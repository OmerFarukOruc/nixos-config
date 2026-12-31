{
  config,
  inputs,
  lib,
  pkgs,
  sessions,
  utils,
  ...
}:
let
  llmAgents = pkgs.llm-agents // {
    # Compiled from source, and `box-browser --brave` needs it only on a PC.
    agent-browser =
      if config.oruc.machine.kind == "server" then
        pkgs.llm-agents.agent-browser
      else
        pkgs.callPackage ../pkgs/agent-browser.nix { };
    herdr-app =
      if config.oruc.machine.name == "nixos-latitude" then
        pkgs.llm-agents.herdr-app
      else
        pkgs.callPackage ../pkgs/herdr-app.nix { };
    herdr-core =
      if config.oruc.machine.name == "nixos-latitude" then
        pkgs.llm-agents.herdr-core
      else
        pkgs.callPackage ../pkgs/herdr-core.nix {
          server = config.oruc.machine.kind == "server";
        };
    claude-code = pkgs.callPackage ../pkgs/claude-code.nix { };
    codex = pkgs.callPackage (
      if config.oruc.machine.name == "nixos-latitude" then
        ../machines/nixos-latitude/codex.nix
      else
        ../pkgs/codex.nix
    ) { };
    grok = pkgs.callPackage ../pkgs/grok-build-cli.nix { };
  };
  homeManagerBackup = pkgs.writeShellScript "home-manager-backup" ''
    set -euo pipefail
    target=$1
    stamp=$(${pkgs.coreutils}/bin/date -u +%Y%m%dT%H%M%SZ)
    backup="$target.hm-backup-$stamp"
    suffix=0
    while [[ -e "$backup" || -L "$backup" ]]; do
      suffix=$((suffix + 1))
      backup="$target.hm-backup-$stamp-$suffix"
    done
    ${pkgs.coreutils}/bin/mv -- "$target" "$backup"
  '';
in
{
  _module.args.llmAgents = llmAgents;

  nixpkgs.overlays = [
    (import ../overlays/gh.nix)
    (import ../overlays/ghostty.nix)
    (import ../overlays/iptvnator.nix)
    (final: _: { llm-agents = inputs.llm-agents.packages.${final.stdenv.hostPlatform.system}; })
  ];

  imports = [ inputs.home-manager.nixosModules.home-manager ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupCommand = homeManagerBackup;
    extraSpecialArgs = {
      inherit inputs sessions;
      agents = llmAgents;
    };
    sharedModules = [
      inputs.nix-index-database.homeModules.nix-index
      {
        home = {
          stateVersion = "26.11";
          preferXdgDirectories = true;
        };
        xdg.enable = true;
      }
    ];
    users.${config.oruc.machine.user}.imports = [
      ../home-manager/common.nix
      (
        if config.oruc.machine.name == "nixos-latitude" then
          ../home-manager/modules/herdr.nix
        else
          ../home-manager/modules/herdr-core.nix
      )
    ];
    users.root.imports = [ ../home-manager/modules/shell.nix ];
  };
  users.users.root.shell = pkgs.zsh;
  # A lingering user manager starts at boot. Started before Home Manager links
  # this generation, it loads the previous generation's user units and can
  # start, for example, a Herdr Core of the old build.
  systemd.services."user@".after = map (
    user: "home-manager-${utils.escapeSystemdPath user}.service"
  ) (lib.attrNames config.home-manager.users);
  environment.etc = lib.mapAttrs' (
    user: home:
    lib.nameValuePair "nixos-config-deploy/core-check/${user}" { source = home.oruc.coreCheck; }
  ) (lib.filterAttrs (_: home: home ? oruc.coreCheck) config.home-manager.users);
}
