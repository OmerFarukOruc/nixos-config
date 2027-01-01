import fnmatch
import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
from pathlib import Path


class Deferred(Exception):
    pass


class LeftAlone(Exception):
    pass


class Busy(RuntimeError):
    """Work, or a terminal that is starting, holds the Core for now."""


class Refused(Exception):
    def __init__(self, code, kind):
        super().__init__(f"Core refused the request: {code} {kind}")
        self.code = code
        self.kind = kind


def request(conn, reader, method, params=None):
    message = {"jsonrpc": "2.0", "id": 1, "method": method,
               "params": params or {}}
    conn.sendall(json.dumps(message).encode() + b"\n")
    reply = json.loads(reader.readline())
    if reply.get("id") != 1:
        raise Deferred("unexpected Core reply")
    error = reply.get("error")
    if isinstance(error, dict):
        data = error.get("data")
        raise Refused(error.get("code"),
                      data.get("kind") if isinstance(data, dict) else None)
    if "result" not in reply:
        raise Deferred("unexpected Core reply")
    return reply["result"]


def version(value):
    if not re.fullmatch(r"\d+\.\d+\.\d+", value):
        raise Deferred("unknown Core version")
    return tuple(map(int, value.split(".")))


def own_terminals(rows):
    return [row for row in rows
            if row["state"] != "finished" and "/" not in row["address"]]


def programs(rows):
    result = {}
    for row in rows:
        if (row["address"] in result or row["state"] != "live" or
                not row["pid"]):
            raise Deferred("unresolved program")
        proc = Path("/proc") / str(row["pid"])
        try:
            stat = (proc / "stat").read_bytes()
        except (FileNotFoundError, ProcessLookupError) as exc:
            raise Deferred("unresolved program") from exc
        start = stat.rsplit(b")", 1)[1].split()[19]
        result[row["address"]] = (row["pid"], start)
    return result


def environment(pid):
    data = (Path("/proc") / str(pid) / "environ").read_bytes()
    return dict(
        item.split(b"=", 1) for item in data.split(b"\0") if b"=" in item
    )


def starting_execs(env, name):
    state = env.get(b"XDG_STATE_HOME") or (
        env.get(b"HOME") or os.fsencode(Path.home())
    ) + b"/.local/state"
    notes = Path(os.fsdecode(state)) / "herdr-core" / name / "execs"
    try:
        found = list(notes.iterdir())
    except FileNotFoundError:
        return False
    for note in found:
        try:
            if abs(time.time() - note.lstat().st_mtime) < 60:
                return True
        except FileNotFoundError:
            continue
    return False


def running_execs(server):
    for proc in Path("/proc").iterdir():
        if not proc.name.isdecimal():
            continue
        try:
            parent = (proc / "stat").read_bytes().rsplit(b")", 1)[1].split()[1]
            if (int(parent) == server and
                    "/app-jobs.slice/" in (proc / "cgroup").read_text()):
                return True
        except (FileNotFoundError, ProcessLookupError):
            continue
    return False


def client_socket(proc, env):
    cwd = proc / "cwd"
    if env.get(b"HC_SOCKET"):
        return cwd / os.fsdecode(env[b"HC_SOCKET"])
    if env.get(b"XDG_RUNTIME_DIR"):
        runtime = cwd / os.fsdecode(env[b"XDG_RUNTIME_DIR"])
    else:
        runtime = Path(f"/run/user/{os.getuid()}")
        if not runtime.is_dir():
            return None
    session = (env.get(b"HC_SESSION") or b"").strip() or b"default"
    return runtime / "herdr-core" / (os.fsdecode(session) + ".sock")


GUARDED = "server.restart_if_idle"
# Only a Core from before the guarded method is ever asked for this one.
UNGUARDED = "server.restart"


