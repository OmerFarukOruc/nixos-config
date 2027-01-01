#!/usr/bin/env bash
# usage: update-fixer BRIEFS
# Starts one fixing agent for the newest patch or eval warning of an open
# update-held issue of nixos-config, from the templates KIND.md and land.md in
# the folder BRIEFS, and posts its result, a missed deadline or a failed start
# on the issue. The agent runs as the user update-fixer in the system unit
# update-fixer-agent@RUN.service (update-fixer-agent.sh), in a clone of its own.
# This script writes to that user's files and reads them only as that user, and
# takes the commit from a bundle, so no setting, hook or link of the clone acts
# as the user of this script. Once the agent reports that its commit is ready
# and no process of its user is left, the script checks with update-fix-check
# that the commit changes nothing the run may not change and with
# update-fix-source that the moved input comes from its upstream, runs the pre-push
# checks on it in update-fixer-gate@RUN.service, also as the user update-fixer,
# and pushes it to main through the pre-push hook of a worktree of main. So this
# script's user reads the commit and never runs or evaluates it. A start that
# fails, a wait for an account that ends, and an agent that ends without a
# report each use one of attempts_max attempts, with a backoff between them.
set -euo pipefail

briefs=${1:?usage: update-fixer BRIEFS}
repo=OmerFarukOruc/nixos-config
owner=${repo%%/*}
checkout=$HOME/Desktop/workspace/nixos-config
runs=${STATE_DIRECTORY:?}/runs
agent_home=${AGENT_HOME:?the home folder of the user update-fixer}
token_folder=$agent_home/.config/claude-tokens
model=claude-sonnet-5-6
deadline=$((120 * 60))
report_margin=$((20 * 60))
retry_after=$((24 * 3600))
account_wait_max=$((24 * 3600))
report_max=8192
bundle_max=$((2 * 1024 * 1024))
unpacked_max=$((16 * 1024 * 1024))
transcripts_max=$((256 * 1024 * 1024))
attempts_max=3
pushes_max=3
moves_max=10
bounded_seconds=${BOUNDED_SECONDS:-300}
source_seconds=${SOURCE_SECONDS:-1200}
private_values=${AGENTS_PRIVATE_VALUES:-/run/secrets/agents-private-values}
retry_backoff=$((30 * 60))
errors=0
mkdir -p "$runs"

# as_agent COMMAND...: from /, because the agent's user cannot open the folder this
# script starts in, and find fails when it cannot go back there.
as_agent() { (cd / && exec sudo -n -u update-fixer -- "$@"); }
unit_of() { echo "update-fixer-agent@$(basename "$1").service"; }
agent_folder() { echo "$agent_home/runs/$(basename "$1")"; }
gate_folder() { echo "$agent_home/gates/$(basename "$1")"; }
push_branch_of() { echo "$(<"$1/branch")-push"; }

# put FILE TEXT: replaces FILE in one step, so a cut-off run leaves the old or
# the new text and never a part.
put() { printf '%s\n' "$2" >"$1.tmp" && mv "$1.tmp" "$1"; }

# bounded COMMAND...: runs a program on what the agent wrote, with at most 2 GiB
# of address space, 64 MiB per written file and bounded_seconds. Exits 124 or
# 137 at the time limit.
bounded() {
  (
    ulimit -v $((2 * 1024 * 1024)) -f $((64 * 1024))
    exec timeout -k 10 "$bounded_seconds" "$@"
  )
}

# hold_reboot: takes the lock under which scripts/reboot-decision.sh decides on
# a reboot, until this script ends, as every other managed start does. Returns 1
# while an update or a reboot of this host is under way.
hold_reboot() {
  local upgrade=${UPGRADE_RUN:-/run}/nixos-upgrade
  if [[ -e $upgrade-start.lock ]]; then
    exec 9<"$upgrade-start.lock" && flock --shared --nonblock 9 || return 1
  fi
  [[ ! -e $upgrade-reboot && ! -e $upgrade-activating ]]
}

comment_once() {
  local run=$1 key=$2 text=$3
  [[ ! -e $run/posted-$key ]] || return 0
  gh issue comment "$(<"$run/issue")" -R "$repo" --body "$text" >/dev/null || return
  touch "$run/posted-$key"
}

# agent_runs RUN: whether the unit of the run's agent still runs. A state that
# systemd does not give counts as running.
agent_runs() {
  local state
  state=$(systemctl show -P ActiveState "$(unit_of "$1")") || return 0
  [[ $state != inactive && $state != failed ]]
}

# stop_agent RUN: stops the run's agent, and records in RUN/stopped once no
# process of its user is left. A failure counts in errors.
stop_agent() {
  local rc=0
  [[ ! -e $1/stopped ]] || return 0
  if systemctl --no-ask-password stop "$(unit_of "$1")"; then
    pgrep -u update-fixer >/dev/null || rc=$?
  fi
  if ((rc != 1)); then
    errors=$((errors + 1))
    printf 'update-fixer: cannot confirm that %s stopped; tried again at the next run\n' "$(unit_of "$1")" >&2
    return 1
  fi
  touch "$1/stopped"
}

# read_out PATH MAX [tail]: prints the first or last MAX bytes of a file that the
# agent's user wrote, once no process of it is left, and nothing when that is
# missing, a link, no regular file or not readable for that user. A link could
# name a file that the unit hides and this read, outside the unit, reaches.
read_out() {
  # shellcheck disable=SC2016 # the agent's shell expands these
  as_agent timeout 60 bash -c '[[ -L $1 || ! -f $1 || ! -r $1 ]] || "$3" -c "$2" -- "$1"' bash "$1" "$2" "${3:-head}"
}

# take RUN NAME MAX: copies the file NAME in the agent's folder to RUN/NAME.
take() { read_out "$(agent_folder "$1")/$2" "$3" >"$1/$2"; }

# report_text REPORT [RESULT]: the report for the issue, with RESULT in place of
# its first line when given.
report_text() {
  local first=${2:-}
  if [[ -z $first ]]; then
    first=$(head -n 1 "$1")
    [[ $first =~ ^RESULT:\ (nothing\ to\ fix|refused|failed)$ ]] ||
      first="RESULT: unreadable (the report does not start with a RESULT line)"
  fi
  printf '%s\n\n```\n' "$first"
  sed -n '2,16p' "$1" | cut -c1-200 | tr '`' "'"
  printf '```\n'
}

worktree_of() { git -C "$checkout" branch --list "$1" --format='%(worktreepath)'; }

# remove_worktree BRANCH: returns non-zero when a step fails, so the caller
# decides whether that blocks anything.
remove_worktree() {
  local branch=$1 path changes
  path=$(worktree_of "$branch") || return
  [[ -n $path ]] || return 0
  changes=$(git -C "$path" status --porcelain) || return
  if [[ -n $changes ]]; then
    printf 'update-fixer: kept %s with uncommitted changes at %s\n' "$branch" "$path" >&2
    return 0
  fi
  git -C "$checkout" fetch -q origin || return
  wt -C "$checkout" remove --reap --foreground "$branch"
}

# start_workflow RUN: starts the update workflow once after the script pushed
# the run's commit, so the workflow closes the issue.
start_workflow() {
  local run=$1
  [[ -e $run/pushed && ! -e $run/workflow-started ]] || return 0
  gh workflow run update.yml -R "$repo" >/dev/null || return
  touch "$run/workflow-started"
}

# landed RUN: whether the run's result, which only finish writes, is a push or
# "nothing to fix".
landed() { [[ $(cat "$1/result" 2>/dev/null) =~ ^RESULT:\ (pushed|nothing\ to\ fix) ]]; }

# drop_clone RUN: removes the agent's clone after a run that needs no further
# look. tmpfiles removes the clone of every other run, and all transcripts.
drop_clone() {
  landed "$1" || return 0
  # shellcheck disable=SC2016 # the agent's shell expands these
  as_agent bash -c 'cd -- "$1" 2>/dev/null || exit 0; [[ ! -d nixos-config ]] || chmod -R u+w nixos-config; rm -rf nixos-config' \
    bash "$(agent_folder "$1")" || printf 'update-fixer: could not remove the clone of %s\n' "$1" >&2
}

# cleanup RUN: the steps that need no agent. A failure leaves the phase at
# finishing for the next timer run.
cleanup() {
  local run=$1
  post_final "$run" &&
    start_workflow "$run" &&
    remove_worktree "$(push_branch_of "$run")" &&
    drop_clone "$run" &&
    put "$run/phase" "done"
}

# past_deadline RUN: whether the run's agent started more than deadline seconds ago.
past_deadline() {
  [[ -e $1/started ]] && (($(date +%s) - $(stat -c %Y "$1/started") > deadline))
}

# record_usage RUN: writes RUN/usage.json with the run's minutes since its last
# agent started, its result, and its tokens by model, of every session of the
# run with their subagents. The transcripts repeat a message for each of its
# content blocks, so the last row of a message ID counts.
record_usage() {
  local run=$1 started
  [[ ! -e $run/usage.json && -e $run/started ]] || return 0
  started=$(stat -c %Y "$run/started")
  # shellcheck disable=SC2016 # jq expands these
  { as_agent timeout 60 find "$(agent_folder "$run")/.claude/projects" -type f -name '*.jsonl' -exec cat {} + 2>/dev/null || true; } |
    head -c "$transcripts_max" | bounded jq -nR --argjson minutes "$((($(date +%s) - started) / 60))" --arg attempts "$(cat "$run/attempts" 2>/dev/null)" \
      --arg result "$(<"$run/result")" '
      reduce (inputs | fromjson? | select(.type? == "assistant") | .message | select(.usage? and .id?)) as $m
        ({}; .[$m.id] = $m)
      | [.[]] | group_by(.model) | map({model: .[0].model, requests: length,
          input: (map(.usage.input_tokens // 0) | add),
          cache_write: (map(.usage.cache_creation_input_tokens // 0) | add),
          cache_read: (map(.usage.cache_read_input_tokens // 0) | add),
          output: (map(.usage.output_tokens // 0) | add)})
      | {result: $result, minutes: $minutes, attempts: ($attempts | tonumber? // 0), models: .}' >"$run/usage.json.tmp" &&
    mv "$run/usage.json.tmp" "$run/usage.json"
}

# may_post TEXT: whether TEXT may go on the public issue. public-text-check knows
# a Claude login token only as a whole, and passes without its list of private
# values.
may_post() {
  [[ $1 != *sk-ant-* && -r $private_values && -s $private_values ]] && public-text-check <<<"$1" >&2
}

# post_final RUN: posts RUN/final.md on the public issue once. The check runs at
# each try to post, because the text or the list of private values can change
# between two timer runs. A text it refuses once goes to RUN/withheld.md and is
# never posted; the issue then gets the result alone.
post_final() {
  local run=$1 text
  [[ ! -e $run/posted-final ]] || return 0
  text=$(<"$run/final.md") || return
  if [[ -e $run/withheld.md ]] || ! may_post "$text"; then
    put "$run/withheld.md" "$text" || return
    text="The fixing agent \`$(unit_of "$run")\` ended. The check for private text refused what it left or could not run, so read it on devbox in \`~/.local/state/update-fixer/runs/$(basename "$run")/withheld.md\`.

$(<"$run/result")"
  fi
  comment_once "$run" final "$text"
}

# finish RUN TEXT: stops the run's agent; the confirmed stop ends the run's
# claim on the one agent slot. A failing cleanup after the stop is counted in
# errors and retried at the next timer run, and blocks nothing. TEXT goes to
# RUN/final.md, for post_final. The first RESULT line, which this script wrote,
# goes to RUN/result and alone decides what follows the run.
finish() {
  local run=$1 text=$2 result
  if [[ ! -s $run/final.md ]]; then
    result=$(grep -m1 '^RESULT: ' <<<"$text") || result="RESULT: none"
    put "$run/result" "$result" && put "$run/final.md" "$text" || return
  fi
  put "$run/phase" finishing
  stop_agent "$run" || return 0
  record_usage "$run" || printf 'update-fixer: could not record the tokens of %s\n' "$run" >&2
  if ! cleanup "$run"; then
    errors=$((errors + 1))
    printf 'update-fixer: cleanup of %s failed, tried again at the next run\n' "$run" >&2
  fi
}

# fetch_commit RUN: puts the commit of the agent's bundle on the run's branch in
# the checkout. Returns 1 when the bundle holds no commit this script accepts
# and 2 when the bundle or main cannot be fetched. Git takes a file that starts
# with "gitdir:" for a link to a repository, so only a bundle's first line passes.
fetch_commit() {
  local run=$1 branch
  branch=refs/heads/$(<"$run/branch")
  take "$run" commit.bundle "$bundle_max" && git -C "$checkout" fetch -q origin || return 2
  LC_ALL=C grep -qaxE -m1 '# v[23] git bundle' < <(head -c 32 "$run/commit.bundle" | head -n 1) || return 1
  bounded git -C "$checkout" -c fetch.fsckObjects=true -c pack.threads=1 -c maintenance.auto=false fetch -q --no-prune --no-tags \
    --no-recurse-submodules --no-write-fetch-head "$run/commit.bundle" "+HEAD:$branch" >>"$run/push.log" 2>&1 || return 1
  # A small bundle can unpack to a lot.
  if ! bounded git -C "$checkout" rev-list --objects --no-object-names "origin/main..$branch" |
    bounded git -C "$checkout" cat-file --batch-check='%(objectsize)' |
    awk -v max="$unpacked_max" '{ total += $1 } END { exit total > max }'; then
    git -C "$checkout" update-ref -d "$branch"
    return 1
  fi
}

# reasons TEXT: what a check printed, which can hold words of the commit, for the issue.
reasons() { printf '%s\n' "$1" | head -n 10 | tr -cd '[:alnum:]._/: \n-' | cut -c1-200 | sed 's/^/    /'; }

# rebase_and_check RUN: puts the run's one commit on the fetched origin/main
# without a checkout, so no code of the branch runs before the check of what it
# changes, and writes the checked commit to RUN/candidate and the run's branch.
# Returns 1 with the reason in land_text when the commit may not land, 2 when
# main cannot be fetched, and 3 when the commit cannot be checked, as when GitHub
# does not answer.
rebase_and_check() {
  local run=$1 branch onto tip count tree candidate refused rc=0
  branch=refs/heads/$(<"$run/branch")
  git -C "$checkout" fetch -q origin || return 2
  onto=$(git -C "$checkout" rev-parse origin/main) &&
    tip=$(git -C "$checkout" rev-parse --verify -q "$branch^{commit}") &&
    count=$(bounded git -C "$checkout" rev-list --count "$onto..$tip") || return 3
  if [[ $count == 0 ]]; then
    land_text="RESULT: nothing to fix (main already holds the same change)"
    return 1
  fi
  if [[ $count != 1 ]]; then
    land_text="RESULT: failed (the branch holds $count commits instead of one)"
    return 1
  fi
  tree=$(bounded git -C "$checkout" merge-tree --write-tree --no-messages --merge-base="$tip^" "$onto" "$tip" 2>>"$run/push.log") || rc=$?
  if ((rc == 1)); then
    land_text="RESULT: failed (the commit conflicts with main)"
    return 1
  fi
  ((rc == 0)) || return 3
  if [[ $tree == "$(git -C "$checkout" rev-parse "$onto^{tree}")" ]]; then
    land_text="RESULT: nothing to fix (main already holds the same change)"
    return 1
  fi
  candidate=$(git -C "$checkout" log -1 --format=%B "$tip" | git -C "$checkout" commit-tree "$tree" -p "$onto" -F -) || return 3
  refused=$(cd "$checkout" && bounded update-fix-check "$(cat "$run/kind" 2>/dev/null || echo patch)" "$(<"$run/item")" "$run/issue.md" "$onto" "$candidate") || rc=$?
  case $rc in
    0) ;;
    1)
      land_text="RESULT: refused (the commit changes more than this run may)

$(reasons "$refused")"
      return 1
      ;;
    124 | 137)
      land_text="RESULT: refused (the check of what the commit changes ran into its time limit)"
      return 1
      ;;
    *) return 3 ;;
  esac
  # The limits of bounded are too small for a download of nixpkgs.
  refused=$(cd "$checkout" && timeout -k 10 "$source_seconds" update-fix-source "$onto" "$candidate" 2>>"$run/push.log") || rc=$?
  if ((rc == 1)); then
    land_text="RESULT: refused (the moved input does not come from its upstream)

$(reasons "$refused")"
    return 1
  fi
  ((rc == 0)) && git -C "$checkout" update-ref "$branch" "$candidate" && put "$run/candidate" "$candidate" || return 3
}

# gate_candidate RUN: runs the pre-push checks of the checked commit in
# update-fixer-gate@RUN.service, which ends with them (update-fixer-gate.sh).
# Returns 1 when they reject the commit, also by their time limit, and 3 when
# they did not begin, as when GitHub does not answer the clone. Only the unit's
# result decides that they passed.
gate_candidate() {
  local run=$1 unit folder candidate rc=0
  unit=update-fixer-gate@$(basename "$run").service
  folder=$(gate_folder "$run")
  candidate=$(<"$run/candidate")
  git -C "$checkout" bundle create -q "$run/candidate.bundle" "$candidate^..refs/heads/$(<"$run/branch")" || return 3
  # A timer run that was cut off leaves its unit behind.
  systemctl --no-ask-password stop "$unit" || return 3
  drop_folder "$folder" && as_agent mkdir -- "$folder" || return 3
  tar -C "$run" -c candidate.bundle branch | as_agent tar -C "$folder" -x || return 3
  systemctl --no-ask-password start "$unit" || rc=1
  # A failed start can return while the unit still stops its processes.
  systemctl --no-ask-password stop "$unit" || return 3
  read_out "$folder/gate.log" 65536 tail || true
  if ((rc == 1)) && ! as_agent test -f "$folder/checks-began"; then rc=3; fi
  drop_folder "$folder" || printf 'update-fixer: could not remove %s\n' "$folder" >&2
  return "$rc"
}

# drop_folder FOLDER: removes a folder of the agent's user.
drop_folder() {
  # shellcheck disable=SC2016 # the agent's shell expands these
  as_agent bash -c '[[ ! -d $1 ]] || chmod -R u+w -- "$1"; rm -rf -- "$1"' bash "$1"
}

# push_candidate RUN: pushes the checked commit from a worktree of main, whose
# devenv shell holds the pre-push hook. The hook runs main's code: it scans the
# pushed commit for private values and encrypted files, and its other checks
# read the worktree, so those of the commit ran in gate_candidate.
push_candidate() {
  local branch path
  branch=$(push_branch_of "$1")
  path=$(worktree_of "$branch") || return
  if [[ -n $path ]]; then
    git -C "$path" reset -q --hard origin/main || return
  else
    ! git -C "$checkout" rev-parse -q --verify "refs/heads/$branch" >/dev/null || git -C "$checkout" branch -q -D "$branch" || return
    path=$(wt -C "$checkout" switch --create "$branch" --base origin/main --no-cd --format json | jq -er .path) || return
  fi
  direnv exec "$path" git -C "$path" push origin "$(<"$1/candidate"):refs/heads/main"
}

# candidate_on_main RUN: whether the fetched main holds the commit that the
# script checked last. Returns 1 when it does not and 2 when git cannot tell.
candidate_on_main() {
  [[ -s $1/candidate ]] || return 1
  git -C "$checkout" fetch -q origin || return 2
  git -C "$checkout" merge-base --is-ancestor "$(<"$1/candidate")" origin/main || return $(($? == 1 ? 1 : 2))
}

# main_moved RUN: whether main is no longer the parent of the checked commit.
main_moved() { [[ $(git -C "$checkout" rev-parse origin/main) != "$(git -C "$checkout" rev-parse "$(<"$1/candidate")^")" ]]; }

# try_to_land RUN: one try to check and push the run's commit. Returns 1 with the
# reason in land_text when it may not land, 2 when main cannot be fetched, 3 when
# the commit could not be checked, and 4 when main moved meanwhile.
try_to_land() {
  local run=$1 pushes rc=0
  pushes=$(cat "$run/pushes" 2>/dev/null || echo 0)
  if ((pushes >= pushes_max)); then
    land_text="RESULT: failed (the checks or the push were cut off $pushes times)"
    return 1
  fi
  # The count is on disk, so a run that is cut off from here on stays within the limit.
  put "$run/pushes" $((pushes + 1))
  rebase_and_check "$run" || rc=$?
  if ((rc != 0)); then
    put "$run/pushes" "$pushes"
    return "$rc"
  fi
  gate_candidate "$run" >>"$run/push.log" 2>&1 || rc=$?
  if ((rc == 1)); then
    land_text="RESULT: failed (the pre-push checks rejected the commit or ran into their time limit)"
    return 1
  elif ((rc != 0)); then
    put "$run/pushes" "$pushes"
    return "$rc"
  fi
  git -C "$checkout" fetch -q origin || return 2
  # The push of a commit on an old main would fail after the hook ran.
  if ! main_moved "$run"; then
    if push_candidate "$run" >>"$run/push.log" 2>&1; then return 0; fi
    candidate_on_main "$run" || rc=$?
    ((rc == 1)) || return "$rc"
    if ! main_moved "$run"; then
      land_text="RESULT: failed (the pre-push hook or the push failed)"
      return 1
    fi
  fi
  put "$run/pushes" "$pushes"
  return 4
}

# land_later RUN COUNTER MAX WAIT: leaves a commit to a later timer run, WAIT
# seconds from now and twice as long after each further time. Returns 1 when
# COUNTER, which is on disk, reached MAX.
land_later() {
  local run=$1 counter=$2 count
  count=$(($(cat "$run/$counter" 2>/dev/null || echo 0) + 1))
  put "$run/$counter" "$count"
  ((count < $3)) || return 1
  put "$run/land-at" $(($(date +%s) + ($4 << (count - 1))))
}

# land RUN: pushes the commit of a run whose report says it is ready and whose
# agent is stopped, with one try in each timer run. Only the checked commit in
# RUN/candidate counts as pushed, so a run cut off between the push and its
# record does not push again. The run keeps the agent slot meanwhile.
land() {
  local run=$1 name rc=0
  name=$(unit_of "$run")
  put "$run/phase" landing
  [[ ! -e $run/land-at ]] || (($(date +%s) >= $(<"$run/land-at"))) || return 0
  candidate_on_main "$run" || rc=$?
  if ((rc == 1)); then
    rc=0
    try_to_land "$run" || rc=$?
  fi
  case $rc in
    0)
      touch "$run/pushed"
      finish "$run" "The fix of the agent \`$name\` is on \`main\`.

$(report_text "$run/report.md" "RESULT: pushed $(<"$run/candidate")")"
      return
      ;;
    1) ;;
    3)
      errors=$((errors + 1))
      if land_later "$run" unchecked "$attempts_max" "$retry_backoff"; then
        printf 'update-fixer: the commit of %s could not be checked; %s says why, and it is tried again later\n' "$name" "$run/push.log" >&2
        return
      fi
      land_text="RESULT: failed (the commit could not be checked in $attempts_max tries)"
      ;;
    4)
      if land_later "$run" moved "$moves_max" 0; then
        printf 'update-fixer: main moved while the commit of %s was checked; the next run tries again\n' "$name" >&2
        return
      fi
      land_text="RESULT: failed (main moved during each of $moves_max tries)"
      ;;
    *)
      errors=$((errors + 1))
      printf 'update-fixer: cannot tell whether %s can be pushed; tried again at the next run\n' "$name" >&2
      return
      ;;
  esac
  finish "$run" "The commit of the fixing agent \`$name\` was not pushed. The branch \`$(<"$run/branch")\` in omer's checkout on devbox holds it, and the log is there in \`~/.local/state/update-fixer/runs/$(basename "$run")/push.log\`.

$land_text"
}

# retry_later RUN FINAL: an infrastructure failure ended one attempt. The run
# tries again after a backoff while attempts are left, otherwise it finishes
# with FINAL.
retry_later() {
  local run=$1 final=$2 attempts when
  attempts=$(cat "$run/attempts" 2>/dev/null || echo 0)
  if ((attempts >= attempts_max)); then
    finish "$run" "$final"
    return
  fi
  when=$(($(date +%s) + (retry_backoff << (attempts > 0 ? attempts - 1 : 0))))
  put "$run/retry-at" "$when"
  if ! comment_once "$run" "retry-$attempts" "$final A new agent starts at the next timer run after $(date -u -d "@$when" '+%H:%M UTC'), attempt $((attempts + 1)) of $attempts_max."; then
    errors=$((errors + 1))
    return 0
  fi
  put "$run/phase" starting
}

# check_run RUN: waits while the agent runs, and stops it at the deadline. The
# report is untrusted text, read once no process of the agent is left.
check_run() {
  local run=$1 name rc=0
  name=$(unit_of "$run")
  if agent_runs "$run" && ! past_deadline "$run"; then return; fi
  stop_agent "$run" || return 0
  take "$run" report.md "$report_max" || rc=2
  if ((rc == 0)) && [[ $(head -n 1 "$run/report.md") == 'RESULT: ready' ]]; then
    fetch_commit "$run" || rc=$?
    case $rc in
      0) land "$run" ;;
      1)
        finish "$run" "The fixing agent \`$name\` reported a fix, but left no commit that update-fixer accepts.

RESULT: failed (no commit)"
        ;;
    esac
  elif ((rc == 0)) && [[ -s $run/report.md ]]; then
    finish "$run" "The fixing agent \`$name\` finished on devbox.

$(report_text "$run/report.md")"
  elif ((rc == 0)) && past_deadline "$run"; then
    finish "$run" "The fixing agent \`$name\` wrote no report within $((deadline / 60)) minutes. $(transcript_note "$run")"
  elif ((rc == 0)); then
    retry_later "$run" "The fixing agent \`$name\` ended without a report. $(transcript_note "$run")"
  fi
  if ((rc == 2)); then
    errors=$((errors + 1))
    printf 'update-fixer: cannot read what %s left; tried again at the next run\n' "$name" >&2
  fi
}

transcript_note() {
  echo "Its output is on devbox in \`$(agent_folder "$1")/claude.log\`, with the transcripts under \`.claude/projects/\` beside it."
}

# pick_account: prints the first account with room for the model of those whose
# token the agent's user holds, or the first token's account when the usage or
# the order cannot be read, and nothing when none has room. Returns 1 when the
# folder of the tokens cannot be read and 2 when it holds none.
pick_account() {
  local tokens order
  tokens=$(as_agent find "$token_folder/" -maxdepth 1 -type f -size +0 -printf '%f\n') || return 1
  [[ -n $tokens ]] || return 2
  if ! claude-tools usage --quiet --max-age 300 >/dev/null 2>&1 ||
    ! order=$(claude-tools usage --order --model "$model" 2>/dev/null); then
    order=$tokens
  fi
  grep -m1 -xF -f <(printf '%s\n' "$tokens") <<<"$order" || true
}

# hand_over RUN ACCOUNT: writes the brief and what the agent reads into the
# agent's folder, and points the unit's credential at the account's token.
hand_over() {
  local run=$1 folder
  folder=$(agent_folder "$run")
  { cat "$briefs/$(cat "$run/kind" 2>/dev/null || echo patch).md" && echo && cat "$briefs/land.md"; } |
    sed -e "s|@ISSUE@|$(<"$run/issue")|g" -e "s|@INPUT@|$(<"$run/item")|g" -e "s|@CLONE@|$folder/nixos-config|g" \
      -e "s|@BRANCH@|$(<"$run/branch")|g" -e "s|@REPORT@|$folder/report.md|g" -e "s|@ISSUE_TEXT@|$folder/issue.md|g" \
      -e "s|@STOP_AT@|$(date -d "+$deadline seconds" '+%F %H:%M %Z')|g" \
      -e "s|@REPORT_BY@|$(date -d "+$((deadline - report_margin)) seconds" '+%F %H:%M %Z')|g" \
      >"$run/brief.md" &&
    printf '%s %s\n' "$model" "$(<"$run/branch")" >"$run/session" &&
    as_agent ln -sfn -- "$token_folder/$2" "$agent_home/run-tokens/$(basename "$run")" &&
    as_agent mkdir -p -- "$folder" &&
    tar -C "$run" -c brief.md issue.md session | as_agent tar -C "$folder" -x
}

# start_agent RUN: one attempt to start the run's agent. A failed start, a wait
# for an account that ran out and an agent that ended without a report each use
# one of attempts_max attempts, and the next one waits for RUN/retry-at.
start_agent() {
  local run=$1 name attempts account since rc=0 suffix='' wait_key=waiting
  name=$(unit_of "$run")
  attempts=$(cat "$run/attempts" 2>/dev/null || echo 0)
  [[ ! -e $run/retry-at ]] || (($(date +%s) >= $(<"$run/retry-at"))) || return 0
  ((attempts == 0)) || wait_key=waiting-$attempts
  account=$(pick_account) || rc=$?
  if ((rc != 0)); then
    errors=$((errors + 1))
    if ((rc == 1)); then
      printf 'update-fixer: cannot read %s; tried again at the next run\n' "$token_folder" >&2
    else
      printf 'update-fixer: %s holds no Claude token (docs/devbox.md, Update fixer)\n' "$token_folder" >&2
      comment_once "$run" no-token "The fixing agent \`$name\` has not started: its user has no Claude token on devbox. The section \"Update fixer\" of \`docs/devbox.md\` says how to add one." || true
    fi
    return
  fi
  if [[ -z $account ]]; then
    since=$(cat "$run/wait-since" 2>/dev/null || stat -c %Y "$run/issue")
    if (($(date +%s) - since > account_wait_max)); then
      attempts=$((attempts + 1))
      put "$run/attempts" "$attempts"
      if ((attempts >= attempts_max)); then
        finish "$run" "The fixing agent \`$name\` did not start: no Claude account whose token it holds had room for it in $attempts waits of $((account_wait_max / 3600)) hours."
      else
        put "$run/wait-since" "$(date +%s)"
        put "$run/retry-at" $(($(date +%s) + (retry_backoff << (attempts - 1))))
      fi
    else
      comment_once "$run" "$wait_key" "The fixing agent \`$name\` has not started yet: no Claude account whose token it holds has room for it. It tries again at each timer run for up to $((account_wait_max / 3600)) hours."
    fi
    return
  fi
  if ! hold_reboot; then
    printf 'update-fixer: an update or a reboot of this host is under way, so %s starts later\n' "$name" >&2
    return
  fi
  attempts=$((attempts + 1))
  put "$run/attempts" "$attempts"
  ((attempts == 1)) || suffix=-$attempts
  if hand_over "$run" "$account" 2>>"$run/start.log"; then
    # The phase changes first, so a run cut off here starts no second agent.
    rm -f "$run/stopped" "$run/retry-at"
    touch "$run/started"
    put "$run/phase" started
    if systemctl --no-ask-password start "$name" 2>>"$run/start.log"; then
      comment_once "$run" "started$suffix" "A fixing agent started on devbox: \`$name\`, as the user \`update-fixer\`. Its result follows here. This is attempt $attempts of $attempts_max."
      return
    fi
    put "$run/phase" starting
  fi
  if ((attempts >= attempts_max)); then
    finish "$run" "The fixing agent \`$name\` could not start on devbox after $attempts attempts. The log is on devbox in \`~/.local/state/update-fixer/runs/$(basename "$run")/start.log\`."
  else
    put "$run/retry-at" $(($(date +%s) + (retry_backoff << (attempts - 1))))
  fi
}

# trusted_posts NUMBER: the body and comments of issue NUMBER that the
# workflow's account or the repository's owner wrote, as a JSON array.
trusted_posts() {
  gh issue view "$1" -R "$repo" --json author,body,comments | jq --arg owner "$owner" '
    def trusted: . == "app/github-actions" or . == "github-actions" or . == $owner;
    [(select(.author.login | trusted) | .body), (.comments[] | select(.author.login | trusted) | .body)]'
}

# unfixed_lately NUMBER: whether a run for issue NUMBER ended without a push or
# a "nothing to fix" result within the last day.
unfixed_lately() {
  local run
  for run in "$runs/$1"-*/; do
    [[ -s $run/final.md ]] || continue
    (($(date +%s) - $(stat -c %Y "$run/final.md") < retry_after)) || continue
    landed "$run" || return 0
  done
  return 1
}

