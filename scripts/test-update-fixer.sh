#!/usr/bin/env bash
# Run machines/devbox/update-fixer.sh against stubs of gh, sudo, systemctl,
# claude-tools, claude and wt and a local bare repository standing in for
# GitHub. The first argument is the script to test; it defaults to the one in
# this checkout. The agent's home folder is closed except inside the sudo stub
# and the agent's own steps, so the script fails when it opens a file of the
# agent as its own user. The systemctl stub runs the real scripts of the agent's
# units: update-fixer-agent.sh, update-fixer-bundle.sh and update-fixer-gate.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
script=$(realpath "${1:-machines/devbox/update-fixer.sh}")
briefs=$root/machines/devbox/update-fixer-briefs
units=$root/machines/devbox
top=$(mktemp -d)
trap 'chmod -R u+rwx "$top"; rm -rf -- "$top"' EXIT
# A git hook exports the caller's repository into the fixtures.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
real_git=$(command -v git)
real_sort=$(command -v sort)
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
  export HOME=$T/home STATE_DIRECTORY=$T/state STUB=$S UNITS=$units UPGRADE_RUN=$T/run AGENTS_PRIVATE_VALUES=$T/private-values
  export AGENT_HOME=$T/agent CLAUDE_FILES=$T/claude-files REPOSITORY=$T/origin.git
  tokens=$AGENT_HOME/.config/claude-tokens
  export PATH=$T/bin:$PATH
  mkdir -p "$UPGRADE_RUN" "$tokens" "$AGENT_HOME"/{run-tokens,gates} "$CLAUDE_FILES"
  : >"$UPGRADE_RUN/nixos-upgrade-start.lock"
  echo private-value >"$AGENTS_PRIVATE_VALUES"
  echo token >"$tokens/account"
  echo settings >"$CLAUDE_FILES/settings.json"
  chmod 000 "$AGENT_HOME"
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
  cat >"$checkout/ci/gate.sh" <<'EOF'
#!/usr/bin/env bash
echo "${AS_AGENT:-script} $(git rev-parse HEAD)" >>"$STUB/checks.log"
if [[ -e $STUB/main-moves-in-checks ]]; then
  rm -rf "$STUB/main-moves-in-checks" "$STUB/mover"
  git clone -q "$STUB/../origin.git" "$STUB/mover"
  git -C "$STUB/mover" commit -q --allow-empty -m moved
  git -C "$STUB/mover" push -q origin HEAD:main
fi
case $(cat "$STUB/gate-log" 2>/dev/null) in
  fifo) rm "$HOME/gate.log" && mkfifo "$HOME/gate.log" ;;
  link) echo hidden >"$STUB/hidden" && ln -sf "$STUB/hidden" "$HOME/gate.log" ;;
  long) head -c 200000 /dev/zero | tr '\0' x ;;
esac
[[ ! -e $STUB/checks-fail ]]
EOF
  chmod +x "$checkout/ci/gate.sh"
  echo on >"$checkout/.github/update.yml"
  printf 'nixpkgs\n# why\n./app.patch\nafter\n' >"$checkout/machines/host.nix"
  echo '# nixpkgs' | tee "$checkout/ci/checks.nix" >"$checkout/tooling.nix"
  echo '# unrelated' >"$checkout/machines/unrelated.nix"
  echo 'see overlays/app.patch' >"$checkout/docs/guide.md"
  echo 'see nothing' >"$checkout/docs/other.md"
  cat >"$checkout/.git/hooks/pre-push" <<'EOF'
#!/usr/bin/env bash
echo gate >>"$STUB/gate.log"
git rev-parse HEAD >"$STUB/hook-head"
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

# lock NIXPKGS-REV OTHER-REV [NIXPKGS-OWNER [REF]]: a flake.lock with four
# inputs, whose moved inputs carry REF. nixpkgs has inputs of its own in the
# shapes that flake.lock holds: a release, a Git ref, a registry name and a follow.
lock() {
  jq -n --arg a "$1" --arg b "$2" --arg owner "${3:-o}" --arg ref "${4:-v1}" '
    def at($rev): {rev: ($rev * 40), narHash: "sha256-\($rev * 40)", lastModified: 1};
    def node($owner; $repo; $rev; $ref): {original: {type: "github", owner: $owner, repo: $repo, ref: $ref},
      locked: ({type: "github", owner: $owner, repo: $repo} + at($rev))};
    def ref($rev): if $rev == "a" then "v1" else $ref end;
    {nodes: {nixpkgs: (node($owner; "nixpkgs"; $a; ref($a)) + {inputs: {lib: "lib", compat: "compat", flat: "flat", same: ["other"]}}),
      lib: node("o"; "lib"; "d"; "main"),
      compat: {flake: false, original: {type: "tarball", url: "https://git.example/compat/archive/main.tar.gz"},
        locked: ({type: "git", ref: "refs/heads/main", revCount: 9, url: "https://git.example/compat.git"} + at("c"))},
      flat: {original: {type: "indirect", id: "nixpkgs"}, locked: ({type: "tarball", url: "https://releases.nixos.org/nixpkgs/nixpkgs-26.11pre1092129.319e4cebef10/nixexprs.tar.zst"} + at("f"))},
      other: node("o"; "other"; $b; ref($b)),
      twin: node("O"; "nixpkgs"; "e"; "small"),
      pinned: (node("o"; "pinned"; "e"; "v1") | .original |= (del(.ref) | .rev = "e" * 40)),
      app: {original: {type: "tarball", url: "https://example.com/app.tar.gz"},
        locked: {type: "tarball", narHash: "a", url: "https://example.com/app/1.1.0-preview.3.tar.gz"}},
      root: {inputs: {nixpkgs: "nixpkgs", other: "other", twin: "twin", pinned: "pinned", app: "app"}}}, root: "root", version: 7}'
}
# lock_with FILTER: the first flake.lock changed by the jq FILTER.
lock_with() { lock a a | jq "$1"; }
app_lock() { lock_with ".nodes.app.locked |= (.narHash = \"sha256-$1\" | .url = \"$1\")"; }
# moves NODE DIGIT: a jq filter that moves NODE to the revision of DIGITs.
moves() { printf '.nodes["%s"].locked |= (.rev = "%s" * 40 | .narHash = "sha256-" + .rev)' "$1" "$2"; }
# below FILTER: nixpkgs moves, and FILTER changes what is below it.
below() { lock_with "$(moves nixpkgs b) | $1"; }
# many_references: a small lock file whose inputs unfold to 2^40 paths.
many_references() {
  below '.nodes += ([range(40)] | map({key: "n\(.)", value: {original: {}, locked: {}, inputs: (if . == 39 then {} else {a: "n\(. + 1)", b: "n\(. + 1)"} end)}}) | from_entries) | .nodes.lib.inputs.a = "n0"'
}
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
  # GitHub's answer for the revision in the path is in compare-DIGIT, or "identical".
  'api repos/'*)
    echo "$2" >>"$STUB/compared"
    cat >/dev/null
    [[ "$3 $4" == '--jq .status' && $2 =~ ^repos/[^/]+/[^/]+/compare/[^/]+\.\.\.([0-9a-f])[0-9a-f]{39}\?per_page=1$ ]] || exit 2
    answer=$(cat "$STUB/compare-${BASH_REMATCH[1]}" 2>/dev/null || echo identical)
    [[ $answer != [0-9]* ]] || { echo "gh: no (HTTP $answer)" >&2; exit 1; }
    echo "$answer" ;;
  *) exit 2 ;;
