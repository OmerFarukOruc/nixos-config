{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "698.1";
  buildId = "46020b74c29ab7f0d025ba953e92c94ab67032f4";
  src = fetchurl {
    url = "https://releases.linear.app/local-coding-worker/releases/${version}-${buildId}/linear-local-coding-worker-linux-x64.tar.gz";
    hash = "sha256-+jHj+JRgzBKooWswCgyNkGev26oV738Eh2zHdyPby9c=";
  };
  passthru.releaseChannel = "https://releases.linear.app/local-coding-worker/channels/prod.json";
in
stdenvNoCC.mkDerivation {
  pname = "linear-coding-worker";
  inherit version src passthru;
  sourceRoot = "linear-coding-worker";
  # strip removes the program that Bun appends to its runtime.
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 linear-local-coding-worker $out/bin/linear-local-coding-worker
    runHook postInstall
  '';
  meta = {
    description = "Linear's local coding worker, which runs Workbench coding chats on this computer";
    homepage = "https://linear.app/docs/workbench";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "linear-local-coding-worker";
  };
}
