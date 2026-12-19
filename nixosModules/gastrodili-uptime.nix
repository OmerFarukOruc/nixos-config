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
      openssh
    ];
    text = builtins.readFile ../scripts/gastrodili-uptime.sh;
  };
  github = unit: {
    environment = {
      REPOSITORY = cfg.repository;
      GH_CONFIG_DIR = "/run/${unit}/gh";
      GH_NO_UPDATE_NOTIFIER = "1";
    };
    serviceConfig = {
      Type = "oneshot";
      RuntimeDirectory = unit;
      LoadCredential = [
        "app-id:${cfg.github.appIdFile}"
        "key:${cfg.github.keyFile}"
      ];
      PrivateTmp = true;
      NoNewPrivileges = true;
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
        default = "https://gastrodili-site.gastrodili.workers.dev/";
        description = "The HTTPS address the check requests.";
      };
      expectedHost = lib.mkOption {
        type = lib.types.str;
        default = "gastrodili-site.gastrodili.workers.dev";
        description = "The host, with \":port\" when it is not 443, that the last redirect must end on.";
      };
      marker = lib.mkOption {
        type = lib.types.str;
        default = ''<meta property="og:site_name" content="gastrodili">'';
        description = "Text the home page holds and a hosting placeholder page does not.";
      };
      controlUrl = lib.mkOption {
        type = lib.types.str;
        default = "https://www.gstatic.com/generate_204";
        description = "An address outside the site's host that answers whenever this machine is online. A failure that this address shares is recorded as \"monitor offline\" and opens no issue.";
      };
      caFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Certificate authorities to trust instead of the system's, for a rehearsal against a local test target only.";
      };
    };
    staleCheck = {
      enable = lib.mkEnableOption "a check every five minutes that the probe on the monitor host completed a run within staleAfter seconds, with one GitHub issue while it did not";
      monitorLogin = lib.mkOption {
        type = lib.types.str;
        default = "omer@devbox";
        description = "The SSH login that reads the probe's state on the monitor host.";
      };
      staleAfter = lib.mkOption {
        type = lib.types.ints.positive;
        default = 1200;
        description = "Seconds after the probe's last completed run when the monitor counts as stale.";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.probe.enable {
      users.users.${name} = {
        isSystemUser = true;
        group = name;
      };
      users.groups.${name} = { };

      systemd.services.${name} = lib.recursiveUpdate (github name) {
        description = "Check that the gastrodili home page loads";
        environment = {
          TARGET = cfg.probe.target;
          EXPECTED_HOST = cfg.probe.expectedHost;
          MARKER = cfg.probe.marker;
          CONTROL_URL = cfg.probe.controlUrl;
          USER_AGENT = "gastrodili-uptime/1";
        }
        // lib.optionalAttrs (cfg.probe.caFile != null) { CA_FILE = cfg.probe.caFile; };
        serviceConfig = {
          ExecStart = "${lib.getExe script} probe";
          User = name;
          Group = name;
          # The stale check on another host reads the state file as omer.
          StateDirectory = name;
          StateDirectoryMode = "0755";
          TimeoutStartSec = "4min";
          ProtectSystem = "strict";
          ProtectHome = true;
        };
      };
      systemd.timers.${name} = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:0/5";
      };
    })

    (lib.mkIf cfg.staleCheck.enable {
      systemd.services."${name}-stale" = lib.recursiveUpdate (github "${name}-stale") {
        description = "Check that the gastrodili uptime check still runs";
        environment = {
          MONITOR_LOGIN = cfg.staleCheck.monitorLogin;
          MONITOR_STATE = "/var/lib/${name}/state";
          STALE_AFTER = toString cfg.staleCheck.staleAfter;
        };
        serviceConfig = {
          ExecStart = "${lib.getExe script} stale";
          # The user's SSH config and known hosts reach the monitor host.
          User = config.oruc.machine.user;
          StateDirectory = "${name}-stale";
          TimeoutStartSec = "2min";
        };
      };
      systemd.timers."${name}-stale" = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:2/5";
      };
    })
  ];
}