esac
EOF
  cat >"$T/bin/agent-home" <<'EOF'
#!/usr/bin/env bash
chmod 700 "$AGENT_HOME"
rc=0
AS_AGENT=1 "$@" || rc=$?
chmod 000 "$AGENT_HOME"
exit "$rc"
EOF
  cat >"$T/bin/sudo" <<'EOF'
#!/usr/bin/env bash
# Some programs, such as find, fail in a folder that their user cannot open.
[[ "$1 $2 $3 $4" == '-n -u update-fixer --' && $PWD == / && ! -e $STUB/sudo-fails ]] || exit 1
exec agent-home "${@:5}"
EOF
  # A unit is active while its agent works, inactive once it ended, and stuck
  # when a process of its user is left. A stop runs the unit's ExecStopPost.
  cat >"$T/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
[[ ! -e $STUB/systemd-down ]] || exit 1
unit=${*: -1}
state=$(cat "$STUB/agents/$unit" 2>/dev/null || echo inactive)
case "$1 $2" in
  'show -P') if [[ $state == active ]]; then echo active; else echo inactive; fi ;;
  '--no-ask-password start')
    if [[ $unit == update-fixer-gate@* ]]; then
      [[ ! -e $STUB/systemd-fails ]] || exit 1
      run-unit gate "$unit"
      exit
    fi
    echo "$unit" >>"$STUB/starts"
    left=$(cat "$STUB/start-fails" 2>/dev/null || echo 0)
    if ((left > 0)); then
      echo $((left - 1)) >"$STUB/start-fails"
      exit 1
    fi
    run-unit agent "$unit" && echo active >"$STUB/agents/$unit" ;;
  '--no-ask-password stop')
    [[ ! -e $STUB/stop-fails ]] || exit 1
    [[ $unit == update-fixer-agent@* ]] || exit 0
    [[ $state != active ]] || run-unit bundle "$unit"
    [[ $state == stuck ]] || echo inactive >"$STUB/agents/$unit" ;;
  *) exit 2 ;;
esac
EOF
  # run-unit PROGRAM UNIT: runs the PROGRAM of UNIT, whose folder must exist, with
  # the credential that systemd reads through the link to the token.
  cat >"$T/bin/run-unit" <<'EOF'
#!/usr/bin/env bash
id=${2#*@}
id=${id%.service}
case $1 in
  agent) credential=$(AS_AGENT=1 agent-home cat "$AGENT_HOME/run-tokens/$id") && export CREDENTIALS_DIRECTORY=$STUB/credentials || exit 1
    mkdir -p "$CREDENTIALS_DIRECTORY" && printf '%s' "$credential" >"$CREDENTIALS_DIRECTORY/token" ;;&
  agent | bundle) HOME=$AGENT_HOME/runs/$id ;;
  gate) HOME=$AGENT_HOME/gates/$id
    [[ ! -e $STUB/clone-fails ]] || export REPOSITORY=/nonexistent ;;
esac
export HOME
exec agent-home bash "$UNITS/update-fixer-$1.sh"
EOF
  cat >"$T/bin/public-text-check" <<'EOF'
#!/usr/bin/env bash
[[ ! -e $STUB/text-check-fails ]] || exit 2
! grep -q private-value
EOF
  cat >"$T/bin/sort" <<EOF
#!/usr/bin/env bash
[[ ! -e \$STUB/sort-fails || \$1 != -z ]] || exit 2
exec $real_sort "\$@"
EOF
  cat >"$T/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ $* == '-u update-fixer' ]] || exit 2
grep -qxE 'active|stuck' "$STUB"/agents/* 2>/dev/null
EOF
  cat >"$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
echo "$CLAUDE_CODE_OAUTH_TOKEN $* $(cat "$HOME/.claude/settings.json") $(head -n 1)" >>"$STUB/claude-calls"
EOF
  cat >"$T/bin/claude-tools" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  'usage --quiet') ;;
  'usage --order') [[ -e $STUB/no-account ]] || printf '%s\n' tokenless account ;;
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
[[ $1 != allow ]] || exit 0
[[ $1 == exec ]] || exit 2
cd "$2" && exec "${@:3}"
EOF
  cat >"$T/bin/update-fix-check" <<EOF
#!/usr/bin/env bash
[[ ! -e $S/check-hangs ]] || exec sleep 60
exec bash "$root/machines/devbox/update-fix-check.sh" "\$@"
EOF
  cat >"$T/bin/update-fix-source" <<EOF
#!/usr/bin/env bash
[[ ! -e $S/source-hangs ]] || exec sleep 60
exec bash "$root/machines/devbox/update-fix-source.sh" "\$@"
EOF
  # A download has the hash of its revision or address, unless the script offers a hash or a used cache.
  cat >"$T/bin/nix" <<'EOF'
#!/usr/bin/env bash
source=${*: -1}
echo "$source" >>"$STUB/downloads"
[[ "$*" == *' flake prefetch --json '* && $source != *narHash* && -n $XDG_CACHE_HOME && ! -e $XDG_CACHE_HOME && ! -e $STUB/download-fails ]] || exit 1
mkdir -p "$XDG_CACHE_HOME"
case $source in
  github:*) hash=${source##*/} ;;
  git+https://*) hash=${source##*rev=} ;;
  tarball+https://*) hash=${source#tarball+} ;;
  *) exit 1 ;;
