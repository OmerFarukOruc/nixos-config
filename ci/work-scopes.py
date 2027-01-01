"""Run as the disposable VM operator, once for each deployed scope policy."""
import base64
import hashlib
import json
import os
import shlex
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path


def resume_fixture():
    if sys.argv[2] == "again":
        Path("resumed").write_text(str(os.getpid()))
    else:
        argv = [sys.executable, __file__, "fixture", "again"]
        encoded = ",".join(base64.b64encode(arg.encode()).decode() for arg in argv)
        body = f"pid={os.getpid()}:time={int(time.time())}:argv={encoded}"
        mac = hashlib.sha256((body + ":" + os.environ["OSC7577_TOKEN"]).encode()).hexdigest()
        print(f"\033]7577;{body}:mac={mac}\a", flush=True)
        Path("reported").touch()
    time.sleep(600)


if sys.argv[1] == "fixture":
    resume_fixture()
    sys.exit(0)

ram, swap, job_ram, job_swap = map(int, sys.argv[1:])
root = Path.home() / f"scope-test-{ram}"
root.mkdir()
os.chdir(root)
os.environ.update(XDG_CONFIG_HOME=str(root), XDG_STATE_HOME=str(root / "state"))
hc = shutil.which("hc")
heavy = shutil.which("heavy")
assert hc and heavy
groups = set()


def call(*args, code=0):
    result = subprocess.run(args, capture_output=True, text=True, timeout=40, check=False)
    assert result.returncode == code, (args, result.returncode, result.stderr)
    return result.stdout.strip()


def wait(condition):
    for _ in range(150):
        if condition():
            return
        time.sleep(0.1)
    raise AssertionError(condition)


def group(pid):
    return Path("/sys/fs/cgroup" + Path(f"/proc/{pid}/cgroup").read_text().strip().split("::")[1])


def value(path, key):
    return (path / key).read_text().strip()


def unlimited_slice(path):
    assert path.name.endswith(".slice")
    for key in ("memory.high", "memory.max", "memory.swap.max", "pids.max"):
        assert value(path, key) == "max", (path, key, value(path, key))


def limits(path, job=False):
    memory, paging = (job_ram, job_swap) if job else (ram, swap)
    expected = [str(memory << 30), str(paging << 30), "4096", str(int(job)), "max"]
    actual = [value(path, key) for key in (
        "memory.max", "memory.swap.max", "pids.max", "memory.oom.group", "memory.high"
    )]
    assert call("systemctl", "--user", "show", "--value", "-p", "CPUQuotaPerSecUSec", path.name) == "infinity"
    assert actual == expected, (path, actual, expected)
    assert path.parent.name == ("app-jobs.slice" if job else "session-terminals.slice")
    unlimited_slice(path.parent)
    unlimited_slice(path.parent.parent)
    assert path.name.endswith(".scope")
    if not job:
        assert call("systemctl", "--user", "show", "-p", "ManagedOOMPreference", "--value", path.name) == "avoid"
    groups.add(path)


def pid(name):
    return json.loads(call(hc, "get", name, "--json"))["pid"]


def terminal(name, *argv):
    call(hc, "run", "--bg", "--name", name, *argv)
    leader = pid(name)
    wait(lambda: group(leader).name.endswith(".scope"))
    limits(group(leader))
    return leader


def controller():
    status = json.loads(call(hc, "server", "status", "--json"))
    server = status["pid"]
    holder = status["holder"]["pid"]
    for role, process in [("serve", server), ("hold", holder)]:
        unit = group(process)
        assert unit.name.startswith(f"hc-{role}-") and unit.parent.name == "session.slice"
        unlimited_slice(unit.parent)
        assert all(value(unit, k) == "max" for k in ("memory.high", "memory.max", "memory.swap.max"))
        default = call("systemctl", "--user", "show", "--value", "-p", "DefaultTasksMax")
        assert value(unit, "pids.max") == ("max" if default == "infinity" else default)
        assert call("systemctl", "--user", "show", "--value", "-p", "MainPID", unit.name) == str(process)
    return server, holder