# A run holds the one agent slot until its agent is confirmed gone: while it
# waits to start or retry, while its agent runs, while its commit lands, and
# while a stop is unconfirmed. A run that only has cleanup left holds nothing.
active=false
for run in "$runs"/*/; do
  run=${run%/}
  [[ -d $run ]] || continue
  if [[ $run == *.new ]]; then
    printf 'update-fixer: a timer run was cut off while it made %s; it is made again\n' "$run" >&2
    rm -rf -- "$run"
    continue
  fi
  phase=$(cat "$run/phase" 2>/dev/null) || phase=
  if [[ $phase != "done" && $phase != "" && (! -e $run/agent-user || -e $run/receipt.json) ]]; then
    active=true
    errors=$((errors + 1))
    printf 'update-fixer: %s belongs to the update-fixer that started agents as this user; stop its agent, then remove it\n' "$run" >&2
    continue
  fi
  # finish was cut off after it settled the result.
  if [[ $phase != "done" && -s $run/result && -s $run/final.md ]]; then phase=finishing; fi
  case $phase in
    starting) start_agent "$run" ;;
    started) check_run "$run" ;;
    landing) land "$run" ;;
    finishing) finish "$run" "" ;;
    "done") continue ;;
    *)
      errors=$((errors + 1))
      printf 'update-fixer: %s has the unknown phase "%s"; check that no unit of it runs, then remove it\n' "$run" "$phase" >&2
      continue
      ;;
  esac
  case $(<"$run/phase") in
    starting | started | landing) active=true ;;
    finishing) [[ -e $run/stopped ]] || active=true ;;
  esac
done
if $active; then
  exit $((errors > 0))
fi

issues=$(gh issue list -R "$repo" --label update-held --state open --limit 100 --json number --jq '.[].number')
inputs=$(git -C "$checkout" show origin/main:flake.lock | jq -r '.nodes.root.inputs | keys[]')
while read -r number; do
  [[ -n $number ]] || continue
  posts=$(trusted_posts "$number")
  warning=$(jq -r 'map(select(startswith("<!-- update-held "))) | last // ""' <<<"$posts")
  mark=$(head -n 1 <<<"$warning")
  read -r _ _ kind item hash _ <<<"$mark"
  if [[ ${kind:-} != patch && ${kind:-} != eval ]]; then
    continue
  fi
  if ! [[ $hash =~ ^[0-9a-f]{16}$ ]] || ! grep -qxF -- "$item" <<<"$inputs"; then
    echo "update-fixer: issue $number has a malformed $kind warning; skipped" >&2
    continue
  fi
  run=$runs/$number-$hash
  [[ ! -e $run ]] || continue
  if unfixed_lately "$number"; then
    echo "update-fixer: issue $number had a run without a fix in the last $((retry_after / 3600)) hours; skipped" >&2
    continue
  fi
  mkdir "$run.new"
  printf '%s\n' "$warning" >"$run.new/issue.md"
  echo "$number" >"$run.new/issue"
  echo "$item" >"$run.new/item"
  echo "$kind" >"$run.new/kind"
  echo update-fixer >"$run.new/agent-user"
  echo "fix/update-held-$number-${hash:0:8}" >"$run.new/branch"
  echo starting >"$run.new/phase"
  mv "$run.new" "$run"
  start_agent "$run"
  break
done <<<"$issues"
exit $((errors > 0))
