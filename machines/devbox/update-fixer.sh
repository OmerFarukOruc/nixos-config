#!/usr/bin/env bash
# usage: update-fixer BRIEFS
# Starts one fixing agent in Core for the newest patch or eval warning of an
# open update-held issue of nixos-config, from the templates KIND.md and
# land.md in the folder BRIEFS, and posts its result, a block, a missed
# deadline or a failed start on the issue.
set -euo pipefail

briefs=${1:?usage: update-fixer BRIEFS}
repo=OmerFarukOruc/nixos-config
owner=${repo%%/*}
checkout=$HOME/Desktop/workspace/nixos-config
runs=${STATE_DIRECTORY:?}/runs
model=claude-sonnet-5-5
deadline=$((120 * 60))
retry_after=$((24 * 3600))
account_wait_max=$((24 * 3600))
api_key_env=${XDG_RUNTIME_DIR:?}/infisical-agent/update-fixer.env
attempts_max=3
mkdir -p "$runs"

comment_once() {
  local run=$1 key=$2 text=$3
  [[ ! -e $run/posted-$key ]] || return 0
  gh issue comment "$(<"$run/issue")" -R "$repo" --body "$text" >/dev/null
  touch "$run/posted-$key"
}

agent_state() {
  local out rc
  if out=$(hc get "$1" --json 2>&1); then
    jq -er --arg name "$1" 'select(.name == $name) |
      if .state == "finished" then "gone"
      elif .state == "live" then .status.state // "unknown" else empty end' <<<"$out"
  else
    rc=$?
    [[ $rc == 3 ]] && jq -er 'select(.error.kind == "not_found") | "gone"' <<<"$out"
  fi
}

report_text() {
  local first
  first=$(head -n 1 "$1")
  [[ $first =~ ^RESULT:\ (pushed\ [0-9a-f]{7,40}|nothing\ to\ fix|refused|failed)$ ]] ||
    first="RESULT: unreadable (the report does not start with a RESULT line)"
  printf '%s\n\n```\n' "$first"
  sed -n '2,16p' "$1" | cut -c1-200 | tr '`' "'"
  printf '```\n'
}

remove_worktree() {
  local branch=$1 path changes
  path=$(git -C "$checkout" branch --list "$branch" --format='%(worktreepath)')
  [[ -n $path ]] || return 0
  changes=$(git -C "$path" status --porcelain)
  if [[ -n $changes ]]; then
    printf 'update-fixer: kept %s with uncommitted changes at %s\n' "$branch" "$path" >&2
    return 0
  fi
  git -C "$checkout" fetch -q origin
  wt -C "$checkout" remove --reap --foreground "$branch"
}

finish() {
  local run=$1 text=$2 name state task
  name=$(<"$run/name")
  [[ -s $run/final.md ]] || printf '%s\n' "$text" >"$run/final.md"
  echo finishing >"$run/phase"
  if [[ -e $run/receipt.json || -e $run/started ]]; then
    state=$(agent_state "$name") || return 0
    if [[ $state != gone ]]; then
      task=$(jq -er '.task | select(type=="string" and length>0)' "$run/receipt.json") || return 0
      claude-tools agent stop --task "$task" "$name" >/dev/null || return 0
      [[ $(agent_state "$name") == gone ]] || return 0
    fi
  fi
  comment_once "$run" final "$(<"$run/final.md")"
  remove_worktree "$(<"$run/branch")"
  echo "done" >"$run/phase"
}

check_run() {
  local run=$1 name state
  name=$(<"$run/name")
  state=$(agent_state "$name") || state=unknown
  if [[ -s $run/report.md ]]; then
    finish "$run" "The fixing agent \`$name\` finished on devbox.

$(report_text "$run/report.md")"
    return
  fi
  if [[ $state == gone ]]; then
    finish "$run" "The fixing agent \`$name\` ended without a report. Its session transcript is on devbox under \`~/.claude*/projects/\`."
  elif (($(date +%s) - $(stat -c %Y "$run/started") > deadline)); then
    finish "$run" "The fixing agent \`$name\` wrote no report within $((deadline / 60)) minutes. Cleanup waits for a confirmed stop. Its session transcript is on devbox under \`~/.claude*/projects/\`."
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

start_agent() {
  local run=$1 name branch path attempts kind create=(--create) login=() on=
  name=$(<"$run/name")
  if [[ -e $run/receipt.json ]]; then
    touch "$run/started"
    echo started >"$run/phase"
    return
  fi
  if ! account_free; then
    if api_key_settings "$run"; then
      login=(--api-key-settings "$run/api-settings.json")
      on=", on the Anthropic API key because no Claude account had room for it"
    elif (($(date +%s) - $(stat -c %Y "$run/issue") > account_wait_max)); then
      finish "$run" "The fixing agent \`$name\` did not start: no Claude account had room for it within $((account_wait_max / 3600)) hours."
      return
    else
      comment_once "$run" waiting "The fixing agent \`$name\` has not started yet: no Claude account has room for it. It tries again at each timer run for up to $((account_wait_max / 3600)) hours."
      return
    fi
  fi
  kind=$(cat "$run/kind" 2>/dev/null || echo patch)
  branch=$(<"$run/branch")
  attempts=$(($(cat "$run/attempts" 2>/dev/null || echo 0) + 1))
  echo "$attempts" >"$run/attempts"
  if git -C "$checkout" show-ref --quiet --verify "refs/heads/$(<"$run/branch")"; then
    create=()
  fi
  if {
    git -C "$checkout" fetch -q origin &&
      path=$(wt -C "$checkout" switch "${create[@]}" "$branch" --base origin/main --no-cd --format json | jq -er .path) &&
      { cat "$briefs/$kind.md" && echo && cat "$briefs/land.md"; } |
      sed -e "s|@ISSUE@|$(<"$run/issue")|g" -e "s|@INPUT@|$(<"$run/item")|g" -e "s|@WORKTREE@|$path|g" \
        -e "s|@BRANCH@|$branch|g" -e "s|@REPORT@|$run/report.md|g" -e "s|@ISSUE_TEXT@|$run/issue.md|g" \
        >"$run/brief.md" &&
      claude-tools agent start "$name" --role maintenance --space fixer --receipt "$run/receipt.json" --background --cwd "$path" \
        --model "$model" --effort high "${login[@]}" --brief "$run/brief.md"
  } 2>>"$run/start.log"; then
    touch "$run/started"
    echo started >"$run/phase"
    comment_once "$run" started "A fixing agent started on devbox: the Core agent \`$name\` in the \`fixer\` workspace, on the branch \`$branch\`$on. Its result follows here."
  elif [[ -e $run/receipt.json ]]; then
    touch "$run/started"
    echo started >"$run/phase"
    comment_once "$run" uncertain "The fixing agent launch is unconfirmed. No second brief will be sent."
  elif ((attempts >= attempts_max)); then
    finish "$run" "The fixing agent \`$name\` could not start on devbox after $attempts attempts. The log is on devbox in \`~/.local/state/update-fixer/runs/$(basename "$run")/start.log\`."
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

active=false
for run in "$runs"/*/; do
  run=${run%/}
  [[ -e $run/phase ]] || continue
  case $(<"$run/phase") in
    starting) start_agent "$run" ;;
    started) check_run "$run" ;;
    finishing) finish "$run" "" ;;
    *) continue ;;
  esac
  [[ $(<"$run/phase") == "done" ]] || active=true
done
$active && exit 0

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
