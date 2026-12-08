{
  fetchurl,
  llm-agents,
}:
let
  version = "2.1.340";
  src = fetchurl {
    url = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/${version}/linux-x64/claude";
    hash = "sha256-y7VGbFgPDQ2/9nFXHrohWGdzbUOvjnuJREb9Q5OqxbQ=";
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
