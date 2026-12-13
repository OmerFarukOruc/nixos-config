{
  callPackage,
  fetchurl,
}:
let
  version = "11.0-20261203-slr";
  src = fetchurl {
    url = "https://github.com/CachyOS/proton-cachyos/releases/download/cachyos-${version}/proton-cachyos-${version}-x86_64_v3.tar.xz";
    hash = "sha512-71/z+3hRHG8ZAP6evYF4BWhDEgF4hVvPVswAeVlQIhI3rdOZ6hslVu6bKaJ9GV/FR45A7b6WBWD1qfrKQKGugw==";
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
