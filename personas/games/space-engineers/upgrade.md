# Space Engineers Dedicated Server: Migrate from umu-launcher to bare Wine

## Background and diagnosis

The current setup runs `SpaceEngineersDedicated.exe` via `umu-launcher`, which
wraps Wine inside Valve's `pressure-vessel` / `steam-runtime` container. With
this setup:

- The .NET process starts and runs all the way through framework
  initialization, world preallocation, and definition loading.
- It logs `Bind IP : 0.0.0.0:27016` to its own log file
  (`<path>/SpaceEngineersDedicated_<ts>.log`) and then **hangs indefinitely**.
- The very next stage in known-good runs is the Steam GameServer SDK init
  (`steamclient64.dll` -> `Setting breakpad minidump AppID = 244850`). That
  stage requires the Wine process to interact with Steam in ways that the
  pressure-vessel sandbox interferes with.
- Every public reference implementation that successfully runs SEDS on Linux
  (the `mmmaxwwwell` Docker image, Devidian's image, `pelican-eggs`,
  `SEDS-Setup`, the older PlayOnLinux script) uses **plain Wine**, not Proton
  and not pressure-vessel. SEDS is a 64-bit .NET Framework 4.8 application
  with no graphics requirements; Proton is overkill and the sandbox layer
  causes the Steam SDK hang.

The fix is to drop `umu-launcher` and `Proton-GE` and run SEDS under bare
Wine with a Wine prefix we control directly.

## Goals

1. Replace `umu-launcher` + Proton-GE with `wineWowPackages` + `winetricks`.
2. Manage a single, owned Wine prefix at `${cfg.installDir}/wineprefix`.
3. Install `dotnet48` and `vcrun2019` into that prefix during the install
   service (`.NET Framework 4.8` is what the SEDS log confirms it runs on).
4. Map drive `X:` inside the prefix to `${cfg.installDir}` so the existing
   `-path 'X:\instance'` invocation keeps working.
5. Fix the log-tail path so journald actually receives the SE log lines.
6. Keep the existing Xvfb display service — Wine still wants a display even
   when SEDS itself is headless.
7. Leave the existing options (`installDir`, `gamePort`, `queryPort`,
   `extraServerArgs`, etc.) and the `-path 'X:\instance' -noconsole
   -ignorelastsession` invocation untouched.

## Files to change

All paths are relative to the repo root. Files not listed should not be
touched.

### 1. `hl1-io/personas/games/space-engineers/install.nix`

Rewrite this file. The new install service must:

- Run `steamcmd` to install the dedicated server (unchanged).
- Remove the Proton-GE GitHub download block entirely.
- Initialize a fresh 64-bit Wine prefix at `${cfg.installDir}/wineprefix`
  with `WINEARCH=win64` and `wineboot --init`, then wait for `wineserver -w`
  before continuing.
- Create a `dosdevices/x:` symlink in the prefix pointing to
  `${cfg.installDir}` so `X:\game\...` and `X:\instance\...` resolve.
- Run `winetricks -q --no-isolate dotnet48 vcrun2019 corefonts` against that
  prefix. Use `WINEDLLOVERRIDES=mscoree=,mshtml=` for the duration of the
  winetricks call to avoid Wine's built-in stubs fighting the .NET installer.
- Touch `${cfg.installDir}/.initialized` only after winetricks completes
  successfully.

Required nixpkgs inputs to bring into scope inside the script:
`pkgs.wineWowPackages.stable` (provides `wine64`, `wineboot`, `wineserver`),
`pkgs.winetricks`, `pkgs.cabextract`, `pkgs.samba` (for `winbind`, needed by
some MSIs), `pkgs.steamcmd`, `pkgs.coreutils`, `pkgs.gnused`. Drop
`pkgs.curl`, `pkgs.jq`, `pkgs.gnutar` from this file; they were only used
for the Proton-GE download.

The `unitConfig.ConditionPathExists = "!${cfg.installDir}/.initialized"`
guard stays. The `path` attribute should include `pkgs.wineWowPackages.stable`
and `pkgs.winetricks` so they resolve inside the script's PATH (winetricks
shells out to `wine`, `cabextract`, etc., and finding them via PATH is more
reliable than absolute `${pkgs.x}/bin/y` references for tools that in turn
exec each other).

The service should also set these env vars (via `Environment =` in
`serviceConfig`):

```
HOME=${cfg.installDir}
WINEPREFIX=${cfg.installDir}/wineprefix
WINEARCH=win64
WINEDEBUG=-all
DISPLAY=:99
```

Yes, the install service needs `DISPLAY=:99` too — `wineboot` and the
.NET installer both create windows. The display service starts before
`space-engineers.service` but **not** before `space-engineers-install.service`
in the current config; add `space-engineers-display.service` to this unit's
`after` and `requires` so the display is up during install.

### 2. `hl1-io/personas/games/space-engineers/server.nix`

Rewrite the `serverScript` and the service's `Environment`.

The new `serverScript` should:

- Start the log-tail child in the background (same `&` + `wait` pattern is
  fine).
- `cd ${cfg.installDir}/game/DedicatedServer64`.
- Exec wine directly:
  `${pkgs.wineWowPackages.stable}/bin/wine64 ./SpaceEngineersDedicated.exe -path 'X:\instance' -noconsole -ignorelastsession <extraServerArgs>`
- Use `exec` rather than `&` + `wait` so the wine process is PID 1 of the
  cgroup. This makes systemd's lifecycle and signal handling correct.

