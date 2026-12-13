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
    text = builtins.readFile ../scripts/upgrade-dashboard.sh;
  };
  lifecycle = lib.getExe (
    import ./upgrade-program.nix {
      inherit pkgs;
      latitude = config.networking.hostName == "nixos-latitude";
    }
  );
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
      AGENTS_USER = config.oruc.machine.user;
      AGENTS_HOME = config.users.users.${config.oruc.machine.user}.home;
      CORE_WORK = toString coreWork;
    };
    text = builtins.readFile ../scripts/reboot-work.sh;
  };
  decide = pkgs.writeShellApplication {
    name = "reboot-decision";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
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
    ];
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
    issueReports = lib.mkEnableOption "a GitHub issue for each revision of main that fails to install twice, posted as the GitHub App nixos-config-hosts (docs/workstations.md, Failures and notifications); nixosModules/install-reports.nix sets it with the App's secrets";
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

    oruc.upgrade = {
      updater = "nixos-upgrade";
      nowFile = "${state}/now";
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
            if [[ $(<${state}/phase) == deferred ]]; then exit 0; fi
            running=$(${pkgs.coreutils}/bin/readlink -f /run/current-system)
            if [[ $running -ef ${state}/built && $running == "$(${pkgs.coreutils}/bin/readlink -f /nix/var/nix/profiles/system)" ]]; then
              printf 'system=%s\nrevision=%s\n' "$running" "$(<${state}/candidate)" >${state}/installed.new
              ${pkgs.coreutils}/bin/mv ${state}/installed.new ${state}/installed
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
      unitConfig.ConditionPathExistsGlob = "${state}/outbox/*.json";
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "2min";
        # A delivery outage must not make a concurrent activation fail.
        ExecStart = "-${pkgs.coreutils}/bin/timeout -k 5 100 ${lib.getExe report} drain";
      };
    };

    environment.systemPackages = lib.optional cfg.reboot work;

    systemd.services.nixos-upgrade-failed = {
      description = "Record a failed install of main and report it";
      serviceConfig.Type = "oneshot";
      environment =
        lib.optionalAttrs cfg.issueReports (reportEnvironment // { INSTALL_REPORT = lib.getExe report; })
        // lib.optionalAttrs (sessions.hasAnyDesktop config.oruc.machine) {
          POPUP_HOST = config.networking.hostName;
        };
      script = lib.getExe failed;
    };
  };
}
