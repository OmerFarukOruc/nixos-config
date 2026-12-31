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
interlopers=()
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
print(os.path.realpath("/proc/self/exe"))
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
fakemode = os.path.join(os.path.dirname(stop), "fakemode")
sent = os.path.join(os.path.dirname(stop), "sent")
sent_params = sent + "-params"
if os.path.exists(job):
    with open(job) as f:
        child = subprocess.Popen(json.load(f), stdin=subprocess.DEVNULL)
    with open(job + "-pid", "w") as f:
        f.write(f"{child.pid}\n")
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen(4)
    server.settimeout(0.1)
    released = False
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
                    mode = open(fakemode).read().strip() if os.path.exists(fakemode) else ""
                    with open(sent, "a") as log:
                        log.write(method + "\n")
                    with open(sent_params, "a") as log:
                        log.write(method + " " + json.dumps(request.get("params") or {}, sort_keys=True) + "\n")
                    # A Core from before the guarded method restarts only with
                    # server.restart; one that lists it must be asked only so.
                    restarts = ("server.restart",) if mode == "old" else ("server.restart_if_idle",)
                    if method == "hello":
                        reply = {"result": {"version": version, "methods": [] if mode == "old" else ["server.restart_if_idle"]}}
                    elif method == "terminal.list":
                        reply = {"result": {"terminals": rows}}
                    elif mode == "busy" and method in restarts:
                        reply = {"error": {"code": -32000, "message": "busy", "data": {"kind": "busy"}}}
                    elif mode == "unsupported" and method in restarts:
                        reply = {"error": {"code": -32601, "message": "unknown method", "data": {"kind": "unknown_method"}}}
                    elif method in restarts:
                        os.unlink(path)
                        released = True
                        reply = {"result": {"stopped": True}}
                    else:
                        reply = {"error": {"message": "unknown method"}}
                    reply.update(jsonrpc="2.0", id=request["id"])
                    stream.write(json.dumps(reply).encode() + b"\n")
                    stream.flush()
                    if method in restarts and "result" in reply:
                        sys.exit(0)
    finally:
        # Once the socket was released, a replacement may own it already.
        if not released and os.path.exists(path):
            os.unlink(path)
CORE

# The packaged client starts the replacement Core with "ls --json". The copy of
# Python runs this file as its script "ls" from the folder the driver runs in.
cat >"$work/new/ls" <<'LS'
import json, os, subprocess, sys, time

path = os.path.join(os.environ["XDG_RUNTIME_DIR"], "herdr-core", os.environ["HC_SESSION"] + ".sock")
# A client of the previous generation takes the socket first, once; the packaged
# client then refuses a Core of another build, as the real one does with exit 5.
if os.path.exists("race"):
    with open("race") as f:
        race = json.load(f)
    os.unlink("race")
    # The reconciler pointed XDG_RUNTIME_DIR at the test's directory; the manager is elsewhere.
    subprocess.run(race["argv"], check=True, env={**os.environ, "XDG_RUNTIME_DIR": race["runtime"]})
    deadline = time.time() + 10
    while not os.path.exists(path) and time.time() < deadline:
        time.sleep(0.05)
    print("different Core build; reconcile the managed server before starting work", file=sys.stderr)
    sys.exit(5)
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

script, step, path, binary, target, mode, *wait = sys.argv[1:]
tree = ast.parse(Path(script).read_text(), script)
kept = (ast.Import, ast.ImportFrom, ast.FunctionDef, ast.ClassDef, ast.Assign)
tree.body = [node for node in tree.body if isinstance(node, kept)]
names = {"__name__": "core_reconcile"}
exec(compile(tree, script, "exec"), names)
# A task name can contain a closing parenthesis and incomplete UTF-8.
Path("/proc/self/comm").write_bytes(b"scan)\xff")
try:
    names[step](Path(path), Path(binary), names["version"](target), mode == "check", *map(float, wait))
except Exception as exc:
    cause = f" ({type(exc.__cause__).__name__}: {exc.__cause__})" if exc.__cause__ else ""
    print(f"error: {exc}{cause}")
    sys.exit(1)
DRIVER

