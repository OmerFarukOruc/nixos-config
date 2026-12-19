# What only the rented server decides. Every value marked FACT is a placeholder
# until the server exists; docs/gastrodili-web.md, Facts, says how to read each
# one. The device below names no disk, so an install with it stops at
# partitioning.
{ modulesPath, ... }:
{
  # FACT: the provider's hypervisor. The plan is a KVM guest with virtio disks.
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  # FACT: the CPU architecture.
  nixpkgs.hostPlatform = "x86_64-linux";

  # FACT: the NixOS release of the first install, which stays afterwards.
  system.stateVersion = "27.05";

  # A BIOS boot partition and an ESP, so GRUB boots under either firmware
  # (FACT: the boot mode, which this layout leaves open).
  disko.devices.disk.main = {
    type = "disk";
    # FACT: the disk, from lsblk in the provider's rescue system.
    device = "/dev/disk/by-id/FACT-disk";
    content = {
      type = "gpt";
      partitions = {
        bios = {
          size = "1M";
          type = "EF02";
          priority = 1;
        };
        esp = {
          size = "1G";
          type = "EF00";
          priority = 2;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "filesystem";
            format = "ext4";
            mountpoint = "/";
          };
        };
      };
    };
  };
  # disko adds the disk to boot.loader.grub.devices for the BIOS stage.
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    efiInstallAsRemovable = true;
    configurationLimit = 10;
  };

  # FACT: the network. DHCP on every Ethernet interface; a static address
  # cannot live in this public repository.
  networking.useNetworkd = true;
  networking.useDHCP = true;
}
