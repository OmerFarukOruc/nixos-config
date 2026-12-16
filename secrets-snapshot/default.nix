# The private secrets snapshot: a per-host bundle of encrypted files, bound to
# a public revision by the sha256 of its manifest. This file holds no secret,
# recipient or policy. See README.md.
{ pkgs }:
let
  # The format of policy, manifest and lock. A change of any of them raises it,
  # and a revision accepts only its own.
  schema = 1;
in
{
  inherit schema;
  verify = args: import ./verify.nix ({ inherit schema; } // args);
  resolver = pkgs.writeShellApplication {
    name = "secrets-snapshot";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gnutar
      jq
      util-linux
      yq-go
    ];
    runtimeEnv.SECRETS_SNAPSHOT_SCHEMA = toString schema;
    text = builtins.readFile ./resolver.sh;
  };
}