# start_old VERSION ROWS: serves ROWS as the old Core in its own unit.
start_old() {
  rm -f "$sock" "$work/stop" "$work/sent"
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

# start_race ROWS [MODE]: the next replacement start finds a Core of another build
# serving ROWS on the socket, in a unit of its own, as a client of the previous
# generation would leave it. It lists the guarded method, unless MODE "old" says it
# is from before the method; MODE "busy" makes it answer busy. Its requests are
# logged under $work/interloper.
start_race() {
  local iunit
  iunit=hc-serve-$(printf %08x $((RANDOM * 32768 + RANDOM)))
  rm -rf -- "${work:?}/interloper"
  mkdir -p "$work/run/$iunit" "$work/interloper"
  : >"$work/run/$iunit/environment"
  [[ -n ${2:-} ]] && echo "$2" >"$work/interloper/fakemode"
  jq -nc --arg runtime "${XDG_RUNTIME_DIR:-/run/user/$UID}" '{runtime: $runtime, argv: $ARGS.positional}' --args -- "${run[@]}" --quiet --collect --unit="$iunit" -p RuntimeMaxSec=90 \
    -E "PYTHONHOME=$PYTHONHOME" -E "PYTHONPATH=$PYTHONPATH" -E "XDG_STATE_HOME=$work/state" \
    "$work/old/herdr-core" "$work/core.py" "$sock" 0.1.22 "[$1]" "$work/interloper/stop" >"$work/new/race"
  interlopers+=("$iunit")
}

# stop_cores: stops the fake Cores through the stop file and waits for them.
# The test's own unit is stopped if it outlives that wait; a replacement Core
# ends at its own deadline.
stop_cores() {
  local pid stopped=false
  : >"$work/stop"
  [[ -d $work/interloper ]] && : >"$work/interloper/stop"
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
  for iunit in "${interlopers[@]}"; do
    "${ctl[@]}" stop "$iunit.service" 2>/dev/null || true
    rm -rf -- "${work:?}/run/$iunit"
  done
  interlopers=()
  rm -f "$work/new/pid" "$work/new/race" "$sock" "$work/job-pid"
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
    "$work/new/herdr-core" 0.1.23 "$2" ${wait:+"$wait"}) || status=$?
  stop_cores
  verdict "$1" "$6" "$7"
}

# sent_check NAME METHOD yes|no [FILE]: whether the last fake Core (or the Core
# that logged to FILE) was sent METHOD.
sent_check() {
  local found=no
  grep -qFx "$2" "${4:-$work/sent}" 2>/dev/null && found=yes
  if [[ $found == "$3" ]]; then
    echo "ok - $1"
  else
    echo "not ok - $1: $2 sent was $found, expected $3"
    failures=$((failures + 1))
  fi
}

