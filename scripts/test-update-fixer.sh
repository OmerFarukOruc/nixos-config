#!/usr/bin/env bash
# Run machines/devbox/update-fixer.sh against stubs of gh, hc, claude-tools and
# wt and a local bare repository standing in for GitHub. The first argument is
# the script to test; it defaults to the one in this checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
script=$(realpath "${1:-machines/devbox/update-fixer.sh}")
briefs=$root/machines/devbox/update-fixer-briefs
top=$(mktemp -d)
trap 'rm -rf -- "$top"' EXIT
# A git hook exports the caller's repository into the fixtures.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
real_git=$(command -v git)
failures=0
cases=0

check() {
  local what=$1
  shift
  if "$@"; then
    echo "ok - $what"
  else
    echo "not ok - $what"
    failures=$((failures + 1))
  fi
}

# new_env NAME: a fresh state folder, a bare origin with a checkout of it, and
# the stubs, with PATH and the variables the script reads pointing at them.
new_env() {
  cases=$((cases + 1))
  echo "# $1"
  T=$top/$cases
  S=$T/stub
  mkdir -p "$T/bin" "$S/agents" "$T/home/Desktop/workspace"
  export HOME=$T/home STATE_DIRECTORY=$T/state XDG_RUNTIME_DIR=$T/run STUB=$S
  export PATH=$T/bin:$PATH
  mkdir -p "$XDG_RUNTIME_DIR"
  git init -q --bare -b main "$T/origin.git"
  git clone -q "$T/origin.git" "$HOME/Desktop/workspace/nixos-config" 2>/dev/null
  checkout=$HOME/Desktop/workspace/nixos-config
  mkdir -p "$checkout"/{agents/skills,ci,docs,home-manager/modules/agent-skills/patches,machines,overlays,.github}
  lock a a >"$checkout/flake.lock"
  cat >"$checkout/flake.nix" <<'EOF'
    nixpkgs.url = "github:o/nixpkgs/v1";
    twin.url = "github:O/nixpkgs/small";
    other = {
      url = "github:o/other/v1";
    };
EOF
  for name in app second; do
    echo old >"$checkout/overlays/$name.patch"
    echo "# ./$name.patch" >"$checkout/overlays/$name.nix"
  done
  echo '# https://example.com/fetched.patch' >"$checkout/overlays/fetched.nix"
  echo old >"$checkout/home-manager/modules/agent-skills/patches/skill.patch"
  printf -- '- before\n- skill: text\n- one, skill, two: text\n- skill-after: text\n' >"$checkout/agents/skills/SOURCES.md"
  printf 'before\napp\napp-after\n' >"$checkout/ci/patches.nix"
  echo old >"$checkout/ci/canary.patch"
  echo true >"$checkout/ci/gate.sh"
  echo on >"$checkout/.github/update.yml"
  printf 'nixpkgs\n# why\n./app.patch\nafter\n' >"$checkout/machines/host.nix"
  echo '# nixpkgs' >"$checkout/ci/checks.nix"
  echo '# unrelated' >"$checkout/machines/unrelated.nix"
  echo 'see overlays/app.patch' >"$checkout/docs/guide.md"
  echo 'see nothing' >"$checkout/docs/other.md"
  cat >"$checkout/.git/hooks/pre-push" <<'EOF'
#!/usr/bin/env bash
echo gate >>"$STUB/gate.log"
cat "$STUB"/agents/* >"$STUB/agents-at-push" 2>/dev/null
left=$(cat "$STUB/main-moves" 2>/dev/null || echo 0)
if ((left > 0)); then
  echo $((left - 1)) >"$STUB/main-moves"
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
  rm -rf "$STUB/mover"
  git clone -q "$STUB/../origin.git" "$STUB/mover" 2>/dev/null
  git -C "$STUB/mover" commit -q --allow-empty -m moved
  git -C "$STUB/mover" push -q origin HEAD:main
fi
if [[ -e $STUB/cut-off ]]; then touch "$STUB/fetch-fails"; fi
[[ ! -e $STUB/gate-fails && ! -e $STUB/cut-off ]]
EOF
  chmod +x "$checkout/.git/hooks/pre-push"
  git -C "$checkout" add .
  git -C "$checkout" commit -q -m init
  git -C "$checkout" push -q origin HEAD:main
  git -C "$checkout" fetch -q origin
  : >"$S/issues"
  : >"$S/starts"
  : >"$S/comments"
  stubs
}

# lock NIXPKGS-REV OTHER-REV [NIXPKGS-OWNER [REF]]: a flake.lock with three
# inputs, whose moved inputs carry REF.
lock() {
  jq -n --arg a "$1" --arg b "$2" --arg owner "${3:-o}" --arg ref "${4:-v1}" '
    def node($owner; $repo; $rev; $ref): {original: {type: "github", owner: $owner, repo: $repo, ref: $ref},
      locked: {type: "github", owner: $owner, repo: $repo, rev: $rev, lastModified: 1}};
    def ref($rev): if $rev == "a" then "v1" else $ref end;
    {nodes: {nixpkgs: node($owner; "nixpkgs"; $a; ref($a)), other: node("o"; "other"; $b; ref($b)),
      twin: node("O"; "nixpkgs"; "t"; "small"),
      app: {original: {type: "tarball", url: "https://example.com/app.tar.gz"},
        locked: {type: "tarball", narHash: "a", url: "https://example.com/app/1.1.0-preview.3.tar.gz"}},
      root: {inputs: {nixpkgs: "nixpkgs", other: "other", twin: "twin", app: "app"}}}, root: "root", version: 7}'
}
# lock_with FILTER: the first flake.lock changed by the jq FILTER.
lock_with() { lock a a | jq "$1"; }
app_lock() { lock_with ".nodes.app.locked |= (.narHash = \"b\" | .url = \"$1\")"; }
broken_lock() { echo '{"nodes": '; }

stubs() {
  cat >"$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  'issue list') cat "$STUB/issues" ;;
  'issue view') jq -n --arg b "$(cat "$STUB/issue-$3.md")" '{author: {login: "github-actions"}, body: $b, comments: []}' ;;
  'issue comment')
    [[ ! -e $STUB/gh-fails ]] || exit 1
    while [[ $1 != --body ]]; do shift; done
    printf '=== issue ===\n%s\n' "$2" >>"$STUB/comments" ;;
  'workflow run')
    [[ ! -e $STUB/workflow-fails ]] || exit 1
    echo "$3" >>"$STUB/workflows" ;;
  *) exit 2 ;;
esac
EOF
  cat >"$T/bin/hc" <<'EOF'
#!/usr/bin/env bash
[[ ! -e $STUB/core-down ]] || exit 1
case $1 in
  ls) echo '[]' ;;
  get)
    if [[ -e $STUB/agents/$2 ]]; then
      state=$(<"$STUB/agents/$2")
      case $state in
        finished) jq -n --arg n "$2" '{name: $n, state: "finished"}' ;;
        exited | stuck) jq -n --arg n "$2" '{name: $n, state: "live", pid: 100, foreground: {pid: 100}, status: {state: "idle"}}' ;;
        running) jq -n --arg n "$2" '{name: $n, state: "live", pid: 100, foreground: {pid: 200}, status: {state: "working"}}' ;;
        *) jq -n --arg n "$2" --arg s "$state" '{name: $n, state: "live", pid: 100, foreground: {pid: 200}, status: {state: $s}}' ;;
      esac
    else
      echo '{"error": {"kind": "not_found"}}'
      exit 3
    fi ;;
esac
EOF
  cat >"$T/bin/claude-tools" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  'usage --quiet') ;;
  'usage --order') [[ -e $STUB/no-account ]] || echo account ;;
  'agent start')
    name=$3
    echo "$name" >>"$STUB/starts"
    left=$(cat "$STUB/start-fails" 2>/dev/null || echo 0)
    if ((left > 0)); then
      echo $((left - 1)) >"$STUB/start-fails"
      echo 'start failed' >&2
      exit 1
    fi
    while [[ $1 != --receipt ]]; do shift; done
    jq -n --arg t "task-$name" '{task: $t}' >"$2"
    late=$(cat "$STUB/start-fails-late" 2>/dev/null || echo 0)
    if ((late > 0)); then
      echo $((late - 1)) >"$STUB/start-fails-late"
      echo 'start failed after the receipt' >&2
      exit 1
    fi
    echo running >"$STUB/agents/$name" ;;
  'agent stop')
    [[ ! -e $STUB/stop-fails ]] || exit 1
    force=false
    for arg; do [[ $arg != --force ]] || force=true; done
    name=${*: -1}
    case $(cat "$STUB/agents/$name" 2>/dev/null || echo finished) in
      stuck) exit 1 ;;
      running | blocked) $force || exit 1 ;;
    esac
    echo finished >"$STUB/agents/$name" ;;
  *) exit 2 ;;
esac
EOF
  cat >"$T/bin/wt" <<'EOF'
#!/usr/bin/env bash
co=$2
shift 2
cmd=$1
shift
create=false
branch=
while (($#)); do
  case $1 in
    --create) create=true ;;
    --base | --format) shift ;;
    --*) ;;
    *) branch=$1 ;;
  esac
  shift
done
dir=$STUB/worktrees/${branch//\//_}
case $cmd in
  switch)
    echo "switch create=$create $branch" >>"$STUB/wt.log"
    if [[ ! -d $dir ]]; then
      if $create; then git -C "$co" worktree add -q -b "$branch" "$dir" origin/main; else git -C "$co" worktree add -q "$dir" "$branch"; fi
    fi
    jq -n --arg p "$dir" '{path: $p}' ;;
  remove)
    [[ ! -e $STUB/wt-fails ]] || exit 1
    echo "remove $branch" >>"$STUB/wt.log"
    git -C "$co" worktree remove --force "$dir" ;;
esac
EOF
  cat >"$T/bin/direnv" <<'EOF'
#!/usr/bin/env bash
[[ $1 == exec ]] || exit 2
cd "$2" && exec "${@:3}"
EOF
  cat >"$T/bin/update-fix-check" <<EOF
#!/usr/bin/env bash
exec bash "$root/machines/devbox/update-fix-check.sh" "\$@"
EOF
  cat >"$T/bin/git" <<EOF
#!/usr/bin/env bash
if [[ -e \$STUB/fetch-fails ]]; then for arg; do [[ \$arg != fetch ]] || exit 128; done; fi
if [[ -e \$STUB/show-ref-fails ]]; then for arg; do [[ \$arg != show-ref ]] || exit 128; done; fi
exec $real_git "\$@"
EOF
  chmod +x "$T/bin/"*
}

# issue NUMBER [KIND [PATCH]]: an open issue whose build log applies
# second.patch and fails at PATCH, with a triage section that names another.
issue() {
  local store
  store=/nix/store/$(printf 'a%.0s' {1..32})
  {
    printf '<!-- update-held %s nixpkgs %s -->\nThe input is held back.\n\nLog of app.drv:\n' "${2:-patch}" "aaaaaaaaaaaaaaaa"
    printf 'applying patch %s-%s\n' "$store" second.patch "$store" "${3:-app.patch}"
    printf '1 out of 1 hunk FAILED\n\n## Triage\n\napplying patch %s-canary.patch\n' "$store"
  } >"$S/issue-$1.md"
  echo "$1" >>"$S/issues"
}

run_fixer() {
  rc=0
  bash "$script" "$briefs" >"$T/out.log" 2>&1 || rc=$?
}

run_of() { echo "$STATE_DIRECTORY/runs/$1-aaaaaaaaaaaaaaaa"; }
phase_is() { [[ $(cat "$(run_of "$1")/phase") == "$2" ]]; }
starts_are() { [[ $(wc -l <"$S/starts") == "$1" ]]; }
attempts_are() { [[ $(cat "$(run_of "$1")/attempts") == "$2" ]]; }
final_has() { grep -qF -- "$2" "$(run_of "$1")/final.md"; }
comments_have() { grep -qF -- "$1" "$S/comments"; }
elapse() { echo 0 >"$(run_of "$1")/retry-at"; }
agent_ends() { echo exited >"$S/agents/$(cat "$(run_of "$1")/name")"; }
agent_vanishes() { echo finished >"$S/agents/$(cat "$(run_of "$1")/name")"; }
agent_sticks() { echo stuck >"$S/agents/$(cat "$(run_of "$1")/name")"; }
other_picks() {
  [[ -d $T/other ]] || git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  git -C "$T/other" pull -q origin main
  git -C "$T/other" fetch -q "$(worktree_of "$1")" HEAD
  git -C "$T/other" cherry-pick FETCH_HEAD >/dev/null
  git -C "$T/other" push -q origin HEAD:main
}
agent_state_is() { [[ $(cat "$S/agents/$(cat "$(run_of "$1")/name")") == "$2" ]]; }
worktree_of() { echo "$S/worktrees/fix_update-held-$1-aaaaaaaa"; }
main_sha() { git -C "$checkout" ls-remote origin refs/heads/main | cut -f1; }
agent_commits() {
  echo "fix $1" >"$(worktree_of "$1")/fix.txt"
  git -C "$(worktree_of "$1")" add fix.txt
  git -C "$(worktree_of "$1")" commit -q -m "fix: patch $1"
}
agent_amends() {
  echo more >>"$(worktree_of "$1")/fix.txt"
  git -C "$(worktree_of "$1")" commit -q -a --amend --no-edit
}
agent_pushes() { git -C "$(worktree_of "$1")" push -q origin HEAD:main; }
agent_rebases() {
  git -C "$(worktree_of "$1")" fetch -q origin
  git -C "$(worktree_of "$1")" rebase -q origin/main
}
other_pushes() {
  [[ -d $T/other ]] || git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  git -C "$T/other" pull -q origin main
  echo other >"$T/other/other-$RANDOM.txt"
  git -C "$T/other" add .
  git -C "$T/other" commit -q -m other
  git -C "$T/other" push -q origin HEAD:main
}
report() {
  printf '%s\nreason\n' "$2" >"$(run_of "$1")/report.md"
  echo idle >"$S/agents/$(cat "$(run_of "$1")/name")"
}

new_env "a failed start is retried within the bound, after a backoff"
issue 101
echo 99 >"$S/start-fails"
run_fixer
check "first attempt is made" starts_are 1
run_fixer
check "no attempt during the backoff" starts_are 1
elapse 101
run_fixer
check "second attempt after the backoff" starts_are 2
check "run still waits to start" phase_is 101 starting
elapse 101
run_fixer
check "third attempt is the last" starts_are 3
check "run ends" phase_is 101 'done'
check "end is reported" final_has 101 "could not start on devbox after 3 attempts"
run_fixer
run_fixer
check "nothing starts again" starts_are 3

new_env "a start that failed once succeeds on the retry"
issue 102
echo 1 >"$S/start-fails"
run_fixer
elapse 102
run_fixer
check "agent runs on the second attempt" starts_are 2
check "run is started" phase_is 102 started

new_env "an agent that ends without a report is retried within the bound, then final"
issue 103
run_fixer
check "first agent started" starts_are 1
agent_ends 103
run_fixer
check "run waits to retry" phase_is 103 starting
check "the exited agent's terminal is closed" test "$(cat "$S/agents/update-fix-103-aaaaaaaa")" = finished
check "retry is announced" comments_have "attempt 2 of 3"
check "first launch receipt is archived" test -e "$(run_of 103)/attempt-1/receipt.json"
run_fixer
check "no agent during the backoff" starts_are 1
elapse 103
run_fixer
check "second agent started" starts_are 2
check "second agent has its own name" grep -qx 'update-fix-103-aaaaaaaa-r2' "$S/starts"
check "second agent works on the same branch" grep -qx 'switch create=false fix/update-held-103-aaaaaaaa' "$S/wt.log"
agent_ends 103
run_fixer
elapse 103
run_fixer
check "third agent started" starts_are 3
agent_ends 103
run_fixer
check "run ends after the last attempt" phase_is 103 'done'
check "end is reported" final_has 103 "ended without a report"
run_fixer
run_fixer
check "no fourth agent" starts_are 3

new_env "an agent that ended at the deadline is not retried"
issue 104
run_fixer
touch -d '3 hours ago' "$(run_of 104)/started"
run_fixer
check "run ends" phase_is 104 'done'
check "the miss is reported" final_has 104 "wrote no report within 120 minutes"
check "the agent was stopped" test "$(cat "$S/agents/update-fix-104-aaaaaaaa")" = finished
run_fixer
check "no second agent" starts_are 1

for result in 'RESULT: refused' 'RESULT: nothing to fix' 'RESULT: failed'; do
  new_env "$result is not retried"
  issue 105
  run_fixer
  report 105 "$result"
  run_fixer
  check "run ends" phase_is 105 'done'
  check "result is posted" comments_have "$result"
  run_fixer
  run_fixer
  check "no second agent" starts_are 1
  check "one attempt" attempts_are 105 1
done

new_env "a push made just before the agent vanished is not repeated"
issue 106
run_fixer
agent_commits 106
agent_pushes 106
pushed=$(main_sha)
agent_ends 106
run_fixer
check "run ends" phase_is 106 'done'
check "the push is reported" final_has 106 "RESULT: pushed $pushed"
run_fixer
run_fixer
check "no second agent" starts_are 1

new_env "the push is still found after main moved on"
issue 107
run_fixer
agent_commits 107
agent_pushes 107
pushed=$(git -C "$(worktree_of 107)" rev-parse HEAD)
other_pushes
agent_ends 107
run_fixer
check "run ends" phase_is 107 'done'
check "the push is reported" final_has 107 "RESULT: pushed $pushed"
check "no second agent" starts_are 1

new_env "a commit that was not pushed is kept for the retry"
issue 108
run_fixer
agent_commits 108
agent_ends 108
run_fixer
check "run waits to retry" phase_is 108 starting
elapse 108
run_fixer
check "second agent started" starts_are 2
check "the commit is still on the branch" test "$(git -C "$checkout" rev-list --count origin/main..fix/update-held-108-aaaaaaaa)" = 1

new_env "a branch rebased without a commit of its own is not a push"
issue 109
run_fixer
other_pushes
git -C "$(worktree_of 109)" fetch -q origin
git -C "$(worktree_of 109)" rebase -q origin/main
agent_ends 109
run_fixer
check "run waits to retry" phase_is 109 starting
check "no push is reported" test ! -e "$(run_of 109)/final.md"

new_env "an agent that wrote no report at the deadline is stopped by force, also when blocked"
issue 111
run_fixer
echo blocked >"$S/agents/update-fix-111-aaaaaaaa"
touch -d '3 hours ago' "$(run_of 111)/started"
run_fixer
check "run ends" phase_is 111 'done'
check "the miss is reported" final_has 111 "wrote no report within 120 minutes"
check "the agent was stopped" agent_state_is 111 finished
run_fixer
check "no second agent" starts_are 1

new_env "an agent that vanished after the deadline is not retried"
issue 112
run_fixer
agent_vanishes 112
touch -d '3 hours ago' "$(run_of 112)/started"
run_fixer
check "run ends" phase_is 112 'done'
check "the miss is reported" final_has 112 "wrote no report within 120 minutes"
check "no second agent" starts_are 1

new_env "a launch that fails after its receipt is retried once the terminal is gone"
issue 113
echo 1 >"$S/start-fails-late"
run_fixer
check "the launch is treated as unconfirmed" phase_is 113 started
check "no second brief is sent" starts_are 1
run_fixer
check "run waits to retry" phase_is 113 starting
run_fixer
check "no agent during the backoff" starts_are 1
elapse 113
run_fixer
check "second agent started" starts_are 2

new_env "a push then a rebase onto a newer main is still a push"
issue 114
run_fixer
other_pushes
agent_commits 114
agent_rebases 114
agent_pushes 114
pushed=$(main_sha)
other_pushes
agent_amends 114
agent_ends 114
run_fixer
check "run ends" phase_is 114 'done'
check "the push is reported" final_has 114 "RESULT: pushed"
check "no second agent" starts_are 1
check "the terminal is closed" agent_state_is 114 finished

new_env "a commit reset back to main is not a push"
issue 115
run_fixer
agent_commits 115
git -C "$(worktree_of 115)" fetch -q origin
git -C "$(worktree_of 115)" reset -q --hard origin/main
agent_ends 115
run_fixer
check "run waits to retry" phase_is 115 starting
check "no push is reported" test ! -e "$(run_of 115)/final.md"

new_env "a same-patch commit on main counts as a push"
issue 121
run_fixer
other_pushes
agent_commits 121
other_picks 121
agent_ends 121
run_fixer
check "run ends" phase_is 121 'done'
check "the push is reported with the commit main holds" final_has 121 "RESULT: pushed $(main_sha)"
check "no second agent" starts_are 1

new_env "a commit whose patch main holds, then a rebase that dropped it, is retried"
issue 122
run_fixer
other_pushes
agent_commits 122
other_picks 122
agent_rebases 122
agent_ends 122
run_fixer
check "run waits to retry" phase_is 122 starting
check "no push is reported" test ! -e "$(run_of 122)/final.md"

new_env "a branch lookup that fails holds the run"
issue 123
run_fixer
agent_ends 123
touch "$S/show-ref-fails"
run_fixer
check "the timer run fails" test "$rc" != 0
check "the run waits" phase_is 123 started
check "no retry" attempts_are 123 1

new_env "an exited terminal that cannot be closed fails the timer run and holds the slot"
issue 124
issue 125
run_fixer
agent_sticks 124
run_fixer
check "the timer run fails" test "$rc" != 0
check "the run waits" phase_is 124 started
check "no second agent" starts_are 1
touch -d '3 hours ago' "$(run_of 124)/started"
run_fixer
check "the forced stop failure fails the timer run" test "$rc" != 0
check "the run stays in finishing" phase_is 124 finishing
check "no second agent after the deadline" starts_are 1

new_env "a run that cannot tell whether the agent pushed holds and fails the timer run"
issue 116
run_fixer
agent_ends 116
mv "$T/origin.git" "$T/origin.off"
run_fixer
check "the timer run fails" test "$rc" != 0
check "the run waits" phase_is 116 started
check "no retry yet" attempts_are 116 1
mv "$T/origin.off" "$T/origin.git"
run_fixer
check "the run retries once git answers" phase_is 116 starting

new_env "a failed retry comment is counted and the retry completes later"
issue 117
run_fixer
agent_ends 117
touch "$S/gh-fails"
run_fixer
check "the timer run fails" test "$rc" != 0
check "the run waits" phase_is 117 started
rm "$S/gh-fails"
run_fixer
check "the retry is set up" phase_is 117 starting
check "the retry is announced once" test "$(grep -c 'attempt 2 of 3' "$S/comments")" = 1
check "it used one attempt" attempts_are 117 1

new_env "a report written while the agent still works waits for it to settle"
issue 118
issue 119
run_fixer
printf 'RESULT: refused\nreason\n' >"$(run_of 118)/report.md"
run_fixer
check "run waits in finishing" phase_is 118 finishing
check "the next issue does not start" starts_are 1
echo idle >"$S/agents/update-fix-118-aaaaaaaa"
run_fixer
check "run ends once the agent settles" phase_is 118 'done'
check "the next issue starts" starts_are 2

new_env "waits for an account count as attempts and then end the run"
issue 110
echo x >"$S/no-account"
run_fixer
check "no agent starts" starts_are 0
touch -d '25 hours ago' "$(run_of 110)/issue"
run_fixer
check "the first wait ran out without ending the run" phase_is 110 starting
check "the wait is a counted attempt" attempts_are 110 1
echo 0 >"$(run_of 110)/wait-since"
elapse 110
run_fixer
check "the second wait ran out" attempts_are 110 2
echo 0 >"$(run_of 110)/wait-since"
elapse 110
run_fixer
check "the third wait ends the run" phase_is 110 'done'
check "the end is reported" final_has 110 "no Claude account had room"
check "no agent started" starts_are 0

new_env "an account that returns after a wait ran out starts the agent after a backoff"
issue 120
echo x >"$S/no-account"
run_fixer
touch -d '25 hours ago' "$(run_of 120)/issue"
run_fixer
rm "$S/no-account"
run_fixer
check "no agent during the backoff" starts_are 0
elapse 120
run_fixer
check "the agent starts after the backoff" starts_are 1

new_env "a run whose agent is gone does not block the next issue while its cleanup fails"
issue 201
run_fixer
check "first issue started" starts_are 1
report 201 'RESULT: refused'
touch "$S/gh-fails"
issue 202
run_fixer
check "cleanup waits in finishing" phase_is 201 finishing
check "the failure is visible to the timer" test "$rc" != 0
check "second issue started" starts_are 2
check "second run exists" test -d "$STATE_DIRECTORY/runs/202-aaaaaaaaaaaaaaaa"
rm "$S/gh-fails"
run_fixer
check "cleanup finishes at the next run" phase_is 201 'done'
check "the result is posted once" test "$(grep -c 'RESULT: refused' "$S/comments")" = 1

new_env "a stopped agent needs no answer from Core to finish cleanup"
issue 301
run_fixer
report 301 'RESULT: refused'
touch "$S/gh-fails"
run_fixer
check "cleanup waits in finishing" phase_is 301 finishing
rm "$S/gh-fails"
touch "$S/core-down"
issue 302
run_fixer
check "cleanup finished" phase_is 301 'done'
check "next issue started" starts_are 2

for fault in stop-fails core-down; do
  new_env "an unconfirmed stop ($fault) blocks new agent starts"
  issue 401
  run_fixer
  report 401 'RESULT: refused'
  touch "$S/$fault"
  issue 402
  run_fixer
  run_fixer
  check "run stays in finishing" phase_is 401 finishing
  check "no second agent" starts_are 1
  rm "$S/$fault"
  run_fixer
  check "run ends once the stop is confirmed" phase_is 401 'done'
  check "next issue starts after that" starts_are 2
done

# fix_with NUMBER FILE...: the agent moves nixpkgs, adds a line to each FILE,
# deletes it when written as -FILE, takes out what names the app or skill patch
# when written as =FILE, the line after it too when written as ~FILE, and more
# than the name, or other text for it, when written as ^FILE, commits and reports that its commit is ready.
fix_with() {
  local number=$1 dir file
  shift
  dir=$(worktree_of "$number")
  [[ -e $S/lock ]] || lock b a >"$S/lock"
  cp "$S/lock" "$dir/flake.lock"
  for file; do
    case $file in
      -*) rm "$dir/${file#-}" ;;
      [=~]*)
        sed -i -e '/^# why$/d' -e 's/ skill,//' -e '/^- skill: text$/d' -e '/^app$/d' -e '/^\.\/app\.patch$/d' "$dir/${file:1}"
        [[ $file == =* ]] || sed -i '/after\(: text\)*$/d' "$dir/${file:1}"
        ;;
      ^*) sed -i -e '/^- .*\<skill\>[:,]/d' -e 's/^app$/other/' -e 's/^\.\/app\.patch$/other/' "$dir/${file:1}" ;;
      *) echo new >>"$dir/$file" ;;
    esac
  done
  git -C "$dir" add .
  git -C "$dir" commit -q -m "fix: $number"
  report "$number" 'RESULT: ready'
}
main_has() { [[ $(git -C "$checkout" log --format=%s "$(main_sha)" | grep -cx "fix: $1") == "$2" ]]; }
fetch_main() { git -C "$checkout" fetch -q origin; }

for case in "patch app.patch overlays/app.patch" "patch canary.patch ci/canary.patch" \
  "patch app.patch -overlays/app.patch -overlays/app.nix =ci/patches.nix =machines/host.nix docs/guide.md" \
  "patch skill.patch -home-manager/modules/agent-skills/patches/skill.patch =agents/skills/SOURCES.md" \
  "patch fetched.patch -overlays/fetched.nix" "eval - machines/host.nix"; do
  read -r kind patch files <<<"$case"
  new_env "the script pushes a $kind fix of $files"
  issue 501 "$kind" "$patch"
  run_fixer
  check "the brief holds no placeholder" test -z "$(grep -oE '@[A-Z_]+@' "$(run_of 501)/brief.md")"
  mkdir -p "$HOME/.claude/projects/$(worktree_of 501 | tr -c 'a-zA-Z0-9\n' -)/session/subagents"
  for part in session.jsonl session/subagents/agent-1.jsonl; do
    for output in 1 5; do
      jq -cn --arg id "$part" --argjson n "$output" '{type: "assistant", message: {id: $id, model: "m", usage: {input_tokens: 2, output_tokens: $n}}}'
    done >"$HOME/.claude/projects/$(worktree_of 501 | tr -c 'a-zA-Z0-9\n' -)/$part"
  done
  read -ra list <<<"$files"
  fix_with 501 "${list[@]}"
  run_fixer
  fetch_main
  check "the commit is on main" main_has 501 1
  check "the pre-push gate ran" test "$(wc -l <"$S/gate.log")" = 2
  check "the push is reported" comments_have "RESULT: pushed $(main_sha)"
  check "the agent was stopped before the push" test "$(cat "$S/agents-at-push")" = finished
  check "the workflow started once" test "$(cat "$S/workflows")" = update.yml
  check "the run ends" phase_is 501 'done'
  check "tokens count each message once, subagents included" jq -e '.models == [{model: "m", requests: 2, input: 4, cache_write: 0, cache_read: 0, output: 10}]' "$(run_of 501)/usage.json"
done

for case in "patch ci/gate.sh" "patch .github/update.yml" "patch machines/unrelated.nix" "patch docs/other.md" "patch new.patch.sh" \
  "patch overlays/new.patch" "patch flake.nix" "patch overlays/second.patch" "patch overlays/second.nix" "patch overlays/app.nix" \
  "patch ci/patches.nix" "patch ci/canary.patch" "patch agents/skills/SOURCES.md" "patch machines/host.nix" "patch docs/guide.md" "eval ci/checks.nix" "eval overlays/app.patch" "eval machines/unrelated.nix" "eval docs/guide.md"; do
  read -r kind file <<<"$case"
  new_env "a $kind fix that changes $file is not pushed"
  issue 502 "$kind"
  run_fixer
  before=$(main_sha)
  [[ $kind == eval ]] || echo new >>"$(worktree_of 502)/overlays/app.patch"
  fix_with 502 "$file"
  run_fixer
  check "main is unchanged" test "$(main_sha)" = "$before"
  check "no hook ran" test "$(wc -l <"$S/gate.log")" = 1
  check "the file is named" comments_have "$file:"
  check "the run is refused" final_has 502 "RESULT: refused"
  check "the branch stays" git -C "$checkout" show-ref --quiet --verify refs/heads/fix/update-held-502-aaaaaaaa
  check "no workflow starts" test ! -e "$S/workflows"
done

for case in "app.patch - ^ci/patches.nix -overlays/app.patch -overlays/app.nix" "app.patch - ^machines/host.nix -overlays/app.patch -overlays/app.nix" \
  "skill.patch - ^agents/skills/SOURCES.md -home-manager/modules/agent-skills/patches/skill.patch" \
  "app.patch machines/host.nix -overlays/app.patch -overlays/app.nix" "app.patch ci/patches.nix -overlays/app.patch -overlays/app.nix" \
  "skill.patch ci/patches.nix -home-manager/modules/agent-skills/patches/skill.patch" \
  "skill.patch - ~agents/skills/SOURCES.md -home-manager/modules/agent-skills/patches/skill.patch" \
  "app.patch - ~ci/patches.nix -overlays/app.patch -overlays/app.nix" "app.patch - ~machines/host.nix -overlays/app.patch -overlays/app.nix" \
  "skill.patch agents/skills/SOURCES.md -home-manager/modules/agent-skills/patches/skill.patch" "unknown.patch ci/patches.nix"; do
  read -r patch file rest <<<"$case"
  new_env "a removal of $patch gives no leave for more in $file $rest"
  issue 517 patch "$patch"
  run_fixer
  read -ra list <<<"$rest"
  if [[ $file == - ]]; then file=${list[0]:1}; else list+=("$file"); fi
  fix_with 517 "${list[@]}"
  run_fixer
  fetch_main
  check "main lacks the commit" main_has 517 0
  check "only that file is named" test "$(grep -c 'this run may not change it' "$(run_of 517)/final.md")" = 1
  check "the file is named" final_has 517 "$file: this run"
done

for case in "two inputs move|lock b b|must move one input" "the source of the input changes|lock b a evil|the source of nixpkgs changed" \
  "no input moves|lock a a|does not move the input" "only the lock's metadata changes|lock_with .nodes.nixpkgs.locked.lastModified=2|stays at its revision" \
  "the lock file is broken|broken_lock|no valid lock file" "a lock node is broken|lock_with .nodes.nixpkgs.locked=[]|no valid lock file" \
  "the lock's inputs are broken|lock_with .nodes.other.inputs=3|no valid lock file" "the input changes to a branch|lock b a o main|the ref of nixpkgs" \
  "the input goes back a release|lock b a o v0|the ref of nixpkgs" "the input is pinned|lock b a o 81edfa7f7f0d74997ab730598fa32805b20e4040|the ref of nixpkgs" \
  "a resolved url leaves its site|app_lock https://evil.example/app/1.1.0-preview.4.tar.gz|the source of app changed" \
  "a resolved url leaves its path|app_lock https://example.com/other/1.1.0-preview.4.tar.gz|the source of app changed"; do
  IFS='|' read -r what make reason <<<"$case"
  new_env "a fix is not pushed when $what"
  issue 503
  issue 518
  run_fixer
  before=$(main_sha)
  $make >"$S/lock"
  fix_with 503 overlays/app.patch
  run_fixer
  check "main is unchanged" test "$(main_sha)" = "$before"
  check "the reason is given" comments_have "$reason"
  check "the run ends" phase_is 503 'done'
  check "the next issue starts" starts_are 2
done

new_env "an input whose resolved url holds the release may move"
issue 519
run_fixer
app_lock https://example.com/app/1.1.0-preview.4.tar.gz >"$S/lock"
fix_with 519 overlays/app.patch
run_fixer
fetch_main
check "the commit is on main" main_has 519 1

new_env "an eval fix that moves another input is not pushed"
issue 504 eval
run_fixer
lock a b >"$S/lock"
fix_with 504 machines/host.nix
run_fixer
check "the reason is given" comments_have "moves other instead of nixpkgs"

# url_fix NUMBER SED LOCK...: an eval fix that also edits flake.nix with SED.
url_fix() {
  local number=$1
  issue "$number" eval
  run_fixer
  sed -i "$2" "$(worktree_of "$number")/flake.nix"
  lock "${@:3}" >"$S/lock"
  fix_with "$number" machines/host.nix
  run_fixer
  fetch_main
}
new_env "the url of the moved input may change"
url_fix 505 's|o/nixpkgs/v1|o/nixpkgs/v2|' b a o v2
check "the commit is on main" main_has 505 1

for case in "of another input|s|o/other/v1|o/other/v2|" "of an input from the same repository|s|O/nixpkgs/small|O/nixpkgs/v2|" \
  "to a ref the lock does not hold|s|o/nixpkgs/v1|o/nixpkgs/v3|" "to the same ref in capitals|s|o/nixpkgs/v1|o/nixpkgs/V2|" "to another repository|s|o/nixpkgs/v1|evil/nixpkgs/v2|"; do
  new_env "no url may change ${case%%|*}"
  url_fix 506 "${case#*|}" b a o v2
  check "the commit is refused" main_has 506 0
  check "the reason is given" comments_have "flake.nix: only the url"
done

new_env "a worktree with uncommitted changes is not pushed and stays"
issue 507
run_fixer
fix_with 507 overlays/app.patch
echo more >>"$(worktree_of 507)/overlays/app.patch"
run_fixer
check "the reason is given" comments_have "changes that are not committed"
check "the worktree stays" test -d "$(worktree_of 507)"

new_env "two commits are not pushed"
issue 508
run_fixer
agent_commits 508
fix_with 508 overlays/app.patch
run_fixer
check "the reason is given" comments_have "2 commits instead of one"

new_env "a commit that conflicts with main is not pushed"
issue 509
run_fixer
fix_with 509 overlays/app.patch
git clone -q "$T/origin.git" "$T/other"
echo theirs >"$T/other/overlays/app.patch"
git -C "$T/other" commit -q -a -m theirs
git -C "$T/other" push -q origin HEAD:main
run_fixer
check "the reason is given" comments_have "conflicts with main"

for moves in 1 3; do
  new_env "a main that moves during $moves pushes"
  issue 510
  run_fixer
  fix_with 510 overlays/app.patch
  echo "$moves" >"$S/main-moves"
  run_fixer
  fetch_main
  check "3 pushes at most" test "$(wc -l <"$S/gate.log")" = $((moves == 1 ? 3 : 4))
  check "the commit is on main only when a push won" main_has 510 $((moves == 1 ? 1 : 0))
  check "the run ends" phase_is 510 'done'
done

new_env "the limit of pushes holds across timer runs that are cut off"
issue 520
run_fixer
fix_with 520 overlays/app.patch
touch "$S/cut-off"
for push in 1 2 3; do
  rm -f "$S/fetch-fails"
  run_fixer
  check "timer run $push fails after its push" test "$rc $(wc -l <"$S/gate.log")" = "1 $((push + 1))"
  check "the run waits" phase_is 520 landing
done
rm "$S/fetch-fails" "$S/cut-off"
run_fixer
check "no fourth push" test "$(wc -l <"$S/gate.log")" = 4
check "the failure is reported" final_has 520 "RESULT: failed"
check "the run ends" phase_is 520 'done'

new_env "a push that was cut off once is tried again"
issue 521
run_fixer
fix_with 521 overlays/app.patch
touch "$S/cut-off"
run_fixer
rm "$S/fetch-fails" "$S/cut-off"
run_fixer
fetch_main
check "the commit is on main" main_has 521 1

new_env "an earlier version of the commit on main is not taken for the ready one"
issue 515
run_fixer
fix_with 515 overlays/app.patch
other_picks 515
echo reviewed >>"$(worktree_of 515)/overlays/app.patch"
git -C "$(worktree_of 515)" commit -q -a --amend --no-edit
run_fixer
check "the run does not claim a push" final_has 515 "RESULT: failed (the commit conflicts with main)"
check "no workflow starts" test ! -e "$S/workflows"

new_env "a commit that main already holds is not pushed again"
issue 516
run_fixer
fix_with 516 overlays/app.patch
other_pushes
other_picks 516
run_fixer
fetch_main
check "the commit is on main once" main_has 516 1
check "the run says so" final_has 516 "RESULT: nothing to fix"

new_env "a failing gate ends the run without a push"
issue 511
run_fixer
fix_with 511 overlays/app.patch
touch "$S/gate-fails"
run_fixer
fetch_main
check "main lacks the commit" main_has 511 0
check "the log is named, not posted" comments_have "push.log"
check "the run ends" phase_is 511 'done'

new_env "a run cut off after its push does not push again"
issue 512
run_fixer
fix_with 512 overlays/app.patch
git -C "$(worktree_of 512)" rev-parse HEAD >"$(run_of 512)/candidate"
agent_pushes 512
pushed=$(main_sha)
other_pushes
run_fixer
fetch_main
check "the commit is on main once" main_has 512 1
check "no second push" test "$(wc -l <"$S/gate.log")" = 2
check "the workflow started" test "$(cat "$S/workflows")" = update.yml
check "the push is reported" final_has 512 "RESULT: pushed $pushed"
check "the run ends" phase_is 512 'done'

new_env "a workflow that does not start holds back no other issue"
issue 512
issue 513
run_fixer
fix_with 512 overlays/app.patch
touch "$S/workflow-fails"
run_fixer
check "the timer run fails" test "$rc" != 0
check "the push is reported" comments_have "RESULT: pushed $(main_sha)"
check "the run waits in finishing" phase_is 512 finishing
check "the next issue starts" starts_are 2
rm "$S/workflow-fails"
run_fixer
check "the workflow starts later" test "$(cat "$S/workflows")" = update.yml
check "the run ends" phase_is 512 'done'

new_env "an agent that still works is not pushed"
issue 514
run_fixer
fix_with 514 overlays/app.patch
echo running >"$S/agents/update-fix-514-aaaaaaaa"
run_fixer
fetch_main
check "main lacks the commit" main_has 514 0
check "the run waits" phase_is 514 landing
echo idle >"$S/agents/update-fix-514-aaaaaaaa"
run_fixer
fetch_main
check "the commit lands once the agent is idle" main_has 514 1

echo "$cases cases, $failures failures"
((failures == 0))
