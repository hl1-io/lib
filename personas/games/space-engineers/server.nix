{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.hl1-io.space-engineers;
  user = "spaceengineers";
  group = "spaceengineers";

  # Tails the newest log file from the instance directory into journald.
  # Runs as a background child in the same cgroup; killed automatically when
  # the service stops via KillMode=control-group.
  logTailScript = pkgs.writeShellScript "se-log-tail" ''
    set -euo pipefail
    LOG_DIR=${cfg.installDir}/instance

    # Wait up to 30s for the log directory to be populated
    for i in $(${pkgs.coreutils}/bin/seq 30); do
      LOG=$(find "$LOG_DIR" -name "SpaceEngineersDedicated_*.log" 2>/dev/null | sort | tail -1 || true)
      [ -n "$LOG" ] && break
      sleep 1
    done

    if [ -z "''${LOG:-}" ]; then
      echo "se-log-tail: no log file appeared in $LOG_DIR after 30s"
      exit 0
    fi

    echo "se-log-tail: tailing $LOG"
    exec tail -n0 -f "$LOG" | ${pkgs.util-linux}/bin/logger -t space-engineers-game
  '';

  serverScript = pkgs.writeShellScript "se-server" ''
    set -euo pipefail

    # Start log forwarding in the background (same cgroup, auto-killed on stop)
    ${logTailScript} &

    cd ${cfg.installDir}/game/DedicatedServer64
    exec ${pkgs.wineWowPackages.stable}/bin/wine64 \
      ./SpaceEngineersDedicated.exe \
      -path 'X:\instance' \
      -noconsole \
      -ignorelastsession \
      ${lib.concatStringsSep " " cfg.extraServerArgs}
  '';
in
{
  systemd.services.space-engineers = {
    description = "Space Engineers Dedicated Server";
    wantedBy = [ "multi-user.target" ];
    requires = [
      "space-engineers-install.service"
      "space-engineers-display.service"
    ];
    after = [
      "space-engineers-install.service"
      "network-online.target"
      "space-engineers-display.service"
    ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      Type = "simple";
      User = user;
      Group = group;
      WorkingDirectory = "${cfg.installDir}/game";
      Environment = [
        "HOME=${cfg.installDir}"
        "WINEPREFIX=${cfg.installDir}/wineprefix"
        "WINEARCH=win64"
        "WINEDEBUG=-all"
        "DISPLAY=:99"
        "WINEDLLOVERRIDES=steamclient64=n,b"
      ];
      ExecStart = serverScript;
      Restart = "on-failure";
      RestartSec = "15s";
      # Kills server + log-tail child together on service stop
      KillMode = "control-group";
      StandardOutput = "journal";
      StandardError = "journal";
      SyslogIdentifier = "space-engineers";
    };
  };
}
