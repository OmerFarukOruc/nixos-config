# The two self-hosted GitHub Actions runners of the gastrodili repository
# (docs/devbox.md, gastrodili runners). gastrodili-ci runs the code of every
# branch, so it holds no secret and reaches the public internet alone.
# gastrodili-publish holds the key that may change what the web server serves,
# so it runs only workflows of main.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.gastrodiliRunners;
  health = config.oruc.gastrodiliHealth;
  owner = "OmerFarukOruc";
  repository = "${owner}/gastrodili";
  ci = "gastrodili-ci";
  publish = "gastrodili-publish";
  runners = [
    ci
    publish
  ];
  workDir = name: "/var/lib/${name}/work";
  backups = "/var/lib/${publish}/backups";

  network = "gastrodili-runners-network";
  runnerChain = "gastrodili-runners-out";
  buildChain = "nix-build-out";
  links = {
    ${ci} = {
      host = "gci-host";
      peer = "gci-ns";
      hostAddress = "10.98.97.1";
      address = "10.98.97.2";
    };
    ${publish} = {
      host = "gpub-host";
      peer = "gpub-ns";
      hostAddress = "10.98.97.5";
      address = "10.98.97.6";
    };
  };
  webServerSocket = "/run/gastrodili-web-ssh.sock";
  resolvConf = pkgs.writeText "gastrodili-runners-resolv.conf" ''
    nameserver 1.1.1.1
    nameserver 9.9.9.9
  '';

  # Everything that is not the public internet: the tailnet, private networks
  # and link-local addresses, a cloud's metadata service included.
  privateV4 = [
    "100.64.0.0/10"
    "169.254.0.0/16"
    "10.0.0.0/8"
    "172.16.0.0/12"
    "192.168.0.0/16"
  ];
  privateV6 = [
    "fc00::/7"
    "fe80::/10"
  ];
  nixBuilders = toString config.ids.gids.nixbld;
  rules = chain: lib.concatMapStringsSep "\n" (rule: "-A ${chain} ${rule}");
  buildJump = "OUTPUT -m owner --gid-owner ${nixBuilders} -j ${buildChain}";
  runnerJumps = map (name: "PREROUTING -i ${links.${name}.host} -j ${runnerChain}") runners;
  resolverRules =
    lib.concatMap
      (address: [
        "-o lo -d ${address} -p udp --dport 53 -j RETURN"
        "-o lo -d ${address} -p tcp --dport 53 -j RETURN"
      ])
      [
        "127.0.0.53"
        "127.0.0.54"
      ];

  addNamespace =
    name: with links.${name}; ''
      ip netns add ${name}
      ip netns exec ${name} sysctl -q -w net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1
      ip link add ${host} type veth peer name ${peer} netns ${name}
      ip address add ${hostAddress}/30 dev ${host}
      ip link set ${host} up
      ip -n ${name} link set lo up
      ip -n ${name} address add ${address}/30 dev ${peer}
      ip -n ${name} link set ${peer} up
      ip -n ${name} route add default via ${hostAddress}
    '';
  removeNamespace = name: ''
    ip link delete ${links.${name}.host} 2>/dev/null || true
    ip netns delete ${name} 2>/dev/null || true
  '';

  # Tailscale puts its own rules first in FORWARD, so the packets of the
  # namespaces are dropped before that, in the raw table. A fixed-output Nix
  # build runs outside them and as a Nix build user, whoever asked for it, so
  # those users lose the same networks. The rules stand before a namespace has a
  # way out.
  addNetwork = ''
    iptables-restore -w --noflush <<'RULES'
    *raw
    :${runnerChain} - [0:0]
    ${rules runnerChain (map (net: "-d ${net} -j DROP") privateV4)}
    ${lib.concatMapStringsSep "\n" (jump: "-I ${jump}") runnerJumps}
    COMMIT
    *filter
    :${buildChain} - [0:0]
    ${rules buildChain (
      resolverRules ++ [ "-o lo -j REJECT" ] ++ map (net: "-d ${net} -j REJECT") privateV4
    )}
    -I ${buildJump}
    COMMIT
    RULES
    ip6tables-restore -w --noflush <<'RULES'
    *filter
    :${buildChain} - [0:0]
    ${rules buildChain ([ "-o lo -j REJECT" ] ++ map (net: "-d ${net} -j REJECT") privateV6)}
    -I ${buildJump}
    COMMIT
    RULES
    ${lib.concatMapStringsSep "\n" addNamespace runners}
  '';
  removeRules = tool: table: chain: jumps: ''
    ${lib.concatMapStringsSep "\n" (
      jump: "while ${tool} -w -t ${table} -D ${jump} 2>/dev/null; do :; done"
    ) jumps}
    ${tool} -w -t ${table} -F ${chain} 2>/dev/null || true
    ${tool} -w -t ${table} -X ${chain} 2>/dev/null || true
  '';
  removeNetwork = ''
    ${lib.concatMapStringsSep "\n" removeNamespace runners}
    ${removeRules "iptables" "raw" runnerChain runnerJumps}
    ${removeRules "iptables" "filter" buildChain [ buildJump ]}
    ${removeRules "ip6tables" "filter" buildChain [ buildJump ]}
  '';

  sshConfig = pkgs.writeText "${publish}-ssh-config" ''
    Host gastrodili-vps
      HostName gastrodili-web
      ProxyCommand ${lib.getExe pkgs.netcat-openbsd} -U ${webServerSocket}
      User gastrodili-deploy
      IdentityFile ${config.sops.secrets.gastrodili-publish-deploy-key.path}
      IdentitiesOnly yes
      UserKnownHostsFile ${pkgs.writeText "${publish}-known-hosts" "gastrodili-web ${health.serverHostKey}\n"}
      GlobalKnownHostsFile /dev/null
  '';

  # GitHub runs this before the first step of each job, and a workflow cannot
  # change these variables. A failed hook fails the job but still runs its
  # steps with `if: always()`, so a refusal ends every process of the runner.
  # The whole value is compared, because a branch may be named
  # x@refs/heads/main. The runner also goes on when it cannot start the hook,
  # for example on a full disk, so the deploy key has a passphrase that GitHub
  # gives to jobs of main alone.
  onlyMain = pkgs.writeShellScript "${publish}-only-main.sh" ''
    set -u
    workflow='^${lib.escapeRegex repository}/\.github/workflows/[A-Za-z0-9_-]+\.yml@refs/heads/main$'
    if [[ ''${GITHUB_REPOSITORY:-} == ${repository} && ''${GITHUB_WORKFLOW_REF:-} =~ $workflow ]]; then
      exit 0
    fi
    trap 'kill -KILL -1' EXIT
    message="Refused: ${publish} runs only workflows of main, not ''${GITHUB_WORKFLOW_REF:-one without a name}"
    echo "$message"
    ${lib.getExe' pkgs.util-linux "logger"} -t ${publish} -- "$message"
    exit 1
  '';

  # A finished job makes way for the next one at once. A failed start or a killed
  # runner waits, so that a lasting fault does not flood GitHub with requests.
  pauseAfterFailure = pkgs.writeShellScript "gastrodili-runners-pause-after-failure.sh" ''
    [[ $SERVICE_RESULT == success ]] || exec ${lib.getExe' pkgs.coreutils "sleep"} 13
  '';

  # The registration of nixpkgs' module hands the App's token to curl, and the
  # token of the runner to Runner.Listener, as arguments, which every account of
  # this box can read. These steps do the same work without that.
  registration =
    name:
    lib.getExe (
      pkgs.writeShellApplication {
        name = "gastrodili-runners-registration";
        runtimeInputs = with pkgs; [
          coreutils
          curl
          findutils
          jq
          openssl
        ];
        runtimeEnv = {
          APP_ID = cfg.appId;
          KEY_FILE = config.sops.secrets.gastrodili-runners-app-key.path;
          REPOSITORY = repository;
          RUNNER = name;
        };
        text = builtins.readFile ./gastrodili-runners-registration.sh;
      }
    );
  # The runner takes any argument from ACTIONS_RUNNER_INPUT_<name> too and
  # removes the variable: src/Runner.Listener/CommandSettings.cs of
  # actions/runner. Only the runner's user and root can read its environment.
  configure =
    name:
    pkgs.writeShellScript "${name}-configure.sh" ''
      set -euo pipefail
      state=$1 work=$2 logs=$3
      token=$(<"$state/.new-token")
      ACTIONS_RUNNER_INPUT_TOKEN=$token ${
        config.services.github-runners.${name}.package
      }/bin/Runner.Listener configure \
        --unattended --disableupdate --ephemeral --replace --no-default-labels \
        --url https://github.com/${repository} --name ${name} --labels ${name} --work "$work"
      rm "$state/.new-token"
      mkdir -p "$state/_diag"
      cp -r "$state/_diag/." "$logs/"
      rm -r "$state/_diag"
      ln -s "$logs" "$work/_diag"
      ln -s "$state"/{.credentials,.credentials_rsaparams,.runner} "$work/"
    '';

  runner = name: extra: {
    enable = true;
    inherit name;
    url = "https://github.com/${repository}";
    githubApp = {
      id = cfg.appId;
      login = owner;
      privateKeyFile = config.sops.secrets.gastrodili-runners-app-key.path;
    };
    ephemeral = true;
    user = name;
    group = name;
    workDir = workDir name;
    extraPackages =
      (with pkgs; [
        curl
        devenv
        diffutils
        findutils
        gawk
        gh
        gnugrep
        gnused
        jq
        unzip
        xz
        zstd
      ])
      ++ extra.packages or [ ];
    extraEnvironment = {
      # The host's other caches lie on the tailnet, and each devenv call would
      # wait 25 seconds for them.
      NIX_CONFIG = "substituters = https://cache.nixos.org/";
    }
    // extra.environment or { };
    serviceOverrides = {
      ExecStartPre = lib.mkForce [
        "+${registration name} register %S/github-runner/${name} ${workDir name}"
        "${configure name} %S/github-runner/${name} ${workDir name} %L/github-runner/${name}"
      ];
      ExecStopPost = lib.mkForce [
        "-+${registration name} remove"
        "-+${pauseAfterFailure}"
      ];
      # A refused job kills the runner, and GitHub can be away for a while.
      # RestartSteps would not do: its count also grows with each finished job.
      Restart = lib.mkForce "always";
      RestartSec = 2;
      UMask = "0022";
      LogsDirectoryMode = "0700";
      # Sockets that answer any local user. The name services answer with
      # tailnet names.
      InaccessiblePaths = [
        "-/run/dbus"
        "-/run/nscd"
        "-/run/systemd/resolve/io.systemd.Resolve"
        "-/run/tailscale"
      ];
      NetworkNamespacePath = "/run/netns/${name}";
      BindReadOnlyPaths = [ "${resolvConf}:/etc/resolv.conf" ];
      IPAddressDeny = privateV4 ++ privateV6;
    }
    // extra.service;
  };
in
{
  imports = [ ./gastrodili-health.nix ];

  options.oruc.gastrodiliRunners = {
    enable = lib.mkEnableOption "the self-hosted GitHub Actions runners gastrodili-ci and gastrodili-publish (docs/devbox.md, gastrodili runners)";
    appId = lib.mkOption {
      type = lib.types.ints.positive;
      default = 6390878;
      description = "The ID of the GitHub App gastrodili-runners, which registers the runners. It has Administration on the gastrodili repository and nothing else.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.networking.firewall.enable && !config.networking.nftables.enable;
        message = "nixosModules/gastrodili-runners.nix keeps branch code off the tailnet with iptables rules, and needs the iptables firewall beside them.";
      }
    ];

    users.users = lib.genAttrs runners (name: {
      isSystemUser = true;
      group = name;
    });
    users.groups = lib.genAttrs runners (_: { });

    systemd.tmpfiles.settings.gastrodili-runners =
      lib.listToAttrs (
        lib.concatMap (
          name:
          map
            (
              folder:
              lib.nameValuePair folder {
                d = {
                  mode = "0700";
                  user = name;
                  group = name;
                };
              }
            )
            [
              "/var/lib/${name}"
              (workDir name)
            ]
        ) runners
      )
      // lib.listToAttrs (
        map (name: lib.nameValuePair "/var/log/github-runner/${name}" { e.age = "14d"; }) runners
      )
      // {
        ${backups}.d = {
          mode = "0700";
          user = publish;
          group = publish;
        };
      };

    sops.secrets = {
      gastrodili-runners-app-key = {
        sopsFile = config.oruc.secretFiles."devbox-gastrodili-runners-app-key.yaml";
        key = "app-key";
      };
      gastrodili-publish-deploy-key = {
        sopsFile = config.oruc.secretFiles."devbox-gastrodili-publish-deploy-key.yaml";
        key = "deploy-key";
        owner = publish;
      };
    };

    services.github-runners = {
      ${ci} = runner ci {
        # The home folder is emptied before each job. Without this folder each job
        # downloads and unpacks the inputs of its devenv shell again. The other
        # runner does without, because what a job leaves there could change a
        # later job that has the passphrase of the deploy key.
        environment.NIX_CACHE_HOME = "/var/cache/${ci}/nix";
        service = {
          CacheDirectory = ci;
          CacheDirectoryMode = "0700";
          # Caddy starts under setpriv, which calls capset. The unit has no
          # capability that it could set.
          SystemCallFilter = [ "capset" ];
          # docs/devbox.md has the measurements. The weight, not the quota,
          # makes way for the other work of the box.
          CPUQuota = "1200%";
          CPUWeight = 75;
          MemoryHigh = "12G";
          MemoryMax = "16G";
          TasksMax = 8192;
        };
      };
      ${publish} = runner publish {
        packages = with pkgs; [
          openssh
          rsync
        ];
        environment = {
          ACTIONS_RUNNER_HOOK_JOB_STARTED = "${onlyMain}";
          GASTRODILI_BACKUPS = backups;
          GASTRODILI_SSH_CONFIG = "${sshConfig}";
        };
        service = {
          ReadWritePaths = [ backups ];
          CPUQuota = "200%";
          MemoryMax = "2G";
        };
      };
    };

    # A new system leaves a running job alone. The runner starts anew after each
    # job and then follows the new system.
    systemd.services = lib.mkMerge (
      map (
        name:
        lib.mkIf config.services.github-runners.${name}.enable {
          "github-runner-${name}" = {
            restartIfChanged = false;
            unitConfig.StartLimitIntervalSec = 0;
            bindsTo = [ "${network}.service" ];
            after = [ "${network}.service" ];
          };
        }
      ) runners
      ++ [
        {
          gastrodili-web-ssh = {
            description = "Carries ssh of gastrodili-publish to the web server, the one tailnet address it may reach";
            requires = [ "gastrodili-web-ssh.socket" ];
            after = [ "gastrodili-web-ssh.socket" ];
            # It carries a running deploy.
            restartIfChanged = false;
            serviceConfig = {
              Type = "notify";
              ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd --exit-idle-time=5min gastrodili-web:22";
              DynamicUser = true;
              CapabilityBoundingSet = "";
              NoNewPrivileges = true;
              PrivateDevices = true;
              ProtectHome = true;
              ProtectSystem = "strict";
            };
          };

          # This unit owns every rule and link it makes, so a system without the
          # runners also removes them.
          ${network} = {
            description = "Network of the gastrodili runners: a namespace for each, and the networks they and Nix builds may not reach";
            wantedBy = [ "multi-user.target" ];
            after = [ "firewall.service" ];
            # A stop also stops the runner that is bound to it, and its job.
            restartIfChanged = false;
            path = [
              config.networking.firewall.package
              pkgs.iproute2
              pkgs.procps
            ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            script = ''
              ${removeNetwork}
              ${addNetwork}
            '';
            postStop = removeNetwork;
          };
        }
      ]
    );

    systemd.sockets.gastrodili-web-ssh = {
      description = "The web server's ssh port, for gastrodili-publish";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = webServerSocket;
        SocketUser = publish;
        SocketMode = "0600";
      };
    };

    networking.nat = {
      enable = true;
      internalInterfaces = map (name: links.${name}.host) runners;
    };
  };
}
