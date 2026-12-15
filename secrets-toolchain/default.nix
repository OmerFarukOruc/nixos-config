# The tools that make and read encrypted secrets: age, sops and secretspec, at
# least at the releases the interoperability check proves. It holds no secret,
# recipient or policy, so a public clone and any consumer can build it. See
# README.md for the interface.
{
  pkgs,
  # Plaintext .yaml, .json or .env files that must survive a sops round trip
  # unchanged, such as a consumer's own test fixtures.
  fixtures ? [ ],
}:
let
  inherit (pkgs) lib;
  # age 1.4.0 is the first release whose age-keygen makes a hybrid
  # post-quantum key by default; the others are the releases the check proved.
  minimum = {
    age = "1.4.0";
    sops = "3.13.3";
    secretspec = "0.22.0";
  };
  tools = lib.mapAttrs (
    name: floor:
    let
      package = pkgs.${name};
    in
    lib.throwIfNot (lib.versionAtLeast package.version floor)
      "secrets-toolchain: ${name} ${package.version} is older than ${floor}; build the toolchain with a newer nixpkgs"
      package
  ) minimum;
  package = pkgs.symlinkJoin {
    name = "secrets-toolchain";
    paths = lib.attrValues tools;
  };
  interop = pkgs.writeShellApplication {
    name = "secrets-toolchain-interop";
    # Helpers only: the tools under test come from the caller's PATH.
    runtimeInputs = with pkgs; [
      coreutils
      diffutils
      gnugrep
      jq
      openssh
      yq-go
    ];
    text = builtins.readFile ./interop.sh;
  };
in
{
  contractVersion = 1;
  versions = lib.mapAttrs (_: tool: tool.version) tools;
  inherit tools package interop;
  check =
    pkgs.runCommand "secrets-toolchain-check"
      {
        nativeBuildInputs = [
          package
          interop
        ];
      }
      ''
        secrets-toolchain-interop --expect ${package} ${lib.escapeShellArgs fixtures}
        touch $out
      '';
}
