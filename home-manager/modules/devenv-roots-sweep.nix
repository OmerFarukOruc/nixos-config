{
  config,
  lib,
  pkgs,
  ...
}:
let
  sweep = pkgs.writeShellApplication {
    name = "devenv-roots-sweep";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.findutils
      pkgs.git
    ];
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
      hint = "see /tmp/agents/devenv-roots-sweep/report.md and journalctl --user -t devenv-roots-sweep";
      stopPost = [ "${pkgs.coreutils}/bin/rm -f /tmp/agents/devenv-roots-sweep/.report.draft" ];
      onCalendar = "weekly";
    })
  ];
}
