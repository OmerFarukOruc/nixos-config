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
  version = "0.5.19";
  src = fetchFromGitHub {
    owner = "ovis-sh";
    repo = "ovis";
    tag = "v${version}";
    hash = "sha256-uYZQ6fdDJhe6XGMFYOECOGLa4ja250OGGI3v9LwT+Fs=";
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
    outputHash = "sha256-+PLHrdYoOcyZQvH3kgTC3YNNK0ZT+iwMOtC4LddYUxs=";
  };
  ptyHost = rustPlatform.buildRustPackage {
    pname = "ovis-pty-sidecar";
    inherit version src;
    cargoHash = "sha256-Uu/yzWMKOiIAaYf9ab2HqIwEWLHdTDLh1Wkzg8euu3w=";
    sourceRoot = "${src.name}/crates/pty-sidecar";
    meta.mainProgram = "ovis-pty-sidecar";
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
  # Packages ship musl builds of their native modules beside the glibc ones; Bun loads the glibc ones.
  autoPatchelfIgnoreMissingDeps = [ "libc.musl-x86_64.so.1" ];

  configurePhase = ''
    cp -a ${deps} node_modules
    chmod -R u+w node_modules
  '';
  buildPhase = ''
    export HOME=$TMPDIR
    bun --bun node_modules/vite/bin/vite.js build apps/web
  '';
  installPhase = ''
    mkdir -p $out/lib/ovis $out/bin
    cp -a . $out/lib/ovis
    mkdir -p $out/lib/ovis/crates/pty-sidecar/target/release
    ln -s ${lib.getExe ptyHost} $out/lib/ovis/crates/pty-sidecar/target/release/
    makeWrapper ${lib.getExe bun} $out/bin/ovis \
      --chdir $out/lib/ovis \
      --add-flags "run apps/host/managed.ts"
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    (cd $out/lib/ovis && ${lib.getExe bun} -e '
      import { rustSidecar } from "./apps/host/pty/host.ts";
      process.exit(rustSidecar() === null ? 1 : 0);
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
