{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Each home folder whose roles are installed as regular copies, and its folder in agents/.
  folders = {
    ".codex/agents" = "codex/agents";
    ".grok/agents" = "grok/agents";
  };
  isRole =
    name: folders ? ${builtins.dirOf name} && (lib.hasSuffix ".toml" name || lib.hasSuffix ".md" name);
  sources = pkgs.writeText "agent-role-sources.json" (
    builtins.toJSON (
      lib.mapAttrs (
        folder: _:
        lib.mapAttrs' (name: file: lib.nameValuePair (baseNameOf name) file.source) (
          lib.filterAttrs (name: _: isRole name && builtins.dirOf name == folder) config.home.file
        )
      ) folders
    )
  );
  failure = import ./failure-marker.nix {
    inherit lib pkgs;
  } "agent-roles" "see journalctl --user -u agent-roles";
  sync = "${pkgs.python3}/bin/python3 ${./agent-roles.py} ${sources}";
in
{
  # Codex discovers symlinked roles but opens them with O_NOFOLLOW at launch, and
  # Grok does not offer a symlinked role to spawn_subagent.
  # Keep both role providers' sources and let linkGeneration retire the old links.
  options.home.file = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          config.enable = lib.mkIf (isRole name) false;
        }
      )
    );
  };

  config = {
    home.activation.agentRoles = lib.hm.dag.entryAfter [ "linkGeneration" "agentsPull" ] ''
      run ${sync} || warnEcho "Agent roles could not be refreshed. See the activation log and run systemctl --user start agent-roles.service after fixing the source."
    '';

    systemd.user.paths.agent-roles = {
      Unit.Description = "Watch the checkout for edits to Codex and Grok roles";
      Path.PathChanged = map (folder: "${config.oruc.agents.checkout}/agents/${folder}") (
        builtins.attrValues folders
      );
      Install.WantedBy = [ "default.target" ];
    };
    programs.zsh.initContent = failure.initContent;
    systemd.user.services.agents-pull.Unit.OnSuccess = [ "agent-roles.service" ];
    systemd.user.services.agent-roles = {
      Unit.Description = "Refresh Codex and Grok role files";
      Unit.After = [ "agents-pull.service" ];
      Service = {
        StateDirectory = "agent-roles";
        ExecStopPost = failure.execStopPost;
        Type = "oneshot";
        ExecStart = sync;
      };
    };
  };
}
