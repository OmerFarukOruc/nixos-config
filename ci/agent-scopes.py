"""Run as the disposable VM's operator, for a PC in a scope named like a Ghostty tab."""
import os
import re
import shlex
import signal
import subprocess
import sys
import time
from pathlib import Path

agent_shell, heavy, terminal_args, *sizes = sys.argv[1:]
command_ram, command_swap, total_ram, total_swap, job_ram = (str(int(size) << 30) for size in sizes)
MIB = 1 << 20
root = Path.home() / f"agent scopes {sizes[0]}"
root.mkdir()
os.chdir(root)
# What Claude Code sets for a command of its Bash tool.
os.environ.update(CLAUDECODE="1", CLAUDE_CODE_CHILD_SESSION="1")
GROW = "x=$(tr '\\0' x </dev/zero)"


def group(pid="self"):
    return Path("/sys/fs/cgroup" + Path(f"/proc/{pid}/cgroup").read_text().strip().split("::")[1])


def value(path, key):
    return (path / key).read_text().strip()


def wait(condition, seconds=60):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if condition():
            return
        time.sleep(0.05)
    raise AssertionError(f"timed out after {seconds} s")


def start(command, *wrapper, **env):
    """Starts a command line the way Claude Code does, in a process group of its own."""
    return subprocess.Popen([*wrapper, agent_shell, command], env={**os.environ, **env}, text=True,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            start_new_session=True)


def run(command, *wrapper, code=0, stdin="", **env):
    process = start(command, *wrapper, **env)
    out, err = process.communicate(stdin, timeout=60)
    assert process.returncode == code and not err, (command, process.returncode, err)
    return out.strip()


def job(command):
    return subprocess.Popen([heavy, "bash", "-c", command], text=True, stdout=subprocess.PIPE)


def limit(unit, **properties):
    subprocess.run(["systemctl", "--user", "set-property", "--runtime", unit,
                    *(f"{key}={size}" for key, size in properties.items())], check=True)


def in_slice(process, name="app-jobs-agents.slice"):
    wait(lambda: group(process.pid).parent.name == name)
    return group(process.pid)


def oom_constraints():
    log = subprocess.run(["dmesg"], capture_output=True, text=True, check=True).stdout
    return re.findall(r"oom-kill:constraint=(\w+).*?oom_memcg=([^,]*)|oom-kill:constraint=(\w+)", log)


def sizes_of(path):
    return value(path, "memory.max"), value(path, "memory.swap.max")


def in_native_cgroup(parent, pid):
    """The wrapper that starts a command where Claude Code's own memory cap puts it."""
    native = parent / "claude-code-bash"
    script = f"mkdir -p {native} && echo $$ >{native}/cgroup.procs && CLAUDE_PID={pid} exec \"$@\""
    return "bash", "-c", script, "bash"


