{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  worker = pkgs.callPackage ../../pkgs/linear-coding-worker.nix { };
in
{
  assertions = [
    {
      assertion = osConfig.programs.nix-ld.enable;
      message = "pkgs/linear-coding-worker.nix installs Linear's executable unpatched, so it needs programs.nix-ld.enable.";
    }
  ];

  home.packages = [ worker ];

  systemd.user.services.linear-local-coding-worker = {
    Unit = {
      Description = "Linear local coding worker";
      After = [ "network-online.target" ];
      StartLimitIntervalSec = 0;
      ConditionPathExists = "%h/.linear/local-coding-worker/credentials";
    };
    Service = {
      ExecStart = "${lib.getExe worker} start --no-tui";
      WorkingDirectory = "%h";
      Restart = "on-failure";
      RestartSec = 5;
      KillMode = "process";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
