{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  reportDir = import ./sweep-report-dir.nix { inherit config lib osConfig; } "devenv-roots-sweep";
  sweep = pkgs.writeShellApplication {
    name = "devenv-roots-sweep";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.git
    ];
    runtimeEnv.REPORT_DIR = reportDir;
    text = builtins.readFile ./devenv-roots-sweep.sh;
  };
  scheduledUnit = import ./scheduled-unit.nix { inherit config lib pkgs; };
in
{
  config = lib.mkMerge [
    { home.packages = [ sweep ]; }
    (scheduledUnit {
      name = "devenv-roots-sweep";
      description = "Drop the Nix store links that old devenv machine plans and idle projects keep alive";
      timerDescription = "Weekly sweep of devenv store links";
      execStart = "${sweep}/bin/devenv-roots-sweep";
      timeout = "30min";
      hint = "see ${reportDir}/report.md and journalctl --user -t devenv-roots-sweep";
      stopPost = [ "${pkgs.coreutils}/bin/rm -f ${reportDir}/.report.draft" ];
      onCalendar = "weekly";
    })
  ];
}