def core_terminals():
    """Commands of one Core terminal share the limits of a terminal, and two terminals share none."""

    def terminal(name, command):
        Path(name).write_text(command)
        return subprocess.Popen(["systemd-run", *terminal_args.split(), "--", "bash", name],
                                text=True, stdout=subprocess.PIPE, start_new_session=True)

    def pid(name):
        path = Path(name)
        wait(lambda: path.exists() and path.read_text().endswith("\n"))
        return int(path.read_text())

    def command(name, then="exec sleep 600"):
        return f"{agent_shell} {shlex.quote(f'echo $$ >{name}; {then}')} &\n"

    one = terminal("one", command("a") + command("b") + "wait")
    two = terminal("two", command("c") + command("d", f"while [ ! -e grow ]; do sleep .1; done; {GROW}") + "wait")
    scopes = {name: group(pid(name)) for name in "abcd"}
    slices = {name: scope.parent for name, scope in scopes.items()}
    assert len(set(scopes.values())) == 4 and slices["a"] == slices["b"] != slices["c"] == slices["d"], scopes
    for process, path in [(one, slices["a"]), (two, slices["c"])]:
        name = group(process.pid).name.removesuffix(".scope").replace("-", "_")
        assert path.name == f"app-jobs-core-{name}.slice", path
        assert sizes_of(path) == sizes_of(group(process.pid)) == (total_ram, total_swap), sizes_of(path)
        assert path.parent.name == "app-jobs-core.slice" and path.parent.parent.name == "app-jobs.slice"
    above = slices["a"].parent
    while above != Path("/sys/fs/cgroup"):
        assert sizes_of(above) == ("max", "max"), above
        above = above.parent
    assert sizes_of(scopes["a"]) == (command_ram, command_swap)

    # A command of a command stays in the slice of the terminal. A job leaves it.
    where = "cat /proc/self/cgroup"
    session = group(one.pid)
    core = in_native_cgroup(session.parent, one.pid)
    assert f"/{slices['a'].name}/" in run(where, *core)
    assert f"/{slices['a'].name}/" in run(f"{agent_shell} {shlex.quote(where)}", *core)
    assert re.search(r"/app-jobs\.slice/[^/]+\.scope$", run(f"{heavy} {where}", *core))

    # A growing command dies at the limit of its terminal, not beside it.
    limit(slices["c"].name, MemoryMax="64M", MemorySwapMax=0)
    Path("grow").touch()
    wait(lambda: not scopes["d"].exists())
    assert all(scopes[name].exists() for name in "abc")
    for process in (one, two):
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(10)
    for name in "abc":
        if Path(f"/proc/{pid(name)}").exists():
            os.kill(pid(name), signal.SIGTERM)
    wait(lambda: not slices["a"].exists() and not slices["c"].exists())

    # The slice stops after each last command and starts again for the next.
    loop = f"for _ in {{1..100}}; do {agent_shell} {shlex.quote(where)}; done"
    many = terminal("many", f"{loop}\n" + f"({loop}) &\n" * 4 + "wait")
    lines = many.communicate(timeout=300)[0].splitlines()
    assert len(lines) == 500 and all("/app-jobs-core-" in line for line in lines), [
        line for line in lines if "/app-jobs-core-" not in line]
    units = ["systemctl", "--user", "list-units", "--all", "--plain", "--no-legend", "app-jobs-core-*"]
    wait(lambda: not subprocess.run(units, capture_output=True, text=True, check=True).stdout)


core_terminals()
print(f"PASS Core terminals with {sizes[2]} GiB")
tab = group()
if not tab.name.startswith("app-ghostty-surface-transient-"):
    sys.exit()

# The command runs in place: same process, group, folder, priority and streams.
shown = run('echo "$$ $(ps -o pgid= -p $$) $(ps -o ni= -p $$)"; pwd; cat; cat /proc/self/cgroup; '
            'echo "[${HEAVY_ACTIVE-}]"; cd /tmp && pwd -P >| "$OLDPWD/cwd"; exit 23',
            "nice", "-n", "4", code=23, stdin="two words\n").splitlines()
pid, pgid, nice = shown[0].split()
assert pid == pgid and nice == "4", shown
assert shown[1:3] == [str(root), "two words"] and shown[4] == "[]", shown
assert "/app-jobs.slice/app-jobs-agents.slice/" in shown[3], shown
assert Path("cwd").read_text() == "/tmp\n"
first, second = start("exec sleep 600"), start("sleep 600; echo unreachable")
one, two = in_slice(first), in_slice(second)
assert one != two and tab not in (one, two)
assert [value(one, key) for key in ("memory.max", "memory.swap.max", "pids.max", "memory.oom.group")] == [
    command_ram, command_swap, "4096", "0"]
assert sizes_of(one.parent) == (total_ram, total_swap)
for process, number in [(first, signal.SIGINT), (second, signal.SIGTERM)]:
    os.killpg(process.pid, number)
    assert process.wait(10) == -number
wait(lambda: not one.exists() and not two.exists())

