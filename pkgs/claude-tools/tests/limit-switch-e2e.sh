#!/usr/bin/env bash
set -euo pipefail
tools="$(readlink -f "${1:?usage: $0 BIN-DIR}")/claude-tools"
unset HC_TERMINAL_ID HC_TERMINAL_SOCKET HC_SOCKET
command -v ovis >/dev/null || {
  echo "FAIL: put the deployed Ovis binary on PATH before running this suite"; exit 1
}
SHELL=$(getent passwd "$(id -un)" | cut -d: -f7) && [[ -n $SHELL ]] || {
  echo "FAIL: getent passwd gives no login shell for $(id -un), whose claude function the rotate steps need"
  exit 1
}
export SHELL
dir=$(mktemp -d /tmp/cls-e2e.XXXXXX)
dir_project=${dir//[\/.]/-}
run="cls-e2e-$(basename "$dir" | cut -d. -f2 | tr '[:upper:]' '[:lower:]')"
export HC_SESSION="$run" CLAUDE_TOOLS_STATE="$dir/state"
state="$dir/state/limit-switch/$run"
cls() { "$tools" limit-switch "$@"; }
profiles() { "$tools" accounts "$@"; }
sock="$XDG_RUNTIME_DIR/herdr-core/$run.sock"
name="$run"

ok=0
csid=""
cpane=""
osid=""
ovis_pid=""
cleanup() {
  trap '' INT TERM HUP
  if [[ -n $ovis_pid ]]; then
    touch "$dir/ovis-stop"
    wait "$ovis_pid" || ok=0
  fi
  stop_foreign_agent || ok=0
  stop_trial_core || ok=0
  if [[ -n $csid ]]; then find "$HOME/.codex/sessions" -name "rollout-*-$csid.jsonl" -delete 2>/dev/null; fi
  if ((ok)); then
    rm -rf "${dir:?}" "${HOME:?}/.claude/projects/${dir_project:?}"
  else
    echo "kept $dir"
    exit 1
  fi
  echo PASS
}
trap cleanup EXIT
source "$(dirname "$0")/foreign-agent.sh"
source "$(dirname "$0")/codex-answers.sh"
source "$(dirname "$0")/without-impeccable.sh"
without_impeccable "$dir"
fail() {
  echo "FAIL: $*"
  exit 1
}

mode=${CLS_E2E_AGENT_ARGS:-skip}
if [[ $mode == settings ]]; then
  jq -n '{permissions: {defaultMode: "dontAsk", allow: []}}' >"$dir/settings.json"
  agent_args=(--settings "$dir/settings.json" --permission-mode dontAsk --allow-dangerously-skip-permissions --model haiku)
else
  agent_args=(--dangerously-skip-permissions --model haiku)
fi

claude_in() {
  local p env
  for p in $(pgrep -x 'claude|\.claude-wrapped'); do
    env=$(tr '\0' '\n' 2>/dev/null <"/proc/$p/environ") || continue
    if grep -qx "HC_TERMINAL_ID=$1" <<<"$env" && grep -qx "HC_TERMINAL_SOCKET=$sock" <<<"$env"; then
      printf '%s\t%s\t%s\n' "$(sed -n 's/^CLAUDE_CONFIG_DIR=//p' <<<"$env")" "$(tr '\0' ' ' <"/proc/$p/cmdline")" "$p"
      return
    fi
  done
}
account() {
  local d n
  d=$(claude_in "$1" | cut -f1)
  for n in $(profiles names); do [[ "$(profiles dir "$n")" == "$d" ]] && {
    echo "$n"
    return
  }; done
  fail "pane $1 runs an unknown CLAUDE_CONFIG_DIR '$d'"
}
session() { hc get --json "$name" | jq -r '.labels["claude-tools.session"]'; }
ask() { prompt_to "$name" "$1"; }
transcript() { ls ~/.claude/projects/*/"$sid".jsonl; }
transcript_shows() {
  local t out
  t=$(transcript)
  for _ in $(seq 30); do
    out=$(jq -rs "$1" "$t") && grep -q "${@:2}" <<<"$out" && return 0
    sleep 2
  done
  return 1
}
last_reply='[.[] | select(.type == "assistant") | .message.content[]? | .text? // empty] | last // empty'
check_word() {
  ask "What was the code word I gave you at the start? Reply with only the code word followed directly by the digit 7, no space."
  transcript_shows "$last_reply" -i pelican7 || fail "the agent lost the code word after $1"
}
check_agent() {
  wait_ready "$name" 180 >/dev/null
  [[ "$(session)" == "$sid" ]] || fail "$1 changed the session id"
  claude_in "$pane" | cut -f2 | grep -q -- "--model haiku" || fail "$1 dropped --model haiku"
  if [[ $mode == settings ]]; then
    cmdline=$(claude_in "$pane" | cut -f2)
    grep -q -- "--settings $dir/settings.json" <<<"$cmdline" || fail "$1 dropped --settings"
    grep -q -- "--permission-mode dontAsk" <<<"$cmdline" || fail "$1 dropped --permission-mode dontAsk"
    grep -q -- "--allow-dangerously-skip-permissions" <<<"$cmdline" || fail "$1 dropped the explicit permission companion"
    ! grep -q -- "--dangerously-skip-permissions" <<<"$cmdline" || fail "$1 added --dangerously-skip-permissions"
  else
    claude_in "$pane" | cut -f2 | grep -q -- "--dangerously-skip-permissions" || fail "$1 dropped --dangerously-skip-permissions"
  fi
  check_word "$1"
}
check_loop() {
  [[ $mode == settings ]] && return 0
  ask "Run CronList and reply with only the number of scheduled jobs followed directly by the letter j, no space."
  transcript_shows "$last_reply" 1j || fail "the agent does not have exactly one scheduled job after $1"
}
check_prompted() {
  transcript_shows '.[] | select(.type == "user") | .message.content | if type == "string" then . else (.[]?.text? // empty) end' \
    -F "The usage limit of your Claude account $1 has reset. Continue where you stopped." ||
    fail "scan did not prompt the agent on its own account $1 to continue"
}
# check_told WHAT REASON: the prompt after a move gives the reason and says that the restart ended background work.
check_told() {
  transcript_shows '[.[] | select(.type == "user") | .message.content | if type == "string" then . else (.[]?.text? // empty) end] | last' \
    -E "$2, so Claude Code was restarted.*ended the background work.*Monitors, subagents.*may still run.*CronList" ||
    fail "$1 did not tell the agent why it moved and what ended"
}
inject_limit() {
  local t parent
  t=$(transcript)
  parent=$(jq -rs '[.[] | select(.uuid)] | last | .uuid' "$t")
  jq -cn --arg text "$1" --arg sid "$sid" --arg cwd "$dir" --arg uuid "$(cat /proc/sys/kernel/random/uuid)" \
    --arg parent "$parent" --arg ts "$(date -u +%FT%T.000Z)" \
    '{parentUuid: $parent, isSidechain: false, userType: "external", cwd: $cwd, sessionId: $sid, type: "assistant",
      uuid: $uuid, timestamp: $ts, error: "rate_limit", apiError: "usage_limit_reached", isApiErrorMessage: true,
      message: {id: $uuid, model: "<synthetic>", role: "assistant", type: "message", stop_reason: "stop_sequence",
        content: [{type: "text", text: $text}]}}' >>"$t"
}
limit_line() { echo "You've hit your 5-hour limit · resets $(LC_ALL=C date -u -d "@$1" +%-I:%M%P) (UTC)"; }
check_move() {
  local now
  now=$(account "$pane")
  [[ "$now" != "$2" && "$now" != "$3" ]] || fail "$1 left the agent on $now"
  check_agent "$1"
  echo "$1: moved from $2 to $now"
}

prompt_to() {
  hc send "$1" --if settled "$2" --json --wait --timeout 180 | jq -e '.wait.ended and .wait.reason != "timeout" and .wait.reason != "error"' >/dev/null
}
sid_of() {
  local s
  for _ in $(seq 30); do
    s=$(hc get --json "$1" | jq -r '.labels["claude-tools.session"]')
    [[ -n $s && $s != null ]] && break
    sleep 1
  done
  echo "$s"
}
check_codex_hook() {
  hc get --json "$1" | jq -e '.labels | .["claude-tools.session-hook"] != null and
    .["claude-tools.session-hook"] == .["claude-tools.process"] and
    .["claude-tools.process"] == .["claude-tools.launch-process"]' >/dev/null ||
    fail "Codex SessionStart did not confirm the launched process"
}
name_of() { hc get --json "$1" | jq -r '.name'; }
said_in() {
  local f
  for _ in $(seq 30); do
    f=$(ls ~/.claude/projects/*/"$1".jsonl 2>/dev/null) && jq -rs "$2" "$f" | grep -q "${@:3}" && return 0
    sleep 2
  done
  return 1
}
proc_in() {
  local pid
  pid=$(hc get "$1" --json | jq -er .foreground.pid) || return 1
  grep -Eq "^($2)$" "/proc/$pid/comm" && echo "$pid"
}
oc_agent=e2e-restore
oc_ready=""
if command -v opencode >/dev/null && [[ -d "$HOME/.config/opencode" ]]; then
  oc_files="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../agents/opencode/agents" && pwd)"
  [[ ! -e "$oc_files/$oc_agent.md" ]] || fail "the checkout has an agent file $oc_agent.md, the name of an agent this test writes"
  mkdir -p "$dir/opencode/agents"
  for entry in "$HOME/.config/opencode"/*; do
    [[ "$(basename "$entry")" =~ ^(agents|opencode\.json)$ ]] || ln -s "$entry" "$dir/opencode/"
  done
  ln -s "$oc_files"/*.md "$dir/opencode/agents/"
  (cd "$dir" && OPENCODE_CONFIG_DIR="$dir/opencode" opencode models --standalone) >"$dir/opencode-models" ||
    fail "opencode models exited $?"
  oc_model=""
  while IFS= read -r candidate; do
    { cat "$HOME/.config/opencode/opencode.json" 2>/dev/null || echo '{}'; } |
      jq --arg m "$candidate" '. + {model: $m, small_model: $m}' >"$dir/opencode/opencode.json" ||
      fail "cannot write the opencode config with model $candidate"
    if (cd "$dir" && env -u CLAUDE_CONFIG_DIR -u CLAUDE_TOOLS_ROTATE_ID -u CLAUDE_TOOLS_START_ACCOUNT -u CLAUDE_TOOLS_PICK \
      -u CLAUDE_TOOLS_PLAIN OPENCODE_CONFIG_DIR="$dir/opencode" timeout -k 10 60 opencode run --standalone --archived \
      -m "$candidate" "Reply with only the word OK." </dev/null >"$dir/opencode-probe" 2>&1) &&
      [[ "$(tail -n 1 "$dir/opencode-probe")" == OK ]]; then
      oc_model=$candidate
      break
    fi
    echo "setup: opencode model $candidate did not answer OK within 60 s: $(tail -c 200 "$dir/opencode-probe")"
  done < <(grep -v -E '[[:space:]|&\\]' "$dir/opencode-models" | head -n 5)
  [[ -n "$oc_model" ]] || fail "none of the first 5 usable models opencode lists answered OK within 60 s"
  sed "s|^model: .*|model: $oc_model|" "$oc_files/opencode-review.md" >"$dir/opencode/agents/$oc_agent.md"
  oc_ready=1
fi
codex_ready=""
if ! command -v codex >/dev/null; then
  codex_skip="codex is missing on this host"
elif unanswered=$(codex_answers "$dir/codex-probe" "$HOME/.codex"); then
  codex_ready=1
else
  codex_skip="codex did not answer a one-line prompt: $unanswered"
fi

start=${CLS_E2E_ACCOUNT:-}
if [[ -z $start ]]; then
  for n in $(profiles names); do [[ -d "$(profiles dir "$n")" ]] && start=$n && break; done
fi
[[ -n $start ]] || fail "no account with a folder in accounts.json"
data=${CLAUDE_TOOLS_DATA:-$HOME/.config/claude-tools}
hand=$("$tools" usage --order --skip "$start" | head -n 1 || true)
[[ -n $hand ]] || fail "no account but $start has room, so none can stand for a manual account with the most room"
mkdir -p "$dir/data"
[[ ! -e $data/account-prefs.json ]] || cp -L "$data/account-prefs.json" "$dir/data/"
jq --arg h "$hand" '.accounts[$h].manual = true' "$data/accounts.json" >"$dir/data/accounts.json"
export CLAUDE_TOOLS_DATA="$dir/data"
echo "setup: $hand, the account a move would pick first, is marked manual"
cls restore || fail "restore could not start the $run server"
new_shell() {
  local sites
  sites=("$(dirname "$(dirname "$tools")")"/lib/python*/site-packages)
  PYTHONPATH="${sites[0]}" python3 - "$dir" "$@" <<'PYTHON'
