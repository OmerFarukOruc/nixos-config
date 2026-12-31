{
  config,
  lib,
  pkgs,
  ...
}:
let
  user = "sl-factory";
  home = config.users.users.${user}.home;
  accounts = [
    "own-team"
    "work1"
    "work1-team"
    "work2"
    "work2-team"
    "hurma"
  ];
  omer = config.home-manager.users.${config.oruc.machine.user}.oruc.agents;
  desktopHooks = [
    "stop-sound.sh"
    "rotate-on-limit"
    "core-session claude"
  ];
  runsHook = name: hook: lib.hasInfix name (hook.command or "");
  isFactoryHook = hook: !lib.any (name: runsHook name hook) desktopHooks;
  omerHooks = lib.concatMap (group: group.hooks or [ ]) (
    lib.concatLists (lib.attrValues omer.claudeSettings.hooks)
  );
  factoryHooks = lib.filterAttrs (_: groups: groups != [ ]) (
    lib.mapAttrs (
      _: groups:
      lib.filter (group: group.hooks != [ ]) (
        map (group: group // { hooks = lib.filter isFactoryHook (group.hooks or [ ]); }) groups
      )
    ) omer.claudeSettings.hooks
  );
  settings = (pkgs.formats.json { }).generate "sl-factory-claude-settings.json" (
    removeAttrs omer.claudeSettings [ "statusLine" ]
    // {
      theme = "dark";
      hooks = factoryHooks;
      # The factory's launchers already give each agent a scope of its own.
      env = removeAttrs omer.claudeSettings.env [ "CLAUDE_CODE_SHELL_PREFIX" ] // {
        # Unattended workers cannot answer the per-profile Code Mode prompt.
        CLAUDE_CODE_EXPERIMENTAL_CODE_MODE = "0";
        CLAUDE_CODE_PLUGIN_DIRS = "${../../agents/claude/mods}";
      };
    }
  );
  instructions = pkgs.callPackage ../../home-manager/modules/core-instructions.nix { };
  accountFiles = {
    "settings.json" = settings;
    "CLAUDE.md" = "${instructions}/CLAUDE.md";
    rules = ../../agents/claude/rules;
    agents = ../../agents/claude/agents;
    skills = omer.claudeSkills;
  };
  homeFiles = {
    shared = "${instructions}/shared";
    reference = "${instructions}/reference";
    hooks = ../../agents/claude/hooks;
    "infisical.md" = ../../agents/infisical.md;
  };
  agentTools = pkgs.callPackage ../../pkgs/agent-tools.nix { };
  agentCommands = pkgs.linkFarm "sl-factory-agent-commands" (
    map
      (tool: {
        name = "bin/${tool}";
        path = "${agentTools}/bin/${tool}";
      })
      [
        "claude-ask"
        "codex-ask"
        "wait-exit"
        "sandbox-run"
        "dryer"
        "review-slices"
        "removed-defs"
        "path-claims"
        "public-text-check"
        "scratch-dir"
      ]
  );
  links = dir: files: lib.mapAttrsToList (name: target: "L+ ${dir}/${name} - - - - ${target}") files;
  configDirs = [ "${home}/.claude" ] ++ map (name: "${home}/.claude-accounts/${name}") accounts;
in
{
  assertions = map (name: {
    assertion = lib.any (runsHook name) omerHooks;
    message = "machines/devbox/factory-agent-files.nix leaves the desktop hook ${name} out of the factory settings, but no Claude Code hook of omer runs it any more; update desktopHooks.";
  }) desktopHooks;

  users.users.${user}.packages = [ agentCommands ];

  systemd.tmpfiles.rules =
    map (dir: "d ${dir} 0755 ${user} ${user} -") ([ "${home}/.claude-accounts" ] ++ configDirs)
    ++ [
      "d ${home}/.config 0700 ${user} ${user} -"
      "d ${home}/.config/claude-tokens 0700 ${user} ${user} -"
    ]
    ++ lib.concatMap (dir: links dir accountFiles) configDirs
    ++ links "${home}/.claude" homeFiles;
}
