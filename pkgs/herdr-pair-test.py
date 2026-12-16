"""Run inside sandbox-run with the standalone Core built in herdr-pair.md."""

from concurrent.futures import ThreadPoolExecutor
import ctypes
import json
import os
from pathlib import Path
import shlex
import socket
import subprocess
import sys
import tempfile
import time

HC = sys.argv[1]
SCRIPT = str(Path(__file__).resolve())


def wait(predicate):
    deadline = time.monotonic() + 15
    while not (value := predicate()):
        if time.monotonic() >= deadline:
            raise TimeoutError(predicate)
        time.sleep(0.03)
    return value


def agent(folder):
    # A status-reporting PTY leader. Commands use a separate test control path.
    # Codex also hides /proc/<pid>/exe from other processes.
    replacement = (folder / "replacement").exists()
    first = len(list(folder.glob("*.cmd"))) if replacement else 0
    if not replacement:
        assert ctypes.CDLL(None).prctl(4, 0, 0, 0, 0) == 0
    else:
        (folder / "replaced").touch()
    print("\033]7501;state=blocked\033\\", flush=True)
    for i in range(first, 160):
        request = folder / f"{i}.cmd"
        while not request.exists():
            time.sleep(0.03)
        args = json.loads(request.read_text())
        if args == ["quit"]:
            return
        if args == ["replace"]:
            (folder / "replacement").touch()
            os.execv(sys.executable, [sys.executable, *sys.argv])
        if args == ["rename"]:
            assert ctypes.CDLL(None).prctl(15, b"task-updated", 0, 0, 0) == 0
            result = [0, "{}"]
        elif args == ["draft"]:
            result = [0, input()]
        else:
            with subprocess.Popen([HC, "pair", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) as p:
                if args[0] == "wait":
                    (folder / "waiting").touch()
                out, err = p.communicate()
                result = [p.returncode, out or err]
        tmp = folder / "result"
        tmp.write_text(json.dumps(result))
        tmp.rename(folder / f"{i}.out")


class Core:
    def __init__(self, remote=None):
        self.home = Path(tempfile.mkdtemp(dir="/tmp"))
        self.sock = self.home / "run/core.sock"
        self.env = dict(PATH=os.environ["PATH"], HOME=str(self.home),
                        SHELL="/bin/sh", HC_SOCKET=str(self.sock), HC_SESSION="proof")
        for key in ["RUNTIME_DIR", "CONFIG_HOME", "DATA_HOME", "CACHE_HOME", "STATE_HOME"]:
            self.env["XDG_" + key] = str(self.home / key)
        self.sock.parent.mkdir(mode=0o700)
        if remote:
            transport = self.home / "transport"
            command = ["env", "-i", *(f"{k}={v}" for k, v in remote.env.items()), HC, "connect"]
            transport.write_text("#!/bin/sh\nexec " + shlex.join(command) + "\n")
            transport.chmod(0o700)
            self.env["HC_SSH"] = str(transport)
        self.server = subprocess.Popen([HC, "serve"], env=self.env, cwd=self.home)
        wait(self.sock.is_socket)
        self.identity = self.call("hello")["core"]["id"]
        if remote:
            self.call("machine.add", target="peer")
            wait(lambda: any(t["address"] == "peer/t1" for t in self.call("terminal.list")["terminals"]))

    def call(self, method, denied=False, **params):
        with socket.socket(socket.AF_UNIX) as sock:
            sock.settimeout(10)
            sock.connect(str(self.sock))
            sock.sendall(json.dumps(dict(id=1, jsonrpc="2.0", method=method, params=params)).encode() + b"\n")
            result = json.loads(sock.makefile().readline())
        if denied:
            assert result["error"]["data"]["kind"] == denied, result
            return
        assert "result" in result, result
        return result["result"]

    def start(self, terminal):
        folder = self.home / terminal
        folder.mkdir()
        self.call("terminal.run", argv=[sys.executable, SCRIPT, HC, str(folder)])
        def ready():
            row = self.call("terminal.get", terminal=terminal)
            if row.get("state") == "finished": raise RuntimeError(self.call("terminal.read", terminal=terminal))
            return row.get("reported")
        wait(ready)

        def run(*args, fail=False):
            index = len(list(folder.glob("*.cmd")))
            tmp = folder / "request"
            tmp.write_text(json.dumps(args))
            tmp.rename(folder / f"{index}.cmd")
            if args == ("replace",):
                wait((folder / "replaced").exists)
                return
            if args == ("quit",):
                return
            output = folder / f"{index}.out"
            wait(output.exists)
            code, data = json.loads(output.read_text())
            assert bool(code) == fail, (args, code, data)
            if args == ("draft",):
                return data
            result = json.loads(data)
            if fail:
                assert result["error"]["kind"] in ("denied", "conflict", "full", "invalid", "closed"), result
            return result
        return run

    def stop(self):
        self.call("server.stop")
        self.server.wait(timeout=12)


def block_until_waiting(pending):
    # A wait at the current count must stay pending until the next event.
    try:
        pending.result(timeout=0.15)
    except TimeoutError:
        if pending.done():
            raise
        return
    raise AssertionError("wait returned without an event")


def check(a, b, right):
    left = a.start("t1")
    third = a.start("t2")
    # A peer name colliding with the local hostname is represented by its id.
    back = a.identity + "/t1"
    one = left("open", "peer/t1")
    assert not one["paired"]
    x = one["channel"]
    left("send", x, "one", "before consent", fail=True)
    third("inbox", fail=True)
    third("send", x, "one", "wrong agent", fail=True)
    a.call("pair.local", denied="denied", terminal="t1", action="Inbox")
    two = right("open", back)
    assert two["paired"], two
    y = two["channel"]
    assert left("inbox")["paired"]
    assert not third("open", "peer/t1")["paired"]
    for method in ["terminal.get", "terminal.read", "terminal.send", "terminal.keys"]:
        b.call(method, denied="denied", terminal=back, text="ignored")
    b.call("machine.exec", denied="machine_unknown", on=a.identity, argv=["true"])
    a.call("terminal.keys", terminal="t1", keys=list("draft"))
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(left, "wait", x, "0")
        wait((a.home / "t1/waiting").exists)
        block_until_waiting(pending)
        right("send", y, "proof", "finished")
        assert pending.result()["reports"][0]["id"] == "proof"
    right("send", y, "proof", "finished")
    right("send", y, "proof", "changed", fail=True)
    right("send", y, "escape", "\033[2J", fail=True)
    assert left("inbox")["reports"] == [{"from": "peer/t1", "id": "proof", "text": "finished"}]
    assert a.call("terminal.get", terminal="t1")["status"]["state"] == "blocked"
    a.call("terminal.keys", terminal="t1", keys=["enter"])
    assert left("draft") == "draft"
    left("send", x, "ack", "received")
    assert right("inbox")["reports"] == [{"from": back, "id": "ack", "text": "received"}]
    left("send", x, "final", "done")
    right("rename")
    assert right("inbox")["reports"][-1]["text"] == "done"
    with ThreadPoolExecutor(max_workers=1) as pool:
        pending = pool.submit(right, "wait", y, "2")
        wait((b.home / "t1/waiting").exists)
        block_until_waiting(pending)
        assert left("revoke", x)["peer_confirmed"]
        closed = pending.result()
    assert closed["closed"] and closed == right("inbox")
    assert right("open", back, fail=True)["error"]["kind"] == "closed"
    assert not closed["paired"] and closed["reports"][-1]["text"] == "done"
    right("send", y, "later", "after revoke", fail=True)
    right("revoke", y)
    right("inbox", fail=True)
    opened_before = left("open", "peer/t1", "--ttl", "3")
    opened = right("open", back)
    assert opened["paired"]
    new = opened["channel"]
    right("send", new, "early", "before expiry")
    assert left("open", "peer/t1")["reports"][0]["id"] == "early"
    right("send", y, "proof", "stale retry", fail=True)
    left("wait", opened_before["channel"], "1", fail=True)
    left("inbox", fail=True)
    right("send", new, "late", "expired", fail=True)
    right("revoke", new)
    left("open", "peer/t1")
    opened = right("open", back)
    assert opened["paired"]
    last = opened["channel"]
    right("send", last, "alive", "before exit")
    assert left("inbox")["reports"][0]["id"] == "alive"
    left("replace")
    left("inbox", fail=True)
    right("send", last, "replacement", "after exec", fail=True)
    replacement = left("open", "peer/t1")
    assert not replacement["paired"]
    assert right("open", back, fail=True)["error"]["kind"] == "closed"
    assert not left("inbox")["paired"]
    assert right("inbox")["closed"]
    right("revoke", last)
    assert left("open", "peer/t1")["channel"] == replacement["channel"]
    opened = right("open", back)
    assert opened["paired"]
    last = opened["channel"]
    right("send", last, "ready", "before quit")
    left("quit")
    wait(lambda: a.call("terminal.get", terminal="t1")["state"] == "finished")
    right("send", last, "gone", "exited", fail=True)
    right("revoke", last)
    assert right("open", a.identity + "/t2")["paired"]
    fresh = third("inbox")
    assert fresh["reports"] == []
    for i in range(31):
        third("send", fresh["channel"], str(i), "report")
    third("send", fresh["channel"], "bye", "before disconnect")
    third("send", fresh["channel"], "bye", "before disconnect")
    third("send", fresh["channel"], "extra", "too many", fail=True)
    assert len(right("inbox")["reports"]) == 32
    (b.home / "t1/waiting").unlink()
    return right("inbox")["channel"]


def reciprocal():
    first = Core()
    try:
        second = Core()
        try:
            # Dial from the higher ID first, so the second connection
            # always changes which line would be selected for a new grant.
            a, b = sorted((first, second), key=lambda core: core.identity, reverse=True)
            assert a.identity > b.identity
            check_reciprocal(a, b, a.start("t1"), b.start("t1"))
        finally:
            second.stop()
    finally:
        first.stop()


def dial(source, target, name):
    via = source.home / "transport"
    command = ["env", "-i", *(f"{k}={v}" for k, v in target.env.items()), HC, "connect"]
    via.write_text("#!/bin/sh\nexec " + shlex.join(command) + "\n")
    via.chmod(0o700)
    source.call("machine.add", name=name, via=str(via))
    wait(lambda: any(t["address"] == f"{name}/t1" for t in source.call("terminal.list")["terminals"]))


def check_reciprocal(a, b, left, right):
    dial(a, b, "peer")
    first = left("open", "peer/t1")
    back = a.identity + "/t1"
    before = right("open", back)
    assert before["paired"]
    dial(b, a, "returning")
    assert left("open", "peer/t1")["channel"] == first["channel"]
    assert right("open", back)["channel"] == before["channel"]
    right("send", before["channel"], "old", "original connection")
    assert left("inbox")["reports"][0]["id"] == "old"
    assert left("revoke", first["channel"])["peer_confirmed"]
    right("revoke", before["channel"])
    left("open", "peer/t1")
    assert right("open", "returning/t1")["paired"]
    left("send", left("inbox")["channel"], "test", "both dialed")
    assert right("inbox")["reports"][0]["text"] == "both dialed"
    print("PASS reciprocal connections")


if __name__ == "__main__":
    if len(sys.argv) == 3:
        agent(Path(sys.argv[2]))
    else:
        assert os.environ["HOME"] == "/tmp" and not Path("/run/user").exists()
        b = Core()
        try:
            right = b.start("t1")
            a = Core(b)
            with ThreadPoolExecutor(max_workers=1) as pool:
                try:
                    channel = check(a, b, right)
                    pending = pool.submit(right, "wait", channel, "32")
                    wait((b.home / "t1/waiting").exists)
                    block_until_waiting(pending)
                finally:
                    a.stop()
                closed = pending.result()
            assert closed["closed"] and len(closed["reports"]) == 32
            assert closed["reports"][-1]["id"] == "bye"
            right("send", closed["channel"], "no", "after disconnect", fail=True)
            print("PASS consent, attribution, isolation, wait, draft, retries, revoke, expiry, exit, disconnect")
        finally:
            b.stop()
        reciprocal()
