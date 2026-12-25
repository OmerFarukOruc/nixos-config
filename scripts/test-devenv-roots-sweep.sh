#!/usr/bin/env bash
# Run devenv-roots-sweep against a throwaway workspace and check what it removes and keeps.
set -euo pipefail
here=$(cd "$(dirname "$0")/../home-manager/modules" && pwd)
root=$(mktemp -d)
trap 'chmod -R u+rwx -- "$root" 2>/dev/null; rm -rf -- "$root"' EXIT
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
project 'odd [1] name' "$old"
project build "$old"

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

# A process works in busy until the test writes to the pipe.
mkfifo "$root/release"
(cd "$WORKSPACE/busy" && exec bash -c 'read -r _ <"$1"' _ "$root/release") &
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
check 'a project name with spaces and glob characters is swept' test ! -L "$WORKSPACE/odd [1] name/.devenv/gc/shell"
check 'its .devenv/state stays whatever the name' test -L "$WORKSPACE/odd [1] name/.devenv/state/linked"
check 'a project named like a build folder is still judged by its own files' test ! -L "$WORKSPACE/build/.devenv/gc/shell"
check 'an old plan with a newer plan for the machine goes' test ! -d "$plans/plan-ci-oldest"
check 'the newer of two old plans stays' test -d "$plans/plan-obs-newer"
check 'the older of two old plans goes' test ! -d "$plans/plan-obs-older"
check 'the only plan of a machine stays' test -d "$plans/plan-spare-only"
check 'a recent plan stays' test -d "$plans/plan-ci-fresh"
check 'the report is written' grep -q 'machine plans and' "$REPORT_DIR/report.md"

echo release >"$root/release"
wait "$busy_pid"
"$here/devenv-roots-sweep.sh" >"$root/second.out"
check 'a project is swept once its process has ended' test ! -L "$WORKSPACE/busy/.devenv/gc/shell"
"$here/devenv-roots-sweep.sh" >"$root/third.out"
check 'a run with nothing left to do changes nothing' grep -q '^0 machine plans and 0 projects changed' "$root/third.out"

# Scenario 2: inputs that must never lead to a deletion.
export WORKSPACE=$root/workspace2
mkdir -p "$WORKSPACE"
project locked "$old"
mkdir "$WORKSPACE/locked/src/private"
echo x >"$WORKSPACE/locked/src/private/file"
chmod 000 "$WORKSPACE/locked/src/private"
project linked "$old"
mv "$WORKSPACE/linked/.devenv" "$root/elsewhere"
ln -s "$root/elsewhere" "$WORKSPACE/linked/.devenv"
project proj '1 day ago'
plans=$WORKSPACE/proj/.devenv/machine-plans
plan plan-valid-old '30 days ago' ci
plan plan-fake-new '10 days ago'
touch "$plans/plan-fake-new/ci-1-system"
mkdir "$plans/plan-dash"
echo '{}' >"$plans/plan-dash/plan.json"
ln -s /nix/store/dash "$plans/plan-dash/-system"
touch -d '30 days ago' "$plans/plan-dash"
plan plan-tie-a '20 days ago' obs
plan plan-tie-b '20 days ago' obs

project brokengit "$old"
mkdir -p "$WORKSPACE/brokengit/.git"
plan_in_state=$WORKSPACE/proj/.devenv/state/nested/.devenv/machine-plans
mkdir -p "$plan_in_state/plan-hidden"
ln -s /nix/store/hidden "$plan_in_state/plan-hidden/ci-1-system"
touch -d '60 days ago' "$plan_in_state/plan-hidden"

rc=0
"$here/devenv-roots-sweep.sh" >"$root/second.out" 2>"$root/second.err" || rc=$?
check 'an invalid .git keeps the project' test -L "$WORKSPACE/brokengit/.devenv/gc/shell"
check 'a plan under .devenv/state is never touched' test -d "$plan_in_state/plan-hidden"
check 'an unreadable folder fails the run' test "$rc" -eq 1
check 'a project with an unreadable folder keeps its links' test -L "$WORKSPACE/locked/.devenv/gc/shell"
check 'a symlinked .devenv is not followed' test -L "$root/elsewhere/gc/shell"
check 'a plan with no machine symlink stays' test -d "$plans/plan-fake-new"
check 'a regular file does not replace the only plan of a machine' test -d "$plans/plan-valid-old"
check 'a plan named only -system stays and does not crash the run' test -d "$plans/plan-dash"
check 'plans that tie for newest both stay' test -d "$plans/plan-tie-a" -a -d "$plans/plan-tie-b"

# Scenario 3: shell scripts and evaluation caches of active projects.
export WORKSPACE=$root/workspace3 CACHE_WAIT=1
mkdir -p "$WORKSPACE"
cache() { # cache <project>: a WAL database like devenv's; prints its path
  local db=$WORKSPACE/$1/.devenv/nix-eval-cache.db
  project "$1" '1 day ago'
  sqlite3 "$db" "pragma journal_mode = wal; create table t (id integer primary key, v text);
    with recursive n(i) as (select 1 union all select i + 1 from n where i < 2000)
    insert into t select i, hex(randomblob(40)) from n;" >/dev/null
  echo "$db"
}
corrupt() { # overwrite inner pages, so the database still opens
  dd if=/dev/urandom of="$1" bs=4096 seek=10 count=5 conv=notrunc status=none
}
healthy=$(cache healthy)
broken=$(cache 'broken [1] cache')
corrupt "$broken"
echo leftover >"$broken-wal"
echo leftover >"$broken-shm"
held=$(cache held)
corrupt "$held"
locked=$(cache locked)
sqlite3 "$locked" 'pragma journal_mode = delete' >/dev/null
starting=$(cache starting)
corrupt "$starting"
garbage=$(cache garbage)
echo 'this file is not a database, whatever its name says' >"$garbage"
outside=$(cache outside)
corrupt "$outside"
mv "$WORKSPACE/outside/.devenv" "$root/outside"
ln -s "$root/outside" "$WORKSPACE/outside/.devenv"
outside=$root/outside/nix-eval-cache.db

