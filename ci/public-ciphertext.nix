# The flake check public-ciphertext: ci/public-ciphertext.py on throwaway
# repositories that hold real sops and age files, keys and snapshot bundles
# made for the run. See ci/public-ciphertext/test.sh.
{ inputs }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  toolchain = import ../secrets-toolchain { inherit pkgs; };
  snapshot = import ../secrets-snapshot { inherit pkgs; };
in
{
  public-ciphertext =
    pkgs.runCommand "public-ciphertext"
      {
        nativeBuildInputs = [
          toolchain.package
          pkgs.git
          pkgs.gnutar
          pkgs.gzip
          pkgs.jq
          pkgs.openssh
          pkgs.python3
          pkgs.xz
          pkgs.zip
        ];
        GUARD = ./public-ciphertext.py;
        RESOLVER = "${snapshot.resolver}/bin/secrets-snapshot";
        SCHEMA = snapshot.schema;
      }
      ''
        bash ${./public-ciphertext/test.sh}
        touch $out
      '';
}
