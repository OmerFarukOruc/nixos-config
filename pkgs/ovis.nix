{
  lib,
  stdenv,
  stdenvNoCC,
  fetchFromGitHub,
  rustPlatform,
  autoPatchelfHook,
  bun,
  makeWrapper,
}:
let
  version = "0.5.16";
  src = fetchFromGitHub {
    owner = "ovis-sh";
    repo = "ovis";
    tag = "v${version}";
    hash = "sha256-CXz6TYx2MpXuIFHp59fdqCnbFFVQcr0CDTAoYY0EEsM=";
  };
  deps = stdenvNoCC.mkDerivation {
    pname = "ovis-deps";
    inherit version src;
    nativeBuildInputs = [ bun ];
    dontConfigure = true;
    buildPhase = ''
      export HOME=$TMPDIR
      bun install --frozen-lockfile --ignore-scripts --no-progress
    '';
    installPhase = "cp -a node_modules $out";
    dontFixup = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-6mvNK9FHe9UnR49qeC8ThfpGcRTRRDSv9FEwOQiOYYs=";
  };
  crate =
    {
      name,
      cargoHash,
      checkFlags ? [ ],
    }:
    rustPlatform.buildRustPackage {
      pname = "ovis-${name}";
      inherit
        version
        src
        cargoHash
        checkFlags
        ;
      sourceRoot = "${src.name}/crates/${name}";
      meta.mainProgram = "ovis-${name}";
    };
  ptyHost = crate {
    name = "pty-sidecar";
    cargoHash = "sha256-vin5SGninwkDlpWIK4Cc5oO4cZ7DjTXDovUpu0fWwlE=";
  };
  acpKeeper = crate {
    name = "acp-keeper";
    cargoHash = "sha256-3eyrGrkgc8zW7VIpCXW1iiIrNjmChRf/ylVE2b8LRRc=";
    # The test runs /bin/sleep and /bin/true, which the Nix build sandbox lacks.
    checkFlags = [ "--skip=a_stuck_scope_probe_does_not_stop_the_keeper_running" ];
  };
in
stdenv.mkDerivation {
  pname = "ovis";
  inherit version src;

  nativeBuildInputs = [
    autoPatchelfHook
    bun
    makeWrapper
  ];
  buildInputs = [ stdenv.cc.cc.lib ];

  configurePhase = ''
    cp -a ${deps} node_modules
    chmod -R u+w node_modules
  '';
  buildPhase = ''
    export HOME=$TMPDIR
    bun --bun node_modules/vite/bin/vite.js build
  '';
  installPhase = ''
    rm -rf -- node_modules/lightningcss-linux-x64-musl node_modules/@rolldown/binding-linux-x64-musl
    mkdir -p $out/lib/ovis $out/bin
    cp -a . $out/lib/ovis
    for bin in ${lib.getExe ptyHost} ${lib.getExe acpKeeper}; do
      release=$out/lib/ovis/crates/''${bin##*/ovis-}/target/release
      mkdir -p $release
      ln -s $bin $release/
    done
    makeWrapper ${lib.getExe bun} $out/bin/ovis \
      --chdir $out/lib/ovis \
      --add-flags "run server/managed.ts"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    (cd $out/lib/ovis && ${lib.getExe bun} -e '
      import { rustSidecar } from "./server/pty/host.ts";
      import { acpKeeperBin } from "./server/acp/keeper-bin.ts";
      process.exit(rustSidecar() === null || acpKeeperBin() === null ? 1 : 0);
    ')
    runHook postInstallCheck
  '';

  passthru.githubRepo = "ovis-sh/ovis";
  passthru.depsBun = "1.4.5";

  meta = {
    description = "Web UI for Herdr Core terminals";
    homepage = "https://github.com/ovis-sh/ovis";
    license = lib.licenses.mit;
    mainProgram = "ovis";
  };
}
