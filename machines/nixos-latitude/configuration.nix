{ inputs, ... }:

{
  imports = [
    inputs.sops-nix.nixosModules.sops
    ../../nixosModules/install-reports.nix
  ];

  nix = {
    daemonCPUSchedPolicy = "idle";
    daemonIOSchedClass = "idle";
  };

  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
    HandlePowerKey = "ignore";
  };

  sops.age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

  services.udev.extraRules = ''
    SUBSYSTEM=="powercap", KERNEL=="intel-rapl-mmio:0", ACTION=="add", ATTR{constraint_0_power_limit_uw}="25000000"
  '';

  oruc.autoUpgrade = {
    enable = true;
    # A laptop often boots away from any network.
    offlineBoots = true;
    rebootScript = ./upgrade-reboot.sh;
  };

  home-manager.users.oruc.imports = [ ./home.nix ];

  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  system.stateVersion = "26.11";
}
