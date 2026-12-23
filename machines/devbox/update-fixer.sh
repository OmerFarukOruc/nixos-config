#!/usr/bin/env bash
# usage: update-fixer BRIEFS
# Starts one fixing agent in Core for the newest patch or eval warning of an
# open update-held issue of nixos-config, from the templates KIND.md and
# land.md in the folder BRIEFS, and posts its result, a block, a missed
# deadline or a failed start on the issue. The agent only commits: once it
# reports that its commit is ready and is stopped, this script checks with
# update-fix-check that the commit changes nothing the run may not change, and
# pushes it to main through the pre-push hook. A start that fails, a wait for an
# account that ends, and an agent that ends without a report each use one of
# attempts_max attempts, with a backoff between them, after the run's branch and
# origin/main are checked for a push that run already made.
set -euo pipefail

briefs=${1:?usage: update-fixer BRIEFS}
repo=OmerFarukOruc/nixos-config
owner=${repo%%/*}
checkout=$HOME/Desktop/workspace/nixos-config
runs=${STATE_DIRECTORY:?}/runs
model=claude-sonnet-5-6
deadline=$((120 * 60))
report_margin=$((20 * 60))
retry_after=$((24 * 3600))
account_wait_max=$((24 * 3600))
api_key_env=${XDG_RUNTIME_DIR:?}/infisical-agent/update-fixer.env
attempts_max=3
pushes_max=3
retry_backoff=$((30 * 60))
errors=0
mkdir -p "$runs"

comment_once() {
  local run=$1 key=$2 text=$3
  [[ ! -e $run/posted-$key ]] || return 0
  gh issue comment "$(<"$run/issue")" -R "$repo" --body "$text" >/dev/null || return
  touch "$run/posted-$key"
}

# agent_state NAME: gone (finished or unknown to Core), exited (the terminal is
# live but no program runs in front of its shell, as after the agent quits),
# or the agent's status such as working, idle or blocked.
agent_state() {
  local out rc
  if out=$(hc get "$1" --json 2>&1); then
    jq -er --arg name "$1" 'select(.name == $name) |
      if .state == "finished" then "gone"
      elif .state == "live" and .pid != null and (.foreground.pid // .pid) == .pid then "exited"
      elif .state == "live" then .status.state // "unknown" else empty end' <<<"$out"
  else
    rc=$?
    [[ $rc == 3 ]] && jq -er 'select(.error.kind == "not_found") | "gone"' <<<"$out"
  fi
}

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

# cleanup RUN: the steps that need no agent. A failure leaves the phase at
# finishing for the next timer run.
cleanup() {
  local run=$1
  comment_once "$run" final "$(<"$run/final.md")" &&
    start_workflow "$run" &&
    remove_worktree "$(<"$run/branch")" &&
    echo "done" >"$run/phase"
}

# past_deadline RUN: whether the run's agent started more than deadline seconds ago.
past_deadline() {
  [[ -e $1/started ]] && (($(date +%s) - $(stat -c %Y "$1/started") > deadline))
}

# stop_agent RUN NAME [ARGS...]: stops the agent and succeeds once Core confirms
# it gone. Without --force, claude-tools refuses an agent that is working or
# waits at a question.
stop_agent() {
  local run=$1 name=$2 state task
  state=$(agent_state "$name") || return 1
  if [[ $state != gone ]]; then
    task=$(jq -er '.task | select(type=="string" and length>0)' "$run/receipt.json") || return 1
    claude-tools agent stop "${@:3}" --task "$task" "$name" >/dev/null || return 1
    [[ $(agent_state "$name") == gone ]] || return 1
  fi
}

# confirm_stopped RUN: stops the run's agent and records the confirmed stop in
# RUN/stopped. After the deadline the stop is forced, and a forced stop that
# fails counts in errors.
confirm_stopped() {
  local run=$1 name force=()
  [[ ! -e $run/stopped ]] || return 0
  name=$(<"$run/name")
  if [[ -e $run/receipt.json || -e $run/started ]]; then
    ! past_deadline "$run" || force=(--force)
    if ! stop_agent "$run" "$name" "${force[@]}"; then
      ((${#force[@]} == 0)) || errors=$((errors + 1))
      return 1
    fi
  fi
  touch "$run/stopped"
}

# record_usage RUN: writes RUN/usage.json with the run's minutes since its last
# agent started, its result, and its tokens by model, of every session in the
# run's worktree with their subagents. The transcripts repeat a message for each
# of its content blocks, so the last row of a message ID counts.
record_usage() {
  local run=$1 path started
  [[ ! -e $run/usage.json && -e $run/path ]] || return 0
  path=$(<"$run/path")
  started=$(stat -c %Y "$run/started" 2>/dev/null || date +%s)
  find -H "$HOME/.claude/projects/${path//[^a-zA-Z0-9]/-}" -name '*.jsonl' -exec cat {} + 2>/dev/null |
    jq -nR --argjson minutes "$((($(date +%s) - started) / 60))" --arg attempts "$(cat "$run/attempts" 2>/dev/null)" \
      --arg result "$(grep -m1 '^RESULT: ' "$run/final.md")" '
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

# finish RUN TEXT: stops the run's agent; the confirmed stop ends the run's
# claim on the one agent slot. A failing cleanup after the stop is counted in
# errors and retried at the next timer run, and blocks nothing.
finish() {
  local run=$1 text=$2
  [[ -s $run/final.md ]] || printf '%s\n' "$text" >"$run/final.md"
  echo finishing >"$run/phase"
  confirm_stopped "$run" || return 0
  record_usage "$run" || printf 'update-fixer: could not record the tokens of %s\n' "$run" >&2
  if ! cleanup "$run"; then
    errors=$((errors + 1))
    printf 'update-fixer: cleanup of %s failed, tried again at the next run\n' "$run" >&2
  fi
}

# pushed_commit RUN: prints a commit of the run's branch that origin/main
# holds, and returns 1 when there is none and 2 when git cannot tell. A commit
# of the run is a branch reflog entry made by commit, or by a rebase that
# changed the branch (its subject names the commit it was rebased onto, which a
# rebase that dropped every commit of the branch would leave as the tip). The
# commit is on main when main contains it or holds a commit with the same patch,
# as after the brief's rebase before the push; once a rebase that dropped every
# commit was seen, older entries count only when main contains them. A reset
# back to main leaves no such entry.
pushed_commit() {
  local branch remote log sha subject onto ancestor cherry ref dropped=0
  branch=$(<"$1/branch")
  git -C "$checkout" fetch -q origin || return 2
  remote=$(git -C "$checkout" ls-remote origin refs/heads/main | cut -f1) || return 2
  [[ -n $remote ]] && git -C "$checkout" cat-file -e "$remote^{commit}" || return 2
  ref=0
  git -C "$checkout" show-ref --quiet --verify "refs/heads/$branch" || ref=$?
  ((ref == 0)) || return $((ref == 1 ? 1 : 2))
  log=$(git -C "$checkout" reflog show --format='%H %gs' "refs/heads/$branch") || return 2
  while read -r sha subject; do
    case $subject in
      commit*) ;;
      'rebase (finish)'*)
        onto=${subject##* onto }
        if [[ $sha == "$onto" ]]; then
          dropped=1
          continue
        fi
        ;;
      *) continue ;;
    esac
    git -C "$checkout" cat-file -e "$sha^{commit}" 2>/dev/null || continue
    ancestor=0
    git -C "$checkout" merge-base --is-ancestor "$sha" "$remote" || ancestor=$?
    case $ancestor in
      0)
        printf '%s\n' "$sha"; return 0
        ;;
      1) ;;
      *) return 2 ;;
    esac
    ((dropped == 0)) || continue
    cherry=$(git -C "$checkout" cherry "$remote" "$sha") || return 2
    if grep -q "^- $sha" <<<"$cherry"; then
      git -C "$checkout" log --cherry-mark --right-only --format='%m %H' "$sha...$remote" | sed -n '/^= /{s///p;q;}'
      return 0
    fi
  done <<<"$log"
  return 1
}

# push_found RUN NAME: sets pushed_text when the run's branch was pushed, and
# returns 0 then, 1 when it was not, and 2 when git cannot tell, which counts in
# errors and holds the run for the next timer run without using an attempt.
push_found() {
  local sha rc=0
  sha=$(pushed_commit "$1") || rc=$?
  if ((rc == 0)); then
    pushed_text="The fixing agent \`$2\` left no report, but its commit is on \`main\`.

RESULT: pushed $sha"
  elif ((rc == 2)); then
    errors=$((errors + 1))
    printf 'update-fixer: cannot tell whether %s pushed; tried again at the next run\n' "$2" >&2
  fi
  return "$rc"
}

# rebase_and_check RUN WORKTREE: puts the run's one commit on the fetched
# origin/main, checks what it changes before any code of the branch runs, and
# writes the checked commit to RUN/candidate. Returns 1 with the reason in
# land_text when the commit may not land, and 2 when git cannot tell.
rebase_and_check() {
  local run=$1 path=$2 changes count refused rc=0
  changes=$(git -C "$path" status --porcelain) && git -C "$path" fetch -q origin &&
    count=$(git -C "$path" rev-list --count origin/main..HEAD) || return 2
  if [[ -n $changes ]]; then
    land_text="RESULT: failed (the worktree holds changes that are not committed)"
    return 1
  fi
  if [[ $count != 1 ]]; then
    land_text="RESULT: failed (the branch holds $count commits instead of one)"
    return 1
  fi
  if ! git -C "$path" rebase -q origin/main >>"$run/push.log" 2>&1; then
    git -C "$path" rebase --abort >>"$run/push.log" 2>&1 || true
    land_text="RESULT: failed (the commit conflicts with main)"
    return 1
  fi
  count=$(git -C "$path" rev-list --count origin/main..HEAD) || return 2
  if [[ $count == 0 ]]; then
    land_text="RESULT: nothing to fix (main already holds the same change)"
    return 1
  fi
  refused=$(cd "$path" && update-fix-check "$(cat "$run/kind" 2>/dev/null || echo patch)" "$(<"$run/item")" "$run/issue.md" origin/main HEAD) || rc=$?
  case $rc in
    0) git -C "$path" rev-parse HEAD >"$run/candidate" || return 2 ;;
    1)
      land_text="RESULT: refused (the commit changes more than this run may)

$(printf '%s\n' "$refused" | head -n 10 | tr -cd '[:alnum:]._/: \n-' | cut -c1-200 | sed 's/^/    /')"
      return 1
      ;;
    *) return 2 ;;
  esac
}

# candidate_on_main RUN: whether the fetched main holds the commit that the
# script checked last. Returns 1 when it does not and 2 when git cannot tell.
candidate_on_main() {
  [[ -s $1/candidate ]] || return 1
  git -C "$checkout" fetch -q origin || return 2
  git -C "$checkout" merge-base --is-ancestor "$(<"$1/candidate")" origin/main || return $(($? == 1 ? 1 : 2))
}

# land RUN: pushes the commit of a run whose report says it is ready. Only the
# checked commit in RUN/candidate counts as pushed, so a run cut off between
# the push and its record does not push again, and an earlier version of the
# commit on main is not taken for it. The run keeps the agent slot meanwhile.
land() {
  local run=$1 name branch path pushes rc=0
  name=$(<"$run/name")
  branch=$(<"$run/branch")
  echo landing >"$run/phase"
  confirm_stopped "$run" || return 0
  candidate_on_main "$run" || rc=$?
  if ((rc == 1)); then
    path=$(worktree_of "$branch") || rc=2
    if ((rc == 1)) && [[ -z $path ]]; then
      finish "$run" "The worktree of the fixing agent \`$name\` is gone, so its commit was not pushed.

RESULT: failed (no worktree)"
      return
    fi
    # The count is on disk, so a run cut off during a push stays within the limit.
    pushes=$(cat "$run/pushes" 2>/dev/null || echo 0)
    while ((rc == 1 && pushes < pushes_max)); do
      rc=0
      rebase_and_check "$run" "$path" || rc=$?
      if ((rc == 1)); then
        finish "$run" "The commit of the fixing agent \`$name\` was not pushed. Its branch \`$branch\` stays on devbox.

$land_text"
        return
      fi
      ((rc == 0)) || break
      echo $((++pushes)) >"$run/pushes"
      if direnv exec "$path" git -C "$path" push origin "$(<"$run/candidate"):refs/heads/main" >>"$run/push.log" 2>&1; then break; fi
      # The push failed: only a main that moved meanwhile is worth another try.
      candidate_on_main "$run" || rc=$?
      if ((rc == 1)) && git -C "$path" merge-base --is-ancestor origin/main HEAD; then break; fi
    done
    if ((rc == 1)); then
      finish "$run" "The push of the fixing agent \`$name\` failed. Its branch \`$branch\` stays on devbox, and the log is there in \`~/.local/state/update-fixer/runs/$(basename "$run")/push.log\`.

RESULT: failed (the pre-push checks or the push failed)"
      return
    fi
  fi
  if ((rc != 0)); then
    errors=$((errors + 1))
    printf 'update-fixer: cannot tell whether %s can be pushed; tried again at the next run\n' "$name" >&2
    return
  fi
  touch "$run/pushed"
  finish "$run" "The fix of the agent \`$name\` is on \`main\`.

$(report_text "$run/report.md" "RESULT: pushed $(<"$run/candidate")")"
}

# retry_later RUN FINAL: an infrastructure failure ended one attempt. The run
# tries again after a backoff while attempts are left, otherwise it finishes
# with FINAL.
retry_later() {
  local run=$1 final=$2 attempts name when
  attempts=$(cat "$run/attempts" 2>/dev/null || echo 0)
  if ((attempts >= attempts_max)); then
    finish "$run" "$final"
    return
  fi
  when=$(($(date +%s) + (retry_backoff << (attempts > 0 ? attempts - 1 : 0))))
  echo "$when" >"$run/retry-at"
  if [[ -e $run/receipt.json ]]; then
    mkdir -p "$run/attempt-$attempts"
    mv "$run/receipt.json" "$run/attempt-$attempts/"
    mv -f "$run/started" "$run/attempt-$attempts/" 2>/dev/null || true
    name=$(<"$run/name")
    echo "${name%%-r[0-9]*}-r$((attempts + 1))" >"$run/name"
  fi
  if ! comment_once "$run" "retry-$attempts" "$final A new agent starts at the next timer run after $(date -u -d "@$when" '+%H:%M UTC'), attempt $((attempts + 1)) of $attempts_max."; then
    errors=$((errors + 1))
    return 0
  fi
  echo starting >"$run/phase"
}

check_run() {
  local run=$1 name state rc=0
  name=$(<"$run/name")
  state=$(agent_state "$name") || state=unknown
  if [[ -s $run/report.md && $(head -n 1 "$run/report.md") == 'RESULT: ready' ]]; then
    land "$run"
    return
  fi
  if [[ -s $run/report.md ]]; then
    finish "$run" "The fixing agent \`$name\` finished on devbox.

$(report_text "$run/report.md")"
    return
  fi
  if past_deadline "$run" || [[ $state == gone || $state == exited ]]; then
    push_found "$run" "$name" || rc=$?
    case $rc in
      0) finish "$run" "$pushed_text" ;;
      1)
        if past_deadline "$run"; then
          finish "$run" "The fixing agent \`$name\` wrote no report within $((deadline / 60)) minutes. Cleanup waits for a confirmed stop. Its session transcript is on devbox under \`~/.claude*/projects/\`."
        elif [[ $state == exited ]] && ! stop_agent "$run" "$name"; then
          errors=$((errors + 1))
          printf 'update-fixer: the terminal of %s is still open; tried again at the next run\n' "$name" >&2
        else
          retry_later "$run" "The fixing agent \`$name\` ended without a report. Its session transcript is on devbox under \`~/.claude*/projects/\`."
        fi
        ;;
    esac
  elif [[ $state == blocked ]]; then
    comment_once "$run" blocked "The fixing agent \`$name\` waits at a question or an approval. Read it on devbox with \`hc read $name\`."
  fi
}

account_free() {
  local order
  claude-tools usage --quiet --max-age 300 >/dev/null 2>&1 || return 0
  order=$(claude-tools usage --order --model "$model" 2>/dev/null) || return 0
  [[ -n $order ]]
}

# api_key_settings RUN: writes RUN/api-settings.json, whose apiKeyHelper prints
# the Anthropic API key that infisical-agent renders from /harness/update-fixer,
# and fails when that file holds no key.
api_key_settings() {
  grep -q '^ANTHROPIC_API_KEY=.' "$api_key_env" 2>/dev/null || return
  jq -n --arg file "$api_key_env" '{apiKeyHelper: "sed -n s/^ANTHROPIC_API_KEY=//p \($file | @sh)"}' >"$1/api-settings.json"
}

# start_agent RUN: one attempt to launch the run's agent. A failed start, a wait
# for an account that ran out and an agent that ended without a report each use
# one of attempts_max attempts, and the next one waits for RUN/retry-at.
start_agent() {
  local run=$1 name branch path attempts kind rc=0 since create=(--create) login=() on='' suffix='' wait_key=waiting
  name=$(<"$run/name")
  if [[ -e $run/receipt.json ]]; then
    touch "$run/started"
    echo started >"$run/phase"
    return
  fi
  attempts=$(cat "$run/attempts" 2>/dev/null || echo 0)
  [[ ! -e $run/retry-at ]] || (($(date +%s) >= $(<"$run/retry-at"))) || return 0
  ((attempts == 0)) || wait_key=waiting-$attempts
  if ((attempts > 0)); then
    push_found "$run" "$name" || rc=$?
    case $rc in
      0)
        finish "$run" "$pushed_text"
        return
        ;;
      1) ;;
      *) return 0 ;;
    esac
  fi
  if ! account_free; then
    if api_key_settings "$run"; then
      login=(--api-key-settings "$run/api-settings.json")
      on=", on the Anthropic API key because no Claude account had room for it"
    else
      since=$(cat "$run/wait-since" 2>/dev/null || stat -c %Y "$run/issue")
      if (($(date +%s) - since > account_wait_max)); then
        attempts=$((attempts + 1))
        echo "$attempts" >"$run/attempts"
        if ((attempts >= attempts_max)); then
          finish "$run" "The fixing agent \`$name\` did not start: no Claude account had room for it in $attempts waits of $((account_wait_max / 3600)) hours."
        else
          date +%s >"$run/wait-since"
          echo $(($(date +%s) + (retry_backoff << (attempts - 1)))) >"$run/retry-at"
        fi
      else
        comment_once "$run" "$wait_key" "The fixing agent \`$name\` has not started yet: no Claude account has room for it. It tries again at each timer run for up to $((account_wait_max / 3600)) hours."
      fi
      return
    fi
  fi
  kind=$(cat "$run/kind" 2>/dev/null || echo patch)
  branch=$(<"$run/branch")
  attempts=$((attempts + 1))
  echo "$attempts" >"$run/attempts"
  ((attempts == 1)) || suffix=-$attempts
  if git -C "$checkout" show-ref --quiet --verify "refs/heads/$branch"; then
    create=()
  fi
  if {
    git -C "$checkout" fetch -q origin &&
      path=$(wt -C "$checkout" switch "${create[@]}" "$branch" --base origin/main --no-cd --format json | jq -er .path) &&
      { cat "$briefs/$kind.md" && echo && cat "$briefs/land.md"; } |
      sed -e "s|@ISSUE@|$(<"$run/issue")|g" -e "s|@INPUT@|$(<"$run/item")|g" -e "s|@WORKTREE@|$path|g" \
        -e "s|@BRANCH@|$branch|g" -e "s|@REPORT@|$run/report.md|g" -e "s|@ISSUE_TEXT@|$run/issue.md|g" \
        -e "s|@STOP_AT@|$(date -d "+$deadline seconds" '+%F %H:%M %Z')|g" \
        -e "s|@REPORT_BY@|$(date -d "+$((deadline - report_margin)) seconds" '+%F %H:%M %Z')|g" \
        >"$run/brief.md" &&
      printf '%s\n' "$path" >"$run/path" &&
      claude-tools agent start "$name" --role maintenance --space fixer --receipt "$run/receipt.json" --background --cwd "$path" \
        --model "$model" --effort high "${login[@]}" --brief "$run/brief.md"
  } 2>>"$run/start.log"; then
    rm -f "$run/retry-at"
    touch "$run/started"
    echo started >"$run/phase"
    comment_once "$run" "started$suffix" "A fixing agent started on devbox: the Core agent \`$name\` in the \`fixer\` workspace, on the branch \`$branch\`$on. Its result follows here. This is attempt $attempts of $attempts_max."
  elif [[ -e $run/receipt.json ]]; then
    touch "$run/started"
    echo started >"$run/phase"
    comment_once "$run" "uncertain$suffix" "The fixing agent launch is unconfirmed. No second brief will be sent."
  elif ((attempts >= attempts_max)); then
    finish "$run" "The fixing agent \`$name\` could not start on devbox after $attempts attempts. The log is on devbox in \`~/.local/state/update-fixer/runs/$(basename "$run")/start.log\`."
  else
    echo $(($(date +%s) + (retry_backoff << (attempts - 1)))) >"$run/retry-at"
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
    grep -qE '^RESULT: (pushed|nothing to fix)' "$run/final.md" || return 0
  done
  return 1
}

hc ls --json >/dev/null 2>&1 ||
  echo "update-fixer: Core is unreachable, open runs still reach their deadline" >&2

# A run holds the one agent slot until its agent is confirmed gone: while it
# waits to start or retry, while its agent runs, while its commit lands, and
# while a stop is unconfirmed. A run that only has cleanup left holds nothing.
active=false
for run in "$runs"/*/; do
  run=${run%/}
  [[ -e $run/phase ]] || continue
  case $(<"$run/phase") in
    starting) start_agent "$run" ;;
    started) check_run "$run" ;;
    landing) land "$run" ;;
    finishing) finish "$run" "" ;;
    *) continue ;;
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
  echo "update-fix-$number-${hash:0:8}" >"$run.new/name"
  echo "fix/update-held-$number-${hash:0:8}" >"$run.new/branch"
  echo starting >"$run.new/phase"
  mv "$run.new" "$run"
  start_agent "$run"
  break
done <<<"$issues"
exit $((errors > 0))
