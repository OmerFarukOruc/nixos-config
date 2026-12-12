{
  lib,
  buildVscode,
  dpkg,
  fetchurl,
  runCommand,
  commandLineArgs ? "",
}:
let
  version = "3.34.14-1797029231";
  deb = fetchurl {
    url = "https://downloads.cursor.com/aptrepo/pool/stable/c/cu/cursor_${upstreamVersion}_amd64.deb";
    hash = "sha256-v3G0E81axmwTfyCbB6Suzy1Vgq9vIMbgwPwv+qIkk5c=";
  };
  passthru.aptIndex = "https://downloads.cursor.com/aptrepo/dists/stable/main/binary-amd64/Packages";
  passthru.aptPackage = "cursor";
  upstreamVersion = lib.head (lib.splitString "-" version);
  pname = "grok-build";
  src = runCommand "${pname}-${upstreamVersion}-extracted" { nativeBuildInputs = [ dpkg ]; } ''
    mkdir $out
    dpkg-deb --fsys-tarfile ${deb} | tar -x --no-same-owner --no-same-permissions -C $out
  '';
  replaceRequired =
    from: to: text:
    assert lib.assertMsg (lib.hasInfix from text) "grok-build: buildVscode no longer contains ${from}";
    lib.replaceStrings [ from ] [ to ] text;
  executable = "lib/cursor/cursor";
in
(buildVscode {
  inherit pname src commandLineArgs;
  version = upstreamVersion;
  vscodeVersion = "1.121.0";
  sourceRoot = "${src.name}/usr/share/cursor";
  executableName = "grok-build";
  longName = "Grok Build";
  shortName = "cursor";
  libraryName = "cursor";
  iconName = "cursor";
  patchVSCodePath = false;
  updateScript = null;
  tests = { };
  meta = {
    description = "Grok Build desktop app";
    homepage = "https://grok.com/product/build";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "grok-build";
  };
}).overrideAttrs
  (old: {
    passthru = old.passthru // passthru;
    autoPatchelfIgnoreMissingDeps = (old.autoPatchelfIgnoreMissingDeps or [ ]) ++ [
      "libc.musl-*.so.*"
    ];
    postPatch =
      replaceRequired "@vscode/ripgrep/bin/rg" "@cursor/ripgrep-linux-x64/bin/rg"
        old.postPatch;
    postInstall = (old.postInstall or "") + ''
      install -Dm644 ../mime/packages/cursor-workspace.xml -t $out/share/mime/packages
    '';
    preFixup = old.preFixup + ''
      substituteInPlace $out/share/applications/grok-build.desktop \
        --replace-fail "MimeType=application/x-code-workspace;" "MimeType=application/x-cursor-workspace;application/x-code-workspace;"
      gappsWrapperArgs+=(--set CURSOR_CLI_BLOCK_CURSOR_AGENT true)
    '';
    postFixup = replaceRequired "$out/lib/cursor/grok-build" "$out/${executable}" old.postFixup;
  })
