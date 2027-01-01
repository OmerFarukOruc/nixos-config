{
  config,
  lib,
  llmAgents,
  pkgs,
  ...
}:
let
  user = "update-fixer";
  home = "/var/lib/${user}";
  agentFiles = import ./run-user-agent-files.nix { inherit config lib pkgs; };
  script =
    name:
    lib.getExe (
      pkgs.writeShellApplication {
        inherit name;
        text = builtins.readFile (./. + "/${name}.sh");
      }
    );
  hour = 60 * 60 * 1000;

  # A unit template of the user whose HOME is the folder of its instance in
  # PARENT, the only part of the user's home it can reach.
  sandboxed =
    parent: unit:
    let
      folder = "${home}/${parent}/%i";
    in
    unit
    // {
      restartIfChanged = false;
      unitConfig.CollectMode = "inactive-or-failed";
      path = [
        pkgs.curl
        pkgs.devenv
        pkgs.direnv
        pkgs.git
        pkgs.jq
        config.nix.package
        "/run/current-system/sw"
      ]
      ++ unit.path or [ ];
      environment = {
        HOME = folder;
        REPOSITORY = "https://github.com/OmerFarukOruc/nixos-config.git";
        GIT_AUTHOR_NAME = user;
        GIT_AUTHOR_EMAIL = "${user}@localhost";
        GIT_COMMITTER_NAME = user;
        GIT_COMMITTER_EMAIL = "${user}@localhost";
        # ci/private-scan.sh needs a list. omer's pre-push hook has the real one.
        AGENTS_PRIVATE_VALUES = pkgs.writeText "no-private-values" "${user} knows no private value\n";
      }
      // unit.environment or { };
      serviceConfig = {
        User = user;
        Group = user;
        WorkingDirectory = folder;
        TimeoutStopSec = "30s";
        MemoryMax = "32G";
        MemorySwapMax = "8G";
        TasksMax = 4096;
        OOMPolicy = "kill";
        NoNewPrivileges = true;
        PrivatePIDs = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        # tailscaled's socket in /run connects whoever can open it to the tailnet
        # past the firewall, and the bus there starts units outside this one. The
        # user's home holds the other runs and the tokens of every account.
        TemporaryFileSystem = [
          "/run:ro"
          "/dev/shm:mode=1777"
          "${home}:ro"
        ];
        BindPaths = [ folder ];
        ReadWritePaths = [ folder ];
        BindReadOnlyPaths = [
          "/run/current-system"
          "/run/systemd/resolve"
        ];
      }
      // unit.serviceConfig;
    };
in
{
  # A Nix build that needs the network runs as a Nix build user, whoever asked
  # for it, and so past the firewall rules of this user.
  assertions = [
    {
      assertion = config.oruc.gastrodiliRunners.enable;
      message = "machines/devbox/update-fixer-agent.nix relies on the chain nix-build-out of nixosModules/gastrodili-runners.nix to keep Nix builds off loopback and private networks; keep oruc.gastrodiliRunners on or move the chain.";
    }
  ];

  users.groups.${user} = { };
  users.users.${user} = {
    isSystemUser = true;
    group = user;
    inherit home;
    description = "Agent of update-fixer";
  };

  systemd.tmpfiles.rules = [
    "d ${home} 0700 ${user} ${user} -"
    "d ${home}/runs 0700 ${user} ${user} 30d"
    "d ${home}/gates 0700 ${user} ${user} 30d"
    "d ${home}/run-tokens 0700 ${user} ${user} 30d"
    "d ${home}/.config 0700 ${user} ${user} -"
    "d ${home}/.config/claude-tokens 0700 ${user} ${user} -"
  ];

  # update-fixer, as omer, hands files over and reads them as this user.
  security.sudo.extraRules = [
    {
      users = [ config.oruc.machine.user ];
      runAs = user;
      commands = [
        {
          command = "ALL";
          options = [ "NOPASSWD" ];
        }
      ];
    }
  ];
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          subject.user == "${config.oruc.machine.user}" &&
          /^update-fixer-(agent|gate)@[0-9]+-[0-9a-f]{16}\.service$/.test(action.lookup("unit")) &&
          ["start", "stop"].indexOf(action.lookup("verb")) >= 0) {
        return polkit.Result.YES;
      }
    });
  '';

  networking.firewall.extraCommands = import ./run-user-fence.nix user [ ];

  systemd.services."update-fixer-agent@" = sandboxed "runs" {
    description = "Fixing agent of the update-fixer run %i";
    path = [
      agentFiles.commands
      llmAgents.claude-code
    ];
    environment = {
      CLAUDE_FILES = pkgs.linkFarm "update-fixer-claude-files" (
        agentFiles.accountFiles
        // agentFiles.homeFiles
        // {
          "settings.json" = (pkgs.formats.json { }).generate "update-fixer-claude-settings.json" (
            removeAttrs agentFiles.settings [
              "enabledPlugins"
              "extraKnownMarketplaces"
            ]
          );
        }
      );
      # Claude Code ends a -p run while background work is open after 10
      # minutes, and a command after 2; the pre-push checks take longer.
      CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS = "0";
      BASH_DEFAULT_TIMEOUT_MS = toString hour;
    };
    serviceConfig = {
      Type = "exec";
      ExecStart = script "update-fixer-agent";
      ExecStopPost = script "update-fixer-bundle";
      # update-fixer points this link at the token of the run's account.
      LoadCredential = "token:${home}/run-tokens/%i";
      # update-fixer stops the unit after 2 hours. This holds when its timer is off.
      RuntimeMaxSec = "150min";
    };
  };

  systemd.services."update-fixer-gate@" = sandboxed "gates" {
    description = "Pre-push checks of the commit of the update-fixer run %i";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = script "update-fixer-gate";
      TimeoutStartSec = "60min";
    };
  };
}