The new `logTailScript` must look in `${cfg.installDir}/instance` (not
`${cfg.installDir}/game/Logs`) for `SpaceEngineersDedicated_*.log` files.
SEDS writes its logs to the directory passed via `-path`, not into the game
install directory.

Replace the existing `Environment = [ ... ]` block with the bare-wine
equivalent. Drop everything Proton- and umu-related:

```
Environment = [
  "HOME=${cfg.installDir}"
  "WINEPREFIX=${cfg.installDir}/wineprefix"
  "WINEARCH=win64"
  "WINEDEBUG=-all"
  "DISPLAY=:99"
  "WINEDLLOVERRIDES=steamclient64=n,b"
];
```

Remove: `GAMEID`, `STEAM_COMPAT_DATA_PATH`, `STEAM_COMPAT_CLIENT_INSTALL_PATH`,
`PROTONPATH`, `PROTON_NO_FSYNC`, `PROTON_NO_ESYNC`, `USE_XALIA`, `WINEFSYNC`,
`WINEESYNC`, `PROTON_LOG`. None of those have any meaning under bare Wine.

`KillMode = "control-group"` stays — it correctly cleans up wine64,
wineserver, the SEDS process, and the log-tail child together.

### 3. `hl1-io/personas/games/space-engineers/update.nix`

The only change here is removing any reliance on Proton/umu. The current
update script already uses raw `steamcmd` with `HOME=${cfg.installDir}`,
which is correct under bare Wine too. No functional changes needed; just
verify nothing else snuck in.

### 4. `hl1-io/personas/games/space-engineers/default.nix`

- Add `${cfg.installDir}/wineprefix` to the `systemd.tmpfiles.rules` block
  (mode `0750`, owned by the `spaceengineers` user/group).
- Remove `${cfg.installDir}/proton` and `${cfg.installDir}/proton-prefix`
  from `systemd.tmpfiles.rules`.
- In `environment.systemPackages`, replace `umu-launcher` and `xvfb-run`
  (xvfb-run isn't used; Xvfb is invoked directly in display.nix) with
  `pkgs.wineWowPackages.stable` and `pkgs.winetricks`. `steamcmd` stays.
- Firewall rules stay as-is.

### 5. `hl1-io/personas/games/space-engineers/display.nix`

No changes needed. Bare Wine still wants a display.

## Migration steps for the operator (post-deploy)

After the new module builds and is deployed, the existing prefix at
`/var/lib/space-engineers/Games/umu/umu-298740` and the Proton-GE install
under `/var/lib/space-engineers/proton` are dead weight. The first deploy
won't re-run the install service because `.initialized` already exists. The
operator should:

```
systemctl stop space-engineers.service space-engineers-install.service
rm -rf /var/lib/space-engineers/Games \
       /var/lib/space-engineers/proton \
       /var/lib/space-engineers/proton-prefix \
       /var/lib/space-engineers/.initialized
systemctl start space-engineers-install.service
journalctl -u space-engineers-install.service -f
```

Preserve `/var/lib/space-engineers/instance/` (cfg + saves) and
`/var/lib/space-engineers/game/` (the SEDS install). Re-running the install
service against an already-installed `game/` dir is a no-op for steamcmd
beyond a manifest check.

The install service is expected to take 5–15 minutes the first time —
`dotnet48` downloads and runs the official Microsoft installer inside the
prefix.

## Verification (after install completes)

1. `systemctl status space-engineers.service` — should be `active (running)`,
   not flapping.
2. `ss -lunp | grep -E '2701[56]|8766'` — must show the wine64 process bound
   to UDP 27015, 27016, and 8766 on 0.0.0.0.
3. `tail -F /var/lib/space-engineers/instance/SpaceEngineersDedicated_*.log`
   — should progress past `Bind IP : 0.0.0.0:27016` into Steam SDK init
   lines (`Setting breakpad minidump AppID = 244850`, `Logging on Steam`,
   etc.) and then into world load.
4. `journalctl -u space-engineers -f` — should now contain the tailed SE
   log lines tagged `space-engineers-game` (because the log-tail path is
   now correct).
5. From a Steam client on the LAN, the server should appear in the LAN tab
   of the Space Engineers server browser.

## Risks and watch-outs

- **`dotnet48` install failures.** The Microsoft installer is finicky in
  Wine. If winetricks fails, common fixes are: add `WINEDLLOVERRIDES=
  mscoree=,mshtml=` (already in the spec), ensure the prefix is genuinely
  fresh (delete and re-run if rerunning), and switch from
  `wineWowPackages.stable` to `wineWowPackages.staging` if a
  Wine-version-specific bug is hit. Staging often fixes installer edge cases.
- **Headless display.** If Wine complains it can't open a display during
  install, the display service didn't start in time — verify the unit
  ordering in install.nix (`requires` and `after` must include
  `space-engineers-display.service`).
- **`winbind` (Samba) not on PATH.** Some MSIs invoke `ntlm_auth` via
  winbind. If install fails with NTLM-related errors, ensure `pkgs.samba`
  is in the install service's `path`.
- **The old `proton-prefix` and `Games/umu/` dirs are not auto-cleaned.**
  The migration step above is manual on purpose; we don't want a
  configuration change to silently delete state.

## Out of scope for this migration

- Bootstrapping a starter `instance/SpaceEngineers-Dedicated.cfg` — the
  operator already has one.
- Modding/plugin support.
- The update timer (`update.nix`) — already correct.
- The firewall config — already correct.
