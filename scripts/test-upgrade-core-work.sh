#!/usr/bin/env bash
# Runs the real scripts/core-work.py against a fake Core socket and real
# processes. Only the Core's answers are faked: the probe still reads /proc, the
# socket's peer and its owner. Every case needs a successful probe exit and its
# whole output, so a working or blocked agent reported as idle, or an idle one
# reported as uncertain, fails here.
set -euo pipefail
cd "$(dirname "$0")"
probe=$PWD/core-work.py
work=$(mktemp -d /tmp/core-work.XXXXXX)
core=
# Every background process ends by itself: the fixtures wait on a FIFO that
# cleanup writes to, and the fake Core waits for the stop file. Each also has its
# own deadline, so none outlives a test that dies.
cleanup() {
  local fifo
  : >"$work/stop"
  for fifo in "$work"/fifo-*; do
    exec 4<>"$fifo"
    echo >&4
    exec 4>&-
  done
  wait 2>/dev/null || true
  rm -rf -- "${work:?}"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
mkdir -p "$work/run/herdr-core"
mkfifo "$work/fifo-program" "$work/fifo-idle" "$work/fifo-busy" "$work/fifo-agent"

# The probe accepts a socket only when its owner's executable is named herdr-core.
mapfile -t py < <(python3 -c 'import os, sys
print(os.path.realpath("/proc/self/exe"))
print(sys.base_prefix)
print(os.pathsep.join(p for p in sys.path if p))')
cp "${py[0]}" "$work/herdr-core"
# A copy of bash serves as a program that is not a shell (prog) and as an agent,
# which the probe recognizes by the name claude.
cp "$(command -v bash)" "$work/prog"
cp "$(command -v bash)" "$work/claude"
cat >"$work/core.py" <<'CORE'
import json, os, socket, sys, time

path, rows, stop = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen(1)
    server.settimeout(0.1)
    deadline = time.time() + 10
    while True:
        try:
            conn, _ = server.accept()
            break
        except socket.timeout:
            if os.path.exists(stop) or time.time() > deadline:
                sys.exit(1)
    conn.settimeout(10)
    with conn, conn.makefile("rwb") as stream:
        for _ in range(2):
            request = json.loads(stream.readline())
            if request["method"] == "terminal.list":
                result = {"terminals": rows}
            else:
                result = {"pid": os.getpid(), "holders": []}
            stream.write(json.dumps({"id": request["id"], "result": result}).encode() + b"\n")
            stream.flush()
        # Stay up while the probe scans /proc, until run_probe creates the stop file.
        deadline = time.time() + 60
        while not os.path.exists(stop) and time.time() < deadline:
            time.sleep(0.05)
CORE
cat >"$work/agent.sh" <<'AGENT'
exec 3<>"$1"
read -r -t 300 _ <&3
AGENT
cat >"$work/parent.sh" <<'PARENT'
"$1" "$2" "$3" &
wait
PARENT

# spawn CMD...: starts CMD in the background and sets pid to its process id.
spawn() {
  "$@" &
  pid=$!
}

# child_of PID: waits for PID's first child and prints it.
child_of() {
  local child
  for _ in $(seq 100); do
    child=$(pgrep -P "$1" | head -n 1) && [[ -n $child ]] && {
      echo "$child"
      return
    }
    sleep 0.05
  done
  echo "no child of $1" >&2
  return 1
}

# run_probe ROW: serves ROW as the only terminal, runs the probe and sets out
# and status. The fake Core and the probe have deadlines, and the Core is
# stopped through its stop file and reaped here whatever the probe did.
run_probe() {
  local sock=$work/run/herdr-core/core.sock ready=0
  rm -f "$sock" "$work/stop"
  PYTHONHOME=${py[1]} PYTHONPATH=${py[2]} "$work/herdr-core" "$work/core.py" "$sock" "[$1]" "$work/stop" &
  core=$!
  for _ in $(seq 200); do
    [[ -S $sock ]] && {
      ready=1
      break
    }
    sleep 0.05
  done
  status=0
  if ((ready)); then
    out=$(XDG_RUNTIME_DIR=$work/run timeout 30 python3 "$probe") || status=$?
  else
    echo "not ok - the fake Core never listened" >&2
    exit 1
  fi
  : >"$work/stop"
  wait "$core" 2>/dev/null || true
  core=
}

row() { # STATE STATUS PID FOREGROUND [EXTRA]
  jq -nc --arg state "$1" --argjson status "$2" --argjson pid "$3" --argjson fg "$4" --argjson extra "${5:-{\}}" \
    '{address: "terminal", state: $state, pid: $pid, status: $status, foreground: (if $fg then {pid: $fg} else null end)} + $extra'
}

# What the probe says about the environment that runs the test, not about the
# terminals of the fake Core: the fixture's processes sit outside Core's scopes,
# and a developer machine may run a real Core and jobs of its own.
environment='^(unchecked: Core terminal outside its scope|active job scope|unchecked: terminal scope with surviving workers|unchecked: Core with an unverified socket|unchecked: holder without a verified Core)$'

failures=0
# check NAME EXPECTED: the probe exited 0 and printed exactly EXPECTED.
check() {
  local got
  got=$(grep -vE "$environment" <<<"$out" || true)
  if ((status == 0)) && [[ $got == "$2" ]]; then
    echo "ok - $1"
  else
    echo "not ok - $1: exit $status, printed '$got', expected '$2'"
    failures=$((failures + 1))
  fi
}

spawn "$work/prog" "$work/agent.sh" "$work/fifo-program"
program=$pid
spawn bash "$work/agent.sh" "$work/fifo-idle"
idle_shell=$pid
spawn bash "$work/parent.sh" "$work/prog" "$work/agent.sh" "$work/fifo-busy"
busy_shell=$pid
busy_child=$(child_of "$busy_shell")
spawn bash "$work/parent.sh" "$work/claude" "$work/agent.sh" "$work/fifo-agent"
agent_shell=$pid
agent=$(child_of "$agent_shell")
boot=$(<"/proc/sys/kernel/random/boot_id")
ticks=$(sed 's/.*) //' "/proc/$agent/stat" | cut -d ' ' -f 20)
launched=$(jq -nc --arg id "$boot:$agent:$ticks" '{reported: true, labels: {"claude-tools.process": $id}}')
stale=$(jq -nc --arg id "$boot:$agent:0" '{reported: true, labels: {"claude-tools.process": $id}}')
unreported=$(jq -nc --arg id "$boot:$agent:$ticks" '{reported: false, labels: {"claude-tools.process": $id}}')

run_probe "$(row live '{"state":"working"}' "$program" "$program")"
check "a working agent is reported" "Core agent is working"
run_probe "$(row live '{"state":"blocked"}' "$program" "$program")"
check "a blocked agent is reported" "Core agent is blocked"
for state in idle "done"; do
  run_probe "$(row live "{\"state\":\"$state\"}" "$program" "$program")"
  check "a $state agent leaves nothing to report" ""
done
run_probe "$(row live '{"state":"thinking"}' "$program" "$program")"
check "an unknown agent state is uncertain" "unchecked: uncertain agent state"
run_probe "$(row live null "$idle_shell" "$idle_shell")"
check "an idle shell leaves nothing to report" ""
run_probe "$(row live null "$busy_shell" "$busy_child")"
check "a shell with a running command is reported" "shell has active children"
run_probe "$(row live '{"state":"idle"}' "$agent_shell" "$agent" "$launched")"
check "an idle agent that Core launched in a shell leaves nothing to report" ""
run_probe "$(row live '{"state":"idle"}' "$agent_shell" "$agent" "$stale")"
check "an agent whose launch label is stale counts as a running command" "shell has active children"
run_probe "$(row live '{"state":"idle"}' "$agent_shell" "$agent" "$unreported")"
check "an agent Core has not reported counts as a running command" "shell has active children"
run_probe "$(row starting null "$program" "$program")"
check "a terminal that is not live is unresolved" "unchecked: unresolved Core terminal"
run_probe "$(row live '{"state":"idle"}' "$program" null)"
check "a terminal without a foreground process is unresolved" "unchecked: unresolved foreground"
run_probe "$(row finished null "$program" "$program")"
check "a finished terminal leaves nothing to report" ""
elsewhere=$(($(</proc/sys/kernel/pid_max) + 1))
run_probe "$(row live '{"state":"working"}' "$elsewhere" "$elsewhere" '{"address":"devbox/t1b"}')"
check "a terminal of another machine's Core is that machine's work" ""
run_probe '"not a terminal"'
check "an unreadable reply is unchecked" "unchecked: cannot reconcile Core processes and terminal sockets"

((failures == 0)) || {
  echo "$failures failures" >&2
  exit 1
}
