{
  config,
  inputs,
  pkgs,
  sessions,
  ...
}:
let
  llmAgents = pkgs.llm-agents // {
    claude-code = pkgs.callPackage ../pkgs/claude-code.nix { };
    codex = pkgs.callPackage ../pkgs/codex.nix { };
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
    (import ../overlays/ghostty.nix)
    (import ../overlays/khal.nix)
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
    users.${config.oruc.machine.user}.imports = [ ../home-manager/common.nix ];
    users.root.imports = [ ../home-manager/modules/shell.nix ];
  };
  users.users.root.shell = pkgs.zsh;
}
