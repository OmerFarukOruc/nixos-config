# What only the rented server decides, each value marked FACT and read on the
# server's first boot (2026-12-20); docs/gastrodili-web.md, Facts, says how to
# read each one.
{ modulesPath, ... }:
{
  # FACT: the provider's hypervisor, KVM, with one SCSI disk.
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  # FACT: the CPU architecture.
  nixpkgs.hostPlatform = "x86_64-linux";

  # FACT: the NixOS release of the first install, which stays afterwards.
  system.stateVersion = "27.05";

  # A BIOS boot partition and an ESP, so GRUB boots under either firmware
  # (FACT: the server boots with BIOS).
  disko.devices.disk.main = {
    type = "disk";
    # FACT: the disk. The name holds the hypervisor's drive slot, no serial
    # number.
    device = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0";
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

  # FACT: the network. The provider answers no DHCP request and gives one
  # static IPv4 address, which cannot live in this public repository. The
  # install puts it on the server as
  # /etc/systemd/network/10-gastrodili-web.network, which matches the
  # interface before NixOS's 99-ethernet-default-dhcp.network does
  # (docs/gastrodili-web.md, Facts).
  networking.useNetworkd = true;
  networking.useDHCP = true;
}