import os
import sys
from pathlib import Path
from claude_tools.agents import Agents
from claude_tools.settings import Settings
from claude_tools.store import locked
ag = Agents(Settings.from_env(os.environ))
core = ag.core
with locked(core.state / "lock"):
    row = core.create(sys.argv[2], Path(sys.argv[1]), sys.argv[3])
    if sys.argv[3] == "claude":
        ag.start_claude(row["address"], sys.argv[2], sys.argv[4], sys.argv[5:])
    else:
        ag.start_codex(row["address"], sys.argv[2], "", sys.argv[4:])
    core.report(row, "active")
    print(row["address"])
PYTHON
}
pane=$(new_shell "$name" claude "$(profiles dir "$start")" "${agent_args[@]}")
wait_ready "$pane" 120
[[ "$(account "$pane")" == "$start" ]] || fail "scratch agent did not start on $start"
ask "Remember the code word PELICAN. Reply only OK."
sid=$(session)
[[ -n "$sid" && "$sid" != null ]] || fail "Core reports no session id"
answer_loop_question() {
  local screen end=$((SECONDS + 30)) moved=0
  while ((SECONDS < end)); do
    screen=$(hc read "$name") || fail "cannot read the /loop question"
    if [[ $screen == *"❯ 2. This session only"* ]]; then
      hc keys --json "$name" enter >/dev/null
      return
    fi
    if ((moved == 0)) && [[ $screen == *"❯ 1. "* && $screen == *"2. This session only"* ]]; then
      hc keys --json "$name" down >/dev/null
      moved=1
    fi
    sleep 0.2
  done
  fail "the /loop question did not mark This session only"
}
start_loop() {
  hc send "$name" "/loop 6h reply only with the word tick" --json --wait --timeout 120 >"$dir/loop.json" || fail "loop delivery uncertain"
  if jq -e '.wait.status == "blocked"' "$dir/loop.json" >/dev/null; then
    answer_loop_question
  fi
  wait_ready "$name" 120 >/dev/null ||
    {
      hc read "$name" | tail -15
      fail "the /loop prompt did not settle"
    }
}
if [[ $mode != settings ]]; then
  start_loop
  t=$(transcript)
  routines=$(jq -rs '[.[] | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use"
    and .name == "RemoteTrigger" and .input.action == "create") | .input.body.name // "unnamed"] | join(", ")' "$t")
  [[ -z $routines ]] || fail "the /loop prompt created the cloud routine $routines on $start (transcript $t); \
disable it there with RemoteTrigger update and the body {\"enabled\": false}"
  ask "Run CronList and reply with only the number of scheduled jobs followed directly by the letter j, no space."
  transcript_shows "$last_reply" 1j || fail "no scheduled job after the single loop request"
