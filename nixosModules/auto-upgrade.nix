{
  config,
  lib,
  pkgs,
  sessions,
  ...
}:
let
  cfg = config.oruc.autoUpgrade;
  inherit (config.oruc.machine) deployUser;
  state = "/var/lib/nixos-upgrade";
  maintenance = lib.mkIf (config.networking.hostName != "nixos-latitude") "!${state}/maintenance";
  rebootWindow = {
    lower = "03:00";
    upper = "07:00";
  };
  metrics = pkgs.writeShellApplication {
    name = "upgrade-metrics";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gawk
      jq
      systemd
    ];
    runtimeEnv.DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
    text = builtins.readFile ../scripts/upgrade-metrics.sh;
  };
  observer = config.networking.hostName == "nixos-desktop";
  dashboard = pkgs.writeShellApplication {
    name = "upgrade-dashboard";
    runtimeInputs = with pkgs; [
      coreutils
      inetutils
      openssh
    ];
    runtimeEnv.DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
    text = builtins.readFile ../scripts/upgrade-dashboard.sh;
  };
  # deploy.sh runs the candidate's copy from /etc, so the program carries the
  # host's settings itself.
  lifecycle = lib.getExe (
    import ./upgrade-program.nix {
      inherit pkgs;
      environment =
        hostEnvironment
        // lib.optionalAttrs cfg.reboot { REBOOT_DECISION = lib.getExe decide; }
        // lib.optionalAttrs (cfg.rebootScript != null) { REBOOT_SCRIPT = "${cfg.rebootScript}"; }
        // lib.optionalAttrs bootCounting {
          BLESS_BOOT = "${config.systemd.package}/lib/systemd/systemd-bless-boot";
        };
    }
  );
  bootCounting =
    config.boot.loader.systemd-boot.enable && config.boot.loader.systemd-boot.bootCounting.enable;
  condition = pkgs.writeShellApplication {
    name = "nixos-upgrade-condition";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gawk
      gitMinimal
      gnugrep
      gnused
      jq
      procps
      util-linux
      config.systemd.package
    ];
    runtimeEnv.DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
    text = builtins.readFile ../scripts/upgrade-condition.sh;
  };
  coreWork = pkgs.writers.writePython3 "core-work" { } (builtins.readFile ../scripts/core-work.py);
  work = pkgs.writeShellApplication {
    name = "reboot-work";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      procps
      util-linux
      jq
      config.systemd.package
    ];
    runtimeEnv = {
      AGENT_HOMES = lib.concatMapStringsSep " " (
        user: "${user}:${config.users.users.${user}.home}"
      ) cfg.agentUsers;
      CORE_WORK = toString coreWork;
    };
    text = builtins.readFile ../scripts/reboot-work.sh;
  };
  decide = pkgs.writeShellApplication {
    name = "reboot-decision";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      gnused
      util-linux
      config.systemd.package
    ];
    runtimeEnv = {
      REBOOT_WORK = lib.getExe work;
      REBOOT_NOTICE = lib.getExe notice;
      REBOOT_WINDOW_LOWER = rebootWindow.lower;
      REBOOT_WINDOW_UPPER = rebootWindow.upper;
    };
    text = builtins.readFile ../scripts/reboot-decision.sh;
  };
  notice = pkgs.writeShellApplication {
    name = "reboot-notice";
    runtimeInputs = with pkgs; [
      gh
      gh-token
      coreutils
    ];
    text = builtins.readFile ../scripts/reboot-notice.sh;
  };
  report = pkgs.writeShellApplication {
    name = "install-report";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gh
      gh-token
      jq
      util-linux
      gitleaks
      gitMinimal
      gnugrep
      gnused
      config.nix.package
      config.systemd.package
    ];
    text = builtins.readFile ../scripts/install-report.sh;
  };
  failed = pkgs.writeShellApplication {
    name = "nixos-upgrade-failed";
    runtimeInputs = with pkgs; [
      coreutils
      dbus
      gawk
      gnugrep
      gnused
      config.systemd.package
    ];
    runtimeEnv.SECRETS_LIB = "${../scripts/lib/secrets-input.sh}";
    text = builtins.readFile ../scripts/upgrade-failed.sh;
  };
  runReport = mode: ''
    ${pkgs.coreutils}/bin/timeout 120 ${lib.getExe report} ${mode} || echo "install-report: could not queue the install, retrying on the next install"
  '';
  hostEnvironment = {
    HOST = config.networking.hostName;
    SSH_LOGIN = "${config.oruc.machine.user}@${config.networking.hostName}";
    RECOVERY_UNITS =
      "tailscaled.service" + lib.optionalString config.services.openssh.enable " sshd.service";
    REBOOTS = lib.boolToString cfg.reboot;
    SESSION_USER = config.oruc.machine.user;
    SSH_PORT = toString (lib.head (config.services.openssh.ports ++ [ 22 ]));
    OFFLINE_BOOTS = lib.boolToString cfg.offlineBoots;
  };
  reportEnvironment = hostEnvironment // {
    APP_ID_FILE = config.sops.secrets.install-reports-app-id.path;
    KEY_FILE = config.sops.secrets.install-reports-key.path;
    VALUES_FILE = config.sops.secrets.agents-private-values.path;
    GH_CONFIG_DIR = "${state}/gh";
  };
