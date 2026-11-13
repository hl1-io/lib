{ config, pkgs, ... }:
let
  cfg = config.hl1-io.space-engineers;
  user = "spaceengineers";
  group = "spaceengineers";

  wine = pkgs.wineWowPackages.stable;

  installScript = pkgs.writeShellScript "se-install" ''
    set -euo pipefail
    echo "Installing Space Engineers (App ID ${toString cfg.steamAppId}) via SteamCMD..."
    ${pkgs.steamcmd}/bin/steamcmd \
      +force_install_dir ${cfg.installDir}/game \
      +login anonymous \
      +app_update ${toString cfg.steamAppId} validate \
      +quit

    WINEPREFIX="${cfg.installDir}/wineprefix"

    echo "Initializing 64-bit Wine prefix at $WINEPREFIX..."
    WINEARCH=win64 ${wine}/bin/wineboot --init
    ${wine}/bin/wineserver -w

    echo "Mapping drive X: -> ${cfg.installDir}..."
    mkdir -p "$WINEPREFIX/dosdevices"
    ln -sfn "${cfg.installDir}" "$WINEPREFIX/dosdevices/x:"

    echo "Installing dotnet48, vcrun2019, corefonts via winetricks..."
    WINEDLLOVERRIDES="mscoree=,mshtml=" \
      ${pkgs.winetricks}/bin/winetricks -q --no-isolate dotnet48 vcrun2019 corefonts

    echo "Installation complete."
    touch ${cfg.installDir}/.initialized
  '';
in
{
  systemd.services.space-engineers-install = {
    description = "Space Engineers: First-run installation via SteamCMD";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network-online.target"
      "systemd-tmpfiles-setup.service"
      "space-engineers-display.service"
    ];
    wants = [ "network-online.target" ];
    requires = [ "space-engineers-display.service" ];
    # Skip if already installed
    unitConfig.ConditionPathExists = "!${cfg.installDir}/.initialized";
    path = with pkgs; [
      cabextract
      samba
      coreutils
      gnused
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = user;
      Group = group;
      Environment = [
        "HOME=${cfg.installDir}"
        "WINEPREFIX=${cfg.installDir}/wineprefix"
        "WINEARCH=win64"
        "WINEDEBUG=-all"
        "DISPLAY=:99"
      ];
      ExecStart = installScript;
      StandardOutput = "journal";
      StandardError = "journal";
      SyslogIdentifier = "space-engineers-install";
    };
  };
}
