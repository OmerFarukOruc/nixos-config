{
  fetchurl,
  llm-agents,
}:
let
  version = "2.0.25";
  src = fetchurl {
    url = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/agent-host-${version}-linux-x86_64";
    hash = "sha256-vqtVh02ADQwSlG80nyUI6Dxkz0dzwD83dhHa/PMOb28=";
  };
  passthru.releasePointer = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified";
in
llm-agents.grok.overrideAttrs (old: {
  inherit version src;
  passthru = old.passthru // passthru;
  meta = old.meta // {
    description = "Grok Build CLI, the unified build of grok";
    platforms = [ "x86_64-linux" ];
  };
})