def restart_core(conn, reader, name, hello, check, seen):
    """Replaces a Core that the scan found without work, or changes nothing.

    A Core that lists the guarded method is asked only through it, with
    the terminals the scan saw and the pid of each program. It checks
    active work and those terminals, and closes admission of new execs,
    transfers and starts, in one step, so work that began after the scan
    cannot be cut off, and a program recovered at the same address is not
    taken for the one that was scanned. Busy or an unknown method defers
    without any unconditional restart. A Core without the method cannot
    do that. The scan above found no work in it, and that is the migration
    of a Core from before the method: it gets the unconditional restart,
    and the programs survive through their holders.
    """
    guarded = GUARDED in (hello.get("methods") or [])
    if check:
        return
    method = GUARDED if guarded else UNGUARDED
    pids = {address: pid for address, (pid, _) in seen.items()}
    params = {"programs": pids} if guarded else None
    try:
        if not request(conn, reader, method, params)["stopped"]:
            raise RuntimeError("restart declined")
        if reader.read(1):
            raise RuntimeError("unexpected restart response")
    except Refused as exc:
        if guarded and exc.kind == "busy":
            raise Busy(
                f"{name}: drain before changing Core builds"
            ) from exc
        if guarded and exc.code == -32601:
            raise RuntimeError(
                f"{name}: running Core cannot restart only when idle"
            ) from exc
        raise RuntimeError("Cannot verify restart") from exc
    except (OSError, ValueError, KeyError, TypeError, Deferred) as exc:
        raise RuntimeError("Cannot verify restart") from exc


def same_file(path, target):
    try:
        found = path.stat()
    except (FileNotFoundError, NotADirectoryError):
        return False
    return (found.st_dev, found.st_ino) == (target.st_dev, target.st_ino)


def connection_work(path):
    target = path.stat()
    for proc in Path("/proc").iterdir():
        if not proc.name.isdecimal():
            continue
        try:
            if (proc.stat().st_uid != os.getuid() or
                    (proc / "exe").resolve().name != "herdr-core"):
                continue
            args = (proc / "cmdline").read_bytes().split(b"\0")[1:]
            command = next((a for a in args if a and a[:1] != b"-"), None)
            if command not in (b"exec", b"put"):
                continue
            used = client_socket(proc, environment(proc.name))
            if used and same_file(used, target):
                return True
        except (FileNotFoundError, ProcessLookupError):
            continue
    return False


def endpoint(folder, name):
    return folder.parent / "herdr-core" / (name + ".sock")


def selector(folder):
    text = (folder / "environment").read_text()
    names = re.findall(r"^HC_SESSION=(.*)$", text, re.MULTILINE)
    names = names or ['"default"']
    if len(names) != 1 or not re.fullmatch(r'"[\w.-]+"', names[0]):
        raise LeftAlone("ambiguous selector")
    name = names[0][1:-1]
    if name in (".", ".."):
        raise LeftAlone("invalid selector")
    # A client such as Ovis sets HC_SOCKET to the session's own socket.
    sockets = re.findall(r"^HC_SOCKET=(.*)$", text, re.MULTILINE)
    if any(s not in ('""', f'"{endpoint(folder, name)}"') for s in sockets):
        raise LeftAlone("custom endpoint")
    return name


def peer(conn):
    pid, uid, _ = struct.unpack(
        "3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
    )
    return pid, uid


