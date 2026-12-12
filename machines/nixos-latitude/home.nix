{ pkgs, ... }:
{
  imports = [ ../../home-manager/profiles/workstation.nix ];

  # Latitude runs plain Zsh in the service instead of per-terminal scopes.
  systemd.user.services.herdr-default.Service = {
    MemoryMax = "20G";
    MemorySwapMax = "6G";
    TasksMax = 4096;
  };

  home.packages = [
    pkgs.nvtop
  ];
}
