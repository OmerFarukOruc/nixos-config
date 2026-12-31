{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  cfg = config.oruc.agents;
  instructions = pkgs.callPackage ./core-instructions.nix { inherit (cfg) preface; };
  pinned = path: {
    source = "${instructions}/${path}";
    force = true;
  };
  coreWatch = pkgs.runCommand "core-watch" { } ''
    mkdir -p $out
    cp ${../../agents/claude/hooks/bash_call.py} $out/bash_call.py
    cp ${../../agents/claude/hooks/bash_segments.py} $out/bash_segments.py
    cp ${../../agents/claude/hooks/checkouts.py} $out/checkouts.py
    cp ${../../agents/claude/hooks/transcript_commands.py} $out/transcript_commands.py
    install -m755 ${./core-watch-lapsed.py} $out/core-watch-lapsed.py
    echo '{"stop_hook_active":true}' | ${pkgs.python3}/bin/python3 -EsB $out/core-watch-lapsed.py
  '';
  # nixpkgs ships strings only with the compiler tools, whose ld and ar would
  # shadow a project's own.
  strings = pkgs.runCommandLocal "strings" { } ''
    mkdir -p $out/bin
    ln -s ${pkgs.binutils-unwrapped}/bin/strings $out/bin/strings
  '';
  live = path: {
    source = config.lib.file.mkOutOfStoreSymlink "${cfg.checkout}/agents/${path}";
    force = true;
  };
  # A link in home for each file of a folder in agents/; agent-roles.nix turns the Codex and Grok ones into copies.
  roleLinks =
    home: folder:
    lib.mapAttrs' (name: _: lib.nameValuePair "${home}/${name}" (live "${folder}/${name}")) (
      builtins.readDir (../../agents + "/${folder}")
    );
  pull = pkgs.writeShellApplication {
    name = "agents-pull";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.curl
      pkgs.git
    ];
    text = builtins.readFile ./agents-pull.sh;
  };
  tyServer = pkgs.writeShellApplication {
    name = "ty-server";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.git
      pkgs.ty
    ];
    text = builtins.readFile ./ty-server.sh;
  };
  referoMcpHeaders = pkgs.writeShellApplication {
    name = "refero-mcp-headers";
    runtimeInputs = [
      pkgs.coreutils
      (pkgs.callPackage ../../pkgs/infisical.nix { })
      pkgs.jq
    ];
    text = builtins.readFile ./refero-mcp-headers.sh;
  };
  scheduledUnit = import ./scheduled-unit.nix { inherit config lib pkgs; };
  claude = config.programs.claude-code;
  claudeDisabledMcpServers = lib.attrNames (
    lib.filterAttrs (_: server: (server.enabled or null) == false || (server.disabled or false) == true)
      (
        lib.optionalAttrs (
          claude.enableMcpIntegration && config.programs.mcp.enable
        ) config.programs.mcp.servers
        // claude.mcpServers
      )
  );
  claudeStaticSettings =
    (pkgs.formats.json { }).generate "claude-code-settings.json"
      cfg.claudeSettings;
