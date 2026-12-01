{
  config,
  lib,
  sessions,
  ...
}:
let
  cfg = config.oruc.machine;
  isNiri = sessions.hasDesktop cfg "niri";
in
lib.mkIf (cfg.kind == "workstation") {
  hardware.bluetooth = {
    enable = true;
    powerOnBoot = false;
  };
  services.blueman.enable = isNiri;

  services.udisks2.enable = true;
  services.upower.enable = lib.mkDefault cfg.hasBattery;

  nixpkgs.overlays = [ (import ../overlays/power-profiles-daemon.nix) ];
  services.power-profiles-daemon.enable = true;
  systemd.services.power-profiles-daemon.wantedBy = [ "graphical.target" ];
}