fi

mkdir -p "$dir/state"
profiles names | jq -R . | jq -s --arg start "$start" --arg hand "$hand" --argjson u "$(($(date +%s) + 3600))" \
  'map(select(. != $start and . != $hand) | {(.): {until: $u, reason: "e2e seed"}}) | add' >"$dir/state/limits.json"
cls switch "$name" && fail "switch moved the agent while the hold file held every other account but the manual $hand"
[[ "$(account "$pane")" == "$start" ]] || fail "switch left $start while every other account but the manual $hand was held"
grep -q "$name: no other verified account is available" \
  "$state/events.log" || fail "switch did not log that it stays"
rm "$dir/state/limits.json"
echo "held: switch kept the agent on $start while the hold file held every other account but the manual $hand"
wait_ready "$name" 120 >/dev/null || fail "the agent did not settle after the held switch"

cls switch "$name" || fail "switch exited $?"
first=$(account "$pane")
check_told switch "limit-switch switch\` was run for this session"
check_move switch "$start" "$hand"
if [[ $mode != settings ]]; then
  grep -q "answered the background-work dialog of $name" "$state/events.log" ||
    fail "switch did not answer the background-work dialog"
  answered=$(date -d "$(grep -m1 "answered the background-work dialog of $name" "$state/events.log" | cut -d' ' -f1)" +%s)
  moved=$(date -d "$(grep -m1 "$name: moved from" "$state/events.log" | cut -d' ' -f1)" +%s)
  ((moved - answered < 25)) || fail "the move came $((moved - answered)) s after the dialog answer, so the SIGHUP did not end claude"
