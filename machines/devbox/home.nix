{
  agents,
  config,
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  nodeRuntime = {
    inherit (inputs.nodepkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}) nodejs_26;
  };
  openchamberWeb = pkgs.callPackage ../../pkgs/openchamber-web.nix nodeRuntime;
  openchamberPort = 3000;
  openchamberHarnessEnv = "%t/infisical-agent/openchamber.env";
  vibeProxy = pkgs.callPackage ../../pkgs/vibe-proxy.nix { };
  vibeProxyPort = 8788;
  stayGreen = pkgs.callPackage ../../pkgs/stay-green.nix { src = inputs.stay-green; };
  ampInstall = pkgs.writeShellApplication {
    name = "amp-install";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gzip
      util-linux
    ];
    text = builtins.readFile ./amp-install.sh;
  };
  openchamberRefresh = pkgs.writeShellApplication {
    name = "openchamber-refresh";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gnugrep
      jq
      procps
      systemd
    ];
    text = builtins.readFile ./openchamber-refresh.sh;
  };
  ampOrbDispatch = pkgs.writeShellApplication {
    name = "amp-orb-dispatch";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      docker-client
      gnutar
      jq
    ];
    text = builtins.readFile ./amp-orb-dispatch.sh;
  };
  home = config.home.homeDirectory;
  hold = name: "!%h/.local/state/herdr-maintenance/${name}";
  dispatch = hold "dispatch";
  control = pkgs.writeShellScript "factory-control-unless-held" ''
    set -eu
    dir="$HOME/.local/state/herdr-maintenance"
    ${pkgs.coreutils}/bin/mkdir -p -m700 "$dir"
    exec 8>>"$dir/callback.lock"
    ${pkgs.util-linux}/bin/flock --shared 8
    exec 9</run/nixos-upgrade-start.lock
    ${pkgs.util-linux}/bin/flock --shared --nonblock 9 || exit 0
    if [[ ! -e "$dir/dispatch" && ! -e /run/nixos-upgrade-reboot && ! -e /run/nixos-upgrade-activating ]]; then
      factory-control
    fi
  '';
  failureMarker =
    name: hint:
    let
      failure = import ../../home-manager/modules/failure-marker.nix { inherit lib pkgs; } name hint;
    in
    {
      service = {
        StateDirectory = name;
        ExecStopPost = failure.execStopPost;
      };
      rerunService = {
        StateDirectory = name;
        ExecStopPost = failure.rerun.execStopPost;
      };
      inherit (failure) initContent;
      rerun = failure.rerun // {
        service = lib.recursiveUpdate failure.rerun.service {
          Unit.ConditionPathExists = [
            failure.rerun.service.Unit.ConditionPathExists
            dispatch
            "!/run/nixos-upgrade-reboot"
            "!/run/nixos-upgrade-activating"
          ];
        };
      };
    };
  auditMarker = failureMarker "statuslantern-audit" "journalctl --user -u statuslantern-audit -n 40";
  nightlyMarker = failureMarker "statuslantern-nightly" "journalctl --user -u statuslantern-nightly -n 40; the night's folder is in ~/.local/state/statuslantern-nightly/runs";
  factoryRunMarker = failureMarker "statuslantern-factory-run" "journalctl --user -u statuslantern-factory-run -n 40; the run's folder is in ~/.local/state/statuslantern-factory/runs";
  triageMarker = failureMarker "statuslantern-factory-triage" "journalctl --user -u statuslantern-factory-triage -n 40; the day's starts are reserved in ~/.local/state/statuslantern-factory/starts";
  fixedMarker = failureMarker "statuslantern-factory-fixed" "journalctl --user -u statuslantern-factory-fixed -n 40";
  warningIntakeMarker = failureMarker "statuslantern-factory-warning-intake" "journalctl --user -u statuslantern-factory-warning-intake -n 40";
  digestMarker = failureMarker "statuslantern-tracker-digest" "journalctl --user -u statuslantern-tracker-digest -n 40";
  cliproxyUpdateMarker = failureMarker "cliproxy-update" "journalctl --user -u cliproxy.service -n 40";
  factoryService =
    {
      description,
      script,
      service,
      unit ? { },
      install ? { },
    }:
    {
      Unit = {
        Description = description;
      }
      // unit;
      Service = {
        WorkingDirectory = "%h/Desktop/workspace/statuslantern";
        Environment = [
          "PATH=/run/wrappers/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
        ];
        ExecStart = "${lib.getExe pkgs.devenv} shell -- ${script}";
      }
      // service;
      Install = install;
    };
  factoryResident = {
    service = {
      Restart = "always";
      RestartSec = 5;
    };
    install.WantedBy = [ "default.target" ];
  };