in
{
  options.oruc.autoUpgrade = {
    enable = lib.mkEnableOption "the hourly install of the newest main with system.autoUpgrade";
    reboot = lib.mkEnableOption "a night reboot when the new main changes the kernel, the initrd or the kernel modules (docs/deploy.md, Deploy to a server)";
    issueReports = lib.mkEnableOption "a GitHub issue when installs of main fail on the same build step or check twice within six hours (a temporary failure three times), or on a boot check once, posted as the GitHub App nixos-config-hosts (docs/workstations.md, Failures and notifications); nixosModules/install-reports.nix sets it with the App's secrets";
    offlineBoots = lib.mkEnableOption "boots without a network: a staged system that boots with no default route waits for its network check instead of failing it, for a laptop (docs/recovery.md, A held host)";
    agentUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "The users whose Herdr Core terminals, agents and user units a night reboot waits for. The machine's user is always one.";
    };
    rebootScript = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "A script the hourly install runs after it staged a new kernel, initrd or kernel modules on a host with oruc.autoUpgrade.reboot, after the boot entries are written.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !cfg.reboot || cfg.issueReports;
        message = "The pending reboot notice needs install reporting credentials.";
      }
      {
        assertion = !cfg.reboot || config.time.timeZone == "Europe/Istanbul";
        message = "oruc.autoUpgrade.reboot sets a rebootWindow in Europe/Istanbul time; change the window with the time zone.";
      }
    ];

    oruc.autoUpgrade.agentUsers = lib.mkBefore [ config.oruc.machine.user ];

    oruc.upgrade = {
      updater = "nixos-upgrade";
      nowFile = "${state}/now";
      recoverFile = "${state}/recover";
    };

    systemd.tmpfiles.rules = [
      "d ${state} 0755 root root -"
    ]
    ++ lib.optional cfg.reboot "f /run/nixos-upgrade-start.lock 0644 root root -";

    system.autoUpgrade = {
      enable = true;
      flake = "git+file://${state}/repo.git";
      upgrade = false;
      dates = "hourly";
      randomizedDelaySec = "10min";
      persistent = true;
      allowReboot = false;
    };

    systemd.timers.nixos-upgrade.unitConfig.ConditionPathExists = maintenance;
    systemd.services.nixos-upgrade = {
      after = [ "nixos-upgrade-accept.service" ];
      unitConfig.ConditionPathExists = maintenance;
      unitConfig.ConditionACPower = true;
      script = lib.mkForce ''
        ${lib.optionalString cfg.reboot ''
          lower="${rebootWindow.lower}"
          upper="${rebootWindow.upper}"
          export REBOOT_WINDOW_LOWER=$lower REBOOT_WINDOW_UPPER=$upper
        ''}
        exec ${lifecycle} install
      '';
      onFailure = [ "nixos-upgrade-failed.service" ];
      environment =
        hostEnvironment
        // {
          REPOSITORY = "https://github.com/OmerFarukOruc/nixos-config.git";
          DEPLOY_HOME = config.users.users.${deployUser}.home;
          RUNNING_REVISION_LIB = "${../scripts/lib/running-revision.sh}";
        }
        // lib.optionalAttrs cfg.reboot {
          REBOOT_WORK = lib.getExe work;
        }
        // lib.optionalAttrs cfg.issueReports reportEnvironment;
      serviceConfig = {
        StateDirectory = "nixos-upgrade";
        SyslogIdentifier = "nixos-upgrade";
        TimeoutStartSec = "3h";
        MemoryHigh = "12G";
        ExecCondition = lib.getExe condition;
        TimeoutStopSec = "6min";
        ExecStopPost =
          if cfg.reboot then
            [
              "${lifecycle} recover"
              "${lib.getExe decide} release"
            ]
          else
            "${lifecycle} recover";
        ExecStartPost = pkgs.writeShellScript "nixos-upgrade-installed" (
          ''
            set -eu
            # Neither run installed anything, so the records of earlier runs
            # stay. install-report reports a day of deferred runs.
            case $(<${state}/phase) in
              deferred) ${lib.optionalString cfg.issueReports "${pkgs.coreutils}/bin/touch ${state}/postponing; "}exit 0 ;;
              unchanged | skipped-rejected) exit 0 ;;
            esac
            running=$(${pkgs.coreutils}/bin/readlink -f /run/current-system)
            if [[ $running -ef ${state}/built && $running == "$(${pkgs.coreutils}/bin/readlink -f /nix/var/nix/profiles/system)" ]]; then
              ${lifecycle} record-installed "$running" "$(<${state}/candidate)"
          ''
          + lib.optionalString cfg.issueReports (runReport "installed")
          + ''
            fi
            ${pkgs.coreutils}/bin/rm -f ${state}/failed ${state}/retry ${state}/rejected
          ''
          + lib.optionalString cfg.reboot "exec ${lib.getExe decide}"
        );
      };
    };

    environment.etc."nixos-config-deploy/upgrade-lifecycle".source = lifecycle;

    # The check of each boot after a staged install, before anything chooses a
    # new candidate. It needs no AC power, network fetch or evaluation. With
    # boot counting, it is the only writer that marks a boot good, each time
    # after a check of the running system that booted. systemd-bless-boot.service would
    # mark any boot that reaches boot-complete.target, so it stays masked.
    # Exit 2 (checking again later) is no unit failure, so an activation that
    # starts this unit does not fail on it.
    systemd.services.nixos-upgrade-accept = {
      description = "Check a staged system after it boots";
      wantedBy = [ "multi-user.target" ];
      after = [ "multi-user.target" ];
      restartIfChanged = false;
      environment = lib.optionalAttrs cfg.issueReports (
        reportEnvironment // { INSTALL_REPORT = lib.getExe report; }
      );
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${lifecycle} accept";
        SuccessExitStatus = 2;
        TimeoutStartSec = "15min";
        StateDirectory = "nixos-upgrade";
      };
    };
    systemd.services.systemd-bless-boot.enable = lib.mkIf bootCounting false;
    # Every activation, deploy.sh test included, waits for a running boot
    # check, so the check never sees the running system change under it.
    system.activationScripts.nixosUpgradeWaitCheck.text = "${lifecycle} wait-check || true";
    # Checks again a boot that lacked evidence, and lets a held reboot host
    # reboot into its fallback in the night window.
    systemd.timers.nixos-upgrade-accept = {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:0/15";
    };

    systemd.timers.upgrade-metrics = lib.mkIf config.oruc.telemetry.enable {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:0/5";
    };
    systemd.services.upgrade-metrics = lib.mkIf config.oruc.telemetry.enable {
      description = "Export upgrade gauges through the local collector";
      environment.OTLP_PORT = toString config.oruc.telemetry.localOtlpPort;
      unitConfig.ConditionPathExists = "${state}/events";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "-${lib.getExe metrics}";
        TimeoutStartSec = "30s";
      };
    };

    systemd.user.timers.upgrade-observer = lib.mkIf observer {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:0/15";
    };
    systemd.user.services.upgrade-observer = lib.mkIf observer {
      description = "Check devbox from the desktop";
      unitConfig.ConditionUser = config.oruc.machine.user;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = pkgs.writeShellScript "observe-devbox" ''
          set -eu
          marker="$XDG_RUNTIME_DIR/upgrade-observer"
          if ${lib.getExe dashboard} --watch-devbox; then
            ${pkgs.coreutils}/bin/rm -f "$marker"
          elif [[ -f $marker ]]; then
            if [[ ! -s $marker ]]; then
              ${pkgs.libnotify}/bin/notify-send -u critical "Check devbox" "Two upgrade checks failed. See journalctl --user -u upgrade-observer."
              echo notified > "$marker"
            fi
          else
            : > "$marker"
          fi
        '';
      };
    };

    systemd.timers.install-report = lib.mkIf cfg.issueReports {
      wantedBy = [ "timers.target" ];
      timerConfig.OnCalendar = "*:0/5";
    };

    systemd.services.install-report = lib.mkIf cfg.issueReports {
      description = "Deliver queued installation reports to GitHub";
      environment = reportEnvironment;
      restartIfChanged = false;
      # Any of these starts it: a queued report, a deferred hourly install, or
      # the receipt of a postponed-install issue that may need closing.
      unitConfig.ConditionPathExistsGlob = "|${state}/outbox/*.json";
      unitConfig.ConditionPathExists = [
        "|${state}/postponing"
        "|${state}/postponed"
      ];
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "4min";
        # A delivery outage must not make a concurrent activation fail, and
        # neither command waits on the other's failure.
        ExecStart = [
          "-${pkgs.coreutils}/bin/timeout -k 5 100 ${lib.getExe report} drain"
          "-${pkgs.coreutils}/bin/timeout -k 5 100 ${lib.getExe report} postponed"
        ];
      };
    };

    environment.systemPackages = lib.optional cfg.reboot work;

    systemd.services.nixos-upgrade-failed = {
      description = "Record a failed install of main and report it";
      serviceConfig = {
        Type = "oneshot";
        # upgrade-condition.sh skips installs while this runs.
        TimeoutStartSec = "5min";
      };
      environment =
        lib.optionalAttrs cfg.issueReports (reportEnvironment // { INSTALL_REPORT = lib.getExe report; })
        // lib.optionalAttrs (sessions.hasAnyDesktop config.oruc.machine) {
          POPUP_HOST = config.networking.hostName;
        };
      script = lib.getExe failed;
    };
  };
}