fi
check_loop switch

rm -f "$state/switched.json"
cls scan || fail "scan exited $?"
[[ "$(account "$pane")" == "$first" ]] || fail "scan moved an agent whose transcript records no limit to $(account "$pane")"
jq -e --arg n "$name" '.agents[$n].session' "$state/hc-agents.json" >/dev/null || fail "scan did not record $name"

reset=$(date -u -d '+2 hours' +%s)
reset=$((reset - reset % 60))
ask "Reply with exactly this line and nothing else: $(limit_line "$reset")"
transcript_shows "$last_reply" -F "$(limit_line "$reset")" || fail "the agent did not print the limit line"
rm -f "$state/switched.json"
cls scan || fail "scan after a printed limit line exited $?"
[[ "$(account "$pane")" == "$first" ]] || fail "scan moved an agent that only printed a limit line to $(account "$pane")"
echo "printed limit: scan left the agent on $first"

inject_limit "$(limit_line "$reset")"
rm -f "$state/switched.json"
cls scan || fail "scan after a limit message exited $?"
check_told "scan after a limit" "hit its usage limit"
check_move "scan after a limit" "$first" "$hand"
first=$(account "$pane")

old=$(date -u -d '-1 hour' +%s)
inject_limit "$(limit_line "$old")"
rm -f "$state/switched.json"
profiles names | jq -R . | jq -s --arg keep "$first" --argjson u "$(($(date +%s) + 3600))" \
  'map(select(. != $keep) | {(.): {until: $u, reason: "e2e seed"}}) | add' >"$dir/state/limits.json"
