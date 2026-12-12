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

  oruc.autoUpgrade.enable = true;

  home-manager.users.oruc.imports = [ ./home.nix ];

  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  system.stateVersion = "26.11";
}
