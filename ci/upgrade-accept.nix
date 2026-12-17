{ inputs }:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  user = "deployer";
  signingKey = "/var/lib/secure-boot/db.key";
  signingCertificate = "/var/lib/secure-boot/db.pem";
  loader = "/boot/EFI/BOOT/BOOTX64.EFI";

  # The options auto-upgrade.nix reads from modules that need secrets or the
  # machine records, with the values a host without them would have.
  stubs = {
    options = {
      oruc.machine = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
      oruc.telemetry = {
        enable = lib.mkOption { default = false; };
        localOtlpPort = lib.mkOption { default = 4318; };
      };
    };
    config._module.args.sessions.hasAnyDesktop = _: false;
  };
  noSecrets.options.sops.secrets = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule { options.path = lib.mkOption { default = "/run/no-secret"; }; }
    );
    default = { };
  };

  sleeper = {
    wantedBy = [ "default.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
      Restart = "on-failure";
      RestartSec = 300;
    };
  };

  # Each candidate initrd carries one more module, so its boot files differ
  # from the running system's and a reboot host stages it for the next boot.
  newInitrd = modules: { boot.initrd.availableKernelModules = modules; };

  node =
    {
      hostName,
      bootloader,
      specialisations,
      secrets ? noSecrets,
    }:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [
        ../nixosModules/auto-upgrade.nix
        ../nixosModules/upgrade.nix
        ../nixosModules/deploy-host.nix
        stubs
        secrets
      ];

      networking.hostName = hostName;
      time.timeZone = "Europe/Istanbul";
      environment.etc."machine-id".text = "1234567890abcdef1234567890abcdef\n";
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];

      # Boot the disk image through the firmware and the boot loader, so a
      # reboot starts whatever entry the last install made the default.
      virtualisation = {
        useBootLoader = lib.mkForce false;
        directBoot.enable = false;
        useEFIBoot = true;
        useDefaultFilesystems = false;
        bootPartition = null;
        memorySize = 3072;
        fileSystems = {
          "/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
          };
          "/boot" = {
            device = "/dev/disk/by-label/ESP";
            fsType = "vfat";
            noCheck = true;
          };
        };
        # Noon in Europe/Istanbul at every start, outside the night window.
        qemu.options = [ "-rtc base=2026-12-13T09:00:00" ];
      };
      system.build.diskImage = import "${inputs.nixpkgs}/nixos/lib/make-disk-image.nix" {
        inherit config lib pkgs;
        format = "qcow2";
        partitionTableType = "efi";
        bootSize = "2G";
        additionalSpace = "2G";
        copyChannel = false;
      };

      boot.loader = lib.mkMerge [
        {
          efi.canTouchEfiVariables = false;
          timeout = 0;
        }
        (lib.mkIf (bootloader == "limine") {
          limine = {
            enable = true;
            efiSupport = true;
            efiInstallAsRemovable = true;
            maxGenerations = 5;
            # The image's own install has no key yet. A test pauses an install
            # here to cut the power while the boot entries are written.
            extraInstallCommands = ''
              if [ -e ${signingKey} ]; then
                signing=$(mktemp --directory ${loader}.XXXXXX)
                ${pkgs.sbsigntool}/bin/sbsign --key ${signingKey} --cert ${signingCertificate} --output "$signing/signed" ${loader} &&
                  mv "$signing/signed" ${loader}
                signed=$?
                rm --recursive "$signing"
                [ "$signed" = 0 ] || exit "$signed"
              fi
              while [ -e /var/lib/test-block-install ]; do
                touch /run/install-blocked
                sleep 1
              done
            '';
          };
        })
        (lib.mkIf (bootloader == "systemd-boot") {
          systemd-boot = {
            enable = true;
            # As on the hosts, so the menu drops older generations.
            configurationLimit = 5;
            bootCounting = {
              enable = true;
              tries = 2;
            };
          };
        })
      ];
      oruc.deploy.signedBootLoaders = lib.mkIf (bootloader == "limine") {
        certificate = signingCertificate;
        files = [ loader ];
      };

      environment.systemPackages = [
        pkgs.git
        pkgs.openssl
        pkgs.rsync
        pkgs.sbsigntool
      ];
      services.openssh.enable = true;
      services.tailscale.enable = true;
      security.sudo.wheelNeedsPassword = false;
      users.users.${user} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        linger = true;
      };
      # The night work probe reads this account's user manager.
      users.users.sl-factory = {
        isNormalUser = true;
        linger = true;
      };
      systemd.user.services.session-test = sleeper;

      # A flag that breaks sshd in every system, the accepted one included.
      systemd.services.sshd.preStart = lib.mkAfter "test ! -e /var/lib/test-break-sshd";

      oruc.machine = {
        inherit user;
        deployUser = user;
      };
      oruc.autoUpgrade = {
        enable = true;
        reboot = bootloader == "limine";
        issueReports = bootloader == "limine";
        offlineBoots = bootloader == "systemd-boot";
      };
      sops.secrets = lib.mkIf config.oruc.autoUpgrade.issueReports {
        install-reports-app-id = { };
        install-reports-key = { };
        agents-private-values = { };
      };
      # The test starts every run itself.
      systemd.timers.nixos-upgrade.wantedBy = lib.mkForce [ ];
      systemd.timers.install-report = lib.mkIf config.oruc.autoUpgrade.issueReports {
        wantedBy = lib.mkForce [ ];
      };

      specialisation = lib.mapAttrs (_: configuration: { inherit configuration; }) specialisations;
    };

  # Lets a test stop an activation at a known point.
  blockActivation.systemd.services.activation-blocker = {
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      while [ -e /run/block-activation ]; do
        touch /run/activation-blocked
        sleep 1
      done
    '';
  };

  limineNode.imports = [
    switchableTailnet
    (node {
      hostName = "upgrade-target";
      bootloader = "limine";
      specialisations = {
        accepted.environment.etc.candidate.text = "accepted";
        recovered.environment.etc.candidate.text = "recovered";
        good = newInitrd [ "dummy" ];
        next = newInitrd [ "veth" ];
        broken = lib.mkMerge [
          (newInitrd [ "ifb" ])
          { systemd.services.sshd.preStart = lib.mkAfter "exit 1"; }
        ];
        # Fails like broken, with the boot files of the accepted system.
        brokenuser.systemd.services.sshd.preStart = lib.mkAfter "exit 1";
        trialblock = blockActivation;
      };
    })
  ];

  # A default route and a tailnet that are up only while the test says so, so
  # a boot can have no route, as on a laptop away from any network, or a route
  # and a tailnet that is not up yet.
  switchableTailnet =
    { lib, pkgs, ... }:
    {
      networking.dhcpcd.enable = false;
      systemd.services.test-network = {
        wantedBy = [ "multi-user.target" ];
        before = [ "nixos-upgrade-accept.service" ];
        after = [ "network.target" ];
        unitConfig.ConditionPathExists = "/var/lib/test-route-up";
        serviceConfig.Type = "oneshot";
        path = [ pkgs.iproute2 ];
        script = "ip link set eth1 up && ip route replace default dev eth1";
      };
      environment.systemPackages = [
        (lib.hiPrio (
          pkgs.writeShellScriptBin "tailscale" ''
            if [ "$1" = status ] && [ -e /var/lib/test-tailnet-up ]; then
              echo '{"BackendState":"Running"}'
              exit 0
            fi
            exit 1
          ''
        ))
      ];
    };

  systemdBootNode.imports = [
    switchableTailnet
    (node {
      hostName = "nixos-latitude";
      bootloader = "systemd-boot";
      specialisations = {
        recovered.environment.etc.candidate.text = "recovered";
        offline = newInitrd [ "macvlan" ];
        good = newInitrd [ "dummy" ];
        # A runtime switch keeps the old kernel and passes; its own boot fails.
        broken = lib.mkMerge [
          (newInitrd [ "ifb" ])
          {
            systemd.services.sshd.preStart = lib.mkAfter ''
              if [ /run/booted-system -ef /run/current-system ]; then exit 1; fi
            '';
          }
        ];
        # Never reaches its boot check, so each try counts down.
        crashing = lib.mkMerge [
          (newInitrd [ "veth" ])
          { boot.kernelParams = [ "systemd.unit=reboot.target" ]; }
        ];
      };
    })
  ];

  # A host that decrypts real sops files with its SSH host key: at first the one
  # its revision tracks, then those of a live secrets snapshot. The candidates
  # are systems of their own, not specialisations, so each can have one.
  secretsHost = "upgrade-target";
  snapshots = import ./live-snapshots.nix {
    inherit pkgs;
    hosts = [
      secretsHost
      "other-host"
    ];
  };
  secretsFrom = file: {
    sops = {
      defaultSopsFile = file;
      # The file comes from a build, which an evaluation cannot read.
      validateSopsFiles = false;
      age.sshKeyPaths = [ "${snapshots}/keys/${secretsHost}" ];
      secrets.probe = { };
    };
  };
  secretsCandidates =
    let
      live = version: module: {
        imports = [
          module
          (secretsFrom (lib.mkForce "${snapshots}/${version}/${secretsHost}/files/${secretsHost}.yaml"))
        ];
        environment.etc.secrets-snapshot.source = "${snapshots}/${version}/${secretsHost}.marker";
        specialisation.child.configuration.environment.etc.child.text = "child";
      };
      ownIdentity = name: {
        imports = [ ../nixosModules/host-identity.nix ];
        environment.etc.candidate.text = name;
      };
    in
    {
      live1 = live "one" { environment.etc.candidate.text = "live1"; };
      live2 = live "two" { environment.etc.candidate.text = "live2"; };
      live2block = live "two" blockActivation;
      own1 = live "own" (ownIdentity "own1");
      own2 = live "own" (ownIdentity "own2");
      # As a revision from before the check of the keys, such as after a revert.
      ownbare = live "own" {
        imports = [ (ownIdentity "ownbare") ];
        environment.etc."nixos-config-deploy/secrets-readable".enable = false;
      };
      live2broken = live "two" {
        imports = [ (newInitrd [ "ifb" ]) ];
        systemd.services.sshd.preStart = lib.mkAfter "exit 1";
      };
    };
  secretsNode.imports = [
    switchableTailnet
    (node {
      hostName = secretsHost;
      bootloader = "limine";
      specialisations = { };
      secrets = inputs.sops-nix.nixosModules.sops;
    })
    (secretsFrom "${snapshots}/tracked/${secretsHost}.yaml")
    ../nixosModules/secrets-readable.nix
    (
      {
        config,
        extendModules,
        lib,
        pkgs,
        ...
      }:
      {
        options.test.candidates = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.package; };
        config = {
          test.candidates = lib.mapAttrs (
            _: module:
            (extendModules {
              modules = [
                module
                { system.extraDependencies = lib.mkForce [ ]; }
              ];
            }).config.system.build.toplevel
          ) secretsCandidates;
          system.extraDependencies = lib.attrValues config.test.candidates ++ [
            snapshots
            (import ./locked-flake.nix { inherit pkgs; })
            config.system.build.nixos-rebuild
          ];
          # What a run adds to the Nix store must outlive a reboot, so the store
          # is the one on the disk image.
          virtualisation.mountHostNixStore = false;
          environment.systemPackages = [ pkgs.jq ];
          # A test node can switch by default only when it has a specialisation.
          system.switch.enable = true;
        };
      }
    )
  ];

  test =
    {
      name,
      node,
      script,
      arguments ? _: "",
    }:
    pkgs.testers.runNixOSTest {
      inherit name;
      # A host without KVM runs these through emulation, several times slower.
      globalTimeout = 7200;
      nodes.machine = node;
      testScript =
        { nodes, ... }:
        ''
          import os
          import subprocess
          import tempfile

          image = tempfile.NamedTemporaryFile()
          subprocess.run(["${nodes.machine.virtualisation.qemu.package}/bin/qemu-img", "create", "-f", "qcow2",
              "-b", "${nodes.machine.system.build.diskImage}/nixos.qcow2", "-F", "qcow2", image.name], check=True)
          os.environ["NIX_DISK_IMAGE"] = image.name

          deploy_sh = "${../deploy.sh}"
          target_lib = "${../scripts/lib/deploy-target.sh}"
          USER = "${user}"
          HOST = "${nodes.machine.networking.hostName}"
          signing_key = "${signingKey}"
          signing_certificate = "${signingCertificate}"
          loader = "${loader}"
          ${arguments nodes.machine}
          ${builtins.readFile ./upgrade-accept/common.py}
          ${builtins.readFile script}
        '';
    };
in
{
  upgrade-boot-check = test {
    name = "upgrade-boot-check";
    node = limineNode;
    script = ./upgrade-accept/boot-check.py;
  };
  upgrade-power-cut = test {
    name = "upgrade-power-cut";
    node = limineNode;
    script = ./upgrade-accept/power-cut.py;
  };
  upgrade-boot-counting = test {
    name = "upgrade-boot-counting";
    node = systemdBootNode;
    script = ./upgrade-accept/boot-counting.py;
  };
  upgrade-secrets = test {
    name = "upgrade-secrets";
    node = secretsNode;
    script = ./upgrade-accept/secrets.py;
    arguments = machine: ''
      candidates = ${builtins.toJSON machine.test.candidates}
      snapshots = "${snapshots}"
      locked_flake = "${import ./locked-flake.nix { inherit pkgs; }}"
      stock_rebuild = "${machine.system.build.nixos-rebuild}/bin/nixos-rebuild"
    '';
  };
}