cls scan || fail "scan after an old limit message exited $?"
jq -e --arg a "$first" 'has($a) | not' "$dir/state/limits.json" >/dev/null ||
  fail "scan held $first after a limit message whose reset has passed: $(jq -c . "$dir/state/limits.json")"
check_prompted "$first"
rm "$dir/state/limits.json"
check_agent "scan after an old limit message"
echo "old limit: scan held nothing and prompted the agent on $first to continue"

upane=$(hc run --bg --keep --no-parent --cwd "$dir" --json | jq -er .address)
hc send "$upane" "env -u OSC7577_TOKEN -u CLAUDE_CONFIG_DIR -u CLAUDE_TOOLS_PLAIN CLAUDE_TOOLS_PICK=0 ANTHROPIC_MODEL=haiku claude-tools rotate --dangerously-skip-permissions" --json >/dev/null
wait_ready "$upane" 120
upid=$(claude_in "$upane" | cut -f3)
grep -qx 'CLAUDE_TOOLS_ROTATE_ID=[0-9]*' <(tr '\0' '\n' <"/proc/$upid/environ") || fail "the claude function of the pane shell $SHELL did not start rotate"
uaccount=$(account "$upane")
[[ "$(name_of "$upane")" == null ]] || fail "the rotate agent kept a Core name"
prompt_to "$upane" "Remember the code word HERON. Reply only OK."
usid=$(sid_of "$upane")
said_in "$usid" '[.[] | select(.type == "assistant") | .message.model] | last' haiku ||
  fail "the rotate agent's transcript shows no haiku reply under ANTHROPIC_MODEL=haiku"
claude_in "$upane" | cut -f2 | grep -q -- --model && fail "the rotate agent has --model in its arguments, so the restore of the transcript model proves nothing"
echo "setup: unnamed rotate agent in $upane on $uaccount, session $usid, model from the pane shell's ANTHROPIC_MODEL, which the restarted server's shells lack"

if [[ -n $codex_ready ]]; then
  cpane=$(new_shell "$run-cx" codex --no-daemon -s read-only -a never)
  pre_sid=$(sid_of "$cpane")
  prompt_to "$cpane" "Remember the code word OTTER. Reply only OK."
  wait_ready "$cpane" 120
  check_codex_hook "$run-cx"
  csid=$(sid_of "$run-cx")
  [[ -n "$csid" && "$csid" != null && "$csid" == "$pre_sid" ]] || fail "Core reports no session id for the codex agent"
  echo "setup: codex agent $run-cx in $cpane, session $csid"
else
  echo "setup: codex agent skipped, $codex_skip"
fi

if [[ -n $oc_ready ]]; then
  OPENCODE_CONFIG_DIR="$dir/opencode" "$tools" agent start --background "$run-oc" --kind opencode --agent "$oc_agent" --cwd "$dir" ||
    fail "agent start of the opencode agent exited $?"
  prompt_to "$run-oc" "Remember the code word LYNX. Reply only OK."
  wait_ready "$run-oc" 180 >/dev/null
  osid=$(sid_of "$run-oc")
  opane=$(hc get --json "$run-oc" | jq -r .address)
  [[ -n "$osid" && "$osid" != null ]] || fail "Core reports no session id for the opencode agent"
  echo "setup: opencode agent $run-oc in $opane, session $osid"
fi

rm -f "$state/switched.json"
for target in "$name" ${codex_ready:+"$run-cx"}; do
  task=$(hc get "$target" --json | jq -er '.labels["claude-tools.owner"]')
  "$tools" agent report "$target" "$task" retry
done
cls scan || fail "scan before the server stop exited $?"
key="pane-$(tr ':' '-' <<<"$upane" | tr '[:upper:]' '[:lower:]')"
jq -e --arg k "$key" --arg s "$usid" '.agents[$k] | .session == $s and .rotate and .named == false and (.model | test("haiku"))' \
  "$state/hc-agents.json" >/dev/null || fail "scan did not record the unnamed agent as $key: $(jq -c --arg k "$key" '.agents[$k]' "$state/hc-agents.json")"
[[ -z $codex_ready ]] || jq -e --arg n "$run-cx" --arg s "$csid" '.agents[$n] | .kind == "codex" and .session == $s' "$state/hc-agents.json" >/dev/null ||
  fail "scan did not record the codex agent: $(jq -c --arg n "$run-cx" '.agents[$n]' "$state/hc-agents.json")"