in
{
  imports = [
    ./adb-phone.nix
    ./update-fixer.nix
    {
      systemd.user =
        let
          guarded = marker: {
            Unit.ConditionPathExists = [
              marker
              "!/run/nixos-upgrade-reboot"
              "!/run/nixos-upgrade-activating"
            ];
          };
          trigger.Unit.ConditionPathExists = [ dispatch ];
          scheduled = lib.genAttrs [
            "statuslantern-audit"
            "statuslantern-nightly"
            "statuslantern-check-runner-watch"
            "statuslantern-check-pin-rollout"
            "statuslantern-gate-nightly"
            "statuslantern-gate-stale"
            "statuslantern-check-relay-watch"
            "statuslantern-factory-triage"
            "statuslantern-factory-warning-intake"
            "statuslantern-factory-fixed"
            "statuslantern-tracker-digest"
            "update-fixer"
          ] (_: guarded dispatch);
        in
        {
          services = scheduled // {
            statuslantern-factory-run = trigger;
            statuslantern-nightly-pin-move = guarded dispatch;
          };
          timers = lib.mapAttrs (_: _: trigger) scheduled // {
            statuslantern-audit-rerun = trigger;
            statuslantern-nightly-rerun = trigger;
          };
          paths.statuslantern-factory-run = trigger;
        };
    }
    ../../home-manager/modules/agent-cli.nix
    ../../home-manager/modules/claude-tools.nix
    ../../home-manager/modules/openrouter-free-guardrail.nix
    ../../home-manager/modules/playwright.nix
    ../../home-manager/modules/rex.nix
  ];

  home.packages = [
    agents.amp
    ampOrbDispatch
    pkgs.aws-signing-helper
    pkgs.awscli2
    (pkgs.callPackage ../../pkgs/cf.nix nodeRuntime)
    pkgs.defuddle
    pkgs.devenv
    pkgs.glow
    (pkgs.callPackage ../../pkgs/impeccable.nix nodeRuntime)
    pkgs.openssl
    stayGreen
    pkgs.wrangler
  ];

  # Node from a project's mise.toml comes prebuilt and runs through nix-ld;
  # mise's default on NixOS compiles it, which fails.
  home.sessionVariables.MISE_NODE_COMPILE = "false";
  home.sessionVariables.PYTHONNOUSERSITE = "true";

  # OpenCode's background server continues each unfinished chat in the shared
  # database when it starts, also one that OpenChamber's own OpenCode is running.
  # With the service disabled, a command such as `opencode models` starts a
  # private server instead, which continues none. OpenCode keeps the service's
  # password in the same file.
  home.activation.opencodeServiceOff = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs;
      format = "json";
      empty = "{}";
      mode = "600";
      path = "${config.xdg.configHome}/opencode/service.json";
      staticSettings = (pkgs.formats.json { }).generate "opencode-service.json" { disabled = true; };
      jqOperation = "$dynamic * $static";
    }
  );

  systemd.user.services.openchamber = {
    Unit = {
      Description = "OpenChamber web UI for OpenCode (loopback only)";
      After = [
        "network-online.target"
        "infisical-agent.service"
      ];
      Wants = [
        "network-online.target"
        "infisical-agent.service"
      ];
      X-SwitchMethod = "keep-old";
    };
    Service = {
      EnvironmentFile = [
        "-${openchamberHarnessEnv}"
        osConfig.sops.templates."openchamber.env".path
      ];
      ExecStart = "${lib.getExe pkgs.zsh} -c 'exec ${lib.getExe openchamberWeb} --port ${toString openchamberPort} --host 127.0.0.1 --foreground'";
      WorkingDirectory = "${home}/Desktop/workspace";
      Restart = "on-failure";
      RestartSec = 3;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.openchamber-refresh = {
    Unit.Description = "Restart OpenChamber into its installed version and environment once no OpenCode session runs";
    Service = {
      Type = "oneshot";
      EnvironmentFile = osConfig.sops.templates."openchamber.env".path;
      ExecStart = "${lib.getExe openchamberRefresh} ${openchamberWeb} ${toString openchamberPort} ${openchamberHarnessEnv}";
    };
  };
  systemd.user.timers.openchamber-refresh = {
    Unit.Description = "Check every 10 minutes whether OpenChamber runs its installed version and environment";
    Timer.OnCalendar = "*:0/10";
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.amp-orb-refresh = {
    Unit = {
      Description = "Cache the approved Amp orb base and report upstream digest changes";
      After = [ "docker.service" ];
      Requires = [ "docker.service" ];
    };
    Service = {
      Type = "oneshot";
      Environment = [ "DOCKER_HOST=unix://%t/docker.sock" ];
      ExecStart = "${lib.getExe ampOrbDispatch} refresh";
    };
  };
  systemd.user.timers.amp-orb-refresh = {
    Unit.Description = "Check the Amp orb image daily";
    Timer = {
      OnCalendar = "daily";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.vibe-proxy = {
    Unit = {
      Description = "vibe-proxy: sends OpenCode's Mistral requests to api.mistral.ai as the Vibe CLI (loopback only)";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
    };
    Service = {
      Environment = [
        "VIBE_PROXY_KEY_FILE=/dev/null"
        "VIBE_PROXY_UPSTREAM=https://api.mistral.ai"
      ];
      ExecStart = "${lib.getExe vibeProxy} run --host 127.0.0.1 --port ${toString vibeProxyPort}";
      Restart = "on-failure";
      RestartSec = 3;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.infisical-agent = {
    Unit = {
      Description = "Infisical Agent: keeps a token and the secret files under %t/infisical-agent current";
      After = [ "network-online.target" ];
      Wants = [ "network-online.target" ];
      X-Restart-Triggers = [
        (builtins.hashString "sha256" osConfig.sops.templates."infisical-agent.yaml".content)
      ];
    };
    Service = {
      ExecStart = "${lib.getExe pkgs.infisical} agent --config ${
        osConfig.sops.templates."infisical-agent.yaml".path
      }";
      ExecStartPost = toString (
        pkgs.writeShellScript "infisical-agent-rendered" ''
          for _ in {1..60}; do
            [[ -s $RUNTIME_DIRECTORY/openrouter-guardrail.env ]] && exit 0
            ${pkgs.coreutils}/bin/sleep 1
          done
          echo "the agent wrote no openrouter-guardrail.env within 60 s" >&2
          exit 1
        ''
      );
      RuntimeDirectory = "infisical-agent";
      WorkingDirectory = "%t/infisical-agent";
      RuntimeDirectoryMode = "0700";
      UMask = "0077";
      Restart = "on-failure";
      RestartSec = 30;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.openrouter-free-guardrail = {
    Unit = {
      Wants = [ "infisical-agent.service" ];
      After = [ "infisical-agent.service" ];
    };
    Service.EnvironmentFile = "-%t/infisical-agent/openrouter-guardrail.env";
  };

  # Serves one CI job at a time through a private controller kept outside this
  # repository; the unit is skipped while that file is missing.
  systemd.user.services.ci-listener = {
    Unit = {
      Description = "CI job listener";
      ConditionFileIsExecutable = "%h/.local/libexec/ci-listener/controller";
      # A restart during a switch would end the job it is serving.
      X-SwitchMethod = "keep-old";
    };
    Service = {
      ExecStart = "%h/.local/libexec/ci-listener/controller";
      Environment = [
        "PATH=${
          lib.makeBinPath [
            pkgs.bash
            config.programs.gh.package
            pkgs.coreutils
            pkgs.jq
            pkgs.openssh
            pkgs.util-linux
          ]
        }:/run/wrappers/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
      ];
      UMask = "0077";
      Restart = "always";
      RestartSec = 30;
      RestartSteps = 5;
      RestartMaxDelaySec = "15min";
    };
    Install.WantedBy = [ "default.target" ];
  };

  services.gnome-keyring = {
    enable = true;
    components = [ "secrets" ];
  };

  systemd.user.services = {
    gnome-keyring = {
      Unit.PartOf = lib.mkForce [ ];
      Service = {
        Type = "dbus";
        BusName = "org.freedesktop.secrets";
      };
      Install.WantedBy = lib.mkForce [ "default.target" ];
    };
    amp-runner = {
      Unit = {
        Description = "Shared Amp workspace runner (outbound connection only)";
        After = [ "network-online.target" ];
        Wants = [ "network-online.target" ];
        X-SwitchMethod = "keep-old";
      };
      Service = {
        ExecStartPre = lib.getExe ampInstall;
        ExecStart = "${lib.getExe pkgs.zsh} -c 'PATH=%h/.amp/bin:$$PATH exec amp --no-tui --runner-id %H --share --amp-env --discover-dirs=%h/Desktop/workspace --remote-control-terminal --remote-control-portals --desktop'";
        WorkingDirectory = "${home}/Desktop/workspace";
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
    amp-orb-provider = {
      Unit = {
        Description = "Amp orb provider that runs Omer's orbs in rootless Docker (outbound connection only)";
        After = [
          "docker.service"
          "network-online.target"
        ];
        Wants = [
          "docker.service"
          "network-online.target"
        ];
        X-SwitchMethod = "keep-old";
      };
      Service = {
        ExecStartPre = lib.getExe ampInstall;
        ExecStart = "%h/.amp/bin/amp orb provider /etc/profiles/per-user/${config.home.username}/bin/amp-orb-dispatch";
        Environment = [
          "DOCKER_HOST=unix://%t/docker.sock"
          "PATH=%h/.amp/bin:/run/wrappers/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
        ];
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
    grok-worker = {
      Unit = {
        Description = "Grok Build Cloud Agent worker for Omer's My Machines (outbound connection only)";
        After = [
          "network-online.target"
          "gnome-keyring.service"
        ];
        Wants = [
          "network-online.target"
          "gnome-keyring.service"
        ];
        X-SwitchMethod = "keep-old";
      };
      Service = {
        ExecStart = "${lib.getExe pkgs.zsh} -c 'exec grok worker --computer-use --share-desktop --name %H --worker-dir %h/Desktop/workspace --idle-release-timeout 0 start'";
        WorkingDirectory = "${home}/Desktop/workspace";
        Environment = [ "XAUTHORITY=%h/.Xauthority" ];
        Restart = "always";
        RestartSec = 10;
      };
      Install.WantedBy = [ "default.target" ];
    };
  };

  systemd.user.services.cliproxy =
    let
      up = "${./cliproxy}/cliproxy-up.sh";
    in
    {
      Unit = {
        Description = "CLIProxyAPI (loopback; tailnet-exposed via cliproxy-share)";
        After = [
          "network-online.target"
          "podman.socket"
        ];
        Wants = [ "network-online.target" ];
        Requires = [ "podman.socket" ];
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = up;
        ExecReload = "${up} update";
        ExecStop = "${up} stop";
        Environment = [
          "PATH=${
            lib.makeBinPath [
              pkgs.coreutils
              pkgs.curl
              pkgs.gnugrep
              pkgs.jq
            ]
          }:/run/current-system/sw/bin"
          "CLIPROXY_RENDERED_CONFIG=${osConfig.sops.templates."cliproxy-config.yaml".path}"
          "CLIPROXY_DNS_TOKEN_FILE=${osConfig.sops.secrets.cliproxy-cloudflare-dns-token.path}"
        ];
        EnvironmentFile = osConfig.sops.templates."cliproxy.env".path;
        Restart = "on-failure";
        RestartSec = 5;
        TimeoutStartSec = "15min";
      };
      Install.WantedBy = [ "default.target" ];
    };
  systemd.user.services.cliproxy-update = {
    Unit = {
      Description = "CLIProxyAPI image update";
      After = [ "cliproxy.service" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl --user reload cliproxy.service";
    }
    // cliproxyUpdateMarker.service;
  };
  systemd.user.timers.cliproxy-update = {
    Unit.Description = "Daily CLIProxyAPI image update";
    Timer = {
      OnCalendar = "*-*-* 04:30 Europe/Istanbul";
      Persistent = true;
      RandomizedDelaySec = "15m";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.stay-green = {
    Unit.Description = "Mark Omer's Teams status Available";
    Service = {
      Type = "oneshot";
      Environment = [
        # systemd splits an unquoted value at the space.
        "\"STAY_GREEN_SCHEDULE=Mon-Fri 09:00-18:00\""
        "STAY_GREEN_TIME_ZONE=Europe/Istanbul"
      ];
      ExecStart = "${lib.getExe stayGreen} run";
      TimeoutStartSec = "2min";
      NoNewPrivileges = true;
      MemoryMax = "64M";
    };
  };
  systemd.user.timers.stay-green = {
    Unit.Description = "Keep Omer's Teams status Available in working hours";
    Timer = {
      OnCalendar = "*-*-* *:00/4:00";
      AccuracySec = "10s";
      Persistent = false;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-audit = {
    Unit = {
      Description = "Start the daily Status Lantern telemetry audit agent";
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "oneshot";
      WorkingDirectory = "%h/Desktop/workspace/statuslantern";
      Environment = [
        "PATH=/run/wrappers/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
        "STATUSLANTERN_AUDIT_AGENT=claude"
      ];
      ExecStart = "${lib.getExe pkgs.devenv} shell -- audit-start";
      TimeoutStartSec = "15min";
    }
    // auditMarker.rerunService;
  };
  systemd.user.services.statuslantern-audit-rerun = auditMarker.rerun.service;
  systemd.user.timers.statuslantern-audit-rerun = auditMarker.rerun.timer;
  systemd.user.timers.statuslantern-audit = {
    Unit.Description = "Run the Status Lantern telemetry audit every morning";
    Timer = {
      OnCalendar = "*-*-* 06:00 Europe/Istanbul";
      RandomizedDelaySec = "5m";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-nightly = factoryService {
    description = "Run the nightly Status Lantern dependency, docs and inventory pull request";
    script = "nightly-start";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "10h30min";
      TimeoutStopSec = "10min";
      StateDirectoryMode = "0700";
    }
    // nightlyMarker.rerunService;
    unit.X-SwitchMethod = "keep-old";
  };
  systemd.user.services.statuslantern-nightly-rerun = nightlyMarker.rerun.service;
  systemd.user.timers.statuslantern-nightly-rerun = nightlyMarker.rerun.timer;
  systemd.user.timers.statuslantern-nightly = {
    Unit.Description = "Run the nightly Status Lantern pull request every day";
    Timer = {
      OnCalendar = "*-*-* 14:30:00 UTC";
      RandomizedDelaySec = "5m";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
  systemd.user.services.statuslantern-nightly-pin-move = factoryService {
    description = "Run the nightly Status Lantern pull request as a forced nixpkgs pin move, which runner-watch starts";
    script = "nightly-start --pin-move";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "10h30min";
      TimeoutStopSec = "10min";
    };
    unit.X-SwitchMethod = "keep-old";
  };

  systemd.user.services.statuslantern-check-runner-watch = factoryService {
    description = "Read the online state, version and GitHub dates of ci-1's Status Lantern runners";
    script = "check-event run runner-watch timer -- runner-watch";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "30min";
    };
  };
  systemd.user.timers.statuslantern-check-runner-watch = {
    Unit.Description = "Read ci-1's Status Lantern runners every 6 hours";
    Timer = {
      OnCalendar = "*-*-* 00/6:20:00 UTC";
      RandomizedDelaySec = "5m";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-check-pin-rollout = factoryService {
    description = "Deploy a new Status Lantern nixpkgs pin to observability-1, ci-1 and spare-1 once staging-1 runs it";
    script = "check-event run pin-rollout timer -- pin-rollout";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "4h";
    };
    unit.X-SwitchMethod = "keep-old";
  };
  systemd.user.timers.statuslantern-check-pin-rollout = {
    Unit.Description = "Deploy a new Status Lantern nixpkgs pin every 30 minutes";
    Timer = {
      OnCalendar = "*:05/30";
      Persistent = false;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-gate-nightly = factoryService {
    description = "Start the daily full gate run of Status Lantern on main";
    script = "gh workflow run gate.yml -R StatusLantern/statuslantern --ref main -f force=true -f is_scheduled=true";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "10min";
    };
  };
  systemd.user.timers.statuslantern-gate-nightly = {
    Unit.Description = "Start Status Lantern's full gate run on main every day at 03:17 UTC";
    Timer = {
      OnCalendar = "*-*-* 03:17:00 UTC";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-gate-stale = factoryService {
    description = "Start Status Lantern's sweep of gate statuses that a dead run left pending";
    script = "gh workflow run gate-stale.yml -R StatusLantern/statuslantern --ref main";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "10min";
    };
  };
  systemd.user.timers.statuslantern-gate-stale = {
    Unit.Description = "Start Status Lantern's stale gate sweep at minute 47 of every hour";
    Timer = {
      OnCalendar = "*:47";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-check-relay-watch = factoryService {
    description = "Post to Slack when SigNoz shows no webhook that Status Lantern's alert relay answered";
    script = "check-event run relay-watch timer -- relay-watch";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "5min";
    };
  };
  systemd.user.timers.statuslantern-check-relay-watch = {
    Unit.Description = "Watch Status Lantern's alert relay every 10 minutes";
    Timer = {
      OnCalendar = "*:03/10";
      Persistent = false;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  systemd.user.services.statuslantern-factory-receive = factoryService (
    factoryResident
    // {
      description = "Receive Lamplighter's agent session webhooks for the Status Lantern factory";
      script = "factory-receive --on-receive ${control}";
    }
  );
  systemd.user.services.statuslantern-factory-tunnel = factoryService (
    factoryResident
    // {
      description = "Carry factory.statuslantern.com to the factory receiver through a Cloudflare Tunnel";
      script = "factory-tunnel";
    }
  );
  systemd.user.services.statuslantern-factory-run = factoryService {
    description = "Dispatch pending Status Lantern factory events";
    script = "factory-run";
    service = {
      # A skipped start leaves DirectoryNotEmpty true and retriggers the path.
      ExecCondition = pkgs.writeShellScript "wait-for-upgrade" ''
        while [[ -e /run/nixos-upgrade-activating || -e /run/nixos-upgrade-reboot ]]; do
          ${pkgs.coreutils}/bin/sleep 1
        done
        [[ ! -e "$HOME/.local/state/herdr-maintenance/dispatch" ]]
      '';
      Type = "oneshot";
      TimeoutStartSec = "infinity";
    }
    // factoryRunMarker.service;
    unit = {
      StartLimitIntervalSec = 0;
      X-SwitchMethod = "keep-old";
    };
  };
  systemd.user.paths.statuslantern-factory-run = {
    Unit.Description = "Start the factory run while its inbox holds an event";
    Path = {
      DirectoryNotEmpty = "%h/.local/state/statuslantern-factory/inbox";
      MakeDirectory = true;
    };
    Install.WantedBy = [ "paths.target" ];
  };

  systemd.user.services.statuslantern-factory-triage = factoryService {
    description = "Start a factory run on the oldest ready Status Lantern issue in Todo";
    script = "check-event run triage-start timer -- triage-start";
    unit.X-SwitchMethod = "keep-old";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "15min";
    }
    // triageMarker.service;
  };
  programs.zsh.initContent = lib.concatMapStrings (m: m.initContent) [
    auditMarker
    nightlyMarker
    factoryRunMarker
    triageMarker
    fixedMarker
    warningIntakeMarker
    digestMarker
    cliproxyUpdateMarker
  ];
  systemd.user.services.statuslantern-factory-warning-intake = factoryService {
    description = "Collect warnings for the Status Lantern factory";
    script = "factory-warning-intake";
    unit.X-SwitchMethod = "keep-old";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "15min";
    }
    // warningIntakeMarker.service;
  };
  systemd.user.timers.statuslantern-factory-warning-intake = {
    Unit.Description = "Collect new Status Lantern warnings every minute";
    Timer = {
      OnCalendar = "minutely";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
  systemd.user.services.statuslantern-factory-fixed = factoryService {
    description = "Mark each merged Status Lantern factory pull request fixed and reply in its alert thread";
    script = "factory-fixed";
    unit.X-SwitchMethod = "keep-old";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "15min";
    }
    // fixedMarker.service;
  };
  systemd.user.timers.statuslantern-factory-fixed = {
    Unit.Description = "Run the factory's fixed-mark reconcile every hour";
    Timer = {
      OnCalendar = "hourly";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
  systemd.user.timers.statuslantern-factory-triage = {
    Unit.Description = "Run the factory's picker of Todo issues every 15 minutes";
    Timer = {
      OnCalendar = "*:00/15";
      Persistent = false;
    };
    Install.WantedBy = [ "timers.target" ];
  };
  systemd.user.services.statuslantern-tracker-digest = factoryService {
    description = "Post the daily Status Lantern tracker digest to Slack";
    script = "check-event run tracker-digest timer -- tracker-digest";
    unit.X-SwitchMethod = "keep-old";
    service = {
      Type = "oneshot";
      TimeoutStartSec = "15min";
    }
    // digestMarker.service;
  };
  systemd.user.timers.statuslantern-tracker-digest = {
    Unit.Description = "Post the Status Lantern tracker digest every morning, three hours after the audit";
    Timer = {
      OnCalendar = "*-*-* 09:00 Europe/Istanbul";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # /etc/zshenv replaces a unit's PATH, so every zsh, interactive or not, gets
  # the CLIs that installers put in ~/.local/bin.
  home.sessionPath = [ "$HOME/.local/bin" ];
}
