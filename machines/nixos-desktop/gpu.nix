{ lib, ... }:
let
  kernelDefaultPpFeatureMask = lib.fromHexString "fff7bfff";
  ppOverdriveBit = lib.fromHexString "4000";
in
{
  hardware.amdgpu.overdrive = {
    enable = true;
    ppfeaturemask =
      "0x" + lib.toLower (lib.toHexString (lib.bitOr kernelDefaultPpFeatureMask ppOverdriveBit));
  };

  # The file is YAML, not services.lact.settings, because the fan curve's keys
  # must be numbers and a Nix attribute name is always a string.
  services.lact.enable = true;
  environment.etc."lact/config.yaml".source = ./lact.yaml;
  systemd.services.lactd.restartTriggers = [ ./lact.yaml ];
}
