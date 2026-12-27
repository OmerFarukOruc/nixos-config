{
  callPackage,
  fetchurl,
}:
let
  version = "11.0-20261226";
  src = fetchurl {
    url = "https://github.com/nanomatters/proton-salkim/releases/download/wineland-${version}/proton-wineland-${version}-x86_64_v3.tar.xz";
    hash = "sha512-k1t4DdcjdBayd83/GtRXA4g6ceLk7KaJ5BnRYEG/SyyKJGHQH1N4l+ASt1npT3Q07lW7gNVjzGrT6TFb7V0Chg==";
  };
in
callPackage ./proton-tarball {
  pname = "proton-wineland";
  inherit version src;
  steamDisplayName = "Proton-Wineland";
  homepage = "https://github.com/nanomatters/proton-salkim";
  description = "Proton build that fixes Wayland problems of Windows launchers, fullscreen windows and overlays";
  passthru.githubRepo = "nanomatters/proton-salkim";
  passthru.releaseTagPrefix = "wineland-";
}
