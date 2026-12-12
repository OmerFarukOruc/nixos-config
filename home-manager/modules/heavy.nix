{ osConfig, pkgs, ... }:
{
  home.packages = [
    (pkgs.callPackage ../../pkgs/work-scopes.nix {
      server = osConfig.oruc.machine.kind == "server";
    })
  ];
}
