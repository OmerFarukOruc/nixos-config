{
  fetchurl,
  llm-agents,
}:
let
  version = "2.1.337";
  src = fetchurl {
    url = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/${version}/linux-x64/claude";
    hash = "sha256-4QL1dSAZZXR3oPOfnI7tK6t7+Z5q275L4Q+TmomQ4oI=";
  };
  passthru.releasePointer = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases";
in
llm-agents.claude-code.overrideAttrs (old: {
  inherit version src;
  passthru = old.passthru // passthru;
  meta = old.meta // {
    platforms = [ "x86_64-linux" ];
  };
})
