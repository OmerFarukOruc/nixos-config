# The hourly health check of the server gastrodili-web, run from this host. It
# logs in over the tailnet as gastrodili-monitor, whose forced command prints
# the server's health report (nixosModules/gastrodili-web.nix), and keeps one
# GitHub issue open while the server needs attention, in the repository and
# with the GitHub App of the uptime check (docs/devbox.md, gastrodili host
# health check).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.gastrodiliHealth;
  uptime = config.oruc.gastrodiliUptime;
  name = "gastrodili-health";
  script = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gh
      gh-token
      gnugrep
      gnused
      jq
      openssh
      config.services.tailscale.package
    ];
    runtimeEnv.ISSUE_LIB = "${../scripts/lib/github-issue.sh}";
    text = builtins.readFile ../scripts/gastrodili-health.sh;
  };
  serverHost = lib.last (lib.splitString "@" cfg.serverLogin);
in
{
  imports = [ ./gastrodili-uptime.nix ];

  options.oruc.gastrodiliHealth = {
    enable = lib.mkEnableOption "an hourly check of the server gastrodili-web's failed units, disks and nightly upgrade, with one GitHub issue \"Server needs attention\" while one fails (docs/devbox.md, gastrodili host health check)";
    serverLogin = lib.mkOption {
      type = lib.types.str;
      default = "gastrodili-monitor@gastrodili-web";
      description = "The SSH login whose forced command prints the server's health report. The host is the server's MagicDNS name on the tailnet.";
    };
    serverHostKey = lib.mkOption {
      type = lib.types.str;
      default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAymC3JqcelI/dcmDQ1NevBEjy8TT8L91T1UHlhwNBJ1";
      description = "The server's public host key, /etc/ssh/ssh_host_ed25519_key.pub there; the check accepts no other.";
    };
    rootLimit = lib.mkOption {
      type = lib.types.ints.between 1 100;
      default = 85;
      description = "The used percentage of / on the server at which the check fails.";
    };
    bootLimit = lib.mkOption {
      type = lib.types.ints.between 1 100;
      default = 85;
      description = "The used percentage of /boot on the server at which the check fails.";
    };
    upgradeHours = lib.mkOption {
      type = lib.types.ints.positive;
      default = 72;
      description = "Hours since the server's last successful nightly upgrade after which the check fails.";
    };
    controlUrls = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = uptime.probe.controlUrls;
      defaultText = lib.literalExpression "config.oruc.gastrodiliUptime.probe.controlUrls";
      description = "Addresses outside the tailnet, any of which answers whenever this machine is online. An unreachable server while none answers, or while this machine's Tailscale is not Running, is recorded as \"monitor offline\" and changes nothing.";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.${name} = {
      isSystemUser = true;
      group = name;
    };
    users.groups.${name} = { };

    systemd.services.${name} = {
      description = "Check the health of the server gastrodili-web";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment = {
        REPOSITORY = uptime.repository;
        GH_CONFIG_DIR = "/run/${name}/gh";
        GH_NO_UPDATE_NOTIFIER = "1";
        SERVER_LOGIN = cfg.serverLogin;
        KNOWN_HOSTS = pkgs.writeText "${name}-known-hosts" "${serverHost} ${cfg.serverHostKey}\n";
        # Made by hand on this host and never in the repository; its public
        # half is in oruc.gastrodiliWeb.monitorKeys of the server. A run
        # without it fails and makes none, because the server would refuse a
        # new one.
        KEY_FILE = "/var/lib/${name}/id_ed25519";
        CONTROL_URLS = lib.concatStringsSep " " cfg.controlUrls;
        ROOT_LIMIT = toString cfg.rootLimit;
        BOOT_LIMIT = toString cfg.bootLimit;
        UPGRADE_HOURS = toString cfg.upgradeHours;
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe script;
        User = name;
        Group = name;
        # systemd gives the folder and everything in it to the unit's user at
        # each start, so a key made as root before the user existed becomes
        # the user's, and only it and root can read the folder.
        StateDirectory = name;
        StateDirectoryMode = "0700";
        RuntimeDirectory = name;
        LoadCredential = [
          "app-id:${uptime.github.appIdFile}"
          "key:${uptime.github.keyFile}"
        ];
        TimeoutStartSec = "6min";
        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };
    # Ten minutes past the hour, apart from this host's hourly install.
    systemd.timers.${name} = {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:10";
    };
  };
}