def restart_owner(path, folder, binary, target, name, check, allowed=None):
    """Checks the Core on the socket and restarts it when it is eligible.

    Returns None when it already is `binary`, else the programs it had.
    With `allowed`, the Core is a stand-in that came up after a restart,
    and it may hold only the programs that the restarted one had.
    """
    with socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(30)
        connect(conn, path)
        pid, uid = peer(conn)
        proc = Path("/proc") / str(pid)
        running = (proc / "exe").resolve(strict=True)
        if uid != os.getuid() or running.name != "herdr-core":
            raise Deferred("unexpected Core process")
        group = (proc / "cgroup").read_text().strip().split("/")[-1]
        if group != folder.name + ".service":
            raise Deferred("unit mismatch")
        if running == binary.resolve():
            return None
        with conn.makefile("rb") as reader:
            try:
                hello = request(conn, reader, "hello")
                running_version = version(hello["version"])
                rows = own_terminals(
                    request(conn, reader, "terminal.list")["terminals"]
                )
                before = programs(rows)
                agent_busy = any(
                    (r.get("status") or {}).get("state") in
                    ("working", "blocked")
                    for r in rows
                )
                work = starting_execs(environment(pid), name) or (
                    running_execs(pid) or connection_work(path)
                )
            except (OSError, ValueError, KeyError, TypeError, IndexError,
                    AttributeError, Deferred, Refused) as exc:
                starting = isinstance(exc, Deferred) and (
                    exc.args == ("unresolved program",)
                )
                raise (Busy if starting else RuntimeError)(
                    f"{folder.name}: cannot verify managed session"
                ) from exc
            guarded = GUARDED in (hello.get("methods") or [])
            if allowed is not None and not guarded:
                # A scan cannot tell that no program starts before a restart
                # that it cannot make conditional.
                raise Deferred(
                    "replacement Core cannot restart only when idle"
                )
            # A restart cuts an exec or a transfer, so they always drain. A
            # Core with the guarded method refuses, in one step, new work and
            # a change to the terminals it was given, and its holders keep
            # every program through the restart, so its live and working
            # agents need no drain. Agents run all day, so waiting for them
            # would hold the update forever. That holds for a downgrade too,
            # which is how a failed install rolls back after the restart.
            lasting = (allowed is not None and before != allowed) or (
                not guarded and (
                    (running_version >= target and before) or agent_busy
                ))
            if lasting or work:
                # Only work ends on its own, so only work is worth a wait.
                raise (RuntimeError if lasting else Busy)(
                    f"{folder.name}: drain before changing Core builds"
                )
            restart_core(conn, reader, folder.name, hello, check, before)
            return before


def connect(conn, path):
    """Connects once the Core that another client is starting listens."""
    deadline = time.monotonic() + 10
    while True:
        try:
            return conn.connect(str(path))
        except (FileNotFoundError, ConnectionRefusedError):
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.1)


# A client of the previous generation can start its own Core in the moment
# the socket is free. Each lost start restarts that Core, if it is eligible.
ATTEMPTS = 5


def displace(path, runtime, binary, target, name, allowed):
    """Restarts the Core of another build that took the socket, if eligible.

    Only a Core that can restart when idle qualifies: it is the one that
    refuses, atomically, a program that starts after the scan.
    """
    try:
        with socket.socket(socket.AF_UNIX) as conn:
            conn.settimeout(30)
            connect(conn, path)
            pid, uid = peer(conn)
        exe = (Path("/proc") / str(pid) / "exe").resolve(strict=True)
        if uid == os.getuid() and exe == binary.resolve():
            # The new build took the socket meanwhile; the next attempt
            # verifies it.
            return
        group = (Path("/proc") / str(pid) / "cgroup").read_text()
        unit = group.strip().split("/")[-1]
        if not re.fullmatch(r"hc-serve-[0-9a-f]{8}\.service", unit):
            raise Deferred("unit mismatch")
        folder = runtime / unit.removesuffix(".service")
        if selector(folder) != name:
            raise Deferred("another session")
        restart_owner(path, folder, binary, target, name, False, allowed)
    except (OSError, ValueError, KeyError, TypeError, IndexError,
            Deferred, LeftAlone) as exc:
        raise RuntimeError("Cannot verify replacement Core") from exc


def patiently(deadline, step, *args):
    """Runs step, again every two seconds until deadline while it is Busy.

    During activation the switch is already under way and agents keep
    working, so an exec, a transfer or a terminal start that began after
    the check before the switch gets time to end.
    """
    while True:
        try:
            return step(*args)
        except Busy:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise
            time.sleep(min(2, remaining))


