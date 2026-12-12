{ pkgs }:
pkgs.runCommand "core-instructions" { } ''
  mkdir -p $out
  cp -r ${../../agents/shared} $out/shared
  cp -r ${../../agents/reference} $out/reference
  cp ${../../agents/claude/CLAUDE.md} $out/CLAUDE.md
  chmod -R u+w $out
  cd $out
  ${pkgs.python3}/bin/python3 ${./core-instructions.py}
  cat shared/core.md ${../../agents/codex/codex.md} > AGENTS.md
''