# params_check NAME METHOD PARAMS [FILE]: whether METHOD was sent with exactly
# PARAMS (JSON, keys sorted) to the last fake Core (or the Core that logged to FILE).
params_check() {
  if grep -qFx "$2 $3" "${4:-$work/sent}-params" 2>/dev/null; then
    echo "ok - $1"
  else
    echo "not ok - $1: $2 was not sent with $3"
    failures=$((failures + 1))
  fi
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
sent_check "a Core that lists the guarded method is restarted only through it" server.restart_if_idle yes
params_check "with the terminals the scan saw and the pid of each program" server.restart_if_idle \
  "{\"programs\": {\"t1\": $program}}"
sent_check "and never with the unconditional restart" server.restart no

# Core stores the environment of the client that started it. Ovis sets HC_SOCKET
# to the session's own socket for the hc it runs.
own_socket="HC_SOCKET=\"$sock\""
echo "$own_socket" >"$work/run/$unit/environment"
run_case "a Core that a client with HC_SOCKET started on the session's own socket is restarted" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 0 "$unit: Core updated, 1 programs preserved"
run_case "and its work is seen in the check" \
  check 0.1.22 "$remote,$(row t1 starting null "$program")" "" 1 \
  "error: $unit: cannot verify managed session (Deferred: unresolved program)"
echo "HC_SOCKET=\"$work/run/herdr-core/other.sock\"" >"$work/run/$unit/environment"
run_case "a Core on another session's socket is left alone" \
  restart 0.1.22 "$remote,$local_idle" "" 1 "error: custom endpoint"
sent_check "and is sent nothing" hello no
: >"$work/run/$unit/environment"

# One-time migration: a Core from before the guarded method, with no work the scan
# sees, is restarted with the unconditional restart, in the check too (allowed).
echo old >"$work/fakemode"
run_case "a Core without the guarded method and no work passes the check" \
  check 0.1.22 "$remote,$local_idle" "" 0 ""
sent_check "the check restarts nothing" server.restart no
run_case "a Core without the guarded method and no work is restarted once, unconditionally" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle,$(row devbox/t1b starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
sent_check "the migration sends server.restart" server.restart yes
sent_check "and never the guarded method it lacks" server.restart_if_idle no
for mode in check restart; do
  run_case "a Core without the guarded method and visible work is deferred in the $mode step" \
    "$mode" 0.1.22 "$remote,$(row t1 live '{"state":"working"}' "$program")" "" 1 \
    "error: $unit: drain before changing Core builds"
  sent_check "and is never restarted in the $mode step" server.restart no
done
# A client of the previous generation can start its own Core before the replacement
# does. The restart is repeated for a Core that lists the guarded method and holds
# no more than the first Core did, and only through that method, with the first
# Core's terminals. A Core without the method is left alone: nothing can make its
# restart conditional.
start_race "$remote,$local_idle"
run_case "a replacement start that loses the socket to another build restarts that Core and then wins" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle,$(row devbox/t1b starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
sent_check "the Core that took the socket was restarted through the guarded method" server.restart_if_idle yes "$work/interloper/sent"
params_check "with the terminals of the first Core" server.restart_if_idle \
  "{\"programs\": {\"t1\": $program}}" "$work/interloper/sent"
sent_check "and never unconditionally" server.restart no "$work/interloper/sent"
start_race "$remote,$local_idle"
echo "$own_socket" >"$work/run/${interlopers[-1]}/environment"
run_case "a Core that a client with HC_SOCKET started in that moment is restarted too" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 0 "$unit: Core updated, 1 programs preserved"
start_race "$remote,$local_idle,$(row t2 live '{"state":"idle"}' "$program")"
run_case "a Core that took the socket and holds another program is not restarted" \
  restart 0.1.22 "$remote,$local_idle" "" 1 \
  "error: ${interlopers[-1]}: drain before changing Core builds"
sent_check "and is never sent a restart" server.restart_if_idle no "$work/interloper/sent"
start_race "$remote,$local_idle" old
run_case "a Core without the guarded method that took the socket is not restarted" \
  restart 0.1.22 "$remote,$local_idle" "" 1 \
  "error: Cannot verify replacement Core (Deferred: replacement Core cannot restart only when idle)"
sent_check "and is never sent the unconditional restart" server.restart no "$work/interloper/sent"
# The client that started the other Core is often still working with it.
start_race "$remote,$local_idle" busy
(sleep 3 && rm "$work/interloper/fakemode") &
wait=30 run_case "an activation waits for a busy Core that took the socket, then restarts it and wins" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 0 "$unit: Core updated, 1 programs preserved"
wait $!
sent_check "through the guarded method" server.restart_if_idle yes "$work/interloper/sent"
echo busy >"$work/fakemode"
run_case "a Core that lists the guarded method and answers busy is deferred" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 1 \
  "error: $unit: drain before changing Core builds (Refused: Core refused the request: -32000 busy)"
sent_check "busy is not retried with the unconditional restart" server.restart no
echo unsupported >"$work/fakemode"
run_case "a Core that lists the guarded method and answers -32601 is deferred" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 1 \
  "error: $unit: running Core cannot restart only when idle (Refused: Core refused the request: -32601 unknown_method)"
sent_check "-32601 is not retried with the unconditional restart" server.restart no
rm "$work/fakemode"
# A Core that lists the guarded method keeps every program through its
# restart, so a live or working local agent waits for nothing, in either
# direction. Agents run all day; a drain would hold the update forever.
local_working=$(row t1 live '{"state":"working"}' "$program")
run_case "a working local agent leaves an upgrade of a Core with the guarded method nothing to drain" \
  check 0.1.22 "$remote,$local_working" "" 0 ""
run_case "the upgrade restarts that Core and keeps the working agent" \
  restart 0.1.22 "$remote,$local_working" "$local_working,$(row devbox/t1b starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
params_check "through the guarded method, with the working agent's program" server.restart_if_idle \
  "{\"programs\": {\"t1\": $program}}"
sent_check "and never with the unconditional restart, despite the working agent" server.restart no
run_case "a blocked local agent leaves that upgrade nothing to drain" \
  check 0.1.22 "$remote,$(row t1 live '{"state":"blocked"}' "$program")" "" 0 ""
run_case "a terminal started on the replacement Core is not a lost program" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle,$(row t2 starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
run_case "another build of the same version with a live local agent passes the check" \
  check 0.1.23 "$remote,$local_idle" "" 0 ""
run_case "and with a working local agent" \
  check 0.1.23 "$remote,$local_working" "" 0 ""
run_case "and is replaced with that agent's program kept" \
  restart 0.1.23 "$remote,$local_idle" "$local_idle,$(row devbox/t1b starting null null)" 0 \
  "$unit: Core updated, 1 programs preserved"
run_case "a downgrade with a live local program, as a rollback makes, passes the check" \
  check 0.1.24 "$remote,$local_idle" "" 0 ""
run_case "and keeps that program" \
  restart 0.1.24 "$remote,$local_idle" "$local_idle" 0 "$unit: Core updated, 1 programs preserved"
params_check "through the guarded method" server.restart_if_idle "{\"programs\": {\"t1\": $program}}"
echo old >"$work/fakemode"
run_case "another build of the same version without the guarded method still needs a drain" \
  check 0.1.23 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
run_case "a working local agent of a Core without the guarded method still needs a drain" \
  check 0.1.22 "$remote,$local_working" "" 1 "error: $unit: drain before changing Core builds"
run_case "a downgrade of a Core without the guarded method with a live program still needs a drain" \
  check 0.1.24 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
rm "$work/fakemode"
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
run_case "an hc exec through another build of the same version needs a drain" \
  check 0.1.23 "$remote,$local_idle" "" 1 "error: $unit: drain before changing Core builds"
started=$SECONDS
wait=1 run_case "an activation that waits gives up once its wait is over" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 1 "error: $unit: drain before changing Core builds"
sent_check "and restarts nothing" server.restart_if_idle no
if ((SECONDS - started < 1)); then
  echo "not ok - the activation did not wait"
  failures=$((failures + 1))
fi
(sleep 3 && : >"$work/stop-clients") &
wait=30 run_case "an activation waits for an hc exec that ends, then restarts the Core" \
  restart 0.1.22 "$remote,$local_idle" "$local_idle" 0 "$unit: Core updated, 1 programs preserved"
wait $!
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
