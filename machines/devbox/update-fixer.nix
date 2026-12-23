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
      check
      config.programs.worktrunk.package
      pkgs.coreutils
      pkgs.direnv
      pkgs.findutils
      pkgs.gh
      pkgs.git
      pkgs.gnused
      pkgs.jq
    ];
    text = builtins.readFile ./update-fixer.sh;
  };
  check = pkgs.writeShellApplication {
    name = "update-fix-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.gnugrep
      pkgs.gnused
      pkgs.jq
    ];
    text = builtins.readFile ./update-fix-check.sh;
  };
  scheduledUnit = import ../../home-manager/modules/scheduled-unit.nix { inherit config lib pkgs; };
in
scheduledUnit {
  name = "update-fixer";
  description = "Start a fixing agent for a patch or Nix code that holds back an input of the update workflow";
  timerDescription = "Look for update-held issues of a broken patch or evaluation every 15 minutes";
  execStart = "${lib.getExe fixer} ${./update-fixer-briefs}";
  # The push of a fix runs the pre-push gate inside this unit.
  timeout = "90min";
  hint = "journalctl --user -u update-fixer -n 40; each run's folder is in ~/.local/state/update-fixer/runs";
  onCalendar = "*:07/15";
  randomizedDelay = "0";
}
