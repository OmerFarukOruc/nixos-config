{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.gastrodiliUptime;
  name = "gastrodili-uptime";
  script = pkgs.writeShellApplication {
    inherit name;
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gh
      gh-token
      gnugrep
      gnused
      openssh
    ];
    runtimeEnv.ISSUE_LIB = "${../scripts/lib/github-issue.sh}";
    text = builtins.readFile ../scripts/gastrodili-uptime.sh;
  };
  monitorHost = lib.last (lib.splitString "@" cfg.staleCheck.monitorLogin);
  # Both units run as this system user, so only it and root can read the
  # GitHub App key that systemd hands to a run as a credential.
  unit = unitName: {
    environment = {
      REPOSITORY = cfg.repository;
      GH_CONFIG_DIR = "/run/${unitName}/gh";
      GH_NO_UPDATE_NOTIFIER = "1";
    };
    serviceConfig = {
      Type = "oneshot";
      User = name;
      Group = name;
      StateDirectory = unitName;
      RuntimeDirectory = unitName;
      LoadCredential = [
        "app-id:${cfg.github.appIdFile}"
        "key:${cfg.github.keyFile}"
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
in
{
  options.oruc.gastrodiliUptime = {
    repository = lib.mkOption {
      type = lib.types.str;
      default = "OmerFarukOruc/gastrodili";
      description = "The repository that gets the issues \"Site unavailable\" and \"Uptime monitor stale\".";
    };
    github = {
      appIdFile = lib.mkOption {
        type = lib.types.str;
        default = config.sops.secrets.install-reports-app-id.path;
        defaultText = lib.literalExpression "config.sops.secrets.install-reports-app-id.path";
        description = "File that holds the ID of the GitHub App that writes the issues; its installation must include the repository. The default is the App nixos-config-hosts of nixosModules/install-reports.nix.";
      };
      keyFile = lib.mkOption {
        type = lib.types.str;
        default = config.sops.secrets.install-reports-key.path;
        defaultText = lib.literalExpression "config.sops.secrets.install-reports-key.path";
        description = "File that holds that GitHub App's private key.";
      };
    };
    probe = {
      enable = lib.mkEnableOption "a check of the gastrodili home page every five minutes that opens one GitHub issue per confirmed outage and closes it at recovery (docs/devbox.md, gastrodili uptime check)";
      target = lib.mkOption {
        type = lib.types.str;
        default = "https://gastrodili.com/";
        description = "The HTTPS address the check requests.";
      };
      expectedHost = lib.mkOption {
        type = lib.types.str;
        default = "gastrodili.com";
        description = "The host, with \":port\" when it is not 443, that the last redirect must end on.";
      };
      marker = lib.mkOption {
        type = lib.types.str;
        default = ''<meta property="og:site_name" content="gastrodili">'';
        description = "Text the home page holds and a hosting placeholder page does not.";
      };
      controlUrls = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "https://www.gstatic.com/generate_204"
          "https://api.github.com/"
        ];
        description = "Addresses outside the site's host, any of which answers whenever this machine is online. A failure that all of them share is recorded as \"monitor offline\" and opens no issue; the stale check reports a monitor offline for longer than staleAfter.";
      };
      caFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Certificate authorities to trust instead of the system's, for a rehearsal against a local test target only.";
      };
    };
    staleCheck = {
      enable = lib.mkEnableOption "a check every five minutes that the probe on the monitor host completed a run within staleAfter seconds, with one GitHub issue while it did not (docs/devbox.md, gastrodili uptime check)";
      monitorLogin = lib.mkOption {
        type = lib.types.str;
        default = "omer@devbox";
        description = "The SSH login that reads the probe's state on the monitor host. Tailscale SSH admits this host's node, so the login needs no key.";
      };
      monitorHostKey = lib.mkOption {
        type = lib.types.str;
        default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExjbEtsaeBuStax++Pzzb6sxkpgffL5grNp+71r7zQ0";
        description = "The public host key that the monitor host's Tailscale SSH presents; the stale check accepts no other.";
      };
      staleAfter = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1200;
        description = "Seconds after the probe's last completed run when the monitor counts as stale.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.probe.enable || cfg.staleCheck.enable) {
      users.users.${name} = {
        isSystemUser = true;
        group = name;
      };
      users.groups.${name} = { };
    })

    (lib.mkIf cfg.probe.enable {
      systemd.services.${name} = lib.recursiveUpdate (unit name) {
        description = "Check that the gastrodili home page loads";
        environment = {
          TARGET = cfg.probe.target;
          EXPECTED_HOST = cfg.probe.expectedHost;
          MARKER = cfg.probe.marker;
          CONTROL_URLS = lib.concatStringsSep " " cfg.probe.controlUrls;
          USER_AGENT = "gastrodili-uptime/1";
          TOOL_HEADER = "X-Gastrodili-Tool: uptime";
        }
        // lib.optionalAttrs (cfg.probe.caFile != null) { CA_FILE = cfg.probe.caFile; };
        serviceConfig = {
          ExecStart = "${lib.getExe script} probe";
          # The stale check on another host reads the state file as omer.
          StateDirectoryMode = "0755";
        };
      };
      systemd.timers.${name} = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:0/5";
      };
    })

    (lib.mkIf cfg.staleCheck.enable {
      systemd.services."${name}-stale" = lib.recursiveUpdate (unit "${name}-stale") {
        description = "Check that the gastrodili uptime check still runs";
        environment = {
          MONITOR_LOGIN = cfg.staleCheck.monitorLogin;
          MONITOR_KNOWN_HOSTS = pkgs.writeText "${name}-known-hosts" "${monitorHost} ${cfg.staleCheck.monitorHostKey}\n";
          MONITOR_STATE = "/var/lib/${name}/state";
          STALE_AFTER = toString cfg.staleCheck.staleAfter;
        };
        serviceConfig = {
          ExecStart = "${lib.getExe script} stale";
        };
      };
      systemd.timers."${name}-stale" = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:2/5";
      };
    })
  ];
}
