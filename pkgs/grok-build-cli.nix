{
  fetchurl,
  llm-agents,
}:
let
  version = "2.0.21";
  src = fetchurl {
    url = "https://storage.googleapis.com/grok-build-public-artifacts/cli/unified/agent-host-${version}-linux-x86_64";
    hash = "sha256-wuHg6bL9xz4iynULc5Zh6TfyNa5YE90sRUnDUPVbwIo=";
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
