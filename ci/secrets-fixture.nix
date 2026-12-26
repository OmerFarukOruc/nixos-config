# The flake check secrets-fixture: no manual path activates a system built
# with public synthetic secrets (nixosModules/secrets-fixture.nix).
{ inputs }:
let
  inherit (inputs.nixpkgs) lib;
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  fixture = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      ../nixosModules/secrets-fixture.nix
      (
        { modulesPath, ... }:
        {
          # Only for the VM that boots it.
          imports = [ "${modulesPath}/profiles/qemu-guest.nix" ];
          networking.hostName = "fixture";
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "/dev/disk/by-label/fixture";
            fsType = "ext4";
          };
          specialisation.child.configuration.environment.etc.child.text = "child\n";
          system.stateVersion = "26.05";
        }
      )
    ];
  };
  # The fixture's root file system with its closure, as an install would leave
  # it, without a boot loader: the VM starts the system's kernel and initrd
  # itself, the way a boot entry does.
  image = import "${inputs.nixpkgs}/nixos/lib/make-disk-image.nix" {
    inherit lib;
    # The build VM of nixos-unstable at cdaea04 lacks the libz.so.1 that its
    # insmod needs. https://github.com/NixOS/nixpkgs/pull/607347 fixes that,
    # and nodepkgs gets it first. Use pkgs again once the nixpkgs input
    # contains it.
    pkgs = pkgs // {
      vmTools = pkgs.callPackage "${inputs.nodepkgs}/pkgs/build-support/vm" { };
    };
    inherit (fixture) config;
    format = "qcow2";
    partitionTableType = "none";
    label = "fixture";
    installBootLoader = false;
    copyChannel = false;
  };
in
{
  secrets-fixture = pkgs.testers.runNixOSTest {
    name = "secrets-fixture";
    globalTimeout = 1800;

    # A host that has the fixture system in its store, the way a build or a
    # copy from a CI cache would put it there.
    nodes.machine = {
      virtualisation.additionalPaths = [ fixture.config.system.build.toplevel ];
      nix.settings.experimental-features = [ "nix-command" ];
    };

    testScript = ''
      fixture = "${fixture.config.system.build.toplevel}"
      image = "${image}/nixos.qcow2"
      qemu = "${pkgs.qemu_test}/bin"
      target_lib = "${../scripts/lib/deploy-target.sh}"
      ${builtins.readFile ./secrets-fixture/test.py}
    '';
  };
}
