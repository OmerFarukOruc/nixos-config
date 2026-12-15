{
  description = "age, sops and secretspec with a hybrid post-quantum interoperability check";

  # No flake.lock: a consumer's own lock pins this nixpkgs, or the consumer
  # makes it follow its own.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      forPkgs = pkgs: import ./. { inherit pkgs; };
      eachSystem =
        f:
        nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (
          system: f (forPkgs nixpkgs.legacyPackages.${system})
        );
    in
    {
      lib = {
        inherit forPkgs;
        inherit ((forPkgs nixpkgs.legacyPackages.x86_64-linux)) contractVersion;
      };
      packages = eachSystem (toolchain: {
        default = toolchain.package;
        inherit (toolchain) interop;
      });
      checks = eachSystem (toolchain: {
        interop = toolchain.check;
      });
    };
}
