#!/usr/bin/env bash
# usage: update-fixer BRIEF
# Starts one fixing agent in herdr for the newest patch warning of an open
# update-held issue of nixos-config, from the template BRIEF, and posts its
# result, a block, a missed deadline or a failed start on the issue.
set -euo pipefail

brief=${1:?usage: update-fixer BRIEF}
repo=OmerFarukOruc/nixos-config
owner=${repo%%/*}
checkout=$HOME/Desktop/workspace/nixos-config
runs=${STATE_DIRECTORY:?}/runs
deadline=$((120 * 60))
attempts_max=3
mkdir -p "$runs"

comment_once() {
  local run=$1 key=$2 text=$3
  [[ ! -e $run/posted-$key ]] || return 0
  gh issue comment "$(<"$run/issue")" -R "$repo" --body "$text" >/dev/null
  touch "$run/posted-$key"
}

agent_state() {
  local out
  out=$(herdr agent get "$1" 2>/dev/null) || true
  [[ -n $out ]] || return 1
  jq -er 'if .result.agent.agent_status then .result.agent.agent_status
    elif .error.code == "agent_not_found" then "gone" else empty end' <<<"$out"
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
  local branch=$1
  git -C "$checkout" show-ref --quiet --verify "refs/heads/$branch" || return 0
  git -C "$checkout" fetch -q origin
  if git -C "$checkout" merge-base --is-ancestor "$branch" origin/main; then
    wt -C "$checkout" remove --reap --foreground --force "$branch"
  else
    git -C "$checkout" tag -f "archive/$branch" "$branch" >/dev/null
    wt -C "$checkout" remove --reap --foreground --force -D "$branch"
  fi
}

finish() {
  local run=$1 text=$2 name state
  name=$(<"$run/name")
  [[ -s $run/final.md ]] || printf '%s\n' "$text" >"$run/final.md"
  echo finishing >"$run/phase"
  comment_once "$run" final "$(<"$run/final.md")"
  if [[ -e $run/started ]] && state=$(agent_state "$name") && [[ $state != gone ]]; then
    claude-tools agent stop --force "$name" >/dev/null
  fi
  remove_worktree "$(<"$run/branch")"
  echo "done" >"$run/phase"
}

check_run() {
  local run=$1 name state
  name=$(<"$run/name")
  if [[ -s $run/report.md ]]; then
    finish "$run" "The fixing agent \`$name\` finished on devbox.

$(report_text "$run/report.md")"
    return
  fi
  state=$(agent_state "$name") || return 0
  if [[ $state == gone ]]; then
    [[ ! -s $run/report.md ]] || return 0
    finish "$run" "The fixing agent \`$name\` ended without a report. Its session transcript is on devbox under \`~/.claude*/projects/\`."
  elif (($(date +%s) - $(stat -c %Y "$run/started") > deadline)); then
    finish "$run" "The fixing agent \`$name\` wrote no report within $((deadline / 60)) minutes, so it was stopped. Its session transcript is on devbox under \`~/.claude*/projects/\`."
  elif [[ $state == blocked ]]; then
    comment_once "$run" blocked "The fixing agent \`$name\` waits at a question or an approval. Read it on devbox with \`herdr agent read $name --source visible\`."
  fi
}

fixer_pane() {
  local workspace
  workspace=$(herdr workspace list | jq -r '[.result.workspaces[] | select(.label == "fixer")][0].workspace_id // empty')
  if [[ -z $workspace ]]; then
    herdr workspace create --cwd "$HOME" --label fixer --no-focus | jq -er '.result.root_pane.pane_id'
  else
    herdr pane list --workspace "$workspace" | jq -er '.result.panes[0].pane_id'
  fi
}

start_agent() {
  local run=$1 name branch path pane attempts create=(--create)
  name=$(<"$run/name")
  branch=$(<"$run/branch")
  attempts=$(($(cat "$run/attempts" 2>/dev/null || echo 0) + 1))
  echo "$attempts" >"$run/attempts"
  if git -C "$checkout" show-ref --quiet --verify "refs/heads/$(<"$run/branch")"; then
    create=()
  fi
  if {
    git -C "$checkout" fetch -q origin &&
      path=$(wt -C "$checkout" switch "${create[@]}" "$branch" --base origin/main --no-cd --format json | jq -er .path) &&
      sed -e "s|@ISSUE@|$(<"$run/issue")|g" -e "s|@INPUT@|$(<"$run/item")|g" -e "s|@WORKTREE@|$path|g" \
        -e "s|@BRANCH@|$branch|g" -e "s|@REPORT@|$run/report.md|g" "$brief" >"$run/brief.md" &&
      pane=$(fixer_pane) &&
      HERDR_PANE_ID=$pane claude-tools agent start "$name" --cwd "$path" \
        --model claude-sonnet-5-5 --effort high --brief "$run/brief.md"
  } 2>>"$run/start.log"; then
    touch "$run/started"
    echo started >"$run/phase"
    comment_once "$run" started "A fixing agent started on devbox: the herdr agent \`$name\` in the \`fixer\` workspace, on the branch \`$branch\`. Its result follows here."
  elif ((attempts >= attempts_max)); then
    finish "$run" "The fixing agent \`$name\` could not start on devbox after $attempts attempts. The log is on devbox in \`~/.local/state/update-fixer/runs/$(basename "$run")/start.log\`."
  fi
}

herdr workspace list >/dev/null 2>&1 || systemctl --user start herdr-default.service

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
  mark=$(gh issue view "$number" -R "$repo" --json author,body,comments | jq -r --arg owner "$owner" '
    def trusted: . == "app/github-actions" or . == "github-actions" or . == $owner;
    [(select(.author.login | trusted) | .body), (.comments[] | select(.author.login | trusted) | .body)]
    | map(select(startswith("<!-- update-held ")) | split("\n")[0]) | last // ""')
  read -r _ _ kind item hash _ <<<"$mark"
  if [[ ${kind:-} != patch ]]; then
    continue
  fi
  if ! [[ $hash =~ ^[0-9a-f]{16}$ ]] || ! grep -qxF -- "$item" <<<"$inputs"; then
    echo "update-fixer: issue $number has a malformed patch warning; skipped" >&2
    continue
  fi
  run=$runs/$number-$hash
  [[ ! -e $run ]] || continue
  mkdir "$run.new"
  echo "$number" >"$run.new/issue"
  echo "$item" >"$run.new/item"
  echo "update-fix-$number-${hash:0:8}" >"$run.new/name"
  echo "fix/update-held-$number-${hash:0:8}" >"$run.new/branch"
  echo starting >"$run.new/phase"
  mv "$run.new" "$run"
  start_agent "$run"
  break
done <<<"$issues"