# Hooks, status lines and MCP servers stay with the agent.
where = "cat /proc/self/cgroup"
assert tab.name in run(where, CLAUDE_PROJECT_DIR=str(root))
assert tab.name in run(where, CLAUDE_CODE_CHILD_SESSION="")
# Claude Code's own memory cap does not keep a command out of its scope.
assert "/app-jobs-agents.slice/" in run(where, *in_native_cgroup(tab.parent, os.getpid()))
assert "/claude-code-bash" in run(where, *in_native_cgroup(tab.parent, "none"))
# Without a user manager the command runs where it is.
missing = {"XDG_RUNTIME_DIR": str(root), "DBUS_SESSION_BUS_ADDRESS": f"unix:path={root}/none"}
assert tab.name in run(where + "; exit 9", code=9, **missing)
# A job keeps its commands. A job inside a command gets the budget of a job.
nested = run(where, heavy)
assert re.search(r"/app-jobs\.slice/[^/]+\.scope$", nested), nested
wide = run(f"{heavy} bash -c 'cat /proc/self/cgroup; cat /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.max'")
assert re.search(r"/app-jobs\.slice/[^/]+\.scope$", wide.splitlines()[0]) and wide.endswith(job_ram), wide
inner = run(f"cat /proc/self/cgroup; {agent_shell} {shlex.quote(where)}").splitlines()
assert len(set(inner)) == 2 and all("/app-jobs-agents.slice/" in line for line in inner), inner

began = time.monotonic()
for number in range(300):
    assert run(f"echo {number}") == str(number)
print(f"300 short commands took {time.monotonic() - began:.1f} s")
wait(lambda: not any(path.is_dir() for path in (group().parent / "app-jobs.slice/app-jobs-agents.slice").glob("*")))

# This process is the biggest one that does not grow, like an agent in its tab.
ballast = bytearray(200 * MIB)
shell = subprocess.Popen(["bash", "-c", "read -r line; echo $line"], text=True,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE)
idle = start("read -r line; echo $line; exit 5")
jobs = [job("sleep 600"), job("sleep 600")]
supervisor = job("python3 -c 'import os, time; x = bytearray(96 << 20)\n"
                 "while not os.path.exists(\"finish\"): time.sleep(.1)' & wait $! && echo built")
in_slice(idle)
for process in [*jobs, supervisor]:
    in_slice(process, "app-jobs.slice")


def survivors():
    assert group() == tab and all(p.poll() is None for p in [shell, idle, *jobs, supervisor])


def killed(*processes, code=-signal.SIGKILL):
    for process in processes:
        assert process.wait(180) == code, process.returncode
    survivors()


# Each growing command reaches its own limit. The shell reports a killed child.
hog = "python3 -c 'x = bytearray(128 << 20)'"
growing = [start(f"read -r go; {command}") for command in (GROW, GROW, hog + "; exit $?")]
for process in growing:
    limit(in_slice(process).name, MemoryMax="64M", MemorySwapMax=0)
for process in growing:
    process.stdin.write("go\n")
    process.stdin.flush()
killed(*growing[:2])
killed(growing[2], code=137)
assert "Killed" in growing[2].stderr.read()
assert {found[0] for found in oom_constraints()} == {"CONSTRAINT_MEMCG"}

# Together they reach the budget of the slice, far below their own limits. The
# swarm loses workers, although this process is bigger than any of them.
limit("app-jobs-agents.slice", MemoryMax="600M", MemorySwapMax=0)
swarm = "for i in {1..24}; do python3 -c 'import time; x = bytearray(40 << 20); time.sleep(600)' & done; wait"
many = start(swarm)
workers = in_slice(many)
killed(start(GROW), start(GROW))
wait(lambda: "Killed" in many.stderr.readline())
survivors()
os.killpg(many.pid, signal.SIGTERM)
assert many.wait(10) == -signal.SIGTERM
wait(lambda: not workers.exists())
assert {found[0] for found in oom_constraints()} == {"CONSTRAINT_MEMCG"}
assert any(found[1].endswith("/app-jobs-agents.slice") for found in oom_constraints()), oom_constraints()

# Without that budget they exhaust the machine.
limit("app-jobs-agents.slice", MemoryMax="infinity")
killed(start(GROW), start(GROW), start(GROW), job(GROW))
assert "CONSTRAINT_NONE" in {found[0] or found[2] for found in oom_constraints()}, oom_constraints()

for process in (shell, idle):
    out, _ = process.communicate("still here\n", timeout=10)
    assert out == "still here\n"
assert (shell.returncode, idle.returncode) == (0, 5)
Path("finish").touch()
assert supervisor.communicate(timeout=30)[0] == "built\n" and supervisor.returncode == 0
for process in jobs:
    process.terminate()
    assert process.wait(10) == -signal.SIGTERM
print("PASS agent commands")
