{
  lib,
  buildNpmPackage,
  jq,
  makeWrapper,
  nodejs_26,
}:
buildNpmPackage {
  pname = "a11y-mcp";
  version = "1.1.1";

  src = lib.fileset.toSource {
    root = ./a11y-mcp;
    fileset = lib.fileset.unions [
      ./a11y-mcp/package.json
      ./a11y-mcp/package-lock.json
    ];
  };

  nodejs = nodejs_26;
  npmDepsHash = "sha256-246Ugxhig5JfygBzDXiUOb0B2bOUvUZpccExf5iFPC4=";
  dontNpmBuild = true;
  env.PUPPETEER_SKIP_DOWNLOAD = "true";

  nativeBuildInputs = [ makeWrapper ];

  postInstall = ''
    makeWrapper ${lib.getExe nodejs_26} $out/bin/a11y-mcp \
      --add-flags $out/lib/node_modules/a11y-mcp-cli/node_modules/a11y-mcp/src/index.js
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ jq ];
  installCheckPhase = ''
    runHook preInstallCheck
    echo '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"check","version":"0"}}}' |
      timeout -k 5 60 $out/bin/a11y-mcp >check.json
    cat check.json
    jq -se --arg version "$version" \
      'length == 1 and (.[0] | .id == 1 and .error == null and .result.serverInfo.version == $version)' check.json
    runHook postInstallCheck
  '';

  passthru.npmPackage = "a11y-mcp";

  meta = {
    description = "MCP server that audits a web page's accessibility with axe-core";
    homepage = "https://github.com/priyankark/a11y-mcp";
    license = lib.licenses.mpl20;
    mainProgram = "a11y-mcp";
  };
}
