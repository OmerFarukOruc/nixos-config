import json
import os
import re
import socket
import struct
import subprocess
import sys
from pathlib import Path


class Deferred(Exception):
    pass


def request(conn, reader, method):
    message = {"jsonrpc": "2.0", "id": 1, "method": method, "params": {}}
    conn.sendall(json.dumps(message).encode() + b"\n")
    reply = json.loads(reader.readline())
    if reply.get("id") != 1 or "result" not in reply:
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
        start = (proc / "stat").read_text().rsplit(")", 1)[1].split()[19]
        result[row["address"]] = (row["pid"], start)
    return result


def selector(folder):
    text = (folder / "environment").read_text()
    if re.search(r"^HC_SOCKET=", text, re.M):
        raise Deferred("custom endpoint")
    names = re.findall(r"^HC_SESSION=(.*)$", text, re.M)
    if not names:
        return "default"
    if len(names) != 1 or not re.fullmatch(r'"[\w.-]+"', names[0]):
        raise Deferred("ambiguous selector")
    name = names[0][1:-1]
    if name in (".", ".."):
        raise Deferred("invalid selector")
    return name


def reconcile(folder, binary, target, check):
    name = selector(folder)
    path = folder.parent / "herdr-core" / (name + ".sock")
    if path.is_symlink() or not path.is_socket():
        raise Deferred("missing standard endpoint")
    with socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(30)
        conn.connect(str(path))
        pid, uid, _ = struct.unpack(
            "3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
        )
        proc = Path("/proc") / str(pid)
        running = (proc / "exe").resolve(strict=True)
        if uid != os.getuid() or running.name != "herdr-core":
            raise Deferred("unexpected Core process")
        group = (proc / "cgroup").read_text().strip().split("/")[-1]
        if group != folder.name + ".service":
            raise Deferred("unit mismatch")
        if running == binary.resolve():
            return
        with conn.makefile("rb") as reader:
            try:
                hello = request(conn, reader, "hello")
                running_version = version(hello["version"])
                rows = own_terminals(
                    request(conn, reader, "terminal.list")["terminals"]
                )
                before = programs(rows)
                active = any(
                    (r.get("status") or {}).get("state") in
                    ("working", "blocked")
                    for r in rows
                )
            except (OSError, ValueError, KeyError, TypeError, IndexError,
                    AttributeError, Deferred) as exc:
                raise RuntimeError(
                    f"{folder.name}: cannot verify managed session"
                ) from exc
            if (running_version >= target and before) or active:
                raise RuntimeError(
                    f"{folder.name}: drain before changing Core builds"
                )
            if check:
                return
            try:
                if not request(conn, reader, "server.restart")["stopped"]:
                    raise RuntimeError("restart declined")
                if reader.read(1):
                    raise RuntimeError("unexpected restart response")
            except (OSError, ValueError, KeyError, TypeError, Deferred) as exc:
                raise RuntimeError("Cannot verify restart") from exc
    env = {k: v for k, v in os.environ.items() if not k.startswith("HC_")}
    env["HC_SESSION"] = name
    env["XDG_RUNTIME_DIR"] = str(folder.parent)
    try:
        subprocess.run(
            [binary, "ls", "--json"], env=env, check=True, timeout=60,
            capture_output=True
        )
        with socket.socket(socket.AF_UNIX) as updated:
            updated.settimeout(30)
            updated.connect(str(path))
            new_pid, uid, _ = struct.unpack(
                "3i", updated.getsockopt(
                    socket.SOL_SOCKET, socket.SO_PEERCRED, 12
                )
            )
            exe = Path(f"/proc/{new_pid}/exe").resolve(strict=True)
            if uid != os.getuid() or exe != binary.resolve():
                raise RuntimeError("Unexpected replacement Core executable")
            with updated.makefile("rb") as stream:
                reply = request(updated, stream, "hello")
                if version(reply["version"]) != target:
                    raise RuntimeError("Unexpected replacement Core version")
                rows = request(updated, stream, "terminal.list")
                after = programs(own_terminals(rows["terminals"]))
    except (OSError, ValueError, KeyError, TypeError, IndexError,
            Deferred) as exc:
        raise RuntimeError("Cannot verify replacement Core") from exc
    if any(after.get(k) != v for k, v in before.items()):
        raise RuntimeError("Core program identity changed")
    print(f"{folder.name}: Core updated, {len(before)} programs preserved")


def main():
    runtime = Path(f"/run/user/{os.getuid()}")
    if not (runtime / "systemd/private").is_socket():
        return
    binary = Path(sys.argv[1])
    target = version(sys.argv[2])
    check = sys.argv[3:] == ["--check"]
    for folder in runtime.glob("hc-serve-????????"):
        try:
            reconcile(folder, binary, target, check)
        except Deferred as exc:
            print(f"{folder.name}: skipped, {exc}", file=sys.stderr)
        except (OSError, ValueError, KeyError, TypeError, IndexError) as exc:
            print(f"{folder.name}: skipped, {type(exc).__name__}",
                  file=sys.stderr)


main()
