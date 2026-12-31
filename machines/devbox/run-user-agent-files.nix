# The Claude Code files of omer's Home Manager configuration as store paths, for
# a run user that cannot read omer's home and runs agents unattended.
{
  config,
  lib,
  pkgs,
}:
let
  omer = config.home-manager.users.${config.oruc.machine.user}.oruc.agents;
  desktopHooks = [
    "stop-sound.sh"
    "rotate-on-limit"
    "core-session claude"
  ];
  runsHook = name: hook: lib.hasInfix name (hook.command or "");
  isRunUserHook = hook: !lib.any (name: runsHook name hook) desktopHooks;
  omerHooks = lib.concatMap (group: group.hooks or [ ]) (
    lib.concatLists (lib.attrValues omer.claudeSettings.hooks)
  );
  instructions = pkgs.callPackage ../../home-manager/modules/core-instructions.nix { };
  agentTools = pkgs.callPackage ../../pkgs/agent-tools.nix { };
in
{
  assertions = map (name: {
    assertion = lib.any (runsHook name) omerHooks;
    message = "machines/devbox/run-user-agent-files.nix leaves the desktop hook ${name} out of the settings of the run users, but no Claude Code hook of omer runs it any more; update desktopHooks.";
  }) desktopHooks;

  settings = removeAttrs omer.claudeSettings [ "statusLine" ] // {
    theme = "dark";
    hooks = lib.filterAttrs (_: groups: groups != [ ]) (
      lib.mapAttrs (
        _: groups:
        lib.filter (group: group.hooks != [ ]) (
          map (group: group // { hooks = lib.filter isRunUserHook (group.hooks or [ ]); }) groups
        )
      ) omer.claudeSettings.hooks
    );
    # Each agent of a run user already has a scope or a unit of its own.
    env = removeAttrs omer.claudeSettings.env [ "CLAUDE_CODE_SHELL_PREFIX" ] // {
      # Unattended workers cannot answer the per-profile Code Mode prompt.
      CLAUDE_CODE_EXPERIMENTAL_CODE_MODE = "0";
      CLAUDE_CODE_PLUGIN_DIRS = "${../../agents/claude/mods}";
    };
  };

  # Beside settings.json in each account folder.
  accountFiles = {
    "CLAUDE.md" = "${instructions}/CLAUDE.md";
    rules = ../../agents/claude/rules;
    agents = ../../agents/claude/agents;
    skills = omer.claudeSkills;
  };
  # In ~/.claude alone.
  homeFiles = {
    shared = "${instructions}/shared";
    reference = "${instructions}/reference";
    hooks = ../../agents/claude/hooks;
    "infisical.md" = ../../agents/infisical.md;
  };

  # The commands that the instructions, the skills and the code-reviewer agent call.
  commands = pkgs.linkFarm "run-user-agent-commands" (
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
}