[[ -z $oc_ready ]] || jq -e --arg n "$run-oc" --arg d "$dir/opencode" '.agents[$n].opencode_config.OPENCODE_CONFIG_DIR == $d' \
  "$state/hc-agents.json" >/dev/null || fail "scan did not record the config folder of the opencode agent"

python3 - "$dir" "$name" ${codex_ready:+"$run-cx"} <<'OVIS' >"$dir/ovis.log" 2>&1 &
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

folder = Path(sys.argv[1])
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
token = secrets.token_urlsafe(32)
env = dict(os.environ, HOST="127.0.0.1", PORT=str(port), OVIS_TOKEN=token,
           OVIS_STATE_DIR=str(folder / "ovis"), OVIS_PASTE_DIR=str(folder / "paste"),
           OVIS_HC_BIN=shutil.which("hc"), OVIS_RUNTIME="herdr-core",
           OVIS_TELEMETRY="0", OVIS_AUTO_UPDATE="0", HERDR_TEST_SESSION="1")
env.pop("OVIS_TAILSCALE_SERVE_ONLY", None)
server = subprocess.Popen(["ovis"], env=env)
try:
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/session",
                                 headers={"Authorization": "Bearer " + token})
    while not (folder / "ovis-stop").exists():
        if server.poll() is not None:
            raise RuntimeError("Ovis exited")
        if not (folder / "ovis-ready").exists():
            try:
                with urllib.request.urlopen(req, timeout=3) as response:
                    body = json.dumps(json.load(response))
                if all(name in body for name in sys.argv[2:]):
                    (folder / "ovis-ready").touch()
            except OSError:
                pass
        time.sleep(0.5)
finally:
    server.terminate()
    try:
        server.wait(timeout=10)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait()
        raise
    with socket.socket() as sock:
        if sock.connect_ex(("127.0.0.1", port)) == 0:
            raise RuntimeError("Ovis listener survived")
OVIS
ovis_pid=$!
for _ in {1..60}; do
  [[ ! -e $dir/ovis-ready ]] || break
  ps -p "$ovis_pid" >/dev/null || fail "Ovis exited during startup"
  sleep 1
done
[[ -e $dir/ovis-ready ]] || fail "Ovis did not list the scratch agents"
original=$(claude_in "$pane" | cut -f3)
hc server restart --json >/dev/null
wait_ready "$pane" 120
[[ $(claude_in "$pane" | cut -f3) == "$original" ]] || fail "restart replaced the Claude process"
hc server stop --json >/dev/null
for _ in $(seq 30); do
  [[ -z "$(claude_in "$pane")$(claude_in "$upane")" ]] && break
  sleep 1
done
[[ -z "$(claude_in "$pane")$(claude_in "$upane")" ]] || fail "claude outlived the stopped server"
hc ls --json >/dev/null
sites=("$(dirname "$(dirname "$tools")")"/lib/python*/site-packages)
PYTHONPATH="${sites[0]}" python3 - "$pane" ${cpane:+"$cpane"} "$upane" ${opane:+"$opane"} <<'SHELLS'
import json
import subprocess
import sys
import time
from claude_tools.core import shell_ready
targets = set(sys.argv[1:])
deadline = time.monotonic() + 60
since = None
while time.monotonic() < deadline:
    rows = [json.loads(subprocess.check_output(["hc", "get", t, "--json"], timeout=5)) for t in targets]
    ready = {r["address"] for r in rows if r["address"] in targets and r["pid"]
             and (r.get("foreground") or {}).get("pid") == r["pid"] and shell_ready(r)}
    since = (since or time.monotonic()) if ready == targets else None
    if since and time.monotonic() - since >= 2:
        break
    time.sleep(0.25)
else:
    sys.exit("no replacement shell before scan")
SHELLS
ps -p "$ovis_pid" >/dev/null || fail "Ovis exited before recovery"
cls scan || fail "automatic recovery failed"
restored_claude=$(claude_in "$pane" | cut -f3)
restored_codex=""
[[ -z $codex_ready ]] || restored_codex=$(proc_in "$cpane" 'codex|\.codex-wrapped')
[[ -n $restored_claude && $restored_claude != "$original" && (-z $codex_ready || -n $restored_codex) ]] || fail "missing managed recovery"
cls scan || fail "repeated recovery failed"
[[ $(claude_in "$pane" | cut -f3) == "$restored_claude" ]] || fail "repeated scan changed the recovered claude"
[[ -z $codex_ready || $(proc_in "$cpane" 'codex|\.codex-wrapped') == "$restored_codex" ]] || fail "repeated scan changed the recovered codex"
[[ -z $(claude_in "$upane") ]] || fail "the unnamed conversation received an automatic launch"
cls resume "$key" || fail "manual unnamed recovery failed"
if [[ -n $oc_ready ]]; then cls resume "$run-oc" || fail "manual OpenCode recovery failed"; fi
[[ "$(account "$pane")" == "$first" ]] || fail "restore put the agent on $(account "$pane"), not $first"
check_agent restore
echo "restore: back in $pane on $first"

