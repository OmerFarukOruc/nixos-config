# recovery-kit makes and tests the offline recovery kits of sops files. See recovery-kit/README.md.
{
  bubblewrap,
  cups,
  git,
  lib,
  makeWrapper,
  pkgs,
  pkgsStatic,
  python3,
  runCommand,
  stdenvNoCC,
  writers,
}:
let
  # The releases that secrets-toolchain proves, without glibc: a kit runs them on any x86_64 Linux.
  static = lib.mapAttrs (
    _: tool:
    tool.overrideAttrs (old: {
      env = (old.env or { }) // {
        CGO_ENABLED = 0;
      };
      doCheck = false;
    })
  ) { inherit ((import ../secrets-toolchain { inherit pkgs; }).tools) age sops; };
  tools = runCommand "recovery-kit-tools" { } ''
    install -Dm755 -t $out ${static.age}/bin/{age,age-keygen,age-plugin-batchpass} ${static.sops}/bin/sops
  '';
  build = writers.writeJSON "build.json" {
    inherit tools;
    ageVersion = static.age.version;
    sopsVersion = static.sops.version;
    busybox = "${pkgsStatic.busybox}/bin";
    bwrap = lib.getExe bubblewrap;
    git = lib.getExe git;
    ipptool = lib.getExe' cups "ipptool";
  };
  python = python3.withPackages (packages: [
    packages.pyyaml
    packages.segno
  ]);
in
stdenvNoCC.mkDerivation {
  pname = "recovery-kit";
  version = "0";
  src = ./recovery-kit;
  nativeBuildInputs = [ makeWrapper ];
  installPhase = ''
    runHook preInstall
    install -Dm644 -t $out/lib/recovery-kit src/*.py restore.sh kit-readme.txt
    install -Dm644 -t $out/lib/recovery-kit/ipp ipp/*
    install -m644 ${build} $out/lib/recovery-kit/build.json
    # -I keeps the caller's folder and PYTHON* variables away from a program that handles keys.
    makeWrapper ${lib.getExe python} $out/bin/recovery-kit \
      --add-flags "-I -B $out/lib/recovery-kit"
    runHook postInstall
  '';
  # The flake check runs the code through an entry point of its own.
  passthru = { inherit python; };
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/recovery-kit --help >/dev/null
    runHook postInstallCheck
  '';
  meta = {
    description = "Makes and tests offline recovery kits for sops files";
    mainProgram = "recovery-kit";
    platforms = [ "x86_64-linux" ];
  };
}
