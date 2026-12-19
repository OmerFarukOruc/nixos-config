{ config, inputs, ... }:

{
  oruc.ovis = {
    enable = true;
    serve = true;
  };
  imports = [
    inputs.sops-nix.nixosModules.sops
    ../../nixosModules/agents.nix
    ../../nixosModules/install-reports.nix
    ../../nixosModules/envfs.nix
    ../../nixosModules/gastrodili-uptime.nix
    ../../nixosModules/fcitx5.nix
    ../../nixosModules/nextdns.nix
    ../../nixosModules/ssh-hosts.nix
    ../../nixosModules/nixpkgs-clone.nix
    ../../nixosModules/via-devbox.nix
    ../../nixosModules/zapret2.nix
    ./fans.nix
    ./gaming.nix
    ./gpu.nix
    ./openrgb.nix
  ];

  boot.loader.limine.style.interface.branding = "NixOS on desktop";
  services.zapret2.firewall.interfaces = [ "enp14s0" ];
  boot.loader.limine.extraEntries = ''
    /Windows
        protocol: efi_boot_entry
        entry: Windows Boot Manager
  '';

  boot.kernelModules = [ "sp5100_tco" ];

  oruc.gastrodiliUptime.staleCheck.enable = true;

  # Windows keeps the hardware clock in local time.
  time.hardwareClockInLocalTime = true;

  programs.appimage = {
    enable = true;
    binfmt = true;
  };

  nix.daemonCPUSchedPolicy = "batch";

  # Rootless Podman holds the e2e containers that agent sessions run, and
  # podman-desktop is installed. Without the CLI on PATH, the disk-cleanup
  # survey cannot size ~/.local/share/containers.
  virtualisation.podman.enable = true;

  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 100;
  };

  users.users.oruc.linger = true;

  security.tpm2.enable = true;
  users.users.oruc.extraGroups = [ "tss" ];

  systemd.services.sshd.serviceConfig.OOMScoreAdjust = -900;
  systemd.services.tailscaled.serviceConfig.OOMScoreAdjust = -900;

  sops = {
    defaultSopsFile = config.oruc.secretFiles."nixos-desktop.yaml";
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
  };

  oruc.autoUpgrade.enable = true;

  home-manager.users.oruc.imports = [
    ./home.nix
    ../../home-manager/profiles/personal.nix
  ];

  system.stateVersion = "26.11";
}