esac
jq -n --arg hash "sha256-$hash" '{hash: $hash}'
EOF
  cat >"$T/bin/git" <<EOF
#!/usr/bin/env bash
if [[ -e \$STUB/fetch-fails && ! \${AS_AGENT:-} ]]; then for arg; do [[ \$arg != fetch ]] || exit 128; done; fi
if [[ -e \$STUB/diff-fails && "\$*" == 'diff --no-renames --name-status '* ]]; then
  printf 'M\\0flake.lock\\0'
  exit 128
fi
exec $real_git -c "url.\$STUB/.insteadOf=https://git.example/" "\$@"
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
lands_again() {
  echo 0 >"$(run_of "$1")/land-at"
  run_fixer
}
unit_of() { echo "update-fixer-agent@$1-aaaaaaaaaaaaaaaa.service"; }
folder_of() { echo "$AGENT_HOME/runs/$1-aaaaaaaaaaaaaaaa"; }
clone_of() { echo "$(folder_of "$1")/nixos-config"; }
# agent_does COMMAND...: runs a command or function as the agent's user.
agent_does() {
  local rc=0
  chmod 700 "$AGENT_HOME"
  AS_AGENT=1 "$@" || rc=$?
  chmod 000 "$AGENT_HOME"
  return "$rc"
}
# agent_ends NUMBER: the unit's main process ends, and its commits go to the bundle.
agent_ends() {
  run-unit bundle "$(unit_of "$1")" 2>/dev/null
  echo inactive >"$S/agents/$(unit_of "$1")"
}
other_picks() {
  [[ -d $T/other ]] || git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  git -C "$T/other" pull -q origin main
  agent_does git -C "$T/other" fetch -q "$(clone_of "$1")" HEAD
  git -C "$T/other" cherry-pick FETCH_HEAD >/dev/null
  git -C "$T/other" push -q origin HEAD:main
}
agent_state_is() { [[ $(cat "$S/agents/$(unit_of "$1")") == "$2" ]]; }
main_sha() { git -C "$checkout" ls-remote origin refs/heads/main | cut -f1; }
branch_of() { git -C "$checkout" rev-parse -q --verify "refs/heads/fix/update-held-$1-aaaaaaaa"; }
no_worktree() { [[ ! -e $S/wt.log ]]; }
commit_in_clone() {
  echo "fix $1" >"$(clone_of "$1")/fix.txt"
  git -C "$(clone_of "$1")" add fix.txt
  git -C "$(clone_of "$1")" commit -q -m "fix: patch $1"
}
agent_commits() { agent_does commit_in_clone "$1"; }
other_pushes() {
  [[ -d $T/other ]] || git clone -q "$T/origin.git" "$T/other" 2>/dev/null
  git -C "$T/other" pull -q origin main
  echo other >"$T/other/other-$RANDOM.txt"
  git -C "$T/other" add .
  git -C "$T/other" commit -q -m other
  git -C "$T/other" push -q origin HEAD:main
}
write_report() { printf '%s\nreason\n' "$2" >"$(folder_of "$1")/report.md"; }
report() {
  agent_does write_report "$1" "$2"
  agent_ends "$1"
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
check "the timer run succeeds" test "$rc" = 0
check "first agent started" starts_are 1
check "the timer run holds no reboot back once it ended" flock -n "$UPGRADE_RUN/nixos-upgrade-start.lock" true
check "Claude Code gets the token, the model, its settings and the brief" grep -q '^token -p --model claude-sonnet-5-6 .* settings # Make the patch' "$S/claude-calls"
check "the start names the unit" comments_have "$(unit_of 103)"
agent_commits 103
agent_ends 103
run_fixer
check "run waits to retry" phase_is 103 starting
check "retry is announced" comments_have "attempt 2 of 3"
check "the output is named" comments_have "$(folder_of 103)/claude.log"
run_fixer
check "no agent during the backoff" starts_are 1
elapse 103
run_fixer
check "second agent started" starts_are 2
check "the commit of the first agent is still in the clone" test "$(agent_does git -C "$(clone_of 103)" rev-list --count origin/main..fix/update-held-103-aaaaaaaa)" = 1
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
check "the agent was stopped" agent_state_is 104 inactive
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

new_env "an agent that ended after the deadline is not retried"
issue 112
run_fixer
agent_ends 112
touch -d '3 hours ago' "$(run_of 112)/started"
run_fixer
check "run ends" phase_is 112 'done'
check "the miss is reported" final_has 112 "wrote no report within 120 minutes"
check "no second agent" starts_are 1

new_env "a run cut off before its agent started uses that attempt"
issue 113
run_fixer
rm "$S/agents/$(unit_of 113)"
run_fixer
check "run waits to retry" phase_is 113 starting
check "one attempt" attempts_are 113 1

for state in active stuck; do
  new_env "a process of the agent that stays ($state) fails the timer run and holds the slot"
  issue 124
  issue 125
  run_fixer
  agent_ends 124
  echo "$state" >"$S/agents/$(unit_of 124)"
  touch -d '3 hours ago' "$(run_of 124)/started"
  touch "$S/stop-fails"
  [[ $state == active ]] || rm "$S/stop-fails"
  run_fixer
  check "the timer run fails" test "$rc" != 0
  check "the run waits" phase_is 124 started
  check "no second agent" starts_are 1
  echo inactive >"$S/agents/$(unit_of 124)"
  rm -f "$S/stop-fails"
  run_fixer
  check "the run ends once nothing is left" phase_is 124 'done'
  check "the next issue starts" starts_are 2
done

new_env "a run whose agent's files cannot be read holds and fails the timer run"
issue 116
run_fixer
report 116 'RESULT: refused'
touch "$S/sudo-fails"
run_fixer
check "the timer run fails" test "$rc" != 0
check "the run waits" phase_is 116 started
check "no retry yet" attempts_are 116 1
rm "$S/sudo-fails"
run_fixer
check "the result is read later" final_has 116 'RESULT: refused'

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

new_env "a report written while the agent still works waits for its end"
issue 118
issue 119
run_fixer
agent_does write_report 118 'RESULT: ready'
run_fixer
check "the run waits" phase_is 118 started
check "the next issue does not start" starts_are 1
agent_ends 118
run_fixer
check "run ends once the agent ended" phase_is 118 'done'
check "a report without a commit fails" final_has 118 "RESULT: failed (no commit)"
check "the next issue starts" starts_are 2

fifo_report() { mkfifo "$(folder_of "$1")/report.md"; }
folder_report() { mkdir "$(folder_of "$1")/report.md"; }
linked_report() {
  printf 'RESULT: refused\nhidden\n' >"$S/hidden"
  ln -s "$S/hidden" "$(folder_of "$1")/report.md"
}
closed_report() { echo 'RESULT: refused' >"$(folder_of "$1")/report.md" && chmod 000 "$(folder_of "$1")/report.md"; }
for kind in fifo folder linked closed; do
  new_env "a report of the kind $kind counts as none"
  issue 126
  run_fixer
  agent_does "${kind}_report" 126
  agent_ends 126
  run_fixer
  check "run waits to retry" phase_is 126 starting
  check "nothing of it is posted" test -z "$(grep -F hidden "$S/comments")"
done

for text in private-value sk-ant-oat01-x check-fails no-list empty-list; do
  new_env "a report is not posted when the check for private text says $text"
  issue 129
  run_fixer
  agent_does write_report 129 "RESULT: refused
$text"
  agent_ends 129
  case $text in
    check-fails) touch "$S/text-check-fails" ;;
    no-list) rm "$AGENTS_PRIVATE_VALUES" ;;
    empty-list) : >"$AGENTS_PRIVATE_VALUES" ;;
  esac
  run_fixer
  check "the report is not posted" test -z "$(grep -F -e "$text" -e reason "$S/comments")"
  check "the result is posted" comments_have "RESULT: refused"
  check "the place of the text is named" comments_have "$(basename "$(run_of 129)")/withheld.md"
  check "the text is there" grep -q "$text" "$(run_of 129)/withheld.md"
