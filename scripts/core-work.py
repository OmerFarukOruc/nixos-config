import json
import os
import re
import socket
import struct
from pathlib import Path


def terminals(path):
    if not path.is_socket() or path.stat().st_uid != os.getuid():
        raise ValueError("unexpected endpoint")
    with socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(5)
        conn.connect(str(path))
        pid, uid, _ = struct.unpack(
            "3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12)
        )
        exe = Path(f"/proc/{pid}/exe").resolve().name
        if uid != os.getuid() or exe != "herdr-core":
            raise ValueError("unexpected socket owner")
        conn.sendall(
            b'{"jsonrpc":"2.0","id":1,'
            b'"method":"terminal.list","params":{}}\n'
        )
        with conn.makefile("rb") as reader:
            response = json.loads(reader.readline())
        rows = response["result"]["terminals"]
        if response["id"] != 1 or not isinstance(rows, list):
            raise ValueError("invalid reply")
        return pid, rows


def activity(row):
    if "/" in row["address"] or row["state"] == "finished":
        return
    if row["state"] != "live" or not row["pid"]:
        print("unchecked: unresolved Core terminal")
        return
    status = row["status"]
    if status is not None:
        state = status["state"]
        if state in ("working", "blocked"):
            print(f"Core agent is {state}")
        elif state not in ("done", "idle"):
            print("unchecked: uncertain agent state")
    pid = row["pid"]
    proc = Path(f"/proc/{pid}")
    comm = (proc / "comm").read_text().strip()
    foreground = (row.get("foreground") or {}).get("pid")
    if not foreground or proc.stat().st_uid != os.getuid():
        print("unchecked: unresolved foreground")
    elif comm in ("bash", "sh", "zsh", "fish"):
        children = (proc / "task" / str(pid) / "children").read_text()
        for child in children.split():
            if (int(child) != foreground or not status or
                    os.getpgid(int(child)) != foreground):
                print("shell has active children")
        if foreground != pid and (
            not status or str(foreground) not in children.split()
        ):
            print("unchecked: unresolved shell job")
    elif not status or foreground != pid:
        print("unchecked: unresolved direct program")
    return int((proc / "stat").read_text().rsplit(")", 1)[1].split()[1])


def inspect():
    base = Path(os.environ["XDG_RUNTIME_DIR"]) / "herdr-core"
    servers = set()
    holders = set()
    parents = {}
    terminal_groups = set()
    if base.exists():
        for path in base.iterdir():
            if re.fullmatch(r".+\.holder\.[0-9a-f]{8}\.sock", path.name):
                holders.add(path)
            elif path.suffix == ".sock":
                pid, rows = terminals(path)
                servers.add(pid)
                for row in rows:
                    parent = activity(row)
                    if parent:
                        parents.setdefault(path, set()).add(parent)
                        pid = row["pid"]
                        group = Path(f"/proc/{pid}/cgroup").read_text().strip()
                        if "/session-terminals.slice/" not in group:
                            print("unchecked: Core terminal outside its scope")
                        terminal_groups.add(group)
    for proc in Path("/proc").iterdir():
        if not proc.name.isdecimal():
            continue
        try:
            if proc.stat().st_uid != os.getuid():
                continue
            group = (proc / "cgroup").read_text().strip()
            if "/app-jobs.slice/" in group:
                print("active job scope")
                return
            if ("/session-terminals.slice/" in group and
                    group not in terminal_groups):
                print("unchecked: terminal scope with surviving workers")
                return
            comm = (proc / "comm").read_text().strip()
            if comm != "herdr-core":
                continue
            args = (proc / "cmdline").read_bytes().split(b"\0")
            if args[1] == b"serve" and int(proc.name) not in servers:
                print("unchecked: Core with an unverified socket")
            if args[1] == b"hold":
                path = Path(os.fsdecode(args[args.index(b"--socket") + 1]))
                server = path.with_name(
                    path.name.rsplit(".holder.", 1)[0] + ".sock"
                )
                if (path not in holders or
                        int(proc.name) not in parents.get(server, set())):
                    print("unchecked: holder without a verified Core")
                holders.discard(path)
        except FileNotFoundError:
            continue
    if holders:
        print("unchecked: unmatched holder socket")


try:
    inspect()
except (OSError, ValueError, TypeError, KeyError, IndexError):
    print("unchecked: cannot reconcile Core processes and terminal sockets")
