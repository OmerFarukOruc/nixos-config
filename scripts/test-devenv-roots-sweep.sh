#!/usr/bin/env bash
# Run devenv-roots-sweep against a throwaway workspace and check what it removes and keeps.
set -euo pipefail
here=$(cd "$(dirname "$0")/../home-manager/modules" && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
export WORKSPACE=$root/workspace REPORT_DIR=$root/report
mkdir -p "$WORKSPACE"

old='45 days ago'
fail=0
check() { # check <description> <test command...>
  local description=$1
  shift
  if "$@"; then echo "ok: $description"; else
    echo "FAIL: $description"
    fail=1
  fi
}

project() { # project <name> <age of its files>: store links under .devenv and .direnv
  local dir=$WORKSPACE/$1
  mkdir -p "$dir/src" "$dir/.devenv/gc" "$dir/.devenv/state" "$dir/.direnv"
  echo code >"$dir/src/main.txt"
  ln -s /nix/store/aaa-shell "$dir/.devenv/gc/shell"
  ln -s /nix/store/bbb-profile "$dir/.direnv/flake-profile-x"
  ln -s /nix/store/ccc-state "$dir/.devenv/state/linked"
  touch -d "$2" "$dir/src/main.txt"
}

project idle "$old"
project active '2 days ago'
project busy "$old"
project indexed "$old"
git -C "$WORKSPACE/indexed" init -q
touch "$WORKSPACE/indexed/.git/index"
mkdir -p "$WORKSPACE/worktrees/repo/branch-a"
project worktrees/repo/branch-a "$old"

# Machine plans: an old plan that a newer plan of the same machine replaces, the
# newest of two old plans, an old plan that is the only one for its machine, and
# a recent plan.
plans=$WORKSPACE/active/.devenv/machine-plans
plan() { # plan <name> <age> <machine>...
  local name=$1 age=$2
  shift 2
  mkdir -p "$plans/$name"
  echo '{}' >"$plans/$name/plan.json"
  for machine in "$@"; do ln -s "/nix/store/$machine" "$plans/$name/$machine-1-system"; done
  touch -d "$age" "$plans/$name"
}
plan plan-ci-oldest '30 days ago' ci
plan plan-ci-fresh '2 days ago' ci
plan plan-spare-only '20 days ago' spare
plan plan-obs-older '25 days ago' observability
plan plan-obs-newer '12 days ago' observability

(cd "$WORKSPACE/busy" && exec sleep 5) &
busy_pid=$!

"$here/devenv-roots-sweep.sh" --dry-run >"$root/dry.out"
check 'a dry run removes nothing' test -L "$WORKSPACE/idle/.devenv/gc/shell" -a -d "$plans/plan-ci-oldest"
check 'a dry run names the idle project' grep -q 'would clear 2 store links in idle ' "$root/dry.out"

"$here/devenv-roots-sweep.sh" >"$root/run.out"
check 'idle project loses its devenv link' test ! -e "$WORKSPACE/idle/.devenv/gc/shell" -a ! -L "$WORKSPACE/idle/.devenv/gc/shell"
check 'idle project loses its direnv link' test ! -L "$WORKSPACE/idle/.direnv/flake-profile-x"
check 'idle project keeps .devenv/state' test -L "$WORKSPACE/idle/.devenv/state/linked"
check 'idle project keeps its sources' test -f "$WORKSPACE/idle/src/main.txt"
check 'active project keeps its links' test -L "$WORKSPACE/active/.devenv/gc/shell"
check 'a project with a running process keeps its links' test -L "$WORKSPACE/busy/.devenv/gc/shell"
check 'a recent git index keeps the links' test -L "$WORKSPACE/indexed/.devenv/gc/shell"
check 'a worktree is swept like a project' test ! -L "$WORKSPACE/worktrees/repo/branch-a/.devenv/gc/shell"
check 'an old plan with a newer plan for the machine goes' test ! -d "$plans/plan-ci-oldest"
check 'the newer of two old plans stays' test -d "$plans/plan-obs-newer"
check 'the older of two old plans goes' test ! -d "$plans/plan-obs-older"
check 'the only plan of a machine stays' test -d "$plans/plan-spare-only"
check 'a recent plan stays' test -d "$plans/plan-ci-fresh"
check 'the report is written' grep -q 'machine plans and' "$REPORT_DIR/report.md"

wait "$busy_pid"
"$here/devenv-roots-sweep.sh" >"$root/second.out"
check 'a project is swept once its process has ended' test ! -L "$WORKSPACE/busy/.devenv/gc/shell"
"$here/devenv-roots-sweep.sh" >"$root/third.out"
check 'a run with nothing left to do changes nothing' grep -q '^0 machine plans and 0 projects changed' "$root/third.out"

exit "$fail"
