# The server side of the gastrodili deploy tool: the site root, the deploy user,
# Caddy and the reload handshake, built to the Server contract in
# docs/runbooks/deploy.md of the gastrodili repository. Each release brings its
# own Caddy rules (site.caddy), and the tool writes host.caddy, so this module
# holds no rule of the site. docs/gastrodili-web.md maps the contract to it.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.gastrodiliWeb;
  root = cfg.siteRoot;
  deployUser = "gastrodili-deploy";
  caddy = config.services.caddy;
  # The file the Caddy module of nixpkgs links its configFile to.
  caddyfile = "/etc/caddy/caddy_config";
  adminSocket = "/run/caddy/admin.sock";

  # Caddy and the reload unit both run as caddy. In their namespace /var and
  # /srv are empty except for the site root and Caddy's state, home folders are
  # hidden, and the rest of the file system is read-only.
  confinement = {
    ProtectSystem = "strict";
    ProtectHome = true;
    TemporaryFileSystem = [
      "/var:ro"
      "/srv:ro"
    ];
    BindReadOnlyPaths = [ root ];
    PrivateTmp = true;
    PrivateDevices = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectKernelLogs = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    ProtectProc = "invisible";
    ProcSubset = "pid";
    NoNewPrivileges = true;
    RestrictNamespaces = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    MemoryDenyWriteExecute = true;
    SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" ];
    UMask = "0027";
  };

  reload = pkgs.writeShellApplication {
    name = "gastrodili-reload";
    runtimeInputs = [
      pkgs.coreutils
      caddy.package
    ];
    text = ''
      cd ${lib.escapeShellArg root}
      # The id of the newest request, or nothing while the request file is
      # missing or not a regular file.
      newest() {
        if [[ -f reload-request && ! -L reload-request ]]; then
          head -c 65 reload-request | tr -d '\n'
        fi
      }
      answered=$(head -c 65 reload-done | tr -d '\n')
      # A request written while this run answers the one before it starts no
      # second run of the running unit, so the loop answers it here.
      while request=$(newest) && [[ -n $request && $request != "$answered" ]]; do
        if [[ ! $request =~ ^[A-Za-z0-9-]{1,64}$ ]]; then
          echo "reload-request holds no request id, so nothing is reloaded" >&2
          exit 1
        fi
        # A refusal goes to reload-failed: the id, then Caddy's error output.
        if ! output=$(
          caddy validate --config ${caddyfile} --adapter caddyfile 2>&1 &&
            caddy reload --config ${caddyfile} --adapter caddyfile --force 2>&1
        ); then
          printf '%s\n' "$output" >&2
          printf '%s\n%s\n' "$request" "$output" | dd of=reload-failed oflag=nofollow status=none
          exit 1
        fi
        printf '%s\n' "$request" | dd of=reload-done oflag=nofollow status=none
        answered=$request
      done
    '';
  };
