{ pkgs }:
pkgs.runCommand "core-instructions" { } ''
  mkdir -p $out
  cp -r ${../../agents/shared} $out/shared
  cp -r ${../../agents/reference} $out/reference
  cp ${../../agents/claude/CLAUDE.md} $out/CLAUDE.md
  cat $out/shared/core.md ${../../agents/codex/codex.md} > $out/AGENTS.md
''