done

new_env "a report that could not be posted is checked again before the next try"
issue 132
run_fixer
agent_does write_report 132 "RESULT: refused
later-private"
agent_ends 132
touch "$S/gh-fails"
run_fixer
check "the report waits" phase_is 132 finishing
rm "$S/gh-fails" "$AGENTS_PRIVATE_VALUES"
run_fixer
check "the run ends" phase_is 132 'done'
check "the report is not posted" test -z "$(grep -F later-private "$S/comments")"
check "the result is posted" comments_have "RESULT: refused"
check "the text is there" grep -q later-private "$(run_of 132)/withheld.md"

new_env "only the script's own result decides what follows a run"
issue 131
run_fixer
agent_does commit_in_clone 131
report 131 "RESULT: failed
RESULT: pushed 0123"
run_fixer
check "the run ends" phase_is 131 'done'
check "the clone stays" agent_does test -e "$(clone_of 131)"
check "the result is failed" test "$(cat "$(run_of 131)/result")" = "RESULT: failed"
mv "$(run_of 131)" "$STATE_DIRECTORY/runs/131-bbbbbbbbbbbbbbbb"
run_fixer
check "no new run within a day" starts_are 1

guard_allows() {
  local file
  file=$(clone_of "$1")/overlays/app.patch
  # The hook lets every edit under /tmp pass, where this test runs.
  printf '{"tool_name": "Edit", "tool_input": {"file_path": "%s"}, "cwd": "%s"}' "$file" "$(clone_of "$1")" |
    python3 -c 'import runpy, sys
sys.path.insert(0, sys.argv[1])
import checkouts
checkouts._in_scratch = lambda path: False
runpy.run_path(sys.argv[1] + "/guard-main-edit.py", run_name="__main__")' "$root/agents/claude/hooks"
}
new_env "the agent may edit its clone"
issue 132
run_fixer
check "the hook guard-main-edit.py lets the edit through" test -z "$(agent_does guard_allows 132)"
agent_does git -C "$(clone_of 132)" config --unset agents.mainCheckoutEdits
check "and refuses it without the clone's setting" grep -q deny <<<"$(agent_does guard_allows 132)"
agent_ends 132
run_fixer
elapse 132
run_fixer
check "also after a retry" test "$(agent_does git -C "$(clone_of 132)" config agents.mainCheckoutEdits)" = true

long_report() { printf 'RESULT: refused\n%s' "$(printf '\140x\140\n%.0s' {1..50000})" >"$(folder_of "$1")/report.md"; }
new_env "a long report is cut"
issue 127
run_fixer
agent_does long_report 127
agent_ends 127
run_fixer
check "the result is posted" comments_have 'RESULT: refused'
check "at most 8 KiB are read" test "$(stat -c %s "$(run_of 127)/report.md")" = 8192
check "the comment is short" test "$(wc -l <"$S/comments")" -lt 40

