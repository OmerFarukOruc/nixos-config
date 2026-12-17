# The flake check secrets-snapshot: bundle, stage and verify of the private
# secrets snapshot (secrets-snapshot/), on synthetic keys and ciphertext. See
# ci/secrets-snapshot/test.sh.
{ inputs }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  toolchain = import ../secrets-toolchain { inherit pkgs; };
  snapshot = import ../secrets-snapshot { inherit pkgs; };
in
{
  secrets-snapshot =
    pkgs.runCommand "secrets-snapshot"
      {
        nativeBuildInputs = [
          toolchain.package
          pkgs.diffutils
          pkgs.findutils
          pkgs.gnutar
          pkgs.jq
          pkgs.nix
          pkgs.util-linux
        ];
        RESOLVER = "${snapshot.resolver}/bin/secrets-snapshot";
        SNAPSHOT = ../secrets-snapshot;
        SCHEMA = snapshot.schema;
        INPUT_LIB = ../scripts/lib/secrets-input.sh;
        RESOLVER_OWN_PATH = 1;
      }
      ''
        bash ${./secrets-snapshot/test.sh}
        touch $out
      '';
}
