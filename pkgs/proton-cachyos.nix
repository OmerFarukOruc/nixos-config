{
  callPackage,
  fetchurl,
}:
let
  version = "11.0-20261204-slr";
  src = fetchurl {
    url = "https://github.com/CachyOS/proton-cachyos/releases/download/cachyos-${version}/proton-cachyos-${version}-x86_64_v3.tar.xz";
    hash = "sha512-lseXdSz7i/Uej3NejSCoFJw0ZFT8je0sy6e3eX6ALyDNmV5nxB9fTAIEHX3HpNwTq4gFgx2ynhyrEteIJp1ztw==";
  };
in
callPackage ./proton-tarball {
  pname = "proton-cachyos";
  inherit version src;
  steamDisplayName = "Proton-CachyOS";
  homepage = "https://github.com/CachyOS/proton-cachyos";
  description = "CachyOS's Proton build, with OptiScaler and the DXVK and VKD3D low-latency options";
  passthru.githubRepo = "CachyOS/proton-cachyos";
  passthru.releaseTagPrefix = "cachyos-";
}
