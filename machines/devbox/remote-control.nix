{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Folders of ~/Desktop/workspace where a claude.ai project can start a thread.
  # Trust a new one by running `claude` in it once.
  repos = [
    "gastrodili"
    "nixos-config"
  ];
  workspace = "${config.home.homeDirectory}/Desktop/workspace";
  # agents-pull already keeps nixos-config current.
  pulled = lib.remove "nixos-config" repos;
  pull = pkgs.writeShellApplication {
    name = "checkout-pull";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.git
    ];
    text = builtins.readFile ./checkout-pull.sh;
  };
  scheduledUnit = import ../../home-manager/modules/scheduled-unit.nix { inherit config lib pkgs; };
in
{
  config = lib.mkMerge [
    {
      systemd.user.services = lib.listToAttrs (
        map (
          repo:
          lib.nameValuePair "claude-remote-control-${repo}" {
            Unit = {
              Description = "Claude Remote Control server for ${repo} (outbound connection only)";
              # A restart during a switch would interrupt the running threads.
              X-SwitchMethod = "keep-old";
            };
            Service = {
              WorkingDirectory = "${workspace}/${repo}";
              ExecStart = "/etc/profiles/per-user/${config.home.username}/bin/claude remote-control --spawn worktree";
              # Remote Control does not work in Code Mode, which settings.json turns on.
              Environment = [ "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0" ];
              KillMode = "mixed";
              # On SIGINT the server disconnects its threads, and the next start connects them again.
              KillSignal = "SIGINT";
              MemoryMax = "24G";
              MemorySwapMax = "8G";
              # The server can exit after a long network outage.
              Restart = "always";
              RestartSec = 60;
            };
            Install.WantedBy = [ "default.target" ];
          }
        ) repos
      );
    }
    (scheduledUnit {
      name = "checkout-pull";
      description = "Pull main into the checkouts that Claude Remote Control threads start from";
      timerDescription = "Hourly pull of the Remote Control checkouts";
      execStart = "${lib.getExe pull} ${lib.escapeShellArgs (map (repo: "${workspace}/${repo}") pulled)}";
      timeout = "10min";
      hint = "see journalctl --user -t checkout-pull";
      onCalendar = "hourly";
      randomizedDelay = "10min";
    })
  ];
}
