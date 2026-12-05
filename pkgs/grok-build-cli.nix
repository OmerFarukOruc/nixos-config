{
  fetchurl,
  llm-agents,
}:
let
  version = "2.0.13";
  src = fetchurl {
    url = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/agent-host-${version}-linux-x86_64";
    hash = "sha256-H3u1QF+PI8yqMG8DM7XyMg7b02F39pVL77Ujb21Zh50=";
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