empty_token() { : >"$tokens/account"; }
no_token() { rm "$tokens/account"; }
closed_folder() { rmdir "$AGENT_HOME/run-tokens" && chmod 000 "$tokens"; }
for case in "no_token|its user has no Claude token" "empty_token|its user has no Claude token" "closed_folder|"; do
  new_env "no agent starts with ${case%%|*}, and the timer run fails"
  issue 128
  agent_does "${case%%|*}"
  run_fixer
  run_fixer
  check "the timer run fails" test "$rc" != 0
  check "no agent starts" starts_are 0
  check "no attempt is used" test ! -e "$(run_of 128)/attempts"
  check "the cause is posted, not a lack of room" test "$(grep -cF "${case#*|}" "$S/comments") $(grep -c 'has room' "$S/comments")" = "$([[ $case == *'|' ]] && echo 0 || echo 1) 0"
done

for marker in reboot activating lock; do
  new_env "no agent starts while a reboot or an update is under way ($marker)"
  issue 133
  if [[ $marker == lock ]]; then
    flock -x "$UPGRADE_RUN/nixos-upgrade-start.lock" bash "$script" "$briefs" >"$T/out.log" 2>&1
  else
    touch "$UPGRADE_RUN/nixos-upgrade-$marker"
    run_fixer
    rm "$UPGRADE_RUN/nixos-upgrade-$marker"
  fi
  check "no agent starts" starts_are 0
  check "no attempt is used" test ! -e "$(run_of 133)/attempts"
  run_fixer
  check "the agent starts afterwards" starts_are 1
done

for left in receipt.json agent-user; do
  for phase in starting started landing finishing; do
    new_env "a run in $phase of the script that started agents as omer is not resumed ($left)"
    issue 137
    run_fixer
    if [[ $left == agent-user ]]; then rm "$(run_of 137)/agent-user"; else echo '{}' >"$(run_of 137)/receipt.json"; fi
    echo "$phase" >"$(run_of 137)/phase"
    issue 138
    run_fixer
    check "the timer run fails" test "$rc" != 0
    check "the folder is named" grep -q "$(run_of 137) belongs to" "$T/out.log"
    check "it stays as it was" phase_is 137 "$phase"
    check "no other agent starts" starts_are 1
  done
done

new_env "an ended run of that script is left alone"
issue 137
run_fixer
rm "$(run_of 137)/agent-user"
echo "done" >"$(run_of 137)/phase"
issue 138
run_fixer
check "the timer run succeeds" test "$rc" = 0
check "the next issue starts" starts_are 2

new_env "a run cut off while it was made is made again"
issue 134
mkdir -p "$(run_of 134).new"
echo starting >"$(run_of 134).new/phase"
run_fixer
check "it says so" grep -q 'cut off while it made' "$T/out.log"
check "the agent starts" starts_are 1
check "nothing of it is left" test ! -e "$(run_of 134).new"

for phase in '' odd; do
  new_env "a run with the phase '$phase' fails the timer run visibly and holds nothing back"
  mkdir -p "$(run_of 135)"
  touch "$(run_of 135)/agent-user"
  echo "$phase" >"$(run_of 135)/phase"
  issue 136
  run_fixer
  check "the timer run fails" test "$rc" != 0
  check "the folder is named" grep -q "$(run_of 135) has the unknown phase" "$T/out.log"
  check "the next issue starts" starts_are 1
done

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
check "the end is reported" final_has 110 "no Claude account whose token it holds had room"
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

new_env "a stopped agent needs no answer from systemd to finish cleanup"
issue 301
run_fixer
report 301 'RESULT: refused'
touch "$S/gh-fails"
run_fixer
check "cleanup waits in finishing" phase_is 301 finishing
rm "$S/gh-fails"
touch "$S/systemd-down"
run_fixer
check "cleanup finished" phase_is 301 'done'

# fix_with NUMBER FILE...: the agent moves nixpkgs, adds a line to each FILE,
# deletes it when written as -FILE, takes out what names the app or skill patch
# when written as =FILE, the line after it too when written as ~FILE, and more
# than the name, or other text for it, when written as ^FILE, commits and reports that its commit is ready.
fix_with() {
  agent_does change_clone "$@"
  report "$1" 'RESULT: ready'
}
change_clone() {
  local number=$1 dir file
  shift
  dir=$(clone_of "$number")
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
}
main_has() { [[ $(git -C "$checkout" log --format=%s "$(main_sha)" | grep -cx "fix: $1") == "$2" ]]; }
fetch_main() { git -C "$checkout" fetch -q origin; }

write_transcripts() {
  local projects part output
  projects=$(folder_of "$1")/.claude/projects/clone
  mkdir -p "$projects/session/subagents"
  for part in session.jsonl session/subagents/agent-1.jsonl; do
    for output in 1 5; do
      jq -cn --arg id "$part" --argjson n "$output" '{type: "assistant", message: {id: $id, model: "m", usage: {input_tokens: 2, output_tokens: $n}}}'
    done >"$projects/$part"
  done
}

for case in "patch app.patch overlays/app.patch" "patch canary.patch ci/canary.patch" \
  "patch app.patch -overlays/app.patch -overlays/app.nix =ci/patches.nix =machines/host.nix docs/guide.md" \
  "patch skill.patch -home-manager/modules/agent-skills/patches/skill.patch =agents/skills/SOURCES.md" \
  "patch fetched.patch -overlays/fetched.nix" "eval - machines/host.nix"; do
  read -r kind patch files <<<"$case"
  new_env "the script pushes a $kind fix of $files"
  issue 501 "$kind" "$patch"
  run_fixer
  check "the brief holds no placeholder" test -z "$(grep -oE '@[A-Z_]+@' "$(run_of 501)/brief.md")"
  agent_does write_transcripts 501
  read -ra list <<<"$files"
  before=$(main_sha)
  fix_with 501 "${list[@]}"
  run_fixer
  fetch_main
  check "the commit is on main" main_has 501 1
  check "the pre-push gate ran" test "$(wc -l <"$S/gate.log")" = 2
  check "the hook ran in a worktree of the old main" test "$(cat "$S/hook-head")" = "$before"
  check "the checks of the commit ran once, as the agent's user" test "$(cat "$S/checks.log")" = "1 $(main_sha)"
  check "their folder is gone" agent_does test ! -e "$AGENT_HOME/gates/501-aaaaaaaaaaaaaaaa"
  check "the push is reported" comments_have "RESULT: pushed $(main_sha)"
  check "the agent was stopped before the push" test "$(cat "$S/agents-at-push")" = inactive
  check "the workflow started once" test "$(cat "$S/workflows")" = update.yml
  check "the run ends" phase_is 501 'done'
  check "the clone is gone" agent_does test ! -e "$(clone_of 501)"
  check "the transcripts stay" agent_does test -e "$(folder_of 501)/.claude/projects/clone/session.jsonl"
  check "no worktree is left" test "$(git -C "$checkout" worktree list | wc -l)" = 1
  check "tokens count each message once, subagents included" jq -e '.models == [{model: "m", requests: 2, input: 4, cache_write: 0, cache_read: 0, output: 10}]' "$(run_of 501)/usage.json"
done

for case in "patch ci/gate.sh" "patch .github/update.yml" "patch machines/unrelated.nix" "patch docs/other.md" "patch new.patch.sh" \
  "patch overlays/new.patch" "patch flake.nix" "patch overlays/second.patch" "patch overlays/second.nix" "patch overlays/app.nix" \
  "patch ci/patches.nix" "patch ci/canary.patch" "patch agents/skills/SOURCES.md" "patch machines/host.nix" "patch docs/guide.md" "eval ci/checks.nix" "eval tooling.nix" "eval overlays/app.patch" "eval machines/unrelated.nix" "eval docs/guide.md"; do
  read -r kind file <<<"$case"
  new_env "a $kind fix that changes $file is not pushed"
  issue 502 "$kind"
  run_fixer
  before=$(main_sha)
  extra=()
  [[ $kind == eval || $file == overlays/app.patch ]] || extra=(overlays/app.patch)
  fix_with 502 "${extra[@]}" "$file"
  run_fixer
  check "main is unchanged" test "$(main_sha)" = "$before"
  check "no hook ran" test "$(wc -l <"$S/gate.log")" = 1
  check "the file is named" comments_have "$file:"
  check "the run is refused" final_has 502 "RESULT: refused"
  check "the branch holds the commit" branch_of 502
  check "nothing of the branch was checked out" no_worktree
  check "the clone stays" agent_does test -e "$(clone_of 502)"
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
  "an input below it has another owner|below .nodes.lib.locked.owner=\"evil\"|another source or ref: nixpkgs/lib" \
  "an input below it has another ref|below .nodes.lib.original.ref=\"v2\"|another source or ref: nixpkgs/lib" \
  "an input below it is pinned elsewhere|below .nodes.compat.original.rev=\"a\"|another source or ref: nixpkgs/compat" \
  "an input below it has another resolved ref|below .nodes.compat.locked.ref=\"refs/heads/evil\"|another source or ref: nixpkgs/compat" \
  "an input below it has another registry name|below .nodes.flat.original.id=\"evil\"|another source or ref: nixpkgs/flat" \
  "a snapshot below it leaves its site|below .nodes.flat.locked.url=\"https://evil.example/nixpkgs/nixpkgs-26.11pre1093000.0123456789ab/nixexprs.tar.zst\"|another source or ref: nixpkgs/flat" \
  "a snapshot below it leaves its path|below .nodes.flat.locked.url=\"https://releases.nixos.org/other/nixpkgs-26.11pre1093000.0123456789ab/nixexprs.tar.zst\"|another source or ref: nixpkgs/flat" \
  "a snapshot below it names another file|below .nodes.flat.locked.url=\"https://releases.nixos.org/nixpkgs/nixpkgs-26.11pre1093000.0123456789ab/other.tar.zst\"|another source or ref: nixpkgs/flat" \
  "an input below it follows another|below .nodes.nixpkgs.inputs.same=[\"twin\"]|another source or ref: nixpkgs/same" \
  "the inputs form a cycle|below .nodes.lib.inputs.again=\"nixpkgs\"|no valid lock file" \
  "a small lock file unfolds without end|many_references|no valid lock file" \
  "an input below it is new|below .nodes.nixpkgs.inputs.extra=\"twin\"|another source or ref: nixpkgs/extra" \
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

for case in "move|$(moves lib a)" \
  'go to a newer nixpkgs snapshot|.nodes.flat.locked |= (.url = "https://releases.nixos.org/nixpkgs/nixpkgs-27.05pre1093000.0123456789ab/nixexprs.tar.zst" | .rev = "a" * 40 | .narHash = "sha256-" + .url)' \
  "go away|del(.nodes.nixpkgs.inputs, .nodes.lib, .nodes.compat, .nodes.flat)"; do
  new_env "the inputs below the moved one may ${case%%|*}"
  issue 523
  run_fixer
  below "${case#*|}" >"$S/lock"
  fix_with 523 overlays/app.patch
  run_fixer
  fetch_main
  check "the commit is on main" main_has 523 1
done

# source_fix NUMBER: an agent's fix that holds the lock file in $S/lock, and the try to land it.
source_fix() {
  issue "$1"
  run_fixer
  fix_with "$1" overlays/app.patch
  run_fixer
  fetch_main
}
# Each case: what moves, GitHub's answers as DIGIT=ANSWER, the jq filter, and the
# entry that the refusal names, or nothing when the move lands.
for case in "a release is its tag|b=identical|$(moves nixpkgs b)|" \
  "a revision is on the branch|a=behind|$(moves twin a)|" \
  "a revision is the tip of the branch|a=identical|$(moves twin a)|" \
  "a revision below the moved input is on the branch|a=behind|$(moves nixpkgs b) | $(moves lib a)|" \
  "a revision is only in a fork|a=diverged|$(moves twin a)|twin moves to" \
  "a revision is on top of the branch|a=ahead|$(moves twin a)|twin moves to" \
  "GitHub knows no such revision|a=404|$(moves twin a)|twin moves to" \
  "a release is not its tag|b=behind|$(moves nixpkgs b)|nixpkgs moves to" \
  "the content has another hash|b=identical|$(moves nixpkgs b) | .nodes.nixpkgs.locked.narHash = \"sha256-forged\"|nixpkgs claims another content hash" \
  "a tarball has another hash||.nodes.app.locked.narHash = \"sha256-forged\"|app claims another content hash" \
  "the hash is missing|b=identical|$(moves nixpkgs b) | del(.nodes.nixpkgs.locked.narHash)|nixpkgs claims another content hash" \
  "a revision is a name|b=identical|$(moves nixpkgs b) | .nodes.nixpkgs.locked.rev = \"main\"|nixpkgs names no commit" \
  "a pinned input moves|a=behind|$(moves pinned a)|pinned moves to" \
  "an entry belongs to no input|b=identical|$(moves nixpkgs b) | .nodes.stray = .nodes.twin|the commit holds no valid lock file" \
  "a forged revision is below the moved input|a=diverged|$(moves nixpkgs b) | $(moves lib a)|lib moves to" \
  "a forged hash is below the moved input||$(moves nixpkgs b) | .nodes.lib.locked.narHash = \"sha256-forged\"|lib claims another content hash"; do
  IFS='|' read -r what answers _ <<<"$case"
  reason=${case##*|}
  filter=${case#*|*|}
  new_env "a fix where $what ${reason:+is not pushed}"
  if [[ -n $answers ]]; then echo "${answers#*=}" >"$S/compare-${answers%%=*}"; fi
  lock_with "${filter%|*}" >"$S/lock"
  source_fix 532
  if [[ -z $reason ]]; then
    check "the commit is on main" main_has 532 1
  else
    check "main lacks the commit" main_has 532 0
    check "the run is refused" final_has 532 "RESULT: refused (the moved input does not come from its upstream)"
    check "the reason is given" comments_have "$reason"
    check "nothing of it ran" test ! -e "$S/checks.log"
  fi
done

for case in "main refs/heads/main 1" "main main 1" "fork refs/heads/main 0" "main refs/tags/main 0"; do
  read -r kind ref lands <<<"$case"
  new_env "an input of a Git repository elsewhere with the ref $ref moves to a commit of its $kind"
  git -C "$checkout" pull -q origin main
  lock_with ".nodes.compat.locked.ref = \"$ref\"" >"$checkout/flake.lock"
  git -C "$checkout" commit -q --allow-empty -a -m ref
  git -C "$checkout" push -q --no-verify origin HEAD:main
  git init -q -b main "$S/compat.git"
  git -C "$S/compat.git" commit -q --allow-empty -m one
  git -C "$S/compat.git" checkout -q -b fork
  git -C "$S/compat.git" commit -q --allow-empty -m two
  git -C "$S/compat.git" tag main main
  git -C "$S/compat.git" config uploadpack.allowAnySHA1InWant true
  below ".nodes.compat.locked |= (.ref = \"$ref\" | .rev = \"$(git -C "$S/compat.git" rev-parse "refs/heads/$kind")\" | .narHash = \"sha256-\" + .rev)" >"$S/lock"
  source_fix 533
  check "only a commit of the branch lands" main_has 533 "$lands"
  check "anything else is refused" test "$(grep -c 'RESULT: refused' "$(run_of 533)/final.md")" = $((1 - lands))
done

for part in compare-b download-fails source-hangs; do
  new_env "an upstream that does not answer is asked again later ($part)"
  lock b a >"$S/lock"
  echo 502 >"$S/$part"
  SOURCE_SECONDS=5 source_fix 534
  check "the timer run fails" test "$rc" != 0
  check "the run waits" phase_is 534 landing
  check "nothing of it ran" test ! -e "$S/checks.log"
  rm "$S/$part"
  lands_again 534
  fetch_main
  check "the commit is on main" main_has 534 1
done

new_env "the limit of tries holds across timer runs that are cut off during the download"
issue 536
run_fixer
lock b a >"$S/lock"
fix_with 536 overlays/app.patch
touch "$S/source-hangs"
for try in 1 2 3; do
  timeout -s KILL 5 bash "$script" "$briefs" >"$T/out.log" 2>&1 || true
  check "try $try is counted" test "$(cat "$(run_of 536)/pushes")" = "$try"
  check "the run waits" phase_is 536 landing
done
rm "$S/source-hangs"
run_fixer
fetch_main
check "no fourth try" main_has 536 0
check "the failure is reported" final_has 536 "RESULT: failed (the checks or the push were cut off 3 times)"
check "the run ends" phase_is 536 'done'

new_env "only the entries that main does not hold are checked"
lock b a >"$S/lock"
source_fix 535
check "GitHub compares the moved one" test "$(cat "$S/compared")" = "repos/o/nixpkgs/compare/v1...$(printf 'b%.0s' {1..40})?per_page=1"
check "only it is downloaded" test "$(cat "$S/downloads")" = "github:o/nixpkgs/$(printf 'b%.0s' {1..40})"

new_env "a check of the changes that runs into its time limit refuses the commit"
issue 527
run_fixer
fix_with 527 overlays/app.patch
touch "$S/check-hangs"
BOUNDED_SECONDS=2 run_fixer
fetch_main
check "main lacks the commit" main_has 527 0
check "the reason is given" final_has 527 "RESULT: refused (the check of what the commit changes ran into its time limit)"
check "the run ends" phase_is 527 'done'

for tool in diff sort; do
  new_env "a $tool that fails while it lists the changes lets nothing pass"
  issue 524
  run_fixer
  fix_with 524 overlays/app.patch docs/other.md
  touch "$S/$tool-fails"
  run_fixer
  fetch_main
  check "main lacks the commit" main_has 524 0
  check "the timer run fails" test "$rc" != 0
  check "the run waits" phase_is 524 landing
  check "nothing of it ran" test ! -e "$S/checks.log"
  rm "$S/$tool-fails"
  lands_again 524
  check "the commit is refused afterwards" comments_have "docs/other.md:"
done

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
  agent_does sed -i "$2" "$(clone_of "$number")/flake.nix"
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

for part in main-moves main-moves-in-checks; do
  new_env "a main that moves leaves the commit to later timer runs, up to a limit ($part)"
  issue 510
  issue 528
  run_fixer
  fix_with 510 overlays/app.patch
  echo 1 >"$S/$part"
  run_fixer
  check "the timer run succeeds" test "$rc" = 0
  check "the run waits" phase_is 510 landing
  check "one try in a timer run" test "$(wc -l <"$S/checks.log")" = 1
  check "no useless push" test "$(wc -l <"$S/gate.log")" = "$([[ $part == main-moves ]] && echo 2 || echo 1)"
  check "it uses no try of a cut-off run" test "$(cat "$(run_of 510)/pushes")" = 0
  if [[ $part == main-moves ]]; then
    run_fixer
    fetch_main
    check "the commit is on main" main_has 510 1
  else
    echo 9 >"$(run_of 510)/moved"
    echo 1 >"$S/$part"
    run_fixer
    fetch_main
    check "main lacks the commit" main_has 510 0
    check "the last move ends the run" final_has 510 "RESULT: failed (main moved during each of 10 tries)"
  fi
  check "the run ends" phase_is 510 'done'
  check "the next issue starts" starts_are 2
done

for part in clone-fails systemd-fails; do
  new_env "checks that did not begin are tried again later, up to a limit ($part)"
  issue 529
  run_fixer
  fix_with 529 overlays/app.patch
  touch "$S/$part"
  run_fixer
  check "the timer run fails" test "$rc" != 0
  check "the run waits" phase_is 529 landing
  rm -f "$S/$part"
  run_fixer
  check "no try during the backoff" test ! -e "$S/checks.log"
  if [[ $part == clone-fails ]]; then
    lands_again 529
    fetch_main
    check "the commit is on main" main_has 529 1
  else
    touch "$S/$part"
    lands_again 529
    lands_again 529
    fetch_main
    check "main lacks the commit" main_has 529 0
    check "the third time ends the run" final_has 529 "RESULT: failed (the commit could not be checked in 3 tries)"
  fi
  check "the run ends" phase_is 529 'done'
done

for log in fifo link long; do
  new_env "a gate.log of the kind $log does not hold the script or reach its log"
  issue 530
  run_fixer
  fix_with 530 overlays/app.patch
  echo "$log" >"$S/gate-log"
  SECONDS=0
  run_fixer
  fetch_main
  check "it does not wait" test "$SECONDS" -lt 30
  check "the unit's result counts" main_has 530 1
  check "nothing hidden is copied" test -z "$(grep hidden "$(run_of 530)/push.log")"
  check "at most 64 KiB of it are copied" test "$(stat -c %s "$(run_of 530)/push.log")" -lt 70000
done

new_env "a result settled before a cut-off is not overtaken by a later push"
issue 531
run_fixer
fix_with 531 overlays/app.patch
touch "$S/checks-fail"
run_fixer
check "the checks rejected the commit" final_has 531 "RESULT: failed (the pre-push checks rejected the commit"
rm "$S/checks-fail" "$(run_of 531)/posted-final"
echo landing >"$(run_of 531)/phase"
run_fixer
fetch_main
check "main lacks the commit" main_has 531 0
check "the run ends" phase_is 531 'done'
check "the same result is posted" test "$(grep -c 'rejected the commit' "$S/comments")" = 2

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
amend_515() {
  echo reviewed >>"$(clone_of 515)/overlays/app.patch"
  git -C "$(clone_of 515)" commit -q -a --amend --no-edit
}
agent_does amend_515
agent_ends 515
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

for part in checks-fail gate-fails; do
  new_env "a commit whose $part ends the run without a push"
  issue 511
  run_fixer
  fix_with 511 overlays/app.patch
  touch "$S/$part"
  run_fixer
  fetch_main
  check "main lacks the commit" main_has 511 0
  check "the log is named, not posted" comments_have "push.log"
  check "the hook ran only after the checks passed" test "$(wc -l <"$S/gate.log")" = "$([[ $part == checks-fail ]] && echo 1 || echo 2)"
  check "the run ends" phase_is 511 'done'
done

new_env "a ready commit lands when its agent still works at the deadline"
issue 526
run_fixer
agent_does change_clone 526 overlays/app.patch
agent_does write_report 526 'RESULT: ready'
run_fixer
check "the run waits for the agent" phase_is 526 started
touch -d '3 hours ago' "$(run_of 526)/started"
run_fixer
fetch_main
check "the commit is on main" main_has 526 1

new_env "a run cut off after its push does not push again"
issue 512
run_fixer
fix_with 512 overlays/app.patch
agent_does git -C "$(clone_of 512)" push -q origin HEAD:main
pushed=$(main_sha)
echo "$pushed" >"$(run_of 512)/candidate"
other_pushes
run_fixer
fetch_main
check "the commit is on main once" main_has 512 1
check "no second push" test "$(wc -l <"$S/gate.log")" = 1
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

# Each way in which git, direnv or a shell takes a command from a repository
# leaves a mark when anyone but the agent's user follows it.
set_traps() {
  local dir hook
  dir=$(clone_of "$1")
  # shellcheck disable=SC2016 # the trap expands these
  printf '#!/usr/bin/env bash\n[[ ${AS_AGENT:-} ]] || echo "$0" >>%q\ncat >/dev/null\n' "$S/trapped" >"$dir/.git/trap"
  chmod +x "$dir/.git/trap"
  mkdir -p "$dir/.git/hooks"
  for hook in pre-commit post-checkout pre-push reference-transaction post-index-change fsmonitor-watchman; do
    ln -sf ../trap "$dir/.git/hooks/$hook"
  done
  git -C "$dir" config core.hooksPath "$dir/.git/hooks"
  git -C "$dir" config core.sshCommand "$dir/.git/trap"
  git -C "$dir" config uploadpack.packObjectsHook "$dir/.git/trap"
  git -C "$dir" config filter.trap.smudge "$dir/.git/trap"
  git -C "$dir" config core.fsmonitor "$dir/.git/trap"
}
new_env "no command of the clone runs as the script's user"
issue 514
run_fixer
agent_does change_clone 514 overlays/app.patch
agent_does set_traps 514
report 514 'RESULT: ready'
run_fixer
fetch_main
check "the commit is on main" main_has 514 1
check "no trap ran" test ! -e "$S/trapped"

no_bundle() { rm "$(folder_of "$1")/commit.bundle"; }
broken_bundle() { echo broken >"$(folder_of "$1")/commit.bundle"; }
closed_bundle() { chmod 000 "$(folder_of "$1")/commit.bundle"; }
linked_bundle() { mv "$(folder_of "$1")/commit.bundle" "$S/linked" && ln -s "$S/linked" "$(folder_of "$1")/commit.bundle"; }
# Git follows such a file to a repository that only the script's user can read.
gitfile_bundle() { echo "gitdir: $S/private/.git" >"$(folder_of "$1")/commit.bundle"; }
# Small in the bundle, large once it is unpacked.
unpacked_bundle() {
  truncate -s 20M "$(clone_of "$1")/overlays/app.patch"
  git -C "$(clone_of "$1")" commit -q -a --amend --no-edit
  git -C "$(clone_of "$1")" bundle create -q "$(folder_of "$1")/commit.bundle" origin/main..HEAD
}
big_bundle() {
  head -c 3000000 /dev/urandom >"$(clone_of "$1")/overlays/app.patch"
  git -C "$(clone_of "$1")" commit -q -a --amend --no-edit
  git -C "$(clone_of "$1")" bundle create -q "$(folder_of "$1")/commit.bundle" origin/main..HEAD
}
# A tree with an entry .git, which would write into the .git of a checkout.
hostile_bundle() {
  local dir blob tree
  dir=$(clone_of "$1")
  blob=$(echo x | git -C "$dir" hash-object -w --stdin)
  tree=$({
    git -C "$dir" ls-tree HEAD
    printf '100644 blob %s\t.git\n' "$blob"
  } | git -C "$dir" mktree)
  git -C "$dir" update-ref HEAD "$(git -C "$dir" commit-tree "$tree" -p HEAD^ -m hostile)"
  git -C "$dir" bundle create -q "$(folder_of "$1")/commit.bundle" origin/main..HEAD
}
for bundle in no broken closed linked gitfile big unpacked hostile; do
  new_env "a report with ${bundle}_bundle is not pushed"
  issue 522
  run_fixer
  before=$(main_sha)
  git clone -q "$T/origin.git" "$S/private"
  echo new >>"$S/private/overlays/app.patch"
  lock b a >"$S/private/flake.lock"
  git -C "$S/private" commit -q -a -m "unpublished"
  fix_with 522 overlays/app.patch
  agent_does "${bundle}_bundle" 522
  run_fixer
  check "the run fails" final_has 522 "RESULT: failed (no commit)"
  check "main is unchanged" test "$(main_sha)" = "$before"
  check "nothing of it was checked out" no_worktree
  check "no branch holds it" test -z "$(branch_of 522)"
done

echo "$cases cases, $failures failures"
((failures == 0))
