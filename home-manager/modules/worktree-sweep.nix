{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  reportDir = import ./sweep-report-dir.nix { inherit config lib osConfig; } "worktree-sweep";
  sweep = pkgs.writeShellApplication {
    name = "worktree-sweep";
    runtimeInputs = [
      config.programs.worktrunk.package
      pkgs.coreutils
      pkgs.git
      pkgs.jq
    ];
    runtimeEnv.REPORT_DIR = reportDir;
    text = builtins.readFile ./worktree-sweep.sh;
  };
  scheduledUnit = import ./scheduled-unit.nix { inherit config lib pkgs; };
in
{
  config = lib.mkMerge [
    { home.packages = [ sweep ]; }
    (scheduledUnit {
      name = "worktree-sweep";
      description = "Remove merged, clean worktrees under ~/Desktop/workspace";
      timerDescription = "Daily sweep of merged worktrees";
      execStart = "${sweep}/bin/worktree-sweep";
      timeout = "30min";
      hint = "see ${reportDir}/report.md and journalctl --user -t worktree-sweep";
      stopPost = [ "${pkgs.coreutils}/bin/rm -f ${reportDir}/.report.draft" ];
    })
  ];
}
