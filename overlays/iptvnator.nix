# Packaging changes of https://github.com/NixOS/nixpkgs/pull/586562: the hosted
# backend and PWA build, the pure-JS sass compiler and the @swc/core bump.
_final: prev:
let
  inherit (prev) lib;
  replaceOnce =
    from: to: text:
    let
      parts = lib.splitString from text;
    in
    assert lib.assertMsg (builtins.length parts == 2)
      "overlays/iptvnator.nix: expected exactly one `${lib.head (lib.splitString "\n" from)}` in nixpkgs' build script";
    lib.concatStringsSep to parts;
  addHostedApps = old: {
    buildPhase = replaceOnce "faketty pnpm run build:backend\n" ''
      faketty pnpm run build:backend
      faketty pnpm nx run web-backend:build
      faketty pnpm nx run web:build-hosted
    '' old.buildPhase;

    postBuild =
      replaceOnce
        ''(["remote-control-web", "electron-backend", "web"] | map({from: "dist/apps/\(.)", to: ., filter: $packFilter}))))''
        ''
          (["remote-control-web", "electron-backend", "web"] | map({from: "dist/apps/\(.)", to: ., filter: $packFilter}))
                   + [{from: "dist/apps/web-backend", to: "hosted-backend", filter: $packFilter},
                      {from: "dist/apps/hosted-pwa/browser", to: "hosted-pwa", filter: $packFilter}]))''
        old.postBuild;
  };
in
{
  iptvnator =
    if lib.versionOlder prev.iptvnator.version "0.26.0" then
      prev.iptvnator.overrideAttrs (
        finalAttrs: old:
        {
          version = "0.26.0";

          src = prev.fetchFromGitHub {
            owner = "4gray";
            repo = "iptvnator";
            rev = "v${finalAttrs.version}";
            hash = "sha256-K2ZPBEYcjmxk0th6mgn3y/FJMTifh2vsEIqgqztsW1U=";
          };

          # @swc/core 1.16.13 fails its native binding cache check in the build sandbox; 1.16.22 passes.
          patches = [ ./iptvnator-update-swc-core.patch ];

          pnpmDeps = prev.fetchPnpmDeps {
            inherit (finalAttrs)
              pname
              version
              src
              patches
              ;
            pnpm = prev.pnpm_10;
            fetcherVersion = 3;
            hash = "sha256-unVvbrbHvehbkIaQOoAnkPTbgq/V2FWDyHShlH7RLHQ=";
          };

          # The dart child process of sass-embedded cannot run in the sandbox, so Angular uses the pure-JS sass compiler.
          env = old.env // {
            NG_BUILD_SASS_EMBEDDED = "0";
          };
        }
        // lib.optionalAttrs (lib.versionOlder old.version "0.25.0") (addHostedApps old)
      )
    else
      prev.iptvnator;
}
