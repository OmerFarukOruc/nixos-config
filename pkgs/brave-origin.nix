{
  brave-origin,
  fetchurl,
  lib,
  commandLineArgs ? "",
}:
let
  upstream = brave-origin.override { inherit commandLineArgs; };
  version = "1.101.68";
  src = fetchurl {
    url = "https://brave-browser-apt-release.s3.brave.com/pool/main/b/brave-origin/brave-origin_${version}_amd64.deb";
    hash = "sha256-qlt/Qy4VhN+QamFhoxRrMHM3zRCNCjZOHBr6KtAMhs8=";
  };
  passthru.aptIndex = "https://brave-browser-apt-release.s3.brave.com/dists/stable/main/binary-amd64/Packages";
  passthru.aptKeyring = "brave-origin/archive-keyring.gpg";
in
# Once nixpkgs has this release or a newer one, its build wins: the binary
# cache holds it, and a stalled move here never runs older than nixpkgs.
if lib.versionAtLeast upstream.version version then
  upstream
else
  upstream.overrideAttrs (old: {
    inherit version src;
    passthru = old.passthru // passthru;
    meta = old.meta // {
      platforms = [ "x86_64-linux" ];
    };
  })
