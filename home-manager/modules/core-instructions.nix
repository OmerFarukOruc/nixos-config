{
  lib,
  runCommand,
  preface ? null,
}:
runCommand "core-instructions" { } (
  ''
    mkdir -p $out
    cp -r ${../../agents/shared} $out/shared
    cp -r ${../../agents/reference} $out/reference
    cp ${../../agents/claude/CLAUDE.md} $out/CLAUDE.md
    cat $out/shared/core.md ${../../agents/codex/codex.md} > $out/AGENTS.md
  ''
  + lib.optionalString (preface != null) ''
    chmod -R u+w $out
    for file in $out/shared/core.md $out/AGENTS.md; do
      { cat ${preface}; echo; cat "$file"; } > with-preface
      cp with-preface "$file"
    done
  ''
)
