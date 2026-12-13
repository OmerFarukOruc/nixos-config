{
  config,
  lib,
  pkgs,
  ...
}:
let
  isRole = name: builtins.dirOf name == ".codex/agents" && lib.hasSuffix ".toml" name;
  roles = lib.filterAttrs (name: _: isRole name) config.home.file;
  sources = pkgs.writeText "codex-role-sources.json" (
    builtins.toJSON (lib.mapAttrs' (name: file: lib.nameValuePair (baseNameOf name) file.source) roles)
  );
  failure = import ./failure-marker.nix {
    inherit lib pkgs;
  } "codex-roles" "see journalctl --user -u codex-roles";
  sync = "${pkgs.python3}/bin/python3 ${./codex-roles.py} ${sources}";
in
{
  # Codex discovers symlinked roles but opens them with O_NOFOLLOW at launch.
  # Keep both role providers' sources and let linkGeneration retire the old links.
  options.home.file = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }: {
          config.enable = lib.mkIf (isRole name) false;
        }
      )
    );
  };

  config = {
    home.activation.codexRoles = lib.hm.dag.entryAfter [ "linkGeneration" "agentsPull" ] ''
      run ${sync} || warnEcho "Codex roles could not be refreshed. See the activation log and run systemctl --user start codex-roles.service after fixing the source."
    '';

    systemd.user.paths.codex-roles = {
      Unit.Description = "Watch the checkout for edits to Codex roles";
      Path.PathChanged = "${config.oruc.agents.checkout}/agents/codex/agents";
      Install.WantedBy = [ "default.target" ];
    };
    programs.zsh.initContent = failure.initContent;
    systemd.user.services.agents-pull.Unit.OnSuccess = [ "codex-roles.service" ];
    systemd.user.services.codex-roles = {
      Unit.Description = "Refresh Codex role files";
      Unit.After = [ "agents-pull.service" ];
      Service = {
        StateDirectory = "codex-roles";
        ExecStopPost = failure.execStopPost;
        Type = "oneshot";
        ExecStart = sync;
      };
    };
  };
}
