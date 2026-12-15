{ inputs }:
{
  secrets-toolchain =
    (import ../secrets-toolchain {
      pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
      fixtures = [ ./server-boot/secrets.yaml ];
    }).check;
}
