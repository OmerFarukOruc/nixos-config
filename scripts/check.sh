#!/usr/bin/env bash
# usage: scripts/check.sh [--fix]
# Runs ci/gate.sh, the checks of the pre-push hook, on this host for a copy
# of this checkout (scripts/lib/work-copy.sh), so a checkout without the devenv
# shell loaded can run them too.
# With --fix, it first formats the copy and locks each input that flake.lock
# lacks, copies the files that changed back here, and then checks.
set -euo pipefail
cd "$(dirname "$0")/.."

fix=false
if (($# > 1)) || { (($# == 1)) && [[ $1 != --fix ]]; }; then
  echo "usage: $0 [--fix]" >&2
  exit 2
fi
(($# == 0)) || fix=true

# shellcheck source=/dev/null
. scripts/lib/work-copy.sh
copy_open

if [[ $fix == true ]]; then
  copy_run <<'EOF'
cd "$1"
nix fmt --no-update-lock-file || echo "nix fmt reported problems; the check below shows them." >&2
nix flake lock || echo "nix flake lock failed; the check below shows why." >&2
EOF
  # shellcheck disable=SC2016 # the remote bash expands $1
  changed=$(copy_run_light <<<'cd "$1" && git diff --name-only')
  if [[ -n $changed ]]; then
    printf '%s\n' "$changed" | "${SSH_RSYNC[@]}" -a --files-from=- "$(copy_path)" ./
    while read -r file; do echo "fixed: $file"; done <<<"$changed"
  fi
fi

copy_run <<'EOF'
set -e
cd "$1"
git add -A
ci/gate.sh --working-copy
EOF
