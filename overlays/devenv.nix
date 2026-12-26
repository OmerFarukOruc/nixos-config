# devenv builds its fork of Nix 2.35 with nixpkgs' packaging of Nix's main
# branch (nixComponents_git), which passes libgit2 2 since cdaea04, and
# nix-fetchers 2.35 no longer compiles. This uses the packaging of Nix 2.35, as
# https://github.com/NixOS/nixpkgs/pull/607650 does. Drop it once the nixpkgs
# input contains that change.
_final: prev: {
  devenv = prev.devenv.override {
    nixVersions = prev.nixVersions // {
      nixComponents_git = prev.nixVersions.nixComponents_2_35;
    };
  };
}
