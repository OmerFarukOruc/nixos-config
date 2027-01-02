#!/usr/bin/env bash
# usage: ci/agents-checks.sh HEAD PATH...
# Lints and parses each agents/ PATH as HEAD holds it, so uncommitted edits in the checkout do not count. When a PATH,
# deleted ones included, is under agents/claude/mods or agents/skills, which a mod can link to, it runs
# `claude plugin validate` on each mod HEAD holds, and `claude plugin test` on each that has a tests folder. It always
# runs the Claude Code hook tests in agents/claude/hooks/tests as HEAD holds them.
set -euo pipefail
cd "$(dirname "$0")/.."

head=${1:?usage: ci/agents-checks.sh HEAD PATH...}
shift
failed=0
mods=false
python=()

fail() {
  echo "agents-checks: $*" >&2
  failed=1
}

for path in "$@"; do
  if [[ $path == agents/claude/mods/* || $path == agents/skills/* ]]; then mods=true; fi
  git cat-file -e "$head:$path" 2>/dev/null || continue
  case $path in
    *.sh) git show "$head:$path" | shellcheck --format=gcc - || fail "shellcheck reported $path" ;;
    *.py) python+=("$path") ;;
    *.json) git show "$head:$path" | jq empty 2>/dev/null || fail "$path is not valid JSON" ;;
    *.toml) git show "$head:$path" | python3 -c 'import sys, tomllib; tomllib.load(sys.stdin.buffer)' 2>/dev/null ||
      fail "$path is not valid TOML" ;;
  esac
done

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# Ruff reads the executable bit from the file, so it gets the files of HEAD instead of their text.
if ((${#python[@]})); then
  mkdir "$scratch/python"
  git archive "$head" -- ruff.toml pkgs/claude-tools/ruff.toml "${python[@]}" | tar -x -C "$scratch/python"
  (cd "$scratch/python" && ruff check --no-cache --quiet --output-format=concise --config ruff.toml -- "${python[@]}") ||
    fail "ruff reported one of: ${python[*]}"
fi

# A git hook exports GIT_DIR and its kin, and the test fixtures' git commands would then act on this repository.
if ! git cat-file -e "$head:agents/claude/hooks" 2>/dev/null; then
  :
elif ! git cat-file -e "$head:agents/claude/hooks/tests" 2>/dev/null; then
  fail "agents/claude/hooks has no tests folder"
else
  mkdir "$scratch/hooks"
  git archive "$head" agents/claude/hooks | tar -x -C "$scratch/hooks"
  status=0
  (cd "$scratch/hooks/agents/claude/hooks" &&
    env -u GIT_DIR -u GIT_INDEX_FILE -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY \
      -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX -u GIT_NAMESPACE PYTHONDONTWRITEBYTECODE=1 \
      python3 -I -m unittest discover -s tests -t .) >"$scratch/hooks.log" 2>&1 || status=$?
  ran=$(sed -n 's/^Ran \([0-9][0-9]*\) tests\{0,1\} in .*/\1/p' "$scratch/hooks.log")
  if ((status == 0 && ${ran:-0} > 0)); then
    echo "agents-checks: hook tests passed ($ran tests)"
  else
    tail -n 60 "$scratch/hooks.log" >&2
    fail "hook tests failed or none ran in agents/claude/hooks/tests"
  fi
fi

if $mods && git cat-file -e "$head:agents/claude/mods" 2>/dev/null; then
  mkdir "$scratch/copy"
  git archive "$head" agents | tar -x -C "$scratch/copy"
  for dir in "$scratch"/copy/agents/claude/mods/*/; do
    mod=agents/claude/mods/$(basename "$dir")
    for step in validate test; do
      [[ $step == validate || -d $dir/tests ]] || continue
      if HOME=$scratch/home CLAUDE_CONFIG_DIR=$scratch/claude claude plugin "$step" "$dir" >"$scratch/$step.log" 2>&1; then
        echo "agents-checks: claude plugin $step passed for $mod$(sed -n 's/^ *\([0-9][0-9]* pass\)$/ (\1)/p' "$scratch/$step.log")"
      else
        tail -n 40 "$scratch/$step.log" >&2
        fail "claude plugin $step failed for $mod"
      fi
    done
  done
fi

exit "$failed"
