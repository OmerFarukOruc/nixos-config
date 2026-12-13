#!/usr/bin/env bash
# Runs the real scripts/core-work.py against a fake Core socket and real
# processes. Only the Core's answers are faked: the probe still reads /proc, the
# socket's peer and its owner, so a regression that reports a working or blocked
# agent as idle fails here.
set -euo pipefail
cd "$(dirname "$0")"
probe=$PWD/core-work.py
work=$(mktemp -d /tmp/core-work.XXXXXX)
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf -- "${work:?}"' EXIT
mkdir -p "$work/run/herdr-core"
mkfifo "$work/fifo"

# The probe accepts a socket only when its owner's executable is named herdr-core.
mapfile -t py < <(python3 -c 'import os, sys
print(os.path.realpath(sys.executable))
print(sys.base_prefix)
print(os.pathsep.join(p for p in sys.path if p))')
cp "${py[0]}" "$work/herdr-core"
cat >"$work/core.py" <<'CORE'
import json, os, socket, sys

path, rows = sys.argv[1], json.loads(sys.argv[2])
with socket.socket(socket.AF_UNIX) as server:
    server.bind(path)
    server.listen(1)
    conn, _ = server.accept()
    with conn, conn.makefile("rwb") as stream:
        for _ in range(2):
            request = json.loads(stream.readline())
            if request["method"] == "terminal.list":
                result = {"terminals": rows}
            else:
                result = {"pid": os.getpid(), "holders": []}
            stream.write(json.dumps({"id": request["id"], "result": result}).encode() + b"\n")
            stream.flush()
CORE

# spawn CMD...: starts CMD in the background and sets pid to its process id.
spawn() {
  "$@" &
  pid=$!
  pids+=("$pid")
}

# child_of PID: waits for PID's first child and prints it.
child_of() {
  local child
  for _ in $(seq 100); do
    child=$(pgrep -P "$1" | head -n 1) && [[ -n $child ]] && {
      echo "$child"; return
    }
    sleep 0.05
  done
  echo "no child of $1" >&2
  return 1
}

# run_probe ROW: serves ROW as the only terminal and prints what the probe says.
run_probe() {
  local sock=$work/run/herdr-core/core.sock core
  rm -f "$sock"
  PYTHONHOME=${py[1]} PYTHONPATH=${py[2]} "$work/herdr-core" "$work/core.py" "$sock" "[$1]" &
  core=$!
  pids+=("$core")
  for _ in $(seq 100); do
    [[ -S $sock ]] && break
    sleep 0.05
  done
  XDG_RUNTIME_DIR=$work/run python3 "$probe" || true
  wait "$core"
}

row() { # STATE STATUS PID FOREGROUND
  jq -nc --arg state "$1" --argjson status "$2" --argjson pid "$3" --argjson fg "$4" \
    '{address: "terminal", state: $state, pid: $pid, status: $status, foreground: (if $fg then {pid: $fg} else null end)}'
}

failures=0
expect() { # NAME OUTPUT PATTERN
  if grep -qF -- "$3" <<<"$2"; then echo "ok - $1"; else
    echo "not ok - $1: no '$3' in: $2"
    failures=$((failures + 1))
  fi
}
refuse() { # NAME OUTPUT PATTERN
  if grep -qF -- "$3" <<<"$2"; then
    echo "not ok - $1: found '$3' in: $2"
    failures=$((failures + 1))
  else echo "ok - $1"; fi
}

spawn sleep 300
program=$pid
# shellcheck disable=SC2016 # the inner shell expands $1
spawn bash -c 'exec 3<>"$1"; read -r _ <&3' _ "$work/fifo"
idle_shell=$pid
spawn bash -c 'sleep 300 & wait'
busy_shell=$pid
busy_child=$(child_of "$busy_shell")
pids+=("$busy_child")

out=$(run_probe "$(row live '{"state":"working"}' "$program" "$program")")
expect "a working agent is reported" "$out" "Core agent is working"
out=$(run_probe "$(row live '{"state":"blocked"}' "$program" "$program")")
expect "a blocked agent is reported" "$out" "Core agent is blocked"
for state in idle "done"; do
  out=$(run_probe "$(row live "{\"state\":\"$state\"}" "$program" "$program")")
  refuse "a $state agent is not reported as working" "$out" "Core agent is"
  refuse "a $state agent is resolved" "$out" "unchecked: unresolved"
  refuse "a $state agent is read from the socket" "$out" "cannot reconcile"
done
out=$(run_probe "$(row live '{"state":"thinking"}' "$program" "$program")")
expect "an unknown agent state is uncertain" "$out" "unchecked: uncertain agent state"
out=$(run_probe "$(row live null "$idle_shell" "$idle_shell")")
refuse "an idle shell is not reported" "$out" "shell has active children"
refuse "an idle shell is resolved" "$out" "unchecked: unresolved"
refuse "an idle shell is read from the socket" "$out" "cannot reconcile"
out=$(run_probe "$(row live null "$busy_shell" "$busy_child")")
expect "a shell with a running command is reported" "$out" "shell has active children"
out=$(run_probe "$(row starting null "$program" "$program")")
expect "a terminal that is not live is unresolved" "$out" "unchecked: unresolved Core terminal"
out=$(run_probe "$(row live '{"state":"idle"}' "$program" null)")
expect "a terminal without a foreground process is unresolved" "$out" "unchecked: unresolved foreground"
out=$(run_probe "$(row finished null "$program" "$program")")
refuse "a finished terminal is not reported" "$out" "unchecked: unresolved"
out=$(run_probe '"not a terminal"')
expect "an unreadable reply is unchecked" "$out" "unchecked: cannot reconcile Core processes and terminal sockets"

((failures == 0)) || {
  echo "$failures failures" >&2; exit 1
}
