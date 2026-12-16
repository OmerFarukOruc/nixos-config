# The private secrets snapshot: a per-host bundle of encrypted files, bound to
# a public revision by the sha256 of its manifest. This file holds no secret,
# recipient or policy. See README.md.
{ pkgs }:
let
  schema = import ./schema.nix;
in
{
  inherit schema;
  # A function of { lock, host, kind, src, needs }; see verify.nix. It needs no
  # pkgs.
  verify = import ./verify.nix;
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
