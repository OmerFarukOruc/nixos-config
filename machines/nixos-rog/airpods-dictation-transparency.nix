{
  config,
  lib,
  pkgs,
  ...
}:
let
  script = pkgs.writeShellApplication {
    name = "airpods-dictation-transparency";
    runtimeInputs = [
      config.services.pods.package
      config.services.superwhisper.package
      pkgs.coreutils
      pkgs.jq
    ];
    text = builtins.readFile ./airpods-dictation-transparency.sh;
  };
in
{
  systemd.user.services.airpods-dictation-transparency = {
    Unit = {
      Description = "Switch the AirPods to Transparency while Superwhisper records";
      After = [
        "graphical-session.target"
        "podsd.service"
        "superwhisper.service"
      ];
      PartOf = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = lib.getExe script;
      Restart = "always";
      RestartSec = 5;
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
