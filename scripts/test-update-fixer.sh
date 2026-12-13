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
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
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
  echo '{"nodes":{"root":{"inputs":{"nixpkgs":"nixpkgs"}}},"root":"root","version":7}' >"$checkout/flake.lock"
  git -C "$checkout" add flake.lock
  git -C "$checkout" commit -q -m init
  git -C "$checkout" push -q origin HEAD:main
  git -C "$checkout" fetch -q origin
  : >"$S/issues"
  : >"$S/starts"
  : >"$S/comments"
  stubs
}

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
      if [[ $state == finished ]]; then
        jq -n --arg n "$2" '{name: $n, state: "finished"}'
      else
        jq -n --arg n "$2" --arg s "$state" '{name: $n, state: "live", status: {state: $s}}'
      fi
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
    echo running >"$STUB/agents/$name" ;;
  'agent stop')
    [[ ! -e $STUB/stop-fails ]] || exit 1
    echo finished >"$STUB/agents/${*: -1}" ;;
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
  chmod +x "$T/bin/"*
}

issue() {
  printf '<!-- update-held patch nixpkgs %s -->\nThe patch no longer applies.\n' "aaaaaaaaaaaaaaaa" >"$S/issue-$1.md"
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
agent_ends() { echo finished >"$S/agents/$(cat "$(run_of "$1")/name")"; }
worktree_of() { echo "$S/worktrees/fix_update-held-$1-aaaaaaaa"; }
main_sha() { git -C "$checkout" ls-remote origin refs/heads/main | cut -f1; }
agent_commits() {
  echo "fix $1" >"$(worktree_of "$1")/fix.txt"
  git -C "$(worktree_of "$1")" add fix.txt
  git -C "$(worktree_of "$1")" commit -q -m "fix: patch $1"
}
agent_pushes() { git -C "$(worktree_of "$1")" push -q origin HEAD:main; }
other_pushes() {
  git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  echo other >"$T/other/other.txt"
  git -C "$T/other" add other.txt
  git -C "$T/other" commit -q -m other
  git -C "$T/other" push -q origin HEAD:main
}
report() {
  printf '%s\nreason\n' "$2" >"$(run_of "$1")/report.md"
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
run_fixer
check "the second wait ran out" attempts_are 110 2
echo 0 >"$(run_of 110)/wait-since"
run_fixer
check "the third wait ends the run" phase_is 110 'done'
check "the end is reported" final_has 110 "no Claude account had room"
check "no agent started" starts_are 0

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

echo "$cases cases, $failures failures"
((failures == 0))
