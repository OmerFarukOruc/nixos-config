# The check that an installer runs before it activates this system: the keys the
# host has now open every sops file the system installs. See
# scripts/secrets-readable.sh. Arguments take the place of those for this system,
# for a candidate that does not bring the check.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.system.build) sops-nix-manifest sops-nix-users-manifest;
  secrets = lib.attrValues config.sops.secrets;
  arguments =
    lib.optional config.sops.age.generateKey "--generates-key"
    ++ lib.optional (lib.any (secret: !secret.neededForUsers) secrets) sops-nix-manifest
    ++ lib.optional (lib.any (secret: secret.neededForUsers) secrets) sops-nix-users-manifest;
  program = pkgs.writeShellApplication {
    name = "secrets-readable";
    runtimeInputs = with pkgs; [
      age
      coreutils
      jq
      sops
      ssh-to-age
    ];
    text = builtins.readFile ../scripts/secrets-readable.sh;
  };
in
{
  environment.etc."nixos-config-deploy/secrets-readable".source =
    pkgs.writeShellScript "secrets-readable" ''
      (($#)) || set -- ${lib.escapeShellArgs arguments}
      exec ${lib.getExe program} "$@"
    '';
}
