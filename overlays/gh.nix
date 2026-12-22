# When gh finds a coding agent in its environment, it prints a "hint: if you
# need to wait for this pull request" block on stderr for each open pull
# request, and a caller that reads stderr with stdout cannot parse the --json
# output. gh 2.107.0 has no setting for it, so the wrapper unsets each variable
# whose presence names an agent there
# (https://github.com/cli/cli/blob/v2.107.0/internal/agents/detect.go). gh also
# reads PATH (Pi), TERM_PROGRAM (Kiro) and GOOSE_PROVIDER, which stay.
_final: prev: {
  gh = prev.symlinkJoin {
    name = "gh-${prev.gh.version}";
    inherit (prev.gh) pname version meta;
    paths = [ prev.gh ];
    nativeBuildInputs = [ prev.makeBinaryWrapper ];
    postBuild = ''
      rm $out/bin/gh
      makeWrapper ${prev.lib.getExe prev.gh} $out/bin/gh \
        ${prev.lib.concatMapStringsSep " " (name: "--unset ${name}") [
          "AGENT"
          "AI_AGENT"
          "ANTIGRAVITY_AGENT"
          "AUGMENT_AGENT"
          "CLAUDECODE"
          "CLAUDE_CODE"
          "CLAUDE_CODE_IS_COWORK"
          "CODEX_CI"
          "CODEX_SANDBOX"
          "CODEX_THREAD_ID"
          "COPILOT_CLI"
          "CURSOR_AGENT"
          "CURSOR_EXTENSION_HOST_ROLE"
          "CURSOR_TRACE_ID"
          "GEMINI_CLI"
          "OPENCODE"
          "REPL_ID"
        ]}
    '';
  };
}