shells=$WORKSPACE/healthy/.devenv
old_shell=$shells/shell-0123456789abcdef.sh
new_shell=$shells/shell-fedcba9876543210.sh
kept_shells=("$shells/shell-env.sh" "$shells/shell-0123456789abcde.sh" "$shells/shell-0123456789abcdeg.sh"
  "$shells/state/shell-0123456789abcdef.sh" "$root/outside/shell-0123456789abcdef.sh")
touch "$new_shell"
touch -d '2 hours ago' "$old_shell" "${kept_shells[@]}"
ln -s "$old_shell" "$shells/shell-aaaaaaaaaaaaaaaa.sh"
touch -h -d '2 hours ago' "$shells/shell-aaaaaaaaaaaaaaaa.sh"
# shellcheck disable=SC2329 # check runs it
all_exist() {
  local path
  for path in "$@"; do [[ -e $path ]] || return 1; done
}

# One process keeps a corrupt cache open, one holds a write lock on a healthy
# cache, and one holds devenv's init lock. Each says when it is ready and ends
# when the test closes its input.
mkfifo "$root/hold" "$root/ready"
(exec 8<"$held" && echo ready >"$root/ready" && read -r _ <"$root/hold") &
read -r _ <"$root/ready"
exec {lock_in}> >(sqlite3 "$locked" >"$root/ready")
lock_pid=$!
echo "begin exclusive; select 'ready';" >&"$lock_in"
read -r _ <"$root/ready"
exec {init_lock}>"$starting.init.lock"
flock "$init_lock"

before=$(cd "$WORKSPACE" && find . -type f -name '*.db' -exec sha256sum {} + | sort)
rc=0
"$here/devenv-roots-sweep.sh" --dry-run >"$root/dry3.out" 2>"$root/dry3.err" || rc=$?
after=$(cd "$WORKSPACE" && find . -type f -name '*.db' -exec sha256sum {} + | sort)
check 'a dry run fails when a cache could not be checked' test "$rc" -eq 1
check 'a dry run leaves shell scripts and caches' test -e "$old_shell" -a "$before" = "$after"
check 'a dry run names the old shell script' grep -q 'would remove 1 old shell script in healthy' "$root/dry3.out"
check 'a dry run names the corrupt cache' grep -qF 'would remove the corrupt evaluation cache in broken [1] cache' "$root/dry3.out"

rc=0
"$here/devenv-roots-sweep.sh" >"$root/run3.out" 2>"$root/run3.err" || rc=$?
check 'an old shell script goes' test ! -e "$old_shell"
check 'a recent shell script stays' test -e "$new_shell"
check 'files with similar names, in state or behind a symlinked .devenv stay' all_exist "${kept_shells[@]}"
check 'a symlink named like a shell script stays' test -L "$shells/shell-aaaaaaaaaaaaaaaa.sh"
check 'a healthy cache stays' test "$(sqlite3 "$healthy" 'select count(*) from t')" = 2000
check 'a corrupt cache goes with its -wal and -shm' test ! -e "$broken" -a ! -e "$broken-wal" -a ! -e "$broken-shm"
check 'a cache that is no database goes' test ! -e "$garbage"
check 'a corrupt cache that a process has open stays' test -e "$held"
check 'and the report says so' grep -q 'kept the corrupt evaluation cache in held' "$root/run3.out"
check 'a corrupt cache stays while a devenv start holds the init lock' test -e "$starting"
check 'a locked cache stays' test -e "$locked"
check 'and the report says it could not be checked' grep -q 'could not check the evaluation cache in locked' "$root/run3.out"
check 'a corrupt cache behind a symlinked .devenv stays' test -e "$outside"
check 'and the report names the cache of the starting devenv' grep -q 'kept the corrupt evaluation cache in starting' "$root/run3.out"
for reason in held starting locked; do
  rc=0
  WORKSPACE=$WORKSPACE/$reason "$here/devenv-roots-sweep.sh" >"$root/$reason.out" 2>&1 || rc=$?
  check "a cache that had to stay because it is $reason fails the run" test "$rc" -eq 1
done
chmod 000 "$healthy"
rc=0
WORKSPACE=$WORKSPACE/healthy "$here/devenv-roots-sweep.sh" >"$root/unreadable.out" 2>&1 || rc=$?
check 'an unreadable cache stays and fails the run' test -e "$healthy" -a "$rc" -eq 1
chmod 644 "$healthy"
phrase=$(cache 'file is not a database')
chmod 000 "$phrase"
rc=0
WORKSPACE="$WORKSPACE/file is not a database" "$here/devenv-roots-sweep.sh" >"$root/phrase.out" 2>&1 || rc=$?
check 'an unreadable cache in a folder named like an SQLite error stays' test -e "$phrase" -a "$rc" -eq 1
chmod 644 "$phrase"

echo release >"$root/hold"
exec {lock_in}>&- {init_lock}>&-
wait "$lock_pid" || true
wait
rc=0
"$here/devenv-roots-sweep.sh" >"$root/run4.out" 2>"$root/run4.err" || rc=$?
check 'both corrupt caches go once nothing uses them' test ! -e "$held" -a ! -e "$starting"
check 'the cache that was locked stays' test "$(sqlite3 "$locked" 'select count(*) from t')" = 2000
check 'a run that could check everything succeeds' test "$rc" -eq 0

exit "$fail"