in
{
  imports = [ ./agent-skills ];

  options.oruc.agents.claudeSettings = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    readOnly = true;
    description = "The Claude Code settings this module writes to ~/.claude/settings.json; machines/devbox/run-user-agent-files.nix derives the settings of devbox's run users from them.";
  };

  options.oruc.agents.checkout = lib.mkOption {
    type = lib.types.str;
    default = "${config.home.homeDirectory}/Desktop/workspace/nixos-config";
    description = "The nixos-config main checkout whose agents/ folder the agent CLIs read live (agents/README.md).";
  };

  options.oruc.agents.preface = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = null;
    description = "A Markdown file put ahead of agents/shared/core.md in the instructions of every agent CLI. An account that is not Omer's says here whose it is, because the instructions name Omer as the user.";
  };

  options.oruc.agents.infisicalIds = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = osConfig.sops.secrets.agents-infisical-ids.path;
    defaultText = lib.literalExpression "osConfig.sops.secrets.agents-infisical-ids.path";
    description = "The file of Omer's Infisical project IDs, which every zsh sources and the Refero MCP server's login reads. null leaves both out.";
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.infisicalIds != null) {
      # Not in programs.mcp.servers: only Claude Code knows headersHelper.
      programs.claude-code.mcpServers.refero = {
        url = "https://api.refero.design/mcp";
        headersHelper = "${lib.getExe referoMcpHeaders} ${cfg.infisicalIds}";
      };
      programs.zsh.envExtra = ''
        if [[ -r ${cfg.infisicalIds} ]]; then
          source ${cfg.infisicalIds}
        fi
      '';
    })
    {
      oruc.agents.claudeSettings =
        claude.settings
        // {
          "$schema" = "https://json.schemastore.org/claude-code-settings.json";
        }
        // lib.optionalAttrs (claudeDisabledMcpServers != [ ]) {
          # Home Manager puts every MCP server into its plugin "hm", disabled ones
          # included, and Claude Code names them plugin:hm:<name>.
          deniedMcpServers = lib.unique (
            (claude.settings.deniedMcpServers or [ ])
            ++ map (name: { serverName = "plugin:hm:${name}"; }) claudeDisabledMcpServers
          );
        };
      home.packages = [
        pull
        (pkgs.callPackage ../../pkgs/agent-tools.nix { })
        pkgs.bc
        pkgs.bubblewrap
        pkgs.corepack
        pkgs.dnsutils
        pkgs.go_latest
        pkgs.poppler-utils
        pkgs.psmisc
        pkgs.socat
        pkgs.sqlite
        strings
        pkgs.unixtools.xxd
      ];
    }
    {
      home.file =
        roleLinks ".codex/agents" "codex/agents"
        // roleLinks ".grok/agents" "grok/agents"
        // roleLinks ".gemini/config/agents" "antigravity/agents"
        // {
          ".claude/CLAUDE.md" = pinned "CLAUDE.md";
          ".claude/rules" = live "claude/rules";
          ".claude/shared" = pinned "shared";
          ".claude/reference" = pinned "reference";
          ".claude/infisical.md" = live "infisical.md";
          ".claude/hooks" = live "claude/hooks";
          ".claude/statusline.sh" = live "claude/statusline.sh";
          ".claude/agents" = live "claude/agents";
          ".config/opencode/agents" = live "opencode/agents";
          ".config/opencode/AGENTS.md" = pinned "shared/core.md";
          ".grok/rules/core.md" = pinned "shared/core.md";
          ".gemini/AGENTS.md" = pinned "shared/core.md";
          ".codex/AGENTS.md" = pinned "AGENTS.md";
        };
      programs.claude-code = {
        mutableSettings = true;
        lspServers.python = {
          command = lib.getExe tyServer;
          args = [ "server" ];
          extensionToLanguage = {
            ".py" = "python";
            ".pyi" = "python";
          };
        };
        settings = lib.mkMerge [
          (lib.importJSON ../../agents/claude/settings.json)
          {
            hooks.Stop = [
              {
                hooks = [
                  {
                    type = "command";
                    command = "${pkgs.python3}/bin/python3 ${coreWatch}/core-watch-lapsed.py";
                    timeout = 10;
                  }
                ];
              }
            ];
            # Claude Code gives each session its own CLAUDE_ENV_FILE and sources it
            # before each Bash command.
            hooks.SessionStart = [
              {
                hooks = [
                  {
                    type = "command";
                    command = ''[ -z "$CLAUDE_ENV_FILE" ] || cat "$HOME/.claude/hooks/bash-env.sh" >> "$CLAUDE_ENV_FILE"'';
                    timeout = 5;
                  }
                ];
              }
            ];
            env.CLAUDE_CODE_PLUGIN_DIRS = "${cfg.checkout}/agents/claude/mods";
          }
        ];
      };
      assertions = [
        {
          assertion = claude.marketplaces == { };
          message = "home-manager/modules/agents.nix builds the static Claude Code settings without extraKnownMarketplaces; add the key that the Home Manager module adds to its static file before setting programs.claude-code.marketplaces.";
        }
      ];
      home.activation.claudeCodeSettings = lib.mkIf claude.mutableSettings (
        lib.mkForce (
          lib.hm.dag.entryAfter [ "linkGeneration" ] (
            lib.hm.generators.mkImpureConfigMerger {
              inherit pkgs;
              format = "json";
              empty = "{}";
              mode = "600";
              path = "${claude.configDir}/settings.json";
              staticSettings = claudeStaticSettings;
              jqOperation = ''
                if ($dynamic | type) != "object" or ($static | type) != "object" then error("expected JSON objects")
                else
                  [$static.hooks.SessionStart[]?.hooks[]?.command] as $declared
                  | ($dynamic.hooks.SessionStart // [] | map(
                    select(type == "object") | select(.hooks | type == "array")
                    | .hooks |= map(select(type == "object") | select(.command as $c | any($declared[]; . == $c) | not) | select((.command // "" | test("^/nix/store/[a-z0-9]{32}-claude-tools-[^/]+/bin/claude-tools core-session claude$|/\\.claude/hooks/bash-env\\.sh")) | not))
                    | select(.hooks | length > 0)
                  )) as $other
                  | $static | .hooks.SessionStart = ($other + (.hooks.SessionStart // []))
                end
              '';
            }
          )
        )
      );
      home.activation.agentsPull = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe' pkgs.coreutils "timeout"} 2m ${lib.getExe pull} ${lib.escapeShellArg cfg.checkout} \
          || warnEcho "agents-pull failed, so links under ~/.claude can point at files the checkout lacks until a run succeeds"
      '';
    }
    (scheduledUnit {
      name = "agents-pull";
      description = "Pull nixos-config main into the checkout that agents/ is read from";
      timerDescription = "Hourly pull of the nixos-config checkout";
      execStart = "${lib.getExe pull} ${lib.escapeShellArg cfg.checkout}";
      timeout = "10min";
      hint = "see journalctl --user -t agents-pull";
      onCalendar = "hourly";
      randomizedDelay = "10min";
    })
  ];
}
