{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  fixer = pkgs.writeShellApplication {
    name = "update-fixer";
    runtimeInputs = [
      check
      source
      config.programs.worktrunk.package
      (pkgs.callPackage ../../pkgs/agent-tools.nix { }) # public-text-check
      pkgs.coreutils
      pkgs.direnv
      pkgs.gawk
      pkgs.gh
      pkgs.git
      pkgs.gnugrep
      pkgs.gnused
      pkgs.gnutar
      pkgs.jq
      pkgs.procps
      pkgs.systemd
      pkgs.util-linux
    ];
    runtimeEnv.AGENT_HOME = osConfig.users.users.update-fixer.home;
    text = ''
      # The unit's PATH holds a sudo without the setuid bit.
      PATH=/run/wrappers/bin:$PATH
      ${builtins.readFile ./update-fixer.sh}
    '';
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
  source = pkgs.writeShellApplication {
    name = "update-fix-source";
    runtimeInputs = [
      osConfig.nix.package
      pkgs.coreutils
      pkgs.gh
      pkgs.git
      pkgs.gnugrep
      pkgs.jq
    ];
    text = builtins.readFile ./update-fix-source.sh;
  };
  scheduledUnit = import ../../home-manager/modules/scheduled-unit.nix { inherit config lib pkgs; };
in
scheduledUnit {
  name = "update-fixer";
  description = "Start a fixing agent for a patch or Nix code that holds back an input of the update workflow";
  timerDescription = "Look for update-held issues of a broken patch or evaluation every 15 minutes";
  execStart = "${lib.getExe fixer} ${./update-fixer-briefs}";
  # A push runs the pre-push checks twice: update-fixer-gate@ on the commit, and
  # the hook inside this unit.
  timeout = "150min";
  hint = "journalctl --user -u update-fixer -n 40; each run's folder is in ~/.local/state/update-fixer/runs";
  onCalendar = "*:07/15";
  randomizedDelay = "0";
}