# A foreign listener must never be adopted or displaced by an ordinary client.
endpoint = Path(os.environ["XDG_RUNTIME_DIR"]) / "herdr-core/default.sock"
endpoint.parent.mkdir(exist_ok=True, mode=0o700)
with socket.socket(socket.AF_UNIX) as listener:
    listener.bind(str(endpoint))
    listener.listen()
    result = subprocess.run([hc, "ls", "--json"], capture_output=True, timeout=5, check=False)
    assert result.returncode and b"unmanaged" in result.stderr, result.stderr
    endpoint.unlink()
result = subprocess.run([hc, "serve"], capture_output=True, timeout=5, check=False)
assert result.returncode and b"unmanaged" in result.stderr, result.stderr

# A missing manager must never produce a detached default server.
private = root / "no-manager"
private.mkdir(mode=0o700)
result = subprocess.run([hc, "ls", "--json"], capture_output=True, timeout=5, check=False,
                        env=dict(os.environ, XDG_RUNTIME_DIR=str(private)))
assert result.returncode and b"systemd" in result.stderr, result.stderr
assert not (private / "herdr-core/default.sock").exists()

templates = root / "herdr-core/templates"
templates.mkdir(parents=True)
(templates / "trial.md").write_text("---\ncommand: sleep 600\nready: quiet\n---\n")
first = terminal("first", "--keep")
second = terminal("second")
# Hardened TUIs deny cwd reads while their foreground group remains observable.
direct = terminal("direct", "--", sys.executable, "-c",
                  "import ctypes,time; assert ctypes.CDLL(None).prctl(4,0,0,0,0)==0; time.sleep(600)")


def protected_foreground():
    fg = json.loads(call(hc, "get", "direct", "--json")).get("foreground")
    return fg and fg["pid"] == direct and fg["cwd"] is None


wait(protected_foreground)
template = terminal("role", "trial")
reporter = terminal("resume", "--keep", "--", sys.executable, __file__, "fixture", "initial")
wait(Path("reported").exists)
assert len({group(p) for p in [first, second, direct, template, reporter]}) == 5
server, holder = controller()
assert group(holder) != group(server)
assert call(hc, "exec", "--cwd", str(root), "--env", "SCOPE_TEST=two words", "--",
            "bash", "-c", 'echo "$SCOPE_TEST"; pwd; cat /proc/self/cgroup; exit 17', code=17).startswith(
                f"two words\n{root}\n0::/user.slice/")
assert "/app-jobs.slice/" in call(hc, "exec", "--", "cat", "/proc/self/cgroup")
assert call("nice", "-n", "4", heavy, "bash", "-c", "ps -o ni= -p $$") == "4"
echo = subprocess.run([heavy, "bash", "-c", 'read -r line; echo "$1:$line"; exit 23', "bash", "$literal"],
                      input="two words\n", text=True, capture_output=True, timeout=10, check=False)
assert echo.returncode == 23 and echo.stdout == "$literal:two words\n", echo

# A status change between inspection and paste must leave the PTY untouched.
guard = terminal("guard", "--", "bash", "-c", r"""
  printf '\033]7501;state=working\007'
  while [[ ! -e allow ]]; do sleep .05; done
  printf '\033]7501;state=done\007'
  read -r line
  echo "$line" >received
  printf '\033]7501;state=working\007'
  sleep 600
""")
def guard_state():
    return (json.loads(call(hc, "get", "guard", "--json")).get("status") or {}).get("state")


wait(lambda: guard_state() == "working")
refusal = subprocess.run([hc, "--json", "send", "guard", "--if", "settled", "--", "wrong"],
                         capture_output=True, timeout=10, check=False)
assert refusal.returncode and b"status_mismatch" in refusal.stderr, refusal.stderr
Path("allow").touch()
wait(lambda: guard_state() == "done")
sent = json.loads(call(hc, "--json", "send", "guard", "--if", "settled", "--", "right"))
assert sent["started"] and Path("received").read_text() == "right\n"
call(hc, "kill", "guard")

