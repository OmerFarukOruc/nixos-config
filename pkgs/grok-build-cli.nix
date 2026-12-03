{
  fetchurl,
  llm-agents,
}:
let
  version = "2.0.9";
  src = fetchurl {
    url = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/agent-host-${version}-linux-x86_64";
    hash = "sha256-Sn4J6W692Ey57RMllKPyIho6tsNAip33VWPLHeG/qZM=";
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
