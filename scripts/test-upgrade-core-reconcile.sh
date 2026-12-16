#!/usr/bin/env bash
# Runs the real home-manager/modules/core-reconcile.py against fake Core
# sockets and real processes. The old Core runs in a transient systemd service,
# because the reconciler matches the socket owner's cgroup to its unit. The
# driver loads the reconciler's definitions and calls reconcile() on a server
# folder, or run() on a runtime directory, under the test's own directory; it
# never runs main(), which would scan the real /run/user.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")"
script=$PWD/../home-manager/modules/core-reconcile.py
work=$(mktemp -d /tmp/core-reconcile.XXXXXX)
unit=core-reconcile-test-${work##*.}
run=()
ctl=()
cleanup() {
  : >"$work/stop-fixtures"
  stop_cores
  wait 2>/dev/null || true
  rm -rf -- "${work:?}"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
mkdir -p "$work/run/herdr-core" "$work/run/$unit" "$work/old" "$work/new"
: >"$work/run/$unit/environment"
sock=$work/run/herdr-core/default.sock

# The reconciler accepts a socket only when its owner's executable is named
# herdr-core, and replaces the Core only when the new owner's executable is the
# packaged client it was given. Two copies of Python stand in for both builds.
mapfile -t py < <(python3 -c 'import os, sys
print(os.path.realpath(sys.executable))
print(sys.base_prefix)
print(os.pathsep.join(p for p in sys.path if p))')
cp "${py[0]}" "$work/old/herdr-core"
cp "${py[0]}" "$work/new/herdr-core"
export PYTHONHOME=${py[1]} PYTHONPATH=${py[2]}

cat >"$work/core.py" <<'CORE'
import json, os, socket, subprocess, sys, time

path, version, rows, stop = sys.argv[1], sys.argv[2], json.loads(sys.argv[3]), sys.argv[4]
deadline = time.time() + 60
job = os.path.join(os.path.dirname(stop), "job")
if os.path.exists(job):
    with open(job) as f:
        child = subprocess.Popen(json.load(f), stdin=subprocess.DEVNULL)
    with open(job + "-pid", "w") as f:
        f.write(f"{child.pid}\n")
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen(4)
    server.settimeout(0.1)
    try:
        while not os.path.exists(stop) and time.time() < deadline:
            try:
                conn, _ = server.accept()
            except socket.timeout:
                continue
            conn.settimeout(10)
            with conn, conn.makefile("rwb") as stream:
                for line in stream:
                    request = json.loads(line)
                    method = request["method"]
                    if method == "hello":
                        reply = {"result": {"version": version}}
                    elif method == "terminal.list":
                        reply = {"result": {"terminals": rows}}
                    elif method == "server.restart":
                        os.unlink(path)
                        reply = {"result": {"stopped": True}}
                    else:
                        reply = {"error": {"message": "unknown method"}}
                    reply.update(jsonrpc="2.0", id=request["id"])
                    stream.write(json.dumps(reply).encode() + b"\n")
                    stream.flush()
                    if method == "server.restart":
                        sys.exit(0)
    finally:
        if os.path.exists(path):
            os.unlink(path)
CORE

# The packaged client starts the replacement Core with "ls --json". The copy of
# Python runs this file as its script "ls" from the folder the driver runs in.
cat >"$work/new/ls" <<'LS'
import os, subprocess, sys, time

path = os.path.join(os.environ["XDG_RUNTIME_DIR"], "herdr-core", os.environ["HC_SESSION"] + ".sock")
with open("version") as f:
    version = f.read().strip()
with open("rows") as f:
    rows = f.read()
core = subprocess.Popen(
    [sys.executable, "../core.py", path, version, rows, "../stop"],
    start_new_session=True, stdin=subprocess.DEVNULL,
    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
)
with open("pid", "a") as f:
    f.write(f"{core.pid}\n")
deadline = time.time() + 10
while not os.path.exists(path):
    if time.time() > deadline or core.poll() is not None:
        sys.exit("the replacement Core never listened")
    time.sleep(0.05)
LS

cat >"$work/driver.py" <<'DRIVER'
import ast, sys
from pathlib import Path

script, step, path, binary, target, mode = sys.argv[1:]
tree = ast.parse(Path(script).read_text(), script)
kept = (ast.Import, ast.ImportFrom, ast.FunctionDef, ast.ClassDef, ast.Assign)
tree.body = [node for node in tree.body if isinstance(node, kept)]
names = {"__name__": "core_reconcile"}
exec(compile(tree, script, "exec"), names)
# A task name can contain a closing parenthesis and incomplete UTF-8.
Path("/proc/self/comm").write_bytes(b"scan)\xff")
try:
    names[step](Path(path), Path(binary), names["version"](target), mode == "check")
except Exception as exc:
    cause = f" ({type(exc.__cause__).__name__}: {exc.__cause__})" if exc.__cause__ else ""
    print(f"error: {exc}{cause}")
    sys.exit(1)
DRIVER

# start_old VERSION ROWS: serves ROWS as the old Core in its own unit.
start_old() {
  rm -f "$sock" "$work/stop"
  local args=(--quiet --collect --unit="$unit" -p RuntimeMaxSec=90
    -E "PYTHONHOME=$PYTHONHOME" -E "PYTHONPATH=$PYTHONPATH" -E "XDG_STATE_HOME=$work/state"
    "$work/old/herdr-core" "$work/core.py" "$sock" "$1" "$2" "$work/stop")
  "${run[@]}" "${args[@]}"
  for _ in $(seq 200); do
    [[ -S $sock ]] && break
    sleep 0.05
  done
  [[ -S $sock ]] || {
    echo "not ok - the fake Core never listened" >&2
    exit 1
  }
  [[ -e $work/job ]] || return 0
  for _ in $(seq 200); do
    [[ -e $work/job-pid ]] && grep -q "$(<"$work/job-slice")" "/proc/$(<"$work/job-pid")/cgroup" && return
    sleep 0.05
  done
  echo "not ok - the fake Core's job never started" >&2
  exit 1
}

# stop_cores: stops the fake Cores through the stop file and waits for them.
# The test's own unit is stopped if it outlives that wait; a replacement Core
# ends at its own deadline.
stop_cores() {
  local pid stopped=false
  : >"$work/stop"
  if ((${#ctl[@]})); then
    for _ in $(seq 200); do
      if [[ $("${ctl[@]}" show -p ActiveState --value "$unit.service" 2>/dev/null) != active ]]; then
        stopped=true
        break
      fi
      sleep 0.05
    done
    $stopped || "${ctl[@]}" stop "$unit.service" 2>/dev/null || true
  fi
  if [[ -e $work/new/pid ]]; then
    while read -r pid; do
      for _ in $(seq 200); do
        [[ -e /proc/$pid ]] || break
        sleep 0.05
      done
    done <"$work/new/pid"
  fi
  if [[ -e $work/job-pid ]]; then
    for _ in $(seq 200); do
      [[ -e /proc/$(<"$work/job-pid") ]] || break
      sleep 0.05
    done
  fi
  rm -f "$work/new/pid" "$sock" "$work/job-pid"
}

# ready PID: waits until PID runs the Core build's copy of Python.
ready() {
  for _ in $(seq 200); do
    [[ $(readlink "/proc/$1/exe" 2>/dev/null) == "$work/new/herdr-core" ]] && return
    sleep 0.05
  done
  echo "not ok - fixture $1 never started" >&2
  exit 1
}

failures=0
# run_case NAME MODE OLD-VERSION ROWS NEW-ROWS EXPECTED-STATUS EXPECTED-OUTPUT
run_case() {
  local out status=0
  start_old "$3" "[$4]"
  echo 0.1.23 >"$work/new/version"
  echo "[$5]" >"$work/new/rows"
  out=$(cd "$work/new" && timeout 60 python3 "$work/driver.py" "$script" reconcile "$work/run/$unit" \
    "$work/new/herdr-core" 0.1.23 "$2") || status=$?
  stop_cores
  verdict "$1" "$6" "$7"
}

# verdict NAME EXPECTED-STATUS EXPECTED-OUTPUT: compares them with status and out.
verdict() {
  if [[ $status == "$2" && $out == "$3" ]]; then
    echo "ok - $1"
  else
    echo "not ok - $1: exit $status, printed '$out', expected exit $2 and '$3'"
    failures=$((failures + 1))
  fi
}

# run_runtime NAME MODE EXPECTED-STATUS EXPECTED-OUTPUT: runs the whole
# reconciler on the runtime directory $work/runtime.
run_runtime() {
  local out status=0
  out=$(timeout 60 python3 "$work/driver.py" "$script" run "$work/runtime" \
    "$work/new/herdr-core" 0.1.23 "$2" 2>&1) || status=$?
  verdict "$1" "$3" "$4"
}

row() { # ADDRESS STATE STATUS PID
  jq -nc --arg address "$1" --arg state "$2" --argjson status "$3" --argjson pid "$4" \
    '{address: $address, state: $state, pid: $pid, status: $status}'
}

# A user manager runs the fake Core's unit; a runner without one, such as a
# GitHub-hosted runner, uses the system manager through sudo.
if systemctl --user show-environment >/dev/null 2>&1; then
  run=(systemd-run --user) ctl=(systemctl --user)
elif sudo -n true 2>/dev/null; then
  run=(sudo -n systemd-run --uid="$(id -u)" --gid="$(id -g)") ctl=(sudo -n systemctl)
else
  echo "not ok - no systemd manager can run the fake Core's unit" >&2
  exit 1
fi

# A local program that runs until the test ends, at most 300 seconds.
"$work/new/herdr-core" -c 'import os, sys, time
with open("/proc/self/comm", "wb") as comm:
    comm.write(b"program)\xff")
deadline = time.time() + 300
while not os.path.exists(sys.argv[1]) and time.time() < deadline:
    time.sleep(0.05)' "$work/stop-fixtures" &
program=$!
ready "$program"
# A pid of another host's Core, which names no process here.
elsewhere=$(($(</proc/sys/kernel/pid_max) + 1))
remote="$(row devbox/t1b live '{"state":"done"}' "$elsewhere"),$(row nixos-rog/t1m live '{"state":"working"}' "$elsewhere"),$(row devbox/t2 live '{"state":"blocked"}' null)"
local_idle=$(row t1 live '{"state":"idle"}' "$program")

run_case "terminals of another machine's Core leave a same-build check nothing to drain" \
  check 0.1.23 "$remote" "" 0 ""
run_case "a working terminal of another machine's Core does not stop an upgrade's check" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
run_case "an upgrade restarts the Core and keeps its own programs beside another machine's terminals" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle,$(row devbox/t1b starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
run_case "a working local agent still needs a drain" \
  check 0.1.22 "$remote,$(row t1 live '{"state":"working"}' "$program")" "" 1 \
  "error: $unit: drain before changing Core builds"
run_case "a local terminal that is not live is still unresolved" \
  check 0.1.22 "$remote,$(row t1 starting null "$program")" "" 1 \
  "error: $unit: cannot verify managed session (Deferred: unresolved program)"

# A restart drops every connection to the Core, and Core ends an exec or a
# put whose connection goes, here or on the machine it runs on. The fake
# client is the Core build's copy of Python running a file named exec or put.
# Core notes each exec before it starts the
# program, then runs the program as its own child in a scope under
# app-jobs.slice; the fake Core starts such a child when $work/job holds its
# command line.
mkdir -p "$work/client" "$work/state/herdr-core/default/execs"
ln -s run "$work/run-alias"
printf '%s\n' 'import os, time' 'deadline = time.time() + 120' \
  'while not any(map(os.path.exists, ("../stop-clients", "../stop-fixtures"))) and time.time() < deadline:' \
  '    time.sleep(0.05)' >"$work/client/exec"
printf '%s\n' 'import os, sys, time' 'deadline = time.time() + 60' \
  'while not any(map(os.path.exists, sys.argv[1:])) and time.time() < deadline:' \
  '    time.sleep(0.05)' >"$work/client/job"
ln -s exec "$work/client/put"
# start_client COMMAND VAR=VALUE...: starts an hc client whose Core variables are
# only these, and sets client.
start_client() {
  local command=$1
  shift
  (cd "$work/client" && exec env -u HC_SOCKET -u HC_SESSION -u XDG_RUNTIME_DIR "$@" "$work/new/herdr-core" "$command") &
  client=$!
  ready "$client"
}
stop_client() {
  : >"$work/stop-clients"
  wait "$client" || true
  rm "$work/stop-clients"
}
# start_job SLICE COMMAND...: makes the next fake Core start COMMAND, which
# runs the job file, and wait until it runs in SLICE.
start_job() {
  echo "$1" >"$work/job-slice"
  shift
  jq -nc '$ARGS.positional' --args -- "$@" "$work/new/herdr-core" "$work/client/job" "$work/stop" "$work/stop-fixtures" >"$work/job"
}
note=$work/state/herdr-core/default/execs/12345-0123456789abcdef
touch "$note"
run_case "an exec that this Core is starting needs a drain" \
  check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
touch -d '-5 minutes' "$note"
run_case "an exec noted minutes ago with no program running has ended" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
start_job "/$unit.service"
run_case "a child of this Core outside the job slice is not an exec" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
if [[ ${run[0]} == systemd-run ]]; then
  start_job /app-jobs.slice/ systemd-run --user --scope --quiet --collect --slice=app-jobs.slice --
  run_case "an exec whose program this Core still runs needs a drain" \
    check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
fi
rm "$note" "$work/job" "$work/job-slice"
start_client exec HC_SESSION=default XDG_RUNTIME_DIR="$work/run"
run_case "an hc exec through this Core needs a drain" \
  check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
stop_client
start_client put HC_SESSION=default XDG_RUNTIME_DIR="$work/run"
run_case "an hc put through this Core needs a drain" \
  check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
stop_client
start_client exec HC_SOCKET=../run/herdr-core/default.sock
run_case "an hc exec that names this Core's socket by a relative path needs a drain" \
  check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
stop_client
start_client exec XDG_RUNTIME_DIR="$work/run-alias"
run_case "an hc exec that reaches this Core's socket through another path needs a drain" \
  check 0.1.22 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
stop_client
start_client exec HC_SESSION=other XDG_RUNTIME_DIR="$work/run"
run_case "an hc exec through another session's Core leaves this one alone" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
stop_client
start_client exec HC_SESSION=other
run_case "an hc exec without a runtime directory reaches the user's Core, not this one" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
stop_client

# What the reconciler finds before it reaches a server's terminals: a check
# that cannot inspect a server refuses, while the activation step skips it.
server=hc-serve-0123abcd
mkdir -p "$work/runtime"
run_runtime "a runtime without Core sessions has nothing to check" check 0 ""
mkdir -p "$work/runtime/$server"
: >"$work/runtime/$server/environment"
run_runtime "a check refuses Core sessions while the user manager is unavailable" check 1 \
  "error: cannot inspect Core without the user manager"
run_runtime "the activation step leaves sessions alone while the user manager is unavailable" restart 0 ""
mkdir -p "$work/runtime/systemd"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$work/runtime/systemd/private"
run_runtime "a check refuses a session whose socket is missing" check 1 \
  "error: $server: cannot inspect, missing standard endpoint (Deferred: missing standard endpoint)"
run_runtime "the activation step skips a session whose socket is missing" restart 0 \
  "$server: skipped, missing standard endpoint"
echo 'HC_SOCKET=/elsewhere.sock' >"$work/runtime/$server/environment"
run_runtime "a check leaves a session with a custom endpoint alone" check 0 \
  "$server: skipped, custom endpoint"
# A runtime directory that cannot be read hides its sessions; only a missing
# one has none. Root reads it anyway, so this needs another user.
if ((EUID != 0)); then
  chmod 000 "$work/runtime"
  run_runtime "a check refuses a runtime directory it cannot read" check 1 \
    "error: cannot inspect Core sessions: PermissionError (PermissionError: [Errno 13] Permission denied: '$work/runtime')"
  run_runtime "the activation step skips a runtime directory it cannot read" restart 0 \
    "skipped, cannot list $work/runtime: PermissionError"
  chmod 700 "$work/runtime"
fi
rm -r "$work/runtime"
run_runtime "a missing runtime directory has no Core sessions" check 0 ""

((failures == 0)) || {
  echo "$failures failures" >&2
  exit 1
}