# A reporting TUI can keep redrawing past Core's first five-second settle window.
def slow_start(name):
    terminal(name, "--", "bash", "-c", r"""
      stty -echo
      printf '\033]7501;state=idle\007'
      while [[ ! -e "$0.go" ]]; do sleep .05; done
      for i in {1..65}; do
        echo drawing
        if [[ $0 == changed && $i == 35 ]]; then
          printf '\033]7501;state=working\007\033]7501;state=done\007'
        elif [[ $0 == replaced && $i == 58 ]]; then
          set -m
          bash -c 'read -r line && echo "$line" >replaced.input'
        elif [[ $0 == stable && $i == 45 ]]; then
          printf '\033]7501;state=idle\007'
        fi
        sleep .1
      done
      while read -r line; do
        echo "$line" >>"$0.input"
        printf '\033]7501;state=working\007'
      done
    """, name)
    wait(lambda: all(json.loads(call(hc, "get", name, "--json")).get(k) for k in ("foreground", "reported")))
    Path(name + ".go").touch()
    condition = [] if name == "plain" else ["--if", "settled"]
    return subprocess.Popen([hc, "--json", "send", name, *condition, "--", "once"],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


draws = {name: slow_start(name) for name in ("stable", "changed", "replaced", "plain")}
for name, sender in draws.items():
    out, err = sender.communicate(timeout=20)
    if name == "stable":
        assert sender.returncode == 0 and json.loads(out)["started"], err
        assert Path("stable.input").read_text() == "once\n"
    else:
        reason = "unavailable" if name == "plain" else "status_mismatch"
        assert sender.returncode and json.loads(err)["error"]["kind"] == reason, (name, err)
        assert not Path(name + ".input").exists()
    call(hc, "kill", name)


# Run real foreground jobs on two PTYs. The marker is deliberately stale on entry.
def start_job(name, command):
    script = f'echo $$ > {root}/{name}.pid; {command}'
    call(hc, "send", name, f"HEAVY_ACTIVE=1 {heavy} bash -ec {shlex.quote(script)}")
    path = root / f"{name}.pid"
    wait(lambda: path.exists() and path.stat().st_size)
    process = int(path.read_text())
    limits(group(process), job=True)
    return process


one = start_job("first", "exec sleep 600")
two = start_job("second", f'env -u HEAVY_ACTIVE {heavy} cat /proc/self/cgroup > {root}/nested; exec sleep 600')
assert group(one) != group(two)
wait(lambda: Path("nested").exists() and Path("nested").stat().st_size)
assert group(two).name in Path("nested").read_text()
assert os.getpriority(os.PRIO_PROCESS, one) == os.getpriority(os.PRIO_PROCESS, first)
call(hc, "keys", "first", "ctrl+c")
wait(lambda: not Path(f"/proc/{one}").exists())
assert pid("first") == first and pid("second") == second and group(two).exists()
call(hc, "server", "restart", "--json")
replacement, retained = controller()
assert server != replacement and retained == holder and pid("direct") == direct
assert pid("first") == first and group(two).exists()

# Limit only the synthetic job inside the VM, then require a kernel OOM kill.
Path("first.pid").unlink()
hog = start_job("first", f"while [ ! -e {root}/go ]; do sleep .05; done; "
                "exec python3 -c 'x = bytearray(192 * 1024 * 1024)'")
domain = group(hog)
call("systemctl", "--user", "set-property", "--runtime", domain.name, "MemoryMax=48M", "MemorySwapMax=0")
assert value(domain, "memory.max") == str(48 << 20)
# The surviving sibling keeps the slice's hierarchical counters readable.
def kills():
    return int(dict(line.split() for line in value(domain.parent, "memory.events").splitlines())["oom_kill"])


before = kills()
Path("go").touch()
wait(lambda: not Path(f"/proc/{hog}").exists())
assert kills() > before
assert group(two).exists() and controller() == (replacement, holder) and pid("first") == first
call(hc, "keys", "second", "ctrl+c")
wait(lambda: not Path(f"/proc/{two}").exists())

detached = "setsid sleep 600 </dev/null >/dev/null 2>&1 & echo $! > detached"
call(heavy, "bash", "-c", detached)
child = int(Path("detached").read_text())
limits(group(child), job=True)
os.kill(child, 15)
call(hc, "server", "stop", "--json")
call(hc, "ls", "--json")
wait(Path("resumed").exists)
assert pid("first") != first
limits(group(pid("first")))
limits(group(int(Path("resumed").read_text())))
call(hc, "server", "stop", "--json")
wait(lambda: all(not path.exists() for path in groups))
print(f"PASS {ram} GiB terminals, {job_ram} GiB jobs, {len(groups)} scopes collected")
