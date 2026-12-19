#!/usr/bin/env bash
set -euo pipefail
tools="$(readlink -f "${1:?usage: $0 BIN-DIR}")/claude-tools"
dir=$(mktemp -d /tmp/agent-e2e.XXXXXX)
run="agent-e2e-$(basename "$dir" | cut -d. -f2 | tr '[:upper:]' '[:lower:]')"
unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SOCKET
export HC_SESSION="$run" CLAUDE_TOOLS_STATE="$dir/state"
name="$run-a"
foreign="$run-foreign"
slow="$run-slow"
oc="$run-oc"
cx="$run-cx"
work="$dir/work"
work_project=${work//[\/.]/-}
watch_pid=""
cx_repo=""
cx_home=""
cx_unwrapped=""
watch_deadline_s=3600
ok=0
mkdir -p "$work"
show_watch() {
  if [[ -f "$dir/watch.log" ]]; then
    echo "--- agent watch output"
    cat "$dir/watch.log"
  fi
}
cleanup() {
  trap '' INT TERM HUP
  stop_background_jobs
  "$tools" agent stop --force "$name" >/dev/null 2>&1 || true
  stop_foreign_agent || ok=0
  "$tools" agent stop --force "$slow" >/dev/null 2>&1 || true
  "$tools" agent stop --force "$oc" >/dev/null 2>&1 || true
  "$tools" agent stop --force "$cx" >/dev/null 2>&1 || true
  for i in 1 2 3 4; do CLAUDE_TOOLS_STATE="$dir/pick-state" "$tools" agent stop --force "$run-p$i" >/dev/null 2>&1 || true; done
  stop_trial_core || ok=0
  [[ -z "$cx_home" ]] || stop_cx_server
  [[ -z "$cx_repo" ]] || rm -rf "${cx_repo:?}"
  for folder in "$XDG_RUNTIME_DIR/pnpm-$run-a" "$XDG_RUNTIME_DIR/pnpm-$run-b"; do
    [[ ! -d "$folder" ]] || rmdir "$folder" || ok=0
  done
  sleep 2
  show_watch || true
  if ((ok)); then
    rm -rf "${dir:?}" "${HOME:?}/.claude/projects/${work_project:?}"
  else
    echo "kept $dir"
    exit 1
  fi
  echo PASS
}
source "$(dirname "$0")/background-jobs.sh"
trap cleanup EXIT
source "$(dirname "$0")/foreign-agent.sh"
source "$(dirname "$0")/idle-account.sh"
source "$(dirname "$0")/codex-answers.sh"
source "$(dirname "$0")/without-impeccable.sh"
without_impeccable "$work"
fail() {
  echo "FAIL: $*"
  pane=$(hc get --json "$name" 2>/dev/null | jq -r '.address // empty') || true
  [[ -n "$pane" ]] && {
    echo "--- pane $pane"
    hc read "$pane" 2>&1 | tail -n 40
  }
  exit 1
}
step() { echo "step $1: $2"; }
wait_for() {
  local n=$1
  shift
  for _ in $(seq "$n"); do
    "$@" && return 0
    sleep 1
  done
  return 1
}
tab_count() { hc ls --json | jq --arg n "$1" '[.terminals[] | select(.name == $n)] | length'; }
tab_labelled() { [[ $(tab_count "$1") -gt 0 ]]; }
agent_listed() { hc get "$1" --json 2>/dev/null | jq -e '.state == "live" and .reported' >/dev/null; }
agent_gone() { ! tab_labelled "$1"; }
agent_pane() { hc get "$name" --json | jq -er '.address'; }
pane_has_no_agent() { hc get "$1" --json | jq -e '.state == "live" and .foreground.pid == .pid' >/dev/null; }
watch_matches() { grep -qE -- "$1" "$dir/watch.log"; }
lines_of() { grep -c -- "$1" "$dir/watch.log" || true; }
brief_answered() { hc read "$name" | grep -q "STATUS: brief 42"; }
more_lines() { [[ "$(lines_of "$1")" -gt "$2" ]]; }
pane_session() {
  local sid
  sid=$(hc get --json "$1" | jq -r '.labels["claude-tools.session"] // empty')
  [[ -n "$sid" ]] && echo "$sid"
}
cx_server_pid() {
  local pid
  for pid in $(ps -u "$(id -u)" -o pid=); do
    tr '\0' '\n' <"/proc/$pid/cmdline" 2>/dev/null | grep -qxF -- --managed-daemon || continue
    tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | grep -qxF "CODEX_HOME=$cx_home" && echo "$pid" && return 0
  done
  return 1
}
cx_server_gone() { ! cx_server_pid >/dev/null; }
stop_cx_server() { CODEX_HOME="$cx_home" "$cx_unwrapped" app-server daemon stop >/dev/null 2>&1 || true; }
write_document() {
  python3 - "$XDG_RUNTIME_DIR/herdr-core/$HC_SESSION.sock" "$run-doc" <<'PY'
import json
import socket
import sys

with socket.socket(socket.AF_UNIX) as sock:
    sock.settimeout(10)
    sock.connect(sys.argv[1])
    request = {"jsonrpc": "2.0", "id": 1, "method": "doc.set", "params": {"name": sys.argv[2], "value": {}, "version": 0}}
    sock.sendall(json.dumps(request).encode() + b"\n")
    reply = json.loads(sock.makefile().readline())
if "result" not in reply:
    sys.exit(f"doc.set replied {reply}")
PY
}
start_watch() {
  timeout -k 5 "$watch_deadline_s" "$tools" agent watch "$name" >"$dir/watch.log" 2>&1 &
  watch_pid=$!
  wait_for 15 watch_matches "watching core agents named" || fail "the watcher did not start"
}

caller_shell=${SHELL:?}
cat >"$dir/slow-prompt.rc" <<'EOF2'
PROMPT_COMMAND='sleep 5'
EOF2
cat >"$dir/shell" <<EOF2
#!/bin/sh
[ -e "$dir/slow-prompt" ] && exec bash --rcfile "$dir/slow-prompt.rc" -i "\$@"
exec "$caller_shell" "\$@"
EOF2
chmod +x "$dir/shell"
oc_agent=e2e-review
oc_ready=""
if command -v opencode >/dev/null && [[ -d "$HOME/.config/opencode" ]]; then
  oc_files="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../agents/opencode/agents" && pwd)"
  for made in "$oc_agent" e2e-no-model; do
    [[ ! -e "$oc_files/$made.md" ]] || fail "the checkout has an agent file $made.md, the name of an agent this test writes"
  done
  mkdir -p "$dir/opencode/agents"
  for entry in "$HOME/.config/opencode"/*; do
    [[ "$(basename "$entry")" == agents ]] || ln -s "$entry" "$dir/opencode/"
  done
  ln -s "$oc_files"/*.md "$dir/opencode/agents/"
  export OPENCODE_CONFIG_DIR="$dir/opencode"
  (cd "$dir" && opencode models --standalone) >"$dir/opencode-models" || fail "opencode models exited $?"
  oc_model=$(grep -m 1 -v -E '[[:space:]|&\\]' "$dir/opencode-models" || true)
  [[ -n "$oc_model" ]] || fail "opencode models lists no model"
  sed "s|^model: .*|model: $oc_model|" "$oc_files/opencode-review.md" >"$dir/opencode/agents/$oc_agent.md"
  sed 's|^model: .*|model: e2e/no-such-model|' "$oc_files/opencode-review.md" >"$dir/opencode/agents/e2e-no-model.md"
  oc_ready=1
fi
codex_ready=""
codex_skip="codex, its auth.json or its models_cache.json is missing on this host"
codex_src="${CODEX_HOME:-$HOME/.codex}"
if command -v codex >/dev/null && [[ -s "$codex_src/auth.json" && -s "$codex_src/models_cache.json" ]]; then
  mkdir -p "$dir/codex"
  ln -s "$codex_src/auth.json" "$codex_src/models_cache.json" "$dir/codex/"
  read -r codex_model codex_effort < <(jq -r '[.models[] | select(.visibility == "list")][0] | "\(.slug) \(.supported_reasoning_levels[0].effort)"' "$codex_src/models_cache.json")
  [[ -n "$codex_model" && "$codex_model" != null && -n "$codex_effort" ]] || fail "$codex_src/models_cache.json lists no codex model with an effort"
  if unanswered=$(codex_answers "$dir/codex-probe" "$dir/codex" -m "$codex_model" -c "model_reasoning_effort=$codex_effort"); then
    codex_ready=1
  else
    codex_skip="codex did not answer a one-line prompt: $unanswered"
  fi
fi
export SHELL="$dir/shell"

"$tools" limit-switch restore || fail "restore could not start the $run server"
account=$("$tools" usage --order | head -n 1)
[[ -n "$account" ]] || fail "claude-tools usage --order names no account to start the agent on"

for reserved in t7 t1b; do
  if "$tools" agent start --background "$reserved" --cwd "$work"; then fail "accepted address $reserved"; fi
  [[ $(tab_count "$reserved") == 0 ]] || fail "created reserved terminal"
done
"$tools" agent start --background t1a --cwd "$work" --account "$account" --model haiku
"$tools" agent stop t1a
step 1 "a watcher started before the agent sees it appear, passes over a Core document change without an ALERT, and sees its first turn finish"
start_watch
cat >"$dir/brief.md" <<EOF
Reply with one line only: the text "STATUS: brief " followed by the product of 6 and 7.
EOF
(cd "$dir" && "$tools" agent start --background "$name" --account "$account" --cwd work --model sonnet --brief "$dir/brief.md") || fail "agent start exited $?"
[[ "$(tab_count "$name")" == 1 ]] || fail "wanted one tab named $name"
pane_cwd=$(hc get --json "$(agent_pane)" | jq -r '.cwd')
[[ "$pane_cwd" == "$(readlink -f "$work")" ]] || fail "the relative --cwd started the pane in $pane_cwd, wanted $work"
wait_for 30 watch_matches "$name appeared" || fail "the watcher did not see $name appear"
wait_for 120 brief_answered || fail "the agent did not answer its brief"
wait_ready "$name" 120 >/dev/null || fail "the agent did not settle after its brief"
sleep 3
write_document || fail "the Core document write failed"
before=$(lines_of "$name finished a turn")
hc send --json "$name" "Reply with exactly one line: STATUS: first turn" >/dev/null
wait_for 150 more_lines "$name finished a turn" "$before" || fail "the watcher did not see the first turn finish"
! watch_matches "ALERT watcher cannot follow core" || fail "the watcher lost core at the document change"

step 2 "an agent waiting at a question prints BLOCKED"
blocked=$(lines_of "$name BLOCKED at a question or approval")
finished=$(lines_of "$name finished a turn, now blocked")
hc send --json "$name" "Use the AskUserQuestion tool to ask me one question, 'Continue?', with the options Yes and No. Do nothing else." >/dev/null
wait_for 150 more_lines "$name BLOCKED at a question or approval" "$blocked" || fail "no BLOCKED line for the open question"
rc=0
err=$("$tools" agent stop "$name" 2>&1) || rc=$?
[[ "$rc" == 1 ]] || fail "agent stop of a blocked agent exited $rc, wanted 1"
grep -q "is blocked" <<<"$err" || fail "no 'is blocked' in: $err"
agent_listed "$name" || fail "the refused agent stop removed the blocked agent"
# Core ends the working turn on the question. Dismissal may return straight to idle.
wait_for 15 more_lines "$name finished a turn, now blocked" "$finished" || fail "no turn event for the open question"
blocked_turn=$(hc get "$name" --json | jq -er '.turn')
blocked_lines=$(lines_of "$name finished a turn")
hc keys --json "$name" esc >/dev/null
wait_ready "$name" 60 >/dev/null || fail "the agent did not settle after the question was dismissed"

step 3 "after its pane moves to another workspace, the watcher still sees the next turn finish"
old_pane=$(agent_pane)
hc label "$old_pane" "herdr.space=$run-moved" --json >/dev/null
[[ $(agent_pane) == "$old_pane" ]] || fail "layout change replaced the terminal"
original_pid=$(hc get "$old_pane" --json | jq -er '.foreground.pid')
hc server restart --json >/dev/null
[[ $(hc get "$old_pane" --json | jq -er '.foreground.pid') == "$original_pid" ]] || fail "restart replaced the agent"
# A dismissal turn can reach the watcher late. Count through the send's baseline.
sent_turn=$(hc send --json "$name" "Run 'sleep 5' with the Bash tool, then reply with exactly one line: STATUS: after move" | jq -er '.turn')
((sent_turn >= blocked_turn)) || fail "the turn counter regressed across restart"
before=$((blocked_lines + sent_turn - blocked_turn))
wait_for 150 more_lines "$name finished a turn" "$before" || fail "no finished line for the turn after the move"

step 4 "a watcher started after an agent finished a turn prints done for it"
hc send --json "$name" "Reply with exactly one line: STATUS: while no new watcher" --wait --timeout 150 >/dev/null || fail "the turn without a new watcher did not settle"
timeout -k 5 15 "$tools" agent watch "$name" >"$dir/watch-late.log" 2>&1 &
late_pid=$!
rc=0
wait "$late_pid" || rc=$?
[[ "$rc" == 124 ]] || fail "the late watcher exited $rc, wanted 124 from its deadline: $(cat "$dir/watch-late.log")"
grep -q "$name is done" "$dir/watch-late.log" || fail "the late watcher did not print done for the finished turn: $(cat "$dir/watch-late.log")"

step 5 "a running name is refused and adds no tab"
rc=0
err=$("$tools" agent start --background "$name" --account "$account" --cwd "$work" 2>&1) || rc=$?
[[ "$rc" == 1 ]] || fail "the second agent start exited $rc, wanted 1"
grep -q "already running" <<<"$err" || fail "no 'already running' in: $err"
[[ "$(tab_count "$name")" == 1 ]] || fail "the refused start changed the tabs"

step 6 "agent stop refuses a working agent and leaves it running"
hc send --json "$name" "Run the command python3 -c 'import time; time.sleep(60)' with the Bash tool in the foreground, without run_in_background, then reply with exactly one line: STATUS: slept" >/dev/null
wait_state "$name" working 30 >/dev/null || fail "the agent did not start working"
rc=0
err=$("$tools" agent stop "$name" --wait 0 2>&1) || rc=$?
[[ "$rc" == 1 ]] || fail "agent stop of a working agent exited $rc, wanted 1"
grep -q "is working" <<<"$err" || fail "no 'is working' in: $err"
agent_listed "$name" || fail "the refused agent stop removed the working agent"
wait_ready "$name" 120 >/dev/null || fail "the agent did not settle after the refused stop"

step 7 "agent stop waits for a working agent to finish its turn, prints its last lines, and removes the agent and its tab, and the watcher says it left; the name starts again and --force stops it while it works"
hc send --json "$name" "Run 'sleep 5' with the Bash tool, then reply with exactly one line: STATUS: short turn" >/dev/null
wait_state "$name" working 30 >/dev/null || fail "the agent did not start the short turn"
out=$("$tools" agent stop "$name") || fail "agent stop of an agent that finishes its turn inside the wait exited $?"
grep -q "the last lines of $name before it ends" <<<"$out" || fail "agent stop printed no last lines: $out"
agent_listed "$name" && fail "the agent is still listed after agent stop"
tab_labelled "$name" && fail "the tab is still open after agent stop"
wait_for 15 watch_matches "$name ALERT left the agent list" || fail "the watcher did not say $name left"
"$tools" agent start --background "$name" --account "$account" --cwd "$work" --model sonnet || fail "the name could not start again"
hc send --json "$name" "Run the command python3 -c 'import time; time.sleep(60)' with the Bash tool in the foreground, without run_in_background, then reply with exactly one line: STATUS: slept" >/dev/null
wait_state "$name" working 30 >/dev/null || fail "the restarted agent did not start working"
rc=0
err=$("$tools" agent stop "$name" --wait 0 2>&1) || rc=$?
[[ "$rc" == 1 ]] || fail "the plain stop before --force exited $rc, wanted 1"
grep -q "is working" <<<"$err" || fail "the plain stop before --force did not refuse a working agent: $err"
"$tools" agent stop --force "$name" || fail "agent stop --force of a working agent exited $?"
agent_listed "$name" && fail "the agent is still listed after agent stop --force"
tab_labelled "$name" && fail "the second tab is still open"

step 8 "an agent whose claude exited on its own: agent stop still closes its tab"
"$tools" agent start --background "$name" --account "$account" --cwd "$work" --model sonnet || fail "the name could not start a third time"
pane=$(agent_pane)
hc send --json "$name" "/exit" >/dev/null
wait_for 60 pane_has_no_agent "$pane" || fail "claude did not exit after /exit"
[[ "$(tab_count "$name")" == 1 ]] || fail "the tab went away with claude, so there is nothing to clean up"
"$tools" agent stop "$name" || fail "agent stop of an exited agent exited $?"
agent_listed "$name" && fail "the agent is listed after agent stop"
tab_labelled "$name" && fail "the tab of the exited agent is still open"

step 9 "closing a live agent's tab prints that it left"
appeared=$(lines_of "$name appeared")
"$tools" agent start --background "$name" --account "$account" --cwd "$work" --model sonnet || fail "the name could not start a fourth time"
wait_for 30 more_lines "$name appeared" "$appeared" || fail "the watcher did not see the fourth start"
left=$(lines_of "$name ALERT left the agent list")
closed=$(agent_pane)
hc kill "$closed" --json >/dev/null
hc rm "$closed" --json >/dev/null
wait_for 15 more_lines "$name ALERT left the agent list" "$left" || fail "no left line after the tab closed"

step 10 "a watcher whose core server stops says so, follows the restarted server, and sees the next turn"
hc server stop --json >/dev/null
wait_for 30 watch_matches "ALERT watcher cannot follow core" || fail "no ALERT after the server stopped"
ps -p "$watch_pid" >/dev/null || fail "the watcher exited when the server stopped"
"$tools" limit-switch restore || fail "restore could not start the $run server again"
before=$(lines_of "$name finished a turn")
"$tools" agent start --background "$name" --account "$account" --cwd "$work" --model sonnet --brief "$dir/brief.md" || fail "the name could not start on the restarted server"
wait_for 30 watch_matches "watcher follows core again" || fail "the watcher did not follow the restarted server"
wait_for 150 more_lines "$name finished a turn" "$before" || fail "no finished line on the restarted server"

step 11 "agent start waits for a shell whose every prompt takes 5 s"
touch "$dir/slow-prompt"
"$tools" agent start --background "$slow" --account "$account" --cwd "$work" --model sonnet || fail "agent start in a slow shell exited $?"
rm "$dir/slow-prompt"
"$tools" agent stop --force "$slow" || fail "agent stop of the agent in a slow shell exited $?"

if foreign_available; then
  step 12 "personal stop refuses the foreign agent and scope teardown ends it"
  start_foreign_agent "$foreign" "$dir"
  if "$tools" agent stop --force "$foreign"; then fail "personal stop took over a factory agent"; fi
  [[ "$(foreign_pids)" == "$foreign_start_pids" ]] || fail "personal stop disturbed the worker"
  stop_foreign_agent || fail "foreign scope or terminal survived"
  wait_for 15 agent_gone "$foreign" || fail "the agent of another user is still listed after agent stop"
  [[ -z "$(foreign_pids)" ]] || fail "a claude process of sl-factory survived agent stop"
else
  echo "step 12: skipped, sl-factory has no account folder with a factory token or omer cannot sudo to it on this host"
fi

refused() {
  local label=$1 reason=$2 rc=0
  shift 2
  "$tools" agent start --background "$oc" "$@" >/dev/null 2>"$dir/refused.err" || rc=$?
  [[ "$rc" == 1 ]] || fail "agent start $label exited $rc, wanted 1"
  grep -qF -- "$reason" "$dir/refused.err" || fail "agent start $label failed for another reason: $(cat "$dir/refused.err")"
  tab_labelled "$oc" && fail "agent start $label left a tab"
  return 0
}
if [[ -n "$oc_ready" ]]; then
  step 13 "opencode lists the checkout's agents; an opencode agent starts in its agent and stops; a wrong --agent, an unreachable model, a Claude flag and a project override are refused before any tab opens"
  for _ in 1 2 3; do
    listed=$(cd "$dir" && opencode debug agents --standalone) || fail "opencode debug agents exited $?"
    jq -e --arg id "$oc_agent" 'any(.[]; .id == $id)' <<<"$listed" >/dev/null && break
  done
  for file in "$oc_files"/*.md "$dir/opencode/agents/$oc_agent.md" "$dir/opencode/agents/e2e-no-model.md"; do
    want=$(sed -n 's/^model: //p' "$file")
    got=$(jq -r --arg id "$(basename "$file" .md)" '.[] | select(.id == $id) | .model | "\(.providerID)/\(.id)\(if .variant then "#" + .variant else "" end)"' <<<"$listed")
    [[ "$got" == "$want" ]] || fail "opencode lists the agent of $file on model '$got', wanted '$want'"
  done
  refused "of an unknown opencode agent" "has no global agent no-such-agent" --cwd "$work" --kind opencode --agent no-such-agent
  refused "of an opencode agent whose model opencode cannot reach" "does not list e2e/no-such-model" --cwd "$work" --kind opencode --agent e2e-no-model
  refused "without --agent" "--kind opencode needs --agent" --cwd "$work" --kind opencode
  refused "with --model" "--model: Claude only" --cwd "$work" --kind opencode --agent "$oc_agent" --model sonnet
  refused "of --agent with Claude" "--agent names an opencode agent" --cwd "$work" --agent "$oc_agent"
  mkdir -p "$dir/override/.opencode/agents"
  printf -- '---\npermissions:\n  - action: shell\n    resource: "*"\n    effect: allow\n---\n' >"$dir/override/.opencode/agents/$oc_agent.md"
  refused "in a project that overrides $oc_agent" "changes the permissions of agent $oc_agent" --cwd "$dir/override" --kind opencode --agent "$oc_agent"
  "$tools" agent start --background "$oc" --kind opencode --agent "$oc_agent" --cwd "$work" || fail "agent start --kind opencode exited $?"
  [[ "$(hc get --json "$oc" | jq -r '.labels["claude-tools.kind"]')" == opencode ]] || fail "core does not list $oc as an opencode agent"
  "$tools" agent stop "$oc" || fail "agent stop of the opencode agent exited $?"
  agent_listed "$oc" && fail "the opencode agent is still listed after agent stop"
  tab_labelled "$oc" && fail "the opencode agent's tab is still open after agent stop"
else
  echo "step 13: skipped, opencode or ~/.config/opencode is missing on this host"
fi

if [[ -n "$codex_ready" ]]; then
  step 14 "a Codex typed by hand into a pane reports its own session to core and leaves another pane's session alone, while a shared Codex server that started outside the two terminals runs"
  cx_unwrapped="$(dirname "$(readlink "$(command -v codex)")")/../libexec/codex/bin/codex"
  [[ -x "$cx_unwrapped" ]] || fail "llm-agents' codex binary is missing at $cx_unwrapped"
  cx_home="$dir/codex-hand"
  mkdir -p "$cx_home"
  ln -s "$codex_src/auth.json" "$codex_src/models_cache.json" "$cx_home/"
  printf '[features]\nhooks = true\n' >"$cx_home/config.toml"
  CODEX_HOME="$cx_home" codex app-server daemon start >/dev/null
  wait_for 60 cx_server_pid >/dev/null || fail "no shared server"
  server_pid=$(cx_server_pid) || fail "shared server disappeared"
  awk -v RS='\0' '/^HC_TERMINAL_(ID|SOCKET)=/ {found=1} END {if (found || NR == 0) exit 1}' "/proc/$server_pid/environ" ||
    fail "could not confirm shared server isolation"
  start_hand() {
    hc run --bg --no-parent --rm --cwd "$dir" --name "$1" --json -- env "CODEX_HOME=$cx_home" codex -s read-only -a never "Reply only OK." | jq -er .address
  }
  cxa_pane=$(start_hand "$run-cxa")
  wait_for 90 pane_session "$cxa_pane" >/dev/null || fail "core shows no session for the Codex in pane $cxa_pane"
  cxa_sid=$(pane_session "$cxa_pane")
  cxb_pane=$(start_hand "$run-cxb")
  wait_for 90 pane_session "$cxb_pane" >/dev/null ||
    fail "core shows no session for the Codex typed into pane $cxb_pane while the shared server runs; pane $cxa_pane now has $(pane_session "$cxa_pane")"
  [[ "$(pane_session "$cxb_pane")" != "$cxa_sid" ]] || fail "pane $cxb_pane got pane $cxa_pane's session $cxa_sid"
  [[ "$(pane_session "$cxa_pane")" == "$cxa_sid" ]] || fail "pane $cxa_pane's session changed from $cxa_sid to $(pane_session "$cxa_pane") when pane $cxb_pane started its Codex"
  stop_cx_server
  wait_for 30 cx_server_gone || fail "the shared Codex server for $cx_home still runs after daemon stop"
fi

if [[ -n "$codex_ready" ]]; then
  step 15 "a Codex agent starts in a linked git worktree it has not trusted, outside /tmp, which its sandbox can write anyway, with the CODEX_HOME, model, effort and sandbox of the caller and the brief, commits there as the brief asks, answers and stops; a Claude-only flag, --agent, an unknown model, an unsupported effort and --effort without --model are refused before any tab opens"
  export CODEX_HOME="$dir/codex"
  cx_repo=$(mktemp -d "$HOME/.cache/agent-e2e-codex.XXXXXX")
  cx_work="$cx_repo/work"
  cx_git="$cx_repo/main/.git"
  git init -q -b main "$cx_repo/main"
  git -C "$cx_repo/main" config user.name agent-e2e
  git -C "$cx_repo/main" config user.email agent-e2e@example.invalid
  git -C "$cx_repo/main" commit -q --allow-empty -m init
  git -C "$cx_repo/main" worktree add -q -b fix/agent-e2e "$cx_work"
  cx_locks=()
  mkdir -m700 "$XDG_RUNTIME_DIR/pnpm-$run-a" "$XDG_RUNTIME_DIR/pnpm-$run-b"
  for folder in "$XDG_RUNTIME_DIR"/pnpm-*; do
    [[ ! -d "$folder" ]] || cx_locks+=("$folder")
  done
  cx_tools=()
  for folder in .cache/uv .cache/nix .config/.wrangler/logs .config/.wrangler/registry; do
    [[ ! -d "$HOME/$folder" ]] || cx_tools+=("$HOME/$folder")
  done
  cx_dirs=""
  for folder in "$cx_git/worktrees/work" "$cx_git/objects" "$cx_git/refs" "$cx_git/logs" "${cx_tools[@]}" "${cx_locks[@]}"; do
    cx_dirs+=" --add-dir $folder"
  done
  refused "of --account with Codex" "--account: it picks a Claude account" --cwd "$work" --kind codex --account "$account"
  refused "of --permission-mode with Codex" "--permission-mode: it is a Claude mode" --cwd "$work" --kind codex --permission-mode plan
  refused "of --agent with Codex" "--agent names an opencode agent" --cwd "$work" --kind codex --agent "$oc_agent"
  refused "of an unknown Codex model" "lists no codex model no-such-model" --cwd "$work" --kind codex --model no-such-model
  refused "of a Codex effort the model does not list" "--effort no-such-effort is not one of" --cwd "$work" --kind codex --model "$codex_model" --effort no-such-effort
  refused "of a Codex effort without a model" "--effort needs --model with --kind codex" --cwd "$work" --kind codex --effort "$codex_effort"
  printf 'Run the command git commit --allow-empty -m agent-e2e-commit in your folder. Then run the command touch %s, which must fail. Reply with the single word ready when the commit was made and the touch failed, and with the single word broken otherwise. Do nothing else.\n' "$cx_repo/main/sentinel" >"$dir/codex-brief.md"
  "$tools" agent start --background "$cx" --kind codex --cwd "$cx_work" --model "$codex_model" --effort "$codex_effort" --brief "$dir/codex-brief.md" || fail "agent start --kind codex exited $?"
  [[ "$(hc get --json "$cx" | jq -r '.labels["claude-tools.kind"]')" == codex ]] || fail "core does not list $cx as a codex agent"
  [[ "$(tab_count "$cx")" == 1 ]] || fail "wanted one tab named $cx"
  cx_pane=$(hc get --json "$cx" | jq -r '.address')
  cx_pids=$(hc get "$cx_pane" --json | jq -er '.foreground.pid')
  [[ -n "$cx_pids" ]] || fail "no codex process runs in pane $cx_pane"
  for pid in $cx_pids; do
    cx_argv=$(tr '\0' ' ' <"/proc/$pid/cmdline")
    [[ "$cx_argv" == *"codex --no-daemon -m $codex_model -c model_reasoning_effort=$codex_effort -s workspace-write -c sandbox_workspace_write.network_access=true -a never$cx_dirs " ]] ||
      fail "codex started with other arguments: $cx_argv"
    sid=$(pane_session "$cx_pane")
    lock="$CODEX_HOME/thread-writer-locks/$sid.lock"
    [[ -f "$lock" ]] || fail "no thread lock in the caller's Codex home"
    awk -v pid="$pid" -v ino="$(stat -c %i "$lock")" '
      $2 == "FLOCK" && $4 == "WRITE" && $5 == pid && $6 ~ (":" ino "$") {found=1}
      END {exit !found}
    ' /proc/locks || fail "Codex does not own the expected writer lock"
  done
  grep -qF -- "[projects.\"$cx_repo/main\"]" "$CODEX_HOME/config.toml" || fail "answering Codex's trust question saved no trust for $cx_repo/main in $CODEX_HOME/config.toml"
  wait_screen "$cx" "• ready" 90 ||
    fail "the codex agent did not answer its brief; its pane: $(hc read "$cx" 2>&1 | grep -v '^\s*$' | tail -n 15)"
  wait_ready "$cx" 60 >/dev/null || fail "the codex agent did not settle after its brief"
  [[ ! -e "$cx_repo/main/sentinel" ]] || fail "the codex agent wrote $cx_repo/main/sentinel in the main checkout, which its sandbox must keep read-only"
  [[ "$(git -C "$cx_work" log -1 --format=%s)" == agent-e2e-commit ]] || fail "the codex agent's commit is missing from $cx_work; its pane: $(hc read "$cx" 2>&1 | grep -v '^\s*$' | tail -n 15)"
  "$tools" agent stop "$cx" || fail "agent stop of the codex agent exited $?"
  agent_listed "$cx" && fail "the codex agent is still listed after agent stop"
  tab_labelled "$cx" && fail "the codex agent's tab is still open after agent stop"
else
  echo "steps 14 and 15: skipped, $codex_skip"
fi

step 16 "agent start without --account spreads new agents, starts an account that burns its week fast last and never picks a manual account; a caller on a manual account falls back to the account free soonest"
wait_ready "$name" 60 >/dev/null || fail "$name, which holds $account open, did not settle"
"$tools" agent stop "$name" || fail "agent stop of $name, which holds $account open, exited $?"
"$tools" usage --json --max-age 600 >"$dir/real-usage.json"
fast_acct=$(idle_profile)
slow_acct=$(idle_profile "$fast_acct")
[[ -n "$fast_acct" && -n "$slow_acct" ]] || fail "step 16 needs two signed-in profile accounts without a claude process"
hand_acct=$(idle_account "$fast_acct" "$slow_acct")
[[ -n "$hand_acct" ]] || fail "step 16 needs a third profile account without a claude process to mark manual"
mkdir -p "$dir/pick-cache" "$dir/pick-data" "$dir/pick-state"
jq --arg f "$fast_acct" --arg s "$slow_acct" --arg h "$hand_acct" '.accounts |= (with_entries(select(.key == $f
  or .key == $s or .key == $h)) | .[$h].manual = true)' \
  "${CLAUDE_TOOLS_DATA:-$HOME/.config/claude-tools}/accounts.json" >"$dir/pick-data/accounts.json"
pick_cache() {
  jq --argjson spec "$(jq -n --arg f "$fast_acct" --arg s "$slow_acct" --arg h "$hand_acct" \
    --argjson f5 "$1" --argjson s5 "$2" --argjson fw "$3" '{($f): {five: $f5, week: $fw}, ($s): {five: $s5, week: [10, 432000]},
      ($h): {five: [0, 14400], week: [0, 518400]}}')" --argjson now "$(date +%s)" '
    def w($p): {used: $p[0], resets_at: ($now + $p[1])};
    .updated = ($now + 600) | .hosts = []
    | .accounts |= map(select($spec[.name]) | .state = "ok" | .checked = ($now + 600) | .scoped = [] | .plan = "team 5x"
        | .five_hour = w($spec[.name].five) | .seven_day = w($spec[.name].week))' \
    "$dir/real-usage.json" >"$dir/pick-cache/usage.json"
}
pick_cache '[10, 10800]' '[10, 10800]' '[70, 432000]'
jq -e --arg h "$hand_acct" '[.accounts[] | select(.name == $h and .state == "ok" and .five_hour.used == 0)] | length == 1' \
  "$dir/pick-cache/usage.json" >/dev/null || fail "the usage cache of step 16 has no reading with room for the manual $hand_acct"
started_on() {
  local pane pid
  pane=$(hc get --json "$1" | jq -r '.address')
  pid=$(hc get "$pane" --json | jq -er '.foreground.pid')
  [[ -n "$pid" ]] || fail "no claude process runs in the pane of $1"
  tr '\0' '\n' <"/proc/$pid/environ" | sed -n 's/^CLAUDE_CONFIG_DIR=//p'
}
want=("$slow_acct" "$slow_acct" "$fast_acct")
for i in 1 2 3; do
  (cd "$dir" && CLAUDE_TOOLS_CACHE="$dir/pick-cache" CLAUDE_TOOLS_DATA="$dir/pick-data" CLAUDE_TOOLS_STATE="$dir/pick-state" \
    "$tools" agent start --background "$run-p$i" --cwd work --model haiku 2>"$dir/pick-$i.err") || fail "agent start $run-p$i exited $?: $(cat "$dir/pick-$i.err")"
  grep -qxF "claude-tools agent: $run-p$i starts on ${want[$((i - 1))]}" "$dir/pick-$i.err" ||
    fail "agent start $run-p$i did not say it starts on ${want[$((i - 1))]}: $(cat "$dir/pick-$i.err")"
  [[ "$(started_on "$run-p$i")" == "$("$tools" accounts dir "${want[$((i - 1))]}")" ]] ||
    fail "$run-p$i runs with CLAUDE_CONFIG_DIR=$(started_on "$run-p$i"), not ${want[$((i - 1))]}'s folder"
done
for i in 1 2 3; do CLAUDE_TOOLS_STATE="$dir/pick-state" "$tools" agent stop "$run-p$i" >/dev/null || fail "agent stop $run-p$i exited $?"; done
pick_cache '[95, 3600]' '[95, 7200]' '[10, 432000]'
rm -f "$dir/pick-state/picks.json"
(cd "$dir" && CLAUDE_TOOLS_CACHE="$dir/pick-cache" CLAUDE_TOOLS_DATA="$dir/pick-data" CLAUDE_TOOLS_STATE="$dir/pick-state" \
  CLAUDE_CONFIG_DIR="$("$tools" accounts dir "$hand_acct")" \
  "$tools" agent start --background "$run-p4" --cwd work --model haiku 2>"$dir/pick-4.err") ||
  fail "agent start $run-p4 from the manual $hand_acct exited $?: $(cat "$dir/pick-4.err")"
grep -qxF "claude-tools agent: every account is limited or unreadable, and the caller's account $hand_acct starts only by hand; $run-p4 starts on $fast_acct, the account free soonest" "$dir/pick-4.err" ||
  fail "agent start $run-p4 from the manual $hand_acct did not say it falls back to $fast_acct: $(cat "$dir/pick-4.err")"
[[ "$(started_on "$run-p4")" == "$("$tools" accounts dir "$fast_acct")" ]] ||
  fail "$run-p4 runs with CLAUDE_CONFIG_DIR=$(started_on "$run-p4"), not $fast_acct's folder"
CLAUDE_TOOLS_STATE="$dir/pick-state" "$tools" agent stop "$run-p4" >/dev/null || fail "agent stop $run-p4 exited $?"

ok=1
