{
  config,
  inputs,
  pkgs,
  llmAgents,
  ...
}:
let
  secret = name: config.sops.placeholder.${name};
in
{
  oruc.ovis.enable = true;
  imports = [
    inputs.disko.nixosModules.disko
    inputs.sops-nix.nixosModules.sops
    ./disk.nix
    ./enes.nix
    ./factory-agent-files.nix
    ./rex.nix
    ./services.nix
    ./threadsift.nix
    ../../nixosModules/agent-runtime.nix
    ../../nixosModules/agents.nix
    ../../nixosModules/install-reports.nix
    ../../nixosModules/envfs.nix
    ../../nixosModules/gastrodili-health.nix
    ../../nixosModules/gastrodili-runners.nix
    ../../nixosModules/gastrodili-uptime.nix
    ../../nixosModules/rootless-containers.nix
    ../../nixosModules/tailnet-web.nix
  ];

  # With Nix's default of 1 MiB, devenv 2.4.0 hangs for ever while it downloads
  # the nixpkgs archive into an empty cache.
  nix.settings.download-buffer-size = 1024 * 1024 * 1024;

  boot.loader.efi.canTouchEfiVariables = false;

  services.qemuGuest.enable = true;

  oruc.gastrodiliUptime.probe.enable = true;
  oruc.gastrodiliHealth.enable = true;
  oruc.gastrodiliRunners.enable = true;

  services.smartd.enable = false;

  oruc.autoUpgrade = {
    enable = true;
    reboot = true;
  };

  oruc.deploy = {
    sessionIgnore = [
      "amp-orb-provider.service"
      "amp-runner.service"
      "claude-remote-control-*.service"
      "docker.service"
      "grok-worker.service"
      "hc-hold-*.service"
      "hc-serve-*.service"
      "hc-shutdown-*.service"
      "openchamber.service"
    ];
  };

  sops = {
    defaultSopsFile = config.oruc.secretFiles."devbox.yaml";
    age.sshKeyPaths = [ ];
    secrets = {
      omer-password-hash = {
        sopsFile = config.oruc.secretFiles."devbox-omer-password-hash.yaml";
        neededForUsers = true;
      };
      root-password-hash = {
        sopsFile = config.oruc.secretFiles."devbox-root-password-hash.yaml";
        neededForUsers = true;
      };
      network-ipv4-address = { };
      network-ipv4-gateway = { };
      network-ipv6-address = { };
      network-dns-1 = { };
      network-dns-2 = { };
      network-dns-3 = { };
      cloudflare-acme-dns-token.sopsFile = config.oruc.secretFiles."devbox-acme.yaml";
    };
    templates."10-public.network" = {
      group = "systemd-network";
      mode = "0440";
      restartUnits = [ "systemd-networkd.service" ];
      content = ''
        [Match]
        Type=ether
        Name=en* eth*

        [Network]
        DHCP=no
        IPv6AcceptRA=no
        Address=${secret "network-ipv4-address"}
        Address=${secret "network-ipv6-address"}
        DNS=${secret "network-dns-1"}
        DNS=${secret "network-dns-2"}
        DNS=${secret "network-dns-3"}

        [Route]
        Gateway=${secret "network-ipv4-gateway"}
        GatewayOnLink=yes

        [Route]
        Gateway=fe80::1
      '';
    };
  };

  oruc.telemetry = {
    enable = true;
    environment = "dev";
    endpoint = "signoz.statuslantern.com:4317";
    insecure = true;
    filesystemMounts = [ "/tmp" ];
    certificates.aws-agent = "${
      config.users.users.${config.oruc.machine.user}.home
    }/.aws/rolesanywhere/leaf.pem";
  };

  networking = {
    useDHCP = false;
    useNetworkd = true;
  };
  services.resolved.enable = true;
  environment.etc."systemd/network/10-public.network".source =
    config.sops.templates."10-public.network".path;
  environment.etc."ampcode/managed-settings.json".text = builtins.toJSON {
    "amp.remoteThreadCreation.enabled" = true;
    "amp.updates.mode" = "auto";
  };
  environment.etc."openchamber/policy.json".text = builtins.toJSON {
    opencodeBinary = "/etc/profiles/per-user/${config.oruc.machine.user}/bin/opencode";
  };

  users.mutableUsers = false;
  users.groups.${config.oruc.machine.user}.gid = 1003;
  users.users.${config.oruc.machine.user} = {
    uid = 1003;
    group = config.oruc.machine.user;
    autoSubUidGidRange = false;
    subUidRanges = [
      {
        startUid = 100000;
        count = 65536;
      }
    ];
    subGidRanges = [
      {
        startGid = 100000;
        count = 65536;
      }
    ];
    linger = true;
    hashedPasswordFile = config.sops.secrets.omer-password-hash.path;
  };
  users.users.root.hashedPasswordFile = config.sops.secrets.root-password-hash.path;

  users.groups.sl-factory = { };
  users.users.sl-factory = {
    isNormalUser = true;
    group = "sl-factory";
    home = "/home/sl-factory";
    homeMode = "700";
    autoSubUidGidRange = false;
    description = "Status Lantern factory run user";
    linger = true;
    packages = [
      pkgs.devenv
      pkgs.git
      pkgs.jq
      pkgs.openssh
      llmAgents.claude-code
      llmAgents.codex
      llmAgents.grok
    ];
  };
  # sl-factory has no subordinate UID range, so RootlessKit cannot map users for
  # it and its rootless Docker daemon fails at every start of its user manager.
  # A list adds this line next to the NixOS module's ConditionUser=!root.
  systemd.user.services.docker.unitConfig.ConditionUser = [ "!sl-factory" ];
  security.sudo.extraRules = [
    {
      users = [ config.oruc.machine.user ];
      runAs = "sl-factory";
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];
  security.sudo.extraConfig = ''
    Defaults>sl-factory !use_pty
  '';
  boot.kernel.sysctl."dev.tty.legacy_tiocsti" = 0;
  # 100.127.140.73 is observability-1's tailnet address, where
  # signoz.statuslantern.com serves the SigNoz API on 443.
  networking.firewall.extraCommands = ''
    iptables -w -N sl-factory-out 2>/dev/null || true
    ip6tables -w -N sl-factory-out 2>/dev/null || true
    iptables-restore -w --noflush <<'RULES'
    *filter
    -F sl-factory-out
    -A sl-factory-out -o lo -d 127.0.0.53 -p udp --dport 53 -j RETURN
    -A sl-factory-out -o lo -d 127.0.0.53 -p tcp --dport 53 -j RETURN
    -A sl-factory-out -o lo -d 127.0.0.54 -p udp --dport 53 -j RETURN
    -A sl-factory-out -o lo -d 127.0.0.54 -p tcp --dport 53 -j RETURN
    -A sl-factory-out -o lo -j REJECT
    -A sl-factory-out -o tailscale0 -d 100.127.140.73 -p tcp --dport 443 -j RETURN
    -A sl-factory-out -o tailscale0 -j REJECT
    COMMIT
    RULES
    ip6tables-restore -w --noflush <<'RULES'
    *filter
    -F sl-factory-out
    -A sl-factory-out -o lo -j REJECT
    -A sl-factory-out -o tailscale0 -j REJECT
    COMMIT
    RULES
    iptables -w -C OUTPUT -m owner --uid-owner sl-factory -j sl-factory-out 2>/dev/null ||
      iptables -w -I OUTPUT -m owner --uid-owner sl-factory -j sl-factory-out
    ip6tables -w -C OUTPUT -m owner --uid-owner sl-factory -j sl-factory-out 2>/dev/null ||
      ip6tables -w -I OUTPUT -m owner --uid-owner sl-factory -j sl-factory-out
  '';
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "factory-pane";
      text = ''
        worktree=''${1:?usage: factory-pane WORKTREE ACCOUNT COMMAND [ARGS...]}
        account=''${2:?usage: factory-pane WORKTREE ACCOUNT COMMAND [ARGS...]}
        if [ "$account" != - ]; then
          [[ $account =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || {
            echo "factory-pane: $account is not an account name" >&2
            exit 1
          }
          { set +x; } 2>/dev/null
          token=$HOME/.config/claude-tokens/$account
          CLAUDE_CODE_OAUTH_TOKEN=
          [ ! -f "$token" ] || CLAUDE_CODE_OAUTH_TOKEN=$(<"$token")
          CLAUDE_CODE_OAUTH_TOKEN=''${CLAUDE_CODE_OAUTH_TOKEN//[[:space:]]/}
          [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || {
            echo "factory-pane: $token is missing or empty, so $account has no factory token" >&2
            exit 1
          }
          export CLAUDE_CODE_OAUTH_TOKEN
        fi
        exec bash "$worktree/nix/devenv/factory-pane.sh" "$@"
      '';
    })
  ];

  # The box has 62 GiB of RAM (observed on 2026-10-27); the numbers below are
  # guesses for many agents, not measurements.
  boot.kernel.sysctl."vm.swappiness" = 100;
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 100;
    memoryMax = 16 * 1024 * 1024 * 1024;
  };
  services.journald.settings.Journal.SystemMaxUse = "2G";
  # /tmp stays on the disk and loses files nobody touched for 7 days, except
  # the sockets of tmux and the X servers, which stay while their owners run.
  # The file sorts before systemd's tmp.conf, so its age wins.
  # /tmp/agents ages by modification time alone ("mM:"): a recursive grep by one
  # agent refreshed every access time there and kept 44 GiB past its 7 days.
  # tmpfiles skips a folder while a process holds a flock on it.
  systemd.tmpfiles.settings.omer-tmp = {
    "/tmp".q = {
      mode = "1777";
      user = "root";
      group = "root";
      age = "7d";
    };
    "/tmp/agents".d = {
      mode = "1733";
      user = config.oruc.machine.user;
      group = config.oruc.machine.user;
      age = "mM:7d";
    };
    "/tmp/agents"."a+".argument = "default:other::---";
    "/tmp/tmux-*".x = { };
    "/tmp/.X11-unix".x = { };
    "/tmp/.ICE-unix".x = { };
  };

  home-manager.users.${config.oruc.machine.user}.imports = [ ./home.nix ];

  oruc.tailnetWeb = {
    dnsTokenFile = config.sops.secrets.cloudflare-acme-dns-token.path;
    sites = {
      "openchamber.risoluto.dev" = "127.0.0.1:3000";
      "herdr.risoluto.dev" = "127.0.0.1:7317";
    };
  };

  system.stateVersion = "26.11";
}
