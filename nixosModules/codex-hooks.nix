{
  config,
  lib,
  pkgs,
  ...
}:
let
  tools = pkgs.callPackage ../pkgs/claude-tools.nix { };
in
{

  environment.etc."codex/hooks.json".text = builtins.toJSON {

    hooks = {
      PreToolUse = [
        {
          matcher = "apply_patch";
          hooks = [
            {
              type = "command";
              command = ''guard="$HOME/.claude/hooks/guard-main-edit.py"; [ ! -x "$guard" ] || exec "$guard"'';
              timeout = 10;
            }
          ];
        }
      ];
    }
    // lib.optionalAttrs (config.oruc.machine.name != "nixos-latitude") {
      SessionStart = [
        {
          hooks = [
            {
              type = "command";
              command = "${tools}/bin/claude-tools core-session codex";
              timeout = 10;
            }
          ];
        }
      ];
    };
  };
}
