{
  config,
  osConfig,
  pkgs,
  ...
}:
{
  home.packages = [
    (pkgs.callPackage ../../pkgs/work-scopes.nix {
      server = osConfig.oruc.machine.kind == "server";
    })
  ];

  # A running session keeps this value, also after a switch that removes it, so
  # it is a profile path that outlives store paths. To undo it, remove only this
  # line and keep bin/agent-shell until every session that started with it has
  # ended (docs/recovery.md, Out of memory).
  programs.claude-code.settings.env.CLAUDE_CODE_SHELL_PREFIX =
    "${config.home.profileDirectory}/bin/agent-shell";
}
