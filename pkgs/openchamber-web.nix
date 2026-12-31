{
  lib,
  buildNpmPackage,
  makeWrapper,
  nodejs_26,
  stdenv,
}:
let
  cli = "lib/node_modules/openchamber-web-cli/node_modules/@openchamber/web/bin/cli.js";
in
buildNpmPackage {
  pname = "openchamber-web";
  version = "2.12.1";

  src = lib.fileset.toSource {
    root = ./openchamber-web;
    fileset = lib.fileset.unions [
      ./openchamber-web/package.json
      ./openchamber-web/package-lock.json
    ];
  };

  nodejs = nodejs_26;
  npmDepsHash = "sha256-FsLH+pxZKByryrQ3D65/+MhFEmrrcSWNMKyH9Ms0elA=";
  dontNpmBuild = true;

  nativeBuildInputs = [ makeWrapper ];

  postInstall = ''
    makeWrapper ${lib.getExe nodejs_26} $out/bin/openchamber \
      --add-flags $out/${cli}
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/openchamber --version
    # A terminal opens with the node-pty that the server resolves, wherever npm
    # put it.
    timeout -k 10 60 ${lib.getExe nodejs_26} -e "
      const { spawn } = require('node:module').createRequire('$out/${cli}')('node-pty');
      spawn('${stdenv.shell}', ['-c', 'exit 7'], {}).onExit(({ exitCode }) => process.exit(exitCode === 7 ? 0 : 1));
    "
    runHook postInstallCheck
  '';

  passthru.npmPackage = "@openchamber/web";

  meta = {
    description = "OpenChamber, the web UI for OpenCode";
    homepage = "https://github.com/openchamber/openchamber";
    license = lib.licenses.mit;
    mainProgram = "openchamber";
  };
}
