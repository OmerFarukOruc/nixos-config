{
  fetchurl,
  llm-agents,
}:
let
  version = "2.0.15";
  src = fetchurl {
    url = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/agent-host-${version}-linux-x86_64";
    hash = "sha256-IP/gzmdkLY4kCS7A5j164MMQjIqvgE+SkGamP1g8988=";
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
