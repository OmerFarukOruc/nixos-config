{
  lib,
  buildNpmPackage,
  makeWrapper,
  nodejs_26,
}:
buildNpmPackage {
  pname = "axe-mcp-server";
  version = "1.11.0";

  src = lib.fileset.toSource {
    root = ./axe-mcp-server;
    fileset = lib.fileset.unions [
      ./axe-mcp-server/package.json
      ./axe-mcp-server/package-lock.json
    ];
  };

  nodejs = nodejs_26;
  npmDepsHash = "sha256-Dg4Cowo3HXFyDlu+WxqY8gLxEbwJfAFI6W8tBoKbf4U=";
  dontNpmBuild = true;
  env.PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1";

  nativeBuildInputs = [ makeWrapper ];

  postInstall = ''
    makeWrapper ${lib.getExe nodejs_26} $out/bin/axe-mcp-server \
      --add-flags $out/lib/node_modules/axe-mcp-server-cli/node_modules/axe-mcp-server/index.js
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    # Without a key the server stops before it speaks MCP, so this shows only
    # that it loads and reads its settings.
    status=0
    timeout -k 5 60 $out/bin/axe-mcp-server </dev/null >check.log 2>&1 || status=$?
    cat check.log
    [[ $status == 1 ]]
    grep -q '^Configuration error: AXE_API_KEY.*No credential was found' check.log
    runHook postInstallCheck
  '';

  passthru.npmPackage = "axe-mcp-server";

  meta = {
    description = "Deque's MCP server that audits a web page's accessibility with axe DevTools";
    homepage = "https://www.deque.com/axe/mcp-server/";
    license = lib.licenses.unfree;
    mainProgram = "axe-mcp-server";
  };
}
