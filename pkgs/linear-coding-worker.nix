{
  fetchurl,
  lib,
  stdenvNoCC,
}:
let
  version = "688.1";
  buildId = "ef105095f1ce33b4054d9b809b2f35787cb1732d";
  src = fetchurl {
    url = "https://releases.linear.app/local-coding-worker/releases/${version}-${buildId}/linear-local-coding-worker-linux-x64.tar.gz";
    hash = "sha256-9Zm0ZP9cGXHOytf+A3iiVGJvGHwyDNTFWXiFl4qTRV0=";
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
