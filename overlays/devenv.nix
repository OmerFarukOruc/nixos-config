# devenv builds its fork of Nix 2.35 with nixpkgs' packaging of Nix's main
# branch (nixComponents_git), which passes libgit2 2 since cdaea04, and
# nix-fetchers 2.35 no longer compiles. This uses the packaging of Nix 2.35, as
# https://github.com/NixOS/nixpkgs/pull/607650 does. Drop it once the nixpkgs
# input contains that change.
#
# The fork also lacks https://github.com/NixOS/nix/pull/17014, which nixpkgs
# adds to Nix itself. Without it and with curl 8.24.0, an HTTP/2 download can
# stop for good when resuming it fills Nix's buffer again at once, such as the
# nixpkgs archive on a cold cache
# (https://github.com/curl/curl/issues/24411). Drop the patch once devenv's
# fork contains it.
final: prev: {
  devenv = prev.devenv.override {
    nixVersions =
      let
        components = prev.nixVersions.nixComponents_2_35;
      in
      prev.nixVersions
      // {
        nixComponents_git = components // {
          overrideSource =
            src:
            components.overrideSource (
              src.overrideAttrs (previous: {
                patches = previous.patches ++ [
                  (final.fetchpatch {
                    name = "nix-2.35-curl-8.24-pause-fix.patch";
                    url = "https://github.com/NixOS/nix/commit/cd7a5cd9659f1d41c291899f7040d1411f7878a7.patch";
                    hash = "sha256-oOFbc+OO7EZMib4BZV1lyfPZjoDqxfWObm7A39mdY88=";
                  })
                ];
              })
            );
        };
      };
  };
}
