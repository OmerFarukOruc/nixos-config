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
  ];
  omer = config.home-manager.users.${config.oruc.machine.user};
  ownSkills = builtins.readDir ../../agents/skills;
  skillName = lib.removePrefix ".claude/skills/";
  skillSource =
    name: file: if ownSkills ? ${name} then ../../agents/skills + "/${name}" else file.source;
  skills = pkgs.linkFarm "sl-factory-claude-skills" (
    lib.mapAttrsToList (key: file: {
      name = skillName key;
      path = skillSource (skillName key) file;
    }) (lib.filterAttrs (key: _: lib.hasPrefix ".claude/skills/" key) omer.home.file)
  );
  desktopHooks = [
    "stop-sound.sh"
    "rotate-on-limit"
  ];
  isFactoryHook = hook: !lib.any (name: lib.hasInfix name (hook.command or "")) desktopHooks;
  factoryHooks = lib.filterAttrs (_: groups: groups != [ ]) (
    lib.mapAttrs (
      _: groups:
      lib.filter (group: group.hooks != [ ]) (
        map (group: group // { hooks = lib.filter isFactoryHook (group.hooks or [ ]); }) groups
      )
    ) omer.programs.claude-code.settings.hooks
  );
  omerSettings = omer.programs.claude-code.settings;
  settings = (pkgs.formats.json { }).generate "sl-factory-claude-settings.json" (
    removeAttrs omerSettings [ "statusLine" ]
    // {
      "$schema" = "https://json.schemastore.org/claude-code-settings.json";
      theme = "dark";
      hooks = factoryHooks;
      env = omerSettings.env // {
        CLAUDE_ENV_FILE = "${home}/.claude/hooks/bash-env.sh";
        CLAUDE_CODE_PLUGIN_DIRS = "${../../agents/claude/mods}";
      };
    }
  );
  accountFiles = pkgs.linkFarm "sl-factory-claude-files" [
    {
      name = "settings.json";
      path = settings;
    }
    {
      name = "CLAUDE.md";
      path = ../../agents/claude/CLAUDE.md;
    }
    {
      name = "rules";
      path = ../../agents/claude/rules;
    }
    {
      name = "agents";
      path = ../../agents/claude/agents;
    }
    {
      name = "skills";
      path = skills;
    }
  ];
  homeFiles = pkgs.linkFarm "sl-factory-claude-home-files" [
    {
      name = "shared";
      path = ../../agents/shared;
    }
    {
      name = "reference";
      path = ../../agents/reference;
    }
    {
      name = "hooks";
      path = ../../agents/claude/hooks;
    }
    {
      name = "infisical.md";
      path = ../../agents/infisical.md;
    }
  ];
  agentTools = pkgs.callPackage ../../pkgs/agent-tools.nix { };
  reviewerTools = pkgs.linkFarm "sl-factory-reviewer-tools" (
    map
      (tool: {
        name = "bin/${tool}";
        path = "${agentTools}/bin/${tool}";
      })
      [
        "codex-ask"
        "wait-exit"
        "sandbox-run"
        "dryer"
        "review-slices"
        "removed-defs"
      ]
  );
  link = path: target: "L+ ${path} - - - - ${target}";
  configDirs = [ "${home}/.claude" ] ++ map (name: "${home}/.claude-accounts/${name}") accounts;
in
{
  users.users.${user}.packages = [ reviewerTools ];

  systemd.tmpfiles.rules =
    map (dir: "d ${dir} 0755 ${user} ${user} -") ([ "${home}/.claude-accounts" ] ++ configDirs)
    ++ [ "d ${home}/.config/claude-tokens 0700 ${user} ${user} -" ]
    ++ lib.concatMap (
      dir:
      map (name: link "${dir}/${name}" "${accountFiles}/${name}") [
        "settings.json"
        "CLAUDE.md"
        "rules"
        "agents"
        "skills"
      ]
    ) configDirs
    ++ map (name: link "${home}/.claude/${name}" "${homeFiles}/${name}") [
      "shared"
      "reference"
      "hooks"
      "infisical.md"
    ];
}
