# A self-hosted Claude Code environment confined to its own user.
#
# The user's login shell is a bubblewrap sandbox: it sees the nix store, a
# minimal generated /etc, private /tmp, /run and /proc, and its own home. The
# rest of the host (/etc, /var, /root, other homes, sockets under /run, the nix
# daemon) is not mounted. Outbound traffic from the user is allowed to the
# internet but rejected towards private/tailnet ranges, and the user's slice is
# resource-capped.
#
# Log in with `ssh claude@<host>` (keys from hl1-io.claude-env.authorizedKeys)
# or `sudo -iu claude` from an admin account; both land in the sandbox.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hl1-io.claude-env;
  home = "/home/${cfg.user}";

  env = pkgs.buildEnv {
    name = "claude-env-tools";
    paths =
      cfg.packages
      ++ cfg.extraPackages
      ++ lib.optionals cfg.browser.enable [
        pkgs.chromium
        pkgs.playwright-mcp
      ];
  };

  caBundle = config.environment.etc."ssl/certs/ca-certificates.crt".source;

  # Browsers come from nixpkgs: the ones Playwright/Puppeteer download are
  # generic-linux builds that cannot find their libraries on NixOS.
  browserEnv = lib.optionalString cfg.browser.enable ''
    --setenv PLAYWRIGHT_BROWSERS_PATH ${pkgs.playwright-driver.browsers} \
    --setenv PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD 1 \
    --setenv PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS true \
    --setenv PUPPETEER_SKIP_DOWNLOAD 1 \
    --setenv PUPPETEER_EXECUTABLE_PATH ${lib.getExe pkgs.chromium} \
    --setenv CHROME_PATH ${lib.getExe pkgs.chromium} \
    --setenv FONTCONFIG_FILE ${
      pkgs.makeFontsConf {
        fontDirectories = with pkgs; [
          dejavu_fonts
          liberation_ttf
          noto-fonts
          noto-fonts-color-emoji
        ];
      }
    } \
  '';

  # Expose the host's nix-ld shim so prebuilt binaries pulled in by npm/pip
  # (turbo, biome, prisma engines, ...) can run inside the sandbox.
  nixLd = config.programs.nix-ld;
  nixLdArgs = lib.optionalString nixLd.enable ''
    --setenv NIX_LD ${pkgs.stdenv.cc.bintools.dynamicLinker} \
    --setenv NIX_LD_LIBRARY_PATH ${lib.makeLibraryPath nixLd.libraries} \
    --symlink ${nixLd.package}/libexec/nix-ld /lib64/ld-linux-x86-64.so.2 \
  '';

  etc = pkgs.linkFarm "claude-env-etc" [
    {
      name = "passwd";
      path = pkgs.writeText "passwd" ''
        root:x:0:0::/var/empty:/run/current-system/sw/bin/nologin
        ${cfg.user}:x:${toString cfg.uid}:${toString cfg.uid}::${home}:${env}/bin/bash
        nobody:x:65534:65534::/var/empty:/run/current-system/sw/bin/nologin
      '';
    }
    {
      name = "group";
      path = pkgs.writeText "group" ''
        root:x:0:
        ${cfg.user}:x:${toString cfg.uid}:
        nogroup:x:65534:
      '';
    }
    {
      name = "nsswitch.conf";
      path = pkgs.writeText "nsswitch.conf" ''
        passwd: files
        group: files
        shadow: files
        hosts: files dns
      '';
    }
  ];

  shell =
    (pkgs.writeShellScriptBin "claude-env-shell" ''
      set -eu
      home=${lib.escapeShellArg home}

      cwd="$PWD"
      case "$cwd" in
        "$home" | "$home"/*) ;;
        *) cwd="$home" ;;
      esac

      # A plain login (no -c) gets an interactive login bash.
      if [ "$#" -eq 0 ]; then
        set -- -l
      fi

      exec ${lib.getExe pkgs.bubblewrap} \
        --unshare-all --share-net --die-with-parent \
        --hostname ${lib.escapeShellArg cfg.hostname} \
        --clearenv \
        --setenv HOME "$home" \
        --setenv USER ${cfg.user} \
        --setenv LOGNAME ${cfg.user} \
        --setenv SHELL ${env}/bin/bash \
        --setenv PATH "$home/.local/bin:${env}/bin" \
        --setenv TERM "''${TERM:-xterm-256color}" \
        --setenv COLORTERM "''${COLORTERM:-}" \
        --setenv LANG C.UTF-8 \
        --setenv TERMINFO_DIRS ${env}/share/terminfo \
        --setenv SSL_CERT_FILE /etc/ssl/certs/ca-certificates.crt \
        --setenv NIX_SSL_CERT_FILE /etc/ssl/certs/ca-certificates.crt \
        --setenv CURL_CA_BUNDLE /etc/ssl/certs/ca-certificates.crt \
        --setenv GIT_SSL_CAINFO /etc/ssl/certs/ca-certificates.crt \
        --setenv NODE_EXTRA_CA_CERTS /etc/ssl/certs/ca-certificates.crt \
        --setenv DISABLE_AUTOUPDATER 1 \
        ${browserEnv}${nixLdArgs}--ro-bind /nix/store /nix/store \
        --dev /dev \
        --proc /proc \
        --tmpfs /tmp \
        --tmpfs /run \
        --tmpfs /var/tmp \
        --ro-bind ${etc}/passwd /etc/passwd \
        --ro-bind ${etc}/group /etc/group \
        --ro-bind ${etc}/nsswitch.conf /etc/nsswitch.conf \
        --ro-bind ${caBundle} /etc/ssl/certs/ca-certificates.crt \
        --ro-bind-try /etc/resolv.conf /etc/resolv.conf \
        --ro-bind-try /etc/hosts /etc/hosts \
        --ro-bind-try /etc/localtime /etc/localtime \
        --symlink ${env}/bin/bash /bin/sh \
        --symlink ${env}/bin/bash /bin/bash \
        --symlink ${env}/bin/env /usr/bin/env \
        --bind "$home" "$home" \
        --chdir "$cwd" \
        ${env}/bin/bash "$@"
    '').overrideAttrs
      (old: {
        passthru = (old.passthru or { }) // {
          shellPath = "/bin/claude-env-shell";
        };
      });

  v4Blocked = lib.concatStringsSep "," cfg.blockedNetworks.v4;
  v6Blocked = lib.concatStringsSep "," cfg.blockedNetworks.v6;
  uid = toString cfg.uid;

  iptablesRules =
    cmd: blocked:
    ''
      ${cmd} -w -N claude-env-out 2>/dev/null || true
      ${cmd} -w -F claude-env-out
      ${cmd} -w -D OUTPUT -m owner --uid-owner ${uid} -j claude-env-out 2>/dev/null || true
      ${cmd} -w -I OUTPUT -m owner --uid-owner ${uid} -j claude-env-out
      ${cmd} -w -A claude-env-out -p udp --dport 53 -j RETURN
      ${cmd} -w -A claude-env-out -p tcp --dport 53 -j RETURN
    ''
    +
      lib.concatMapStrings
        (d: ''
          ${cmd} -w -A claude-env-out -d ${d} -j RETURN
        '')
        (if cmd == "iptables" then cfg.allowedPrivateDestinations.v4 else cfg.allowedPrivateDestinations.v6)
    + lib.optionalString (blocked != "") ''
      ${cmd} -w -A claude-env-out -d ${blocked} -j REJECT
    '';

  iptablesStop = cmd: ''
    ${cmd} -w -D OUTPUT -m owner --uid-owner ${uid} -j claude-env-out 2>/dev/null || true
    ${cmd} -w -F claude-env-out 2>/dev/null || true
    ${cmd} -w -X claude-env-out 2>/dev/null || true
  '';

  nftSet = l: "{ ${lib.concatStringsSep ", " l} }";
in
{
  options.hl1-io.claude-env = {
    user = lib.mkOption {
      type = lib.types.str;
      default = "claude";
      description = "Name of the sandboxed user";
    };
    uid = lib.mkOption {
      type = lib.types.int;
      default = 1500;
      description = "Fixed uid (and gid) of the sandboxed user; firewall and slice rules key off it";
    };
    hostname = lib.mkOption {
      type = lib.types.str;
      default = "claude-env";
      description = "Hostname shown inside the sandbox";
    };
    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = config.hl1-io.profile.authorizedKeys;
      defaultText = lib.literalExpression "config.hl1-io.profile.authorizedKeys";
      description = "SSH public keys allowed to log in as the sandboxed user";
    };
    packages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = with pkgs; [
        claude-code
        bashInteractive
        coreutils
        findutils
        diffutils
        gnugrep
        gnused
        gawk
        gnutar
        gzip
        xz
        unzip
        which
        hostname
        less
        procps
        ncurses
        kitty.terminfo
        git
        openssh
        curl
        jq
        ripgrep
        fd
        tree
        gnumake
        nodejs
        python3
      ];
      description = "Tools available on PATH inside the sandbox";
    };
    extraPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ ];
      description = "Additional tools to add to the sandbox without replacing the defaults";
    };
    browser.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Headless Chromium for web development: nixpkgs' Playwright browsers,
        chromium for Puppeteer, the playwright MCP server, and fonts. npm
        `playwright` must match the nixpkgs playwright-driver version.
      '';
    };
    blockedNetworks = {
      v4 = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "10.0.0.0/8"
          "172.16.0.0/12"
          "192.168.0.0/16"
          "100.64.0.0/10"
          "169.254.0.0/16"
        ];
        description = "IPv4 ranges the sandboxed user may not reach (DNS on port 53 is always allowed)";
      };
      v6 = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "fc00::/7"
          "fe80::/10"
        ];
        description = "IPv6 ranges the sandboxed user may not reach (DNS on port 53 is always allowed)";
      };
    };
    allowedPrivateDestinations = {
      v4 = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "10.0.0.5/32" ];
        description = "Exceptions to blockedNetworks.v4";
      };
      v6 = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Exceptions to blockedNetworks.v6";
      };
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "8G";
      description = "MemoryMax for the user's slice";
    };
    cpuQuota = lib.mkOption {
      type = lib.types.str;
      default = "400%";
      description = "CPUQuota for the user's slice";
    };
    tasksMax = lib.mkOption {
      type = lib.types.int;
      default = 4096;
      description = "TasksMax for the user's slice";
    };
    remoteControl = {
      enable = lib.mkEnableOption ''
        a long-running `claude remote-control` server inside the sandbox, so
        sessions can be driven from claude.ai/code or the mobile app without an
        SSH login. Log in once interactively (`claude`, then /login) first'';
      directory = lib.mkOption {
        type = lib.types.str;
        default = home;
        defaultText = lib.literalExpression ''"/home/''${user}"'';
        description = "Directory remote-control sessions start in; must be inside the user's home";
      };
      extraArgs = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [
          "--spawn"
          "worktree"
          "--permission-mode"
          "acceptEdits"
        ];
        description = "Extra arguments for `claude remote-control`";
      };
    };
  };

  config = {
    users.groups.${cfg.user}.gid = cfg.uid;
    users.users.${cfg.user} = {
      isNormalUser = true;
      uid = cfg.uid;
      group = cfg.user;
      extraGroups = lib.mkForce [ ];
      inherit home;
      homeMode = "700";
      createHome = true;
      inherit shell;
      description = "Sandboxed Claude Code environment";
      openssh.authorizedKeys.keys = cfg.authorizedKeys;
    };
    environment.shells = [ shell ];

    # bubblewrap needs unprivileged user namespaces; TIOCSTI injection into the
    # parent terminal is blocked at the kernel instead of with --new-session,
    # which would break job control in the interactive shell.
    security.allowUserNamespaces = true;
    boot.kernel.sysctl."dev.tty.legacy_tiocsti" = lib.mkDefault 0;

    services.openssh.extraConfig = ''
      Match User ${cfg.user}
        AllowTcpForwarding no
        AllowStreamLocalForwarding no
        AllowAgentForwarding no
        X11Forwarding no
        PermitTunnel no
        GatewayPorts no
      Match all
    '';

    systemd.slices."user-${uid}" = {
      overrideStrategy = "asDropin";
      sliceConfig = {
        MemoryMax = cfg.memoryMax;
        CPUQuota = cfg.cpuQuota;
        TasksMax = cfg.tasksMax;
      };
    };

    # A login's sandbox dies with its SSH session (bwrap is the login process and
    # owns the PID namespace), so anything meant to outlive a login runs as its
    # own sandbox under systemd. `script` gives the TUI a pty to draw on.
    systemd.services.claude-remote-control = lib.mkIf cfg.remoteControl.enable {
      description = "Claude Code remote control (sandboxed)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        User = cfg.user;
        Group = cfg.user;
        # Share the login sessions' memory/CPU cap.
        Slice = "user-${uid}.slice";
        WorkingDirectory = cfg.remoteControl.directory;
        ExecStart = lib.escapeShellArgs [
          "${pkgs.util-linux}/bin/script"
          "--quiet"
          "--flush"
          "--return"
          "--command"
          "${shell}/bin/claude-env-shell -c ${
            lib.escapeShellArg ("exec claude remote-control " + lib.escapeShellArgs cfg.remoteControl.extraArgs)
          }"
          "/dev/null"
        ];
        Restart = "always";
        RestartSec = "15s";
      };
      environment.TERM = "xterm-256color";
    };

    networking.firewall = lib.mkIf (!config.networking.nftables.enable) {
      extraCommands = iptablesRules "iptables" v4Blocked + iptablesRules "ip6tables" v6Blocked;
      extraStopCommands = iptablesStop "iptables" + iptablesStop "ip6tables";
    };

    networking.nftables.tables.claude-env = lib.mkIf config.networking.nftables.enable {
      family = "inet";
      content = ''
        chain output {
          type filter hook output priority 0; policy accept;
          meta skuid != ${uid} accept
          udp dport 53 accept
          tcp dport 53 accept
          ${lib.optionalString (
            cfg.allowedPrivateDestinations.v4 != [ ]
          ) "ip daddr ${nftSet cfg.allowedPrivateDestinations.v4} accept"}
          ${lib.optionalString (
            cfg.allowedPrivateDestinations.v6 != [ ]
          ) "ip6 daddr ${nftSet cfg.allowedPrivateDestinations.v6} accept"}
          ${lib.optionalString (
            cfg.blockedNetworks.v4 != [ ]
          ) "ip daddr ${nftSet cfg.blockedNetworks.v4} reject"}
          ${lib.optionalString (
            cfg.blockedNetworks.v6 != [ ]
          ) "ip6 daddr ${nftSet cfg.blockedNetworks.v6} reject"}
        }
      '';
    };
  };
}