in
{
  imports = [ ./ssh.nix ];

  options.oruc.gastrodiliWeb = {
    enable = lib.mkEnableOption "the server side of the gastrodili deploy tool";

    siteRoot = lib.mkOption {
      type = lib.types.strMatching "/srv/[A-Za-z0-9_.-]+";
      default = "/srv/gastrodili";
      description = "The site root that the deploy tool's --target names. It is a folder of /srv, because Caddy's namespace shows nothing else of /srv.";
    };

    deployKeys = lib.mkOption {
      type = lib.types.listOf lib.types.singleLineStr;
      example = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... gastrodili-deploy" ];
      description = "Public SSH keys that log in as ${deployUser}. Whoever holds one controls everything Caddy serves (Trust boundary in the contract).";
    };

    pageCountMonths = lib.mkOption {
      type = lib.types.ints.positive;
      default = 25;
      description = "The months of daily page-view totals that the daily job keeps (Page counts, Retention, in the gastrodili repository).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.groups.${deployUser} = { };
    users.users.${deployUser} = {
      isSystemUser = true;
      group = deployUser;
      description = "gastrodili deploy tool";
      # The tool runs sh -c scripts and rsync --server through the login shell,
      # so the user needs a real one; sshd refuses it a terminal and forwarding.
      shell = pkgs.bashInteractive;
      openssh.authorizedKeys.keys = cfg.deployKeys;
      packages = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gnused
        pkgs.gawk
        pkgs.util-linux
        pkgs.rsync
        caddy.package
      ];
    };
    # Caddy reads auth/*, mode 640, through the deploy user's group.
    users.users.${caddy.user}.extraGroups = [ deployUser ];

    # No user but root may become another user.
    security.sudo.enable = false;

    systemd.tmpfiles.settings.gastrodili-web =
      let
        owned = mode: {
          inherit mode;
          user = deployUser;
          group = deployUser;
        };
        byCaddy = {
          mode = "0644";
          inherit (caddy) user group;
        };
      in
      {
        ${root}.d = owned "0750";
        "${root}/auth".d = owned "0750";
        # An import of a missing file fails Caddy's whole load, so host.caddy
        # exists, empty, before Caddy first starts. f leaves an existing file.
        "${root}/host.caddy".f = owned "0644";
        "${root}/reload-done".f = byCaddy;
        "${root}/reload-failed".f = byCaddy;
        # Files that Caddy creates in the setgid folder keep its group, so the
        # daily job reads them through the group and deletes them as the
        # folder's owner.
        "${root}/logs".d = owned "2770";
        "${root}/logs/access.log".f = {
          mode = "0640";
          inherit (caddy) user;
          group = deployUser;
        };
      }
      //
        lib.genAttrs
          (map (folder: "${root}/${folder}") [
            "releases"
            "previews"
            "preview-builds"
            "incoming"
            "host-files"
          ])
          (_: {
            d = owned "0755";
          });

    services.caddy = {
      enable = true;
      openFirewall = true;
      # The admin socket's default mode, 0200, lets only caddy open it, so other
      # users change Caddy through the reload handshake alone.
      globalConfig = ''
        admin unix/${adminSocket}
        persist_config off
        grace_period 10s
      '';
      # The contract's global log, in place of nixpkgs' "level ERROR": no
      # client address, port, header or TLS detail in any line, no access
      # entry, and no line of Go's HTTP server, whose panic text holds the
      # client's address. It goes to the journal.
      logFormat = ''
        format filter {
          fields {
            request>remote_ip delete
            request>remote_port delete
            request>client_ip delete
            request>headers delete
            request>tls delete
            remote_ip delete
            remote_port delete
            headers delete
          }
        }
        exclude http.log.access http.stdlib
      '';
      extraConfig = ''
        import ${root}/host.caddy
      '';
    };

    systemd.services.caddy = {
      after = [ "systemd-tmpfiles-setup.service" ];
      serviceConfig = confinement // {
        # "-": a missing folder must not keep Caddy from starting.
        ReadWritePaths = [ "-${root}/logs" ];
        RuntimeDirectory = "caddy";
        RuntimeDirectoryMode = "0700";
        # The upstream unit also grants CAP_NET_ADMIN; the empty entry drops it.
        AmbientCapabilities = [
          ""
          "CAP_NET_BIND_SERVICE"
        ];
        CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SocketBindAllow = [
          "tcp:80"
          "tcp:443"
          "udp:443"
        ];
        SocketBindDeny = "any";
      };
    };

    # Caddy refuses to start when it cannot open the page-count log, so root
    # restores the folder and the file before every start of Caddy. The
    # contract's ExecStartPre=-+ in the Caddy unit cannot: systemd runs that
    # command in the unit's mount namespace too, where /srv is read-only, and a
    # missing folder fails the namespace itself. A oneshot that Caddy wants
    # runs again at each start, and Caddy starts even when it fails.
    systemd.services.gastrodili-logs = {
      description = "Restore the folder and the file of the gastrodili page-count log";
      wantedBy = [ "caddy.service" ];
      before = [ "caddy.service" ];
      after = [ "systemd-tmpfiles-setup.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${config.systemd.package}/bin/systemd-tmpfiles --create --prefix=${root}/logs";
      };
    };

    # The handshake: the tool writes an id to reload-request, and this unit
    # answers it in reload-done only after caddy validate and caddy reload pass.
    systemd.paths.gastrodili-reload = {
      wantedBy = [ "paths.target" ];
      pathConfig.PathChanged = "${root}/reload-request";
    };
    systemd.services.gastrodili-reload = {
      description = "Reload Caddy for a request of the gastrodili deploy tool";
      after = [ "caddy.service" ];
      # One deploy reloads several times within seconds. systemd's default
      # limit of 5 starts in 10 seconds would fail the path unit, which then
      # stops watching until it is restarted.
      startLimitIntervalSec = 0;
      serviceConfig = confinement // {
        Type = "oneshot";
        User = caddy.user;
        Group = caddy.group;
        ExecStart = lib.getExe reload;
        # caddy validate opens the page-count log a site names, and creates it
        # when it is missing, so the folder is writable here too.
        ReadWritePaths = [
          "${root}/reload-done"
          "${root}/reload-failed"
          "${root}/logs"
        ];
        # caddy validate provisions every module, and a local CA saves its root
        # in Caddy's data folder. It gets a throwaway one in the private /tmp,
        # so validating never touches Caddy's own state.
        Environment = [
          "XDG_DATA_HOME=/tmp/data"
          "XDG_CONFIG_HOME=/tmp/config"
        ];
        CapabilityBoundingSet = [ "" ];
        RestrictAddressFamilies = [ "AF_UNIX" ];
        SocketBindDeny = "any";
        # The tool waits 60 seconds for the answer.
        TimeoutStartSec = "50s";
      };
    };

    # The daily page-count job of the release that current names.
    systemd.services.gastrodili-count-views = {
      description = "Count the page views of the gastrodili site";
      path = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.gawk
        pkgs.util-linux
      ];
      serviceConfig = {
        Type = "oneshot";
        User = deployUser;
        Group = deployUser;
        ExecStart = "${pkgs.bash}/bin/sh ${root}/current/count-views.sh ${root} ${toString cfg.pageCountMonths}";
        ProtectSystem = "strict";
        ReadWritePaths = [ root ];
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        PrivateNetwork = true;
        NoNewPrivileges = true;
      };
    };
    systemd.timers.gastrodili-count-views = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        # 15 minutes after Caddy's hourly roll at midnight; Persistent runs a
        # missed night at the next boot.
        OnCalendar = "*-*-* 00:15:00 Europe/Istanbul";
        Persistent = true;
      };
    };

    services.openssh = {
      enable = true;
      ports = [ 22 ];
      settings.AllowUsers = [ deployUser ];
      extraConfig = ''
        Match User ${deployUser}
          AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
          PermitTTY no
          AllowTcpForwarding no
          AllowStreamLocalForwarding no
          AllowAgentForwarding no
          X11Forwarding no
          PermitTunnel no
          PermitUserRC no
      '';
    };

    networking.firewall = {
      enable = true;
      allowPing = false;
      allowedTCPPorts = [ 22 ];
    };

    # The hourly installer of nixosModules/auto-upgrade.nix skips a host with
    # less than 10 GiB of free memory and needs Tailscale, so this host runs
    # nixpkgs' own installer; its evaluation took 0.7 GB (2026-12-19). It
    # builds main once a night and reboots only for a new kernel, initrd or
    # kernel modules, in devbox's window of 03:00 to 07:00, when the site has
    # the fewest readers.
    system.autoUpgrade = {
      enable = true;
      flake = "github:OmerFarukOruc/nixos-config#${config.networking.hostName}";
      upgrade = false;
      dates = "04:00";
      randomizedDelaySec = "30min";
      allowReboot = true;
      rebootWindow = {
        lower = "03:00";
        upper = "07:00";
      };
    };
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Each night can add a generation, and the disk is small.
    nix.gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 14d";
    };

    # A VM test turns it off, as qemu-vm.nix does.
    services.timesyncd.enable = lib.mkDefault true;
    services.journald.settings.Journal = {
      Storage = "persistent";
      SystemMaxUse = "512M";
    };
  };
}