wait_ready "$upane" 180 >/dev/null
[[ "$(name_of "$upane")" == null ]] || fail "restore left the unnamed agent with the name $(name_of "$upane")"
[[ "$(sid_of "$upane")" == "$usid" ]] || fail "restore changed the session of the unnamed agent"
[[ "$(account "$upane")" == "$uaccount" ]] || fail "restore put the unnamed agent on $(account "$upane"), not $uaccount"
upid=$(claude_in "$upane" | cut -f3)
grep -qx 'CLAUDE_TOOLS_ROTATE_ID=[0-9]*' <(tr '\0' '\n' <"/proc/$upid/environ") || fail "restore did not start the unnamed agent through rotate"
ucmd=$(claude_in "$upane" | cut -f2)
grep -q -- "--model claude-haiku" <<<"$ucmd" || fail "restore did not pin the transcript model: $ucmd"
grep -q -- "--dangerously-skip-permissions" <<<"$ucmd" || fail "restore dropped the unnamed agent's own flag: $ucmd"
[[ "$(sid_of "$upane")" == "$usid" ]] || fail "manual recovery selected another conversation"
prompt_to "$upane" "What was the code word I gave you? Reply with only the code word followed directly by the digit 7, no space."
said_in "$usid" "$last_reply" -i heron7 || fail "the unnamed agent lost its code word after the restore"
echo "restore: unnamed agent back in $upane on $uaccount through rotate with $(grep -o -- '--model [^ ]*' <<<"$ucmd")"
workspaces=$(hc ls --json | jq '.terminals | length')
cls resume "$key" || fail "resume of the running unnamed agent exited $?"
grep -q "$key is running already in pane $upane" "$state/events.log" || fail "resume did not find the running unnamed agent $key"
(($(hc ls --json | jq '.terminals | length') == workspaces)) || fail "resume of the running unnamed agent opened a workspace"
echo "resume: the running unnamed agent $key stays the only copy"

if [[ -n $codex_ready ]]; then
  wait_ready "$run-cx" 180 >/dev/null
  [[ "$(sid_of "$run-cx")" == "$csid" ]] || fail "restore changed the codex session"
  cpid=$(proc_in "$cpane" 'codex|\.codex-wrapped')
  [[ -n "$cpid" ]] || fail "restore started no codex in $cpane"
  ccmd=$(tr '\0' ' ' <"/proc/$cpid/cmdline")
  [[ "$ccmd" == *"codex --no-daemon resume $csid -s read-only -a never " ]] ||
    fail "restore did not start codex as resume $csid with its options and without its first prompt: $ccmd"
  prompt_to "$run-cx" "What was the code word I gave you? Reply with only the code word followed directly by the digit 7, no space."
  wait_ready "$run-cx" 120 >/dev/null
  check_codex_hook "$run-cx"
  [[ "$(sid_of "$run-cx")" == "$csid" ]] || fail "SessionStart changed the restored thread"
  hc read "$run-cx" --lines 40 | grep -qi otter7 || fail "the codex agent lost its code word after the restore"
  echo "restore: codex agent back in $cpane on session $csid"
else
  echo "restore of a codex agent: skipped, $codex_skip"
fi

if [[ -n $oc_ready ]]; then
  wait_ready "$run-oc" 180 >/dev/null
  [[ "$(sid_of "$run-oc")" == "$osid" ]] || fail "restore changed the opencode session"
  opid=$(proc_in "$opane" 'opencode|\.opencode2-wrap')
  [[ -n "$opid" ]] || fail "restore started no opencode in $opane"
  grep -qxF "OPENCODE_CONFIG_CONTENT={\"default_agent\": \"$oc_agent\"}" <(tr '\0' '\n' <"/proc/$opid/environ") ||
    fail "restore did not start opencode in its agent $oc_agent"
  grep -qxF "OPENCODE_CONFIG_DIR=$dir/opencode" <(tr '\0' '\n' <"/proc/$opid/environ") ||
    fail "restore did not give opencode the config folder it ran with, although the scanner lacks it"
  prompt_to "$run-oc" "What was the code word I gave you? Reply with only the code word followed directly by the digit 7, no space."
  wait_ready "$run-oc" 180 >/dev/null
  hc read "$run-oc" --lines 40 | grep -qi lynx7 || fail "the opencode agent lost its code word after the restore"
  echo "restore: opencode agent back in $opane on session $osid"