def reconcile(folder, binary, target, check, wait=0):
    name = selector(folder)
    path = endpoint(folder, name)
    if path.is_symlink() or not path.is_socket():
        raise Deferred("missing standard endpoint")
    before = patiently(time.monotonic() + wait, restart_owner, path, folder,
                       binary, target, name, check)
    if before is None or check:
        return
    env = {k: v for k, v in os.environ.items() if not k.startswith("HC_")}
    env["HC_SESSION"] = name
    env["XDG_RUNTIME_DIR"] = str(folder.parent)
    displaced_by = time.monotonic() + wait
    try:
        for attempt in range(1, ATTEMPTS + 1):
            subprocess.run(
                [binary, "ls", "--json"], env=env, check=False, timeout=60,
                capture_output=True
            )
            with socket.socket(socket.AF_UNIX) as updated:
                updated.settimeout(30)
                connect(updated, path)
                new_pid, uid = peer(updated)
                exe = Path(f"/proc/{new_pid}/exe").resolve(strict=True)
                ours = uid == os.getuid() and exe == binary.resolve()
                # An agent's hc may start the new build before this one does.
                if ours:
                    with updated.makefile("rb") as stream:
                        reply = request(updated, stream, "hello")
                        if version(reply["version"]) != target:
                            raise RuntimeError(
                                "Unexpected replacement Core version"
                            )
                        rows = request(updated, stream, "terminal.list")
                        # A terminal an agent starts once the new Core is up
                        # is not one the restart could have cut.
                        after = programs([
                            row for row in own_terminals(rows["terminals"])
                            if row["address"] in before
                        ])
                    break
            if attempt == ATTEMPTS:
                raise RuntimeError("Cannot verify replacement Core")
            # The client that started the other Core is often still busy
            # with it. All displacements share one wait, so activation stays
            # well inside its unit's timeout.
            patiently(displaced_by, displace, path, folder.parent, binary,
                      target, name, before)
    except (OSError, ValueError, KeyError, TypeError, IndexError,
            Deferred, Refused, subprocess.SubprocessError) as exc:
        raise RuntimeError("Cannot verify replacement Core") from exc
    if any(after.get(k) != v for k, v in before.items()):
        raise RuntimeError("Core program identity changed")
    print(f"{folder.name}: Core updated, {len(before)} programs preserved")


def sessions(runtime):
    try:
        return sorted(
            path for path in runtime.iterdir()
            if fnmatch.fnmatchcase(path.name, "hc-serve-????????")
        )
    except FileNotFoundError:
        return []


def run(runtime, binary, target, check, wait=0):
    try:
        servers = sessions(runtime)
        manager = bool(servers) and (runtime / "systemd/private").is_socket()
    except OSError as exc:
        if check:
            raise RuntimeError(
                f"cannot inspect Core sessions: {type(exc).__name__}"
            ) from exc
        print(f"skipped, cannot list {runtime}: {type(exc).__name__}",
              file=sys.stderr)
        return
    if not servers:
        return
    if not manager:
        if check:
            raise RuntimeError("cannot inspect Core without the user manager")
        return
    for folder in servers:
        try:
            reconcile(folder, binary, target, check, wait)
        except LeftAlone as exc:
            print(f"{folder.name}: skipped, {exc}", file=sys.stderr)
        except (Deferred, OSError, ValueError, KeyError, TypeError,
                IndexError) as exc:
            reason = str(exc) if isinstance(exc, Deferred) else (
                type(exc).__name__)
            if check:
                raise RuntimeError(
                    f"{folder.name}: cannot inspect, {reason}"
                ) from exc
            print(f"{folder.name}: skipped, {reason}", file=sys.stderr)


def main():
    # core-reconcile HC VERSION [--check] [--wait SECONDS]
    options = sys.argv[3:]
    wait = 0
    if "--wait" in options:
        wait = int(options[options.index("--wait") + 1])
    try:
        run(Path(f"/run/user/{os.getuid()}"), Path(sys.argv[1]),
            version(sys.argv[2]), "--check" in options, wait)
    except (RuntimeError, Deferred) as exc:
        cause = exc.__cause__
        sys.exit(f"{exc}: {cause}" if cause else str(exc))


main()
