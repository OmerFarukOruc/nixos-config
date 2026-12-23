{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  claudeTools = pkgs.callPackage ../../pkgs/claude-tools.nix { };
  accounts = config.oruc.claudeToolsAccounts;
in
{
  options.oruc.claudeToolsAccounts = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = osConfig.sops.secrets.claude-tools-accounts.path;
    defaultText = lib.literalExpression "osConfig.sops.secrets.claude-tools-accounts.path";
    description = "The file that lists Omer's Claude Code accounts. null leaves accounts.json out, so claude-tools uses the logins it finds in the home folder.";
  };

  config = {
    systemd.user.services.claude-tools-limit-switch = {
      Unit.ConditionPathExists = [
        "!%h/.local/state/herdr-maintenance/scanner"
        "!/run/nixos-upgrade-reboot"
        "!/run/nixos-upgrade-activating"
      ];
      Unit.Description = "Reconcile managed Core sessions";
      Unit.Requires = [ "herdr-core.service" ];
      Unit.After = [ "herdr-core.service" ];
      Service = {
        Type = "oneshot";
        ExecStart = "${claudeTools}/bin/claude-tools limit-switch scan";
      };
    };
    systemd.user.timers.claude-tools-limit-switch = {
      Unit.ConditionPathExists = [ "!%h/.local/state/herdr-maintenance/scanner" ];
      Unit.Description = "Reconcile managed Core sessions, every minute";
      Timer = {
        OnCalendar = "*:*:00";
        AccuracySec = "10s";
        Persistent = false;
      };
      Install.WantedBy = [ "timers.target" ];
    };

    xdg.configFile = {
      "claude-tools/accounts.json" = lib.mkIf (accounts != null) {
        source = config.lib.file.mkOutOfStoreSymlink accounts;
      };
      "claude-tools/account-prefs.json".text = builtins.toJSON {
        leftArrowOpensAgents = false;
        hasCompletedOnboarding = true;
        codeModeCaveatsAcceptedV1 = true;
        codeModeAutoModeCaveatAcceptedV1 = true;
      };
    };

    home.activation.claudeToolsAccounts =
      lib.hm.dag.entryAfter [ "linkGeneration" "claudeCodeSettings" ]
        ''
          run ${claudeTools}/bin/claude-tools accounts prefs ||
            warnEcho "claude-tools accounts prefs failed; the lines above name the account file or lock that stopped it"
          run ${claudeTools}/bin/claude-tools accounts relink ||
            warnEcho "claude-tools accounts relink failed; the lines above name the profile file it could not link"
        '';

    home.packages = [
      claudeTools
      pkgs.gum
      pkgs.jq
      pkgs.openssh
      (pkgs.callPackage ../../pkgs/agent-python.nix { })
      pkgs.tmux
    ];

    programs.zsh.initContent = lib.mkOrder 1500 ''
      . ${claudeTools}/share/claude-tools/claude-tools.sh
    '';

    oruc.plasma.claudeAccountsWidget = true;

    programs.claude-code.settings.hooks.SessionStart = [
      {
        hooks = [
          {
            type = "command";
            command = "${claudeTools}/bin/claude-tools core-session claude";
            timeout = 10;
          }
        ];
      }
    ];

    programs.claude-code.settings.hooks.StopFailure = [
      {
        matcher = "rate_limit";
        hooks = [
          {
            type = "command";
            command = "${claudeTools}/libexec/claude-tools/rotate-on-limit";
          }
        ];
      }
    ];

    systemd.user.services.claude-tools-usage = {
      Unit = {
        Description = "Read the usage limits and login state of every Claude Code account";
      }
      // lib.optionalAttrs (accounts != null) {
        ConditionPathExists = accounts;
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${claudeTools}/bin/claude-tools usage --quiet";
        Environment = [
          "PATH=${config.home.homeDirectory}/.local/bin:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
        ];
        TimeoutStartSec = "15min";
      };
    };
    systemd.user.timers.claude-tools-usage = {
      Unit.Description = "Read Claude Code account usage every 10 minutes";
      Timer = {
        OnCalendar = "*:0/10";
        RandomizedDelaySec = "30s";
        OnStartupSec = "1min";
      };
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
