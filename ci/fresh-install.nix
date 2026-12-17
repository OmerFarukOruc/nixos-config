# The flake check fresh-install: docs/install-nixos-latitude.md from an empty
# disk, with a new SSH host key and the bundle of a secrets snapshot, and then
# the first boot of the installed disk.
{ inputs }:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  host = "fresh-host";
  snapshots = import ./live-snapshots.nix {
    inherit pkgs;
    hosts = [
      host
      "other-host"
    ];
  };
  lockedFlake = import ./locked-flake.nix { inherit pkgs; };
  installed = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      inputs.sops-nix.nixosModules.sops
      (
        { modulesPath, ... }:
        {
          imports = [
            "${modulesPath}/profiles/qemu-guest.nix"
            "${modulesPath}/testing/test-instrumentation.nix"
          ];
          networking.hostName = host;
          boot.loader = {
            systemd-boot.enable = true;
            efi.canTouchEfiVariables = false;
            timeout = 0;
          };
          fileSystems = {
            "/" = {
              device = "/dev/disk/by-label/nixos";
              fsType = "ext4";
            };
            "/boot" = {
              device = "/dev/disk/by-label/BOOT";
              fsType = "vfat";
            };
          };
          services.openssh.enable = true;
          sops = {
            defaultSopsFile = "${snapshots}/one/${host}/files/${host}.yaml";
            # The file comes from a build, which an evaluation cannot read.
            validateSopsFiles = false;
            age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
            secrets.probe = { };
          };
          environment.etc.secrets-snapshot.source = "${snapshots}/one/${host}.marker";
          environment.systemPackages = [ (import ../secrets-snapshot { inherit pkgs; }).resolver ];
          system.stateVersion = "26.05";
        }
      )
    ];
  };
  # Systems of the same host that the install must refuse: one that carries the
  # marker of another host, and one whose specialisation does.
  wrongMarker.environment.etc.secrets-snapshot.source =
    lib.mkForce "${snapshots}/one/other-host.marker";
  wrong =
    lib.mapAttrs
      (_: module: (installed.extendModules { modules = [ module ]; }).config.system.build.toplevel)
      {
        system = wrongMarker;
        specialisation.specialisation.child.configuration = wrongMarker;
      };
in
{
  fresh-install = pkgs.testers.runNixOSTest {
    name = "fresh-install";
    globalTimeout = 3600;

    # The installer runs from its own disk and sees an empty one at /dev/vda.
    # It is also the PC that holds the private folder and reaches the installer
    # over SSH.
    nodes.installer = {
      virtualisation = {
        diskImage = "./target.qcow2";
        diskSize = 8192;
        emptyDiskImages = [ 2048 ];
        rootDevice = "/dev/vdb";
        fileSystems."/".autoFormat = true;
        memorySize = 3072;
        additionalPaths = [
          installed.config.system.build.toplevel
          snapshots
          lockedFlake
        ]
        ++ lib.attrValues wrong;
      };
      nix.settings = {
        experimental-features = [
          "nix-command"
          "flakes"
        ];
        substituters = lib.mkForce [ ];
      };
      services.openssh = {
        enable = true;
        settings.PermitRootLogin = "yes";
      };
      environment.systemPackages = [
        pkgs.dosfstools
        pkgs.git
        pkgs.jq
        pkgs.parted
      ];
    };

    nodes.target = {
      virtualisation = {
        diskImage = "./target.qcow2";
        useBootLoader = true;
        useEFIBoot = true;
        useDefaultFilesystems = false;
        efi.keepVariables = false;
        fileSystems."/" = {
          device = "/dev/disk/by-label/the-installed-disk-mounts-its-own";
          fsType = "ext4";
        };
      };
    };

    testScript = ''
      HOST = "${host}"
      system = "${installed.config.system.build.toplevel}"
      wrong = ${builtins.toJSON wrong}
      snapshots = "${snapshots}"
      locked_flake = "${lockedFlake}"
      ${builtins.readFile ./fresh-install/test.py}
    '';
  };
}
