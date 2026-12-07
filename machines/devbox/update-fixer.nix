{
  config,
  lib,
  pkgs,
  ...
}:
let
  fixer = pkgs.writeShellApplication {
    name = "update-fixer";
    runtimeInputs = [
      config.programs.worktrunk.package
      pkgs.coreutils
      pkgs.gh
      pkgs.git
      pkgs.gnused
      pkgs.jq
    ];
    text = builtins.readFile ./update-fixer.sh;
  };
  scheduledUnit = import ../../home-manager/modules/scheduled-unit.nix { inherit config lib pkgs; };
in
scheduledUnit {
  name = "update-fixer";
  description = "Start a fixing agent for a patch or Nix code that holds back an input of the update workflow";
  timerDescription = "Look for update-held issues of a broken patch or evaluation every 15 minutes";
  execStart = "${lib.getExe fixer} ${./update-fixer-briefs}";
  timeout = "20min";
  hint = "journalctl --user -u update-fixer -n 40; each run's folder is in ~/.local/state/update-fixer/runs";
  onCalendar = "*:07/15";
  randomizedDelay = "0";
}