else
  echo "restore of an opencode agent: skipped, opencode or its config is missing on this host"
fi
for target in "$upane" ${codex_ready:+"$run-cx"} ${oc_ready:+"$run-oc"}; do
  hc keys --json "$target" ctrl+c >/dev/null 2>&1 || true
done
hc send --json "$upane" /exit >/dev/null 2>&1 || true

[[ $mode == settings ]] || ask "Delete every scheduled job with CronDelete. Reply only OK."
hc send --json "$name" /exit >/dev/null
for ((attempt = 0; attempt < 30; attempt++)); do
  if [[ -z "$(claude_in "$pane")" ]] && hc get "$pane" --json | jq -e '.foreground.pid == .pid' >/dev/null; then
    break
  fi
  sleep 1
done
((attempt < 30)) || fail "Claude did not exit and leave the Core agent list within 30 s"
cls scan || fail "scan after the exit exited $?"
[[ -z "$(claude_in "$pane")" ]] || fail "scan started an agent that exited on purpose"
jq -e --arg n "$name" --arg s "$sid" '(.agents | has($n) | not) and .ended[$n].session == $s' \
  "$state/hc-agents.json" >/dev/null ||
  fail "the record does not hold $name as ended: $(jq -c . "$state/hc-agents.json")"
echo "exit: $name stays gone and is recorded as ended"

hc kill "$pane" --json >/dev/null
hc rm "$pane" --json >/dev/null
cls resume "$name" || fail "resume exited $?"
new_pane=$(hc get --json "$name" | jq -r .address)
[[ "$new_pane" != "$pane" ]] || fail "resume reused the closed pane $pane"
pane=$new_pane
[[ "$(account "$pane")" == "$first" ]] || fail "resume put the agent on $(account "$pane"), not $first"
check_agent resume
jq -e --arg n "$name" '(.agents | has($n)) and (.ended | has($n) | not)' "$state/hc-agents.json" >/dev/null ||
  fail "the record still holds $name as ended after resume"
pid=$(for p in $(pgrep -x 'claude|\.claude-wrapped'); do
  env=$(tr '\0' '\n' 2>/dev/null <"/proc/$p/environ") || continue
  if grep -qx "HC_TERMINAL_ID=$pane" <<<"$env" && grep -qx "HC_TERMINAL_SOCKET=$sock" <<<"$env"; then echo "$p"; fi
done)
cls resume "$name" || fail "resume of the running agent exited $?"
[[ -n "$pid" && -d "/proc/$pid" ]] || fail "resume of the running agent restarted it"
out=$(cls resume nobody-e2e) && fail "resume of an unknown name exited 0"
grep -qF "resume failed: no record of nobody-e2e" <<<"$out" || fail "resume of an unknown name failed for another reason: $out"
echo "resume: back in new pane $pane on $first"

hc send --json "$name" /exit >/dev/null
for _ in $(seq 30); do
  [[ -z "$(claude_in "$pane")" ]] && break
  sleep 1
done
cls resume "$name" || fail "resume right after /exit exited $?"
[[ -n "$(claude_in "$pane")" ]] || fail "resume right after /exit started nothing"
check_agent "resume right after /exit"
echo "resume right after /exit: back in $pane"
if foreign_available; then
  foreign="$run-foreign"
  start_foreign_agent "$foreign" "$dir"
  cls scan || fail "scan with an agent of another user exited $?"
  [[ "$(foreign_pids)" == "$foreign_start_pids" ]] || fail "scan changed the claude processes of sl-factory"
  grep -q "$foreign" "$state/events.log" 2>/dev/null && fail "scan logged the agent of another user: $(grep "$foreign" "$state/events.log")"
  jq -e --arg n "$foreign" '(.agents | has($n) | not) and (.ended | has($n) | not)' "$state/hc-agents.json" >/dev/null ||
    fail "the record holds the agent of another user: $(jq -c . "$state/hc-agents.json")"
  if cls resume "$foreign"; then fail "resumed an unowned agent"; fi
  [[ "$(foreign_pids)" == "$foreign_start_pids" ]] || fail "resume restarted the agent of another user"
  out=$(cls switch "$foreign" 2>&1) && fail "switch of an agent of another user exited 0"
  [[ "$(foreign_pids)" == "$foreign_start_pids" ]] || fail "switch restarted the agent of another user: $out"
  echo "agent of another user: scan, resume and switch leave it running and unrecorded"
else
  echo "agent of another user: skipped, sl-factory has no account folder with a factory token or omer cannot sudo to it on this host"
fi
ok=1
