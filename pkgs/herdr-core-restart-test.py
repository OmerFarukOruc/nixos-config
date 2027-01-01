r"""Isolated check of the guarded Core restart, server.restart_if_idle.

Each case starts its own Cores with private sockets and state under /tmp, talks
to them by JSON-RPC and prints PASS or FAIL. Against a Core without the method
every case but the unconditional-restart controls fails, which is the point.

From the repository root (the managed Core needs a live user systemd, so the
check runs on the standalone build of the same patches, which has none):

  scripts/build.sh pkgs/herdr-core.nix
  new=$(heavy nix build --no-link --print-out-paths --impure --expr '
    let
      root = builtins.getEnv "PWD";
      pkgs = (builtins.getFlake ("path:" + root)).nixosConfigurations.nixos-rog.pkgs;
    in (pkgs.callPackage (root + "/pkgs/herdr-core.nix") {}).restartTestCore')
  old=$(heavy nix build --no-link --print-out-paths --impure --expr '
    (builtins.getFlake ("path:" + builtins.getEnv "PWD")).nixosConfigurations.nixos-rog.pkgs.llm-agents.herdr-core')
  heavy sandbox-run --ro pkgs/herdr-core-restart-test.py \
    --ro home-manager/modules/core-reconcile.py -- \
    python3 pkgs/herdr-core-restart-test.py "$new/bin/herdr-core" \
    --old "$old/bin/herdr-core" --reconcile home-manager/modules/core-reconcile.py

  managed=$(heavy nix build --no-link --print-out-paths --impure --expr '
    let
      root = builtins.getEnv "PWD";
      pkgs = (builtins.getFlake ("path:" + root)).nixosConfigurations.nixos-rog.pkgs;
    in (pkgs.callPackage (root + "/pkgs/herdr-core.nix") {}).managedTestCore')

Add --managed "$managed/bin/herdr-core" for the cases of a replacement start that
loses the socket to a client of the old build. That build refuses a Core of
another build as the production client does ("different Core build", exit 5),
without needing systemd. --rounds N sets the length of the client loops (20),
--only PREFIX runs the cases whose title starts with it.

OLD_CORE is the unpatched upstream Core: it is the control for a Core from
before the change. Run with it as CORE to see the cases fail. Set TRACE=1 for
tracebacks.
"""

import ast
import base64
import json
import os
import select
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from pathlib import Path

assert os.environ.get("HOME") == "/tmp" and not Path("/run/user").exists(), "run inside sandbox-run"

args = sys.argv[1:]
CORE = args.pop(0)
OLD = RECONCILE = MANAGED = ONLY = None
ROUNDS = 20
while args:
    flag, value = args.pop(0), args.pop(0)
    if flag == "--old":
        OLD = value
    elif flag == "--reconcile":
        RECONCILE = value
    elif flag == "--managed":
        MANAGED = value
    elif flag == "--only":
        ONLY = value
    elif flag == "--rounds":
        ROUNDS = int(value)
    else:
        sys.exit(f"unknown option {flag}")
METHOD = "server.restart_if_idle"
HANDLE = "1234567890abcdef"
SESSIONS = []


def waitfor(predicate, seconds=10):
    deadline = time.monotonic() + seconds
    while not (value := predicate()):
        if time.monotonic() > deadline:
            raise TimeoutError(predicate)
        time.sleep(0.02)
    return value


class Client:
    """One connection: plain (a JSON line per message) or framed."""

    def __init__(self, sess, framed=False):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.settimeout(20)
        self.s.connect(str(sess.sock))
        self.f = self.s.makefile("rb")
        self.frame = False
        self.n = 0
        if framed:
            assert self.call("hello", framed=True)["framed"]
            self.frame = True

    def send(self, method, **params):
        self.n += 1
        body = json.dumps(dict(id=self.n, jsonrpc="2.0", method=method, params=params)).encode()
        self.s.sendall(struct.pack("<IBI", 0, 0, len(body)) + body if self.frame else body + b"\n")

    def read(self):
        if self.frame:
            header = self.f.read(9)
            if not header:
                return None
            channel, kind, size = struct.unpack("<IBI", header)
            assert channel == 0 and kind == 0, (channel, kind)
            data = self.f.read(size)
        else:
            data = self.f.readline()
        return json.loads(data) if data else None

    def reply(self, method, **params):
        self.send(method, **params)
        return self.read()

    def call(self, method, **params):
        rep = self.reply(method, **params)
        assert rep and "result" in rep, (method, rep)
        return rep["result"]

    def error(self, method, **params):
        rep = self.reply(method, **params)
        assert rep and "error" in rep, (method, rep)
        return rep["error"]


class Session:
    """One Core with private directories; relaunch() starts the replacement."""

    def __init__(self, binary=None, name="proof", peer=None):
        self.hc = binary or CORE
        self.home = Path(tempfile.mkdtemp(dir="/tmp"))
        self.sock = self.home / "run/herdr-core" / f"{name}.sock"
        self.env = dict(PATH=os.environ["PATH"], HOME=str(self.home), SHELL="/bin/sh", HC_SESSION=name,
                        HC_SOCKET=str(self.sock), XDG_RUNTIME_DIR=str(self.home / "run"),
                        XDG_CONFIG_HOME=str(self.home / "config"), XDG_STATE_HOME=str(self.home / "state"),
                        XDG_DATA_HOME=str(self.home / "data"), XDG_CACHE_HOME=str(self.home / "cache"))
        if peer:
            command = ["env", "-i", *[f"{k}={v}" for k, v in peer.env.items()], peer.hc, "connect"]
            transport = self.home / "transport"
            transport.write_text("#!/bin/sh\nexec " + " ".join(f"'{c}'" for c in command) + "\n")
            transport.chmod(0o700)
            self.env["HC_SSH"] = str(transport)
        SESSIONS.append(self)

    def launch(self):
        self.server = subprocess.Popen([self.hc, "serve"], env=self.env, cwd=self.home)
        waitfor(self.sock.is_socket)
        self.ctl = Client(self)
        self.hello = self.ctl.call("hello")
        return self

    def need_method(self):
        assert METHOD in self.hello["methods"], f"{METHOD} is not in this Core's methods"

    def reap(self):
        assert self.server.wait(timeout=10) == 0, self.server.returncode

    def idle_restart(self, seconds=8):
        """Retries only while the Core says busy; any other answer fails."""
        deadline = time.monotonic() + seconds
        while True:
            rep = self.ctl.reply(METHOD)
            if rep and "result" in rep:
                assert rep["result"] == {"stopped": True}, rep
                self.reap()
                return
            assert rep["error"]["data"]["kind"] == "busy", rep
            assert time.monotonic() < deadline, "still busy after the work ended"
            time.sleep(0.02)

    def program(self, seconds=60):
        self.ctl.call("terminal.run", argv=["/bin/sh", "-c", f"exec sleep {seconds}"])
        rows = self.ctl.call("terminal.list")["terminals"]
        assert len(rows) == 1 and rows[0]["address"] == "t1" and rows[0]["state"] == "live" and rows[0]["pid"], rows
        return rows[0]["pid"]

    def exec_script(self, name, tail="printf finished", **extra):
        """An exec that signals when it runs and waits for its release."""
        script = (f"echo started >{self.home}/{name}.started; while test ! -f {self.home}/{name}.release; "
                  f"do sleep 0.02; done; {tail}")
        return dict(argv=["/bin/sh", "-c", script], timeout=30, **extra)

    def started(self, name):
        return waitfor((self.home / f"{name}.started").exists)

    def release(self, name):
        (self.home / f"{name}.release").touch()


def out(reply):
    return base64.b64decode(reply["result"]["stdout"])


def after_restart(s, pid=None):
    """The replacement accepts requests and keeps the terminal program."""
    s.launch()
    assert out(Client(s).reply("machine.exec", argv=["/bin/sh", "-c", "printf again"])) == b"again"
    if pid:
        rows = s.ctl.call("terminal.list")["terminals"]
        assert [r["pid"] for r in rows] == [pid], rows


def put_begin(client, total=6):
    return client.call("terminal.put_begin", transfer=HANDLE, terminal="t1", name="proof", bytes=total)


def no_parts(s):
    assert not list((s.home / "state").rglob(".hc-put-*")), "a part file was left behind"


# Each case follows the numbering of the issue.


def exec_first():
    s = Session().launch()
    s.need_method()
    c = Client(s)
    c.send("machine.exec", **s.exec_script("a"))
    s.started("a")
    err = s.ctl.error(METHOD)
    assert err["code"] == -32000 and err["data"]["kind"] == "busy", err
    assert s.ctl.call("server.status")["pid"] == s.server.pid
    assert s.ctl.error(METHOD)["data"]["kind"] == "busy", "a refusal changes nothing"
    assert out(Client(s).reply("machine.exec", argv=["/bin/sh", "-c", "printf second"])) == b"second"
    s.release("a")
    reply = c.read()
    assert reply["result"]["code"] == 0 and out(reply) == b"finished", reply
    s.idle_restart()
    after_restart(s)


def big_reply(s, framed):
    """An exec whose reply is far larger than a socket buffer, in the middle of its delivery.

    The child is gone (it wrote its marker last) and reply bytes are readable
    at the client, which has read none of them: the Core is writing it, and
    the socket's buffer is too small for all of it, so it is blocked doing so.
    """
    c = Client(s, framed=framed)
    done = s.home / "done"
    script = f"import sys;sys.stdout.write('x'*4000000);open('{done}','w')"
    c.send("machine.exec", argv=[sys.executable, "-c", script], timeout=30)
    waitfor(done.exists)
    waitfor(lambda: select.select([c.s], [], [], 0)[0])
    assert c.s.recv(1, socket.MSG_PEEK), "reply bytes are there, and nothing was read"
    return c


def reply_delivery(framed=False, drain=True):
    s = Session().launch()
    s.need_method()
    c = big_reply(s, framed)
    for _ in range(5):
        err = s.ctl.error(METHOD)
        assert err["data"]["kind"] == "busy", "the unread reply must keep the Core busy"
        time.sleep(0.1)
    if drain:
        assert len(out(c.read())) == 4000000
    else:
        c.s.close()
        c.f.close()
    s.idle_restart()
    after_restart(s)


def disconnect_with_queued_requests():
    """A framed client that sends a burst and closes leaves nothing for a restart to wait on.

    Its calls run after the connection is cleaned up: an admitted one must not
    keep the Core busy for ever, and a subscription must not outlive it.
    """
    s = Session().launch()
    s.need_method()
    pid = s.program()
    batch = bytearray()
    for i in range(400):
        for method, params in (("events.subscribe", {}), ("terminal.put_finish", dict(transfer=HANDLE))):
            body = json.dumps(dict(id=len(batch), jsonrpc="2.0", method=method, params=params)).encode()
            batch += struct.pack("<IBI", 0, 0, len(body)) + body
    for _ in range(25):
        c = Client(s, framed=True)
        c.s.sendall(bytes(batch))
        c.s.shutdown(socket.SHUT_RDWR)
        c.s.close()
        c.f.close()
    s.idle_restart()
    after_restart(s, pid)


def restart_first_framed():
    s = Session().launch()
    s.need_method()
    f = Client(s, framed=True)
    assert f.call(METHOD) == {"stopped": True}
    err = f.error("machine.exec", argv=["/bin/sh", "-c", f"echo ran >{s.home}/ran"])
    assert err["data"]["kind"] == "unavailable" and "restarting" in err["message"], err
    s.reap()
    assert not (s.home / "ran").exists(), "a refused exec must not start"
    after_restart(s)


def restart_first_plain():
    s = Session().launch()
    s.need_method()
    c = Client(s)
    lines = [dict(method=METHOD, params={}),
             dict(method="machine.exec", params=dict(argv=["/bin/sh", "-c", f"echo ran >{s.home}/ran"]))]
    c.s.sendall(b"".join(json.dumps(dict(jsonrpc="2.0", id=i + 1, **m)).encode() + b"\n" for i, m in enumerate(lines)))
    first, second = c.read(), c.read()
    assert first["result"] == {"stopped": True}, first
    assert second["error"]["data"]["kind"] == "unavailable", second
    s.reap()
    assert not (s.home / "ran").exists()
    after_restart(s)


def transfer_first():
    s = Session().launch()
    s.need_method()
    pid = s.program()
    p = Client(s, framed=True)
    assert put_begin(p)["transfer"] == HANDLE
    assert p.call("terminal.put_chunk", transfer=HANDLE, offset=0, data="YWJj")["bytes"] == 3
    err = s.ctl.error(METHOD)
    assert err["data"]["kind"] == "busy", err
    assert s.ctl.call("terminal.list")["terminals"][0]["pid"] == pid
    assert p.call("terminal.put_chunk", transfer=HANDLE, offset=3, data="ZGVm")["bytes"] == 6
    landed = p.call("terminal.put_finish", transfer=HANDLE)
    assert Path(landed["path"]).read_bytes() == b"abcdef", landed
    s.idle_restart()
    no_parts(s)
    after_restart(s, pid)


def restart_first_transfer():
    s = Session().launch()
    s.need_method()
    pid = s.program()
    p = Client(s, framed=True)
    assert p.call(METHOD) == {"stopped": True}
    err = p.error("terminal.put_begin", transfer=HANDLE, terminal="t1", name="proof", bytes=6)
    assert err["data"]["kind"] == "unavailable" and "restarting" in err["message"], err
    s.reap()
    no_parts(s)
    after_restart(s, pid)
    q = Client(s, framed=True)
    assert put_begin(q)["transfer"] == HANDLE, "the replacement takes transfers"
    q.call("terminal.put_abort", transfer=HANDLE)
    no_parts(s)


def finished_terminal_releases_transfer():
    """A transfer for a program that has ended is over, whatever its connection does."""
    s = Session().launch()
    s.need_method()
    s.program(2)
    p = Client(s, framed=True)
    put_begin(p)
    p.call("terminal.put_chunk", transfer=HANDLE, offset=0, data="YWJj")
    assert s.ctl.error(METHOD)["data"]["kind"] == "busy"
    waitfor(lambda: not s.ctl.call("terminal.list")["terminals"], 15)
    assert s.ctl.call("terminal.list", all=True)["terminals"][0]["state"] == "finished"
    # Its connection is still open and its next piece would be refused as finished: it holds nothing.
    s.idle_restart()
    assert p.s.fileno() != -1


def programs_precondition():
    s = Session().launch()
    s.need_method()
    pid = s.program()
    for wrong in ({}, {"t1": pid + 1}, {"t2": pid}, {"t1": pid, "t2": pid}):
        err = s.ctl.error(METHOD, programs=wrong)
        assert err["data"]["kind"] == "busy", (wrong, err)
    assert s.ctl.call("server.status")["pid"] == s.server.pid
    assert s.ctl.error("server.restart", programs={"t1": pid})["code"] == -32602
    q = Client(s)
    q.call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])
    rows = s.ctl.call("terminal.list")["terminals"]
    assert [r["address"] for r in rows] == ["t1", "t2"]
    assert s.ctl.error(METHOD, programs={"t1": pid})["data"]["kind"] == "busy", "a program started since the scan"
    told = {r["address"]: r["pid"] for r in rows}
    assert s.ctl.call(METHOD, programs=told) == {"stopped": True}
    s.reap()
    s.launch()
    assert {r["address"]: r["pid"] for r in s.ctl.call("terminal.list")["terminals"]} == told, "both programs survived"


def kept_terminal_recovered():
    """A kept program lost and recovered at the same address is not the one that was scanned."""
    s = Session().launch()
    s.need_method()
    Client(s).call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"], keep=True)
    pid = s.ctl.call("terminal.list")["terminals"][0]["pid"]
    os.kill(pid, signal.SIGKILL)
    # Until the Core has seen the program die, the scan is still true. From then on, through the
    # wait for its recovery to the new program, the old pid is never accepted.
    waitfor(lambda: s.ctl.call("terminal.list")["terminals"][0]["pid"] != pid)
    deadline = time.monotonic() + 20
    while True:
        row = s.ctl.call("terminal.list")["terminals"][0]
        err = s.ctl.error(METHOD, programs={"t1": pid})
        assert err["data"]["kind"] == "busy", (row, err)
        if row["pid"] not in (None, pid):
            break
        assert time.monotonic() < deadline, "the terminal was never recovered"
        time.sleep(0.02)
    assert row["address"] == "t1" and row["state"] == "live", row
    assert s.ctl.call(METHOD, programs={"t1": row["pid"]}) == {"stopped": True}, "the recovered program is accepted"
    s.reap()


# How long past its bound a stop may take on a loaded host: scheduling, not waiting for the client.
STOP_ALLOWANCE = 2
STOP_REPLY = 5


def stop_reply_not_read(method, framed):
    """A client that sends a restart and never reads its reply cannot hold the restart up.

    The reply echoes the request id, which is as large as the socket buffers
    and more, so the Core's write blocks until the client reads: bytes of it
    are pending at the client when the wait begins. A plain connection is
    given up on after the bound, a framed one goes after its short grace, and
    the program that was running is still running in the replacement.
    """
    s = Session().launch()
    s.need_method()
    pid = s.program()
    c = Client(s, framed=framed)
    params = dict(programs={"t1": pid}) if method == METHOD else {}
    body = json.dumps(dict(id="x" * 4000000, jsonrpc="2.0", method=method, params=params)).encode()
    c.s.sendall(struct.pack("<IBI", 0, 0, len(body)) + body if framed else body + b"\n")
    started = time.monotonic()  # from the request, so a late look at the reply cannot shorten the wait
    waitfor(lambda: select.select([c.s], [], [], 0)[0])
    assert c.s.recv(1, socket.MSG_PEEK), "reply bytes are pending and none was read"
    s.server.wait(timeout=STOP_REPLY + STOP_ALLOWANCE + 5)
    elapsed = time.monotonic() - started
    assert s.server.returncode == 0, s.server.returncode
    bound = STOP_REPLY + STOP_ALLOWANCE if not framed else STOP_ALLOWANCE
    assert elapsed <= bound, f"{method} framed={framed}: the Core went after {elapsed:.1f} s, bound {bound}"
    after_restart(s, pid)


def stop_replies_not_read():
    for method in (METHOD, "server.restart"):
        for framed in (False, True):
            stop_reply_not_read(method, framed)


def refused_start_not_read():
    """A start that was refused or ran here, whose reply nobody reads, is not work that holds a restart.

    Each is shown to be what it claims: the unknown machine is refused as machine_unknown
    (asked on a connection that reads), and the start on this Core's own id ran, with a
    live program that the replacement still has.
    """
    for local in (False, True):
        s = Session().launch()
        s.need_method()
        marker = f"hcmark{os.urandom(8).hex()}"
        argv = ["/bin/sh", "-c", f"exec sleep 60 # {marker}"]
        on = s.hello["core"]["id"] if local else "elsewhere"
        if not local:
            err = Client(s).error("terminal.run", on=on, argv=argv)
            assert err["data"]["kind"] == "machine_unknown", err
        c = Client(s)
        body = json.dumps(dict(id="x" * 4000000, jsonrpc="2.0", method="terminal.run",
                               params=dict(on=on, argv=argv))).encode()
        c.s.sendall(body + b"\n")
        waitfor(lambda c=c: select.select([c.s], [], [], 0)[0])
        assert c.s.recv(1, socket.MSG_PEEK), "the reply is being written and nobody reads it"
        rows = s.ctl.call("terminal.list")["terminals"]
        if local:
            ours = [r for r in rows if marker in " ".join(r["argv"]) and r["state"] == "live" and r["pid"]]
            assert len(ours) == 1, f"the start on this Core's own id did not run: {rows}"
        else:
            assert rows == [], rows
        # The real reconciler defers on the first busy, so a retry here would hide one.
        assert s.ctl.call(METHOD) == {"stopped": True}
        s.reap()
        after_restart(s, ours[0]["pid"] if local else None)


def forwarded_run():
    """A terminal started on another machine through this Core is work, and is refused once a restart won."""
    peer = Session(name="peer").launch()
    peer.need_method()
    peer.program(60)
    started = lambda: len(peer.ctl.call("terminal.list")["terminals"])

    # Counted from admission until its result is back, like a forwarded exec.
    s = Session(name="local", peer=peer).launch()
    s.need_method()
    s.ctl.call("machine.add", target="peer")
    waitfor(lambda: [r["address"] for r in s.ctl.call("terminal.list")["terminals"]] == ["peer/t1"])
    c = Client(s)
    c.send("terminal.run", on="peer", argv=["/bin/sh", "-c", "exec sleep 3"], wait=True, timeout=30)
    waitfor(lambda: started() == 2)
    assert s.ctl.error(METHOD, programs={})["data"]["kind"] == "busy", "a start forwarded and still running counts here"
    reply = c.read()
    assert reply and "result" in reply, reply
    s.idle_restart()

    # Refused once the restart is decided, and nothing starts there.
    s = Session(name="local", peer=peer).launch()
    s.ctl.call("machine.add", target="peer")
    waitfor(lambda: len(s.ctl.call("terminal.list")["terminals"]) >= 1)
    before = started()
    c = Client(s)
    lines = [dict(method=METHOD, params=dict(programs={})),
             dict(method="terminal.run", params=dict(on="peer", argv=["/bin/sh", "-c", "exec sleep 60"]))]
    c.s.sendall(b"".join(json.dumps(dict(jsonrpc="2.0", id=i + 1, **m)).encode() + b"\n" for i, m in enumerate(lines)))
    first, second = c.read(), c.read()
    assert first["result"] == {"stopped": True}, first
    assert second["error"]["data"]["kind"] == "unavailable", second
    s.reap()
    time.sleep(0.5)
    assert started() == before, "the program must not have been started on the other machine"


def restart_first_run():
    """A program started after the restart was decided is refused before it starts."""
    s = Session().launch()
    s.need_method()
    c = Client(s)
    lines = [dict(method=METHOD, params=dict(programs={})),
             dict(method="terminal.run", params=dict(argv=["/bin/sh", "-c", f"echo ran >{s.home}/ran"]))]
    c.s.sendall(b"".join(json.dumps(dict(jsonrpc="2.0", id=i + 1, **m)).encode() + b"\n" for i, m in enumerate(lines)))
    first, second = c.read(), c.read()
    assert first["result"] == {"stopped": True}, first
    assert second["error"]["data"]["kind"] == "unavailable" and "restarting" in second["error"]["message"], second
    s.reap()
    assert not (s.home / "ran").exists()
    after_restart(s)
    assert s.ctl.call("terminal.list")["terminals"] == []


def idle_restart():
    s = Session().launch()
    s.need_method()
    pid = s.program()
    first = s.hello["core"]["id"]
    assert s.ctl.call(METHOD) == {"stopped": True}
    assert s.ctl.f.read(1) == b"" and s.server.wait(timeout=10) == 0
    after_restart(s, pid)
    assert s.hello["core"]["id"] == first


def abandoned_transfer():
    """A transfer nobody continues keeps the Core busy until its connection ends."""
    s = Session().launch()
    s.need_method()
    s.program()
    p = Client(s, framed=True)
    put_begin(p)
    p.call("terminal.put_chunk", transfer=HANDLE, offset=0, data="YWJj")
    for _ in range(10):
        assert s.ctl.error(METHOD)["data"]["kind"] == "busy"
        time.sleep(0.1)
    p.s.close()
    p.f.close()
    s.idle_restart()
    no_parts(s)


def remote_rows_and_forwarded_exec():
    peer = Session(name="peer").launch()
    peer.need_method()
    peer_pid = peer.program(30)
    s = Session(name="local", peer=peer).launch()
    s.need_method()
    s.ctl.call("machine.add", target="peer")
    rows = lambda: s.ctl.call("terminal.list")["terminals"]
    waitfor(lambda: [r["address"] for r in rows()] == ["peer/t1"])
    # An exec through this Core to the other machine is work for both Cores.
    c = Client(s)
    c.send("machine.exec", on="peer", **peer.exec_script("r"))
    peer.started("r")
    assert s.ctl.error(METHOD)["data"]["kind"] == "busy", "a forwarded exec counts here"
    assert peer.ctl.error(METHOD)["data"]["kind"] == "busy", "and where it runs"
    peer.release("r")
    reply = c.read()
    assert reply["result"]["code"] == 0 and out(reply) == b"finished", reply
    # Only remote terminal rows are left: none of them is work here.
    s.idle_restart()
    s.launch()
    waitfor(lambda: [r["address"] for r in rows()] == ["peer/t1"])
    assert peer.ctl.call("terminal.list")["terminals"][0]["pid"] == peer_pid, "the remote program survived"


def unconditional_exec():
    s = Session().launch()
    c = Client(s)
    c.send("machine.exec", **s.exec_script("g"))
    s.started("g")
    assert s.ctl.call("server.restart") == {"stopped": True}
    assert c.read() is None, "unchanged: the unconditional restart still cuts the exec"
    s.reap()


def unconditional_transfer():
    s = Session().launch()
    pid = s.program()
    p = Client(s, framed=True)
    put_begin(p)
    p.call("terminal.put_chunk", transfer=HANDLE, offset=0, data="YWJj")
    assert s.ctl.call("server.restart") == {"stopped": True}
    assert p.read() is None, "unchanged: the unconditional restart still cuts the transfer"
    s.reap()
    s.launch()
    assert s.ctl.call("terminal.list")["terminals"][0]["pid"] == pid


def round_trip():
    """A rollback restarts back to the first build while that build's holder drains."""
    s = Session().launch()
    s.need_method()
    pid = s.program()
    assert s.ctl.call(METHOD, programs={"t1": pid}) == {"stopped": True}
    s.reap()
    s.hc = OLD
    s.launch()
    s.ctl.call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])
    assert s.ctl.call("server.restart") == {"stopped": True}
    s.reap()
    s.hc = CORE
    s.launch()
    s.ctl.call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])
    rows = s.ctl.call("terminal.list")["terminals"]
    assert [r["state"] for r in rows] == ["live"] * 3 and rows[0]["pid"] == pid, rows
    for row in rows:
        os.kill(row["pid"], 0)


class Reconciler:
    """The real reconcile() loaded from RECONCILE, with only the cgroup read faked."""

    def __init__(self, source_path=None):
        import contextlib
        import io

        self.contextlib, self.io = contextlib, io
        source = Path(source_path or RECONCILE).read_text()
        tree = ast.parse(source, RECONCILE)
        keep = (ast.Import, ast.ImportFrom, ast.FunctionDef, ast.ClassDef, ast.Assign)
        tree.body = [node for node in tree.body if isinstance(node, keep)]
        outer = self
        self.units = {}
        self.runtime = None

        class FakePath(type(Path())):
            # The units of a real session are systemd services; here they are not.
            # A Core nobody registered gets a unit of its own, as a client's start would.
            def read_text(self, *args, **kwargs):
                if self.name == "cgroup" and self.parent.name.isdigit():
                    unit = outer.units.get(int(self.parent.name)) or f"hc-serve-{int(self.parent.name):08x}"
                    folder = outer.runtime / unit
                    folder.mkdir(exist_ok=True)
                    (folder / "environment").write_text('HC_SESSION="proof"\n')
                    return f"0::/user.slice/{unit}.service\n"
                return super().read_text(*args, **kwargs)

        self.FakePath = FakePath
        self.names = {"__name__": "core_reconcile"}
        exec(compile(tree, RECONCILE, "exec"), self.names)  # noqa: S102 - runs the shipped reconciler itself
        self.names["Path"] = FakePath
        self.target = self.names["version"]("0.1.23")

    def run(self, s, binary, check, before_ls=None):
        """Returns (refusal or None, printed text, exit codes of the starts it tried)."""
        self.runtime = s.home / "run"
        self.units[s.server.pid] = "hc-serve-0123abcd"
        folder = self.runtime / "hc-serve-0123abcd"
        folder.mkdir(exist_ok=True)
        (folder / "environment").write_text('HC_SESSION="proof"\n')
        codes = []

        class Starts:
            SubprocessError = subprocess.SubprocessError

            @staticmethod
            def run(argv, **kwargs):
                if before_ls:
                    before_ls(len(codes))
                try:
                    result = subprocess.run(argv, **kwargs)  # noqa: PLW1510 - the reconciler passes check itself
                except subprocess.CalledProcessError as exc:
                    codes.append(exc.returncode)
                    raise
                codes.append(result.returncode)
                return result

        self.names["subprocess"] = Starts
        saved = dict(os.environ)
        for key in ("STATE", "CONFIG", "DATA", "CACHE"):
            os.environ[f"XDG_{key}_HOME"] = s.env[f"XDG_{key}_HOME"]
        shown = self.io.StringIO()
        try:
            with self.contextlib.redirect_stdout(shown):
                self.names["reconcile"](self.FakePath(folder), self.FakePath(binary), self.target, check)
            return None, shown.getvalue(), codes
        except Exception as exc:  # noqa: BLE001 - any refusal is the result the case compares
            return f"{type(exc).__name__}: {exc}", shown.getvalue(), codes
        finally:
            os.environ.clear()
            os.environ.update(saved)


def reconcile_module():
    """The real reconcile() against real Cores, with only the cgroup read faked."""
    rec = Reconciler()
    names = rec.names

    def reconcile(s, binary, check):
        refusal, shown, _ = rec.run(s, binary, check)
        return refusal, shown

    def alive(s):
        return Client(s).call("server.status")["pid"] == s.server.pid

    def stale_note(s):
        notes = list((s.home / "state/herdr-core/proof/execs").iterdir())
        assert notes, "the Core notes an exec it starts"
        for note in notes:
            os.utime(note, (time.time() - 600,) * 2)

    def stop_replacement(s):
        Client(s).call("server.stop")

    # A Core from before the method, nothing running: the one-time migration restarts it
    # with the unconditional restart. The check allows it and changes nothing.
    old = Session(binary=OLD).launch()
    assert METHOD not in old.hello["methods"]
    before = old.server.pid
    assert reconcile(old, CORE, True) == (None, "") and alive(old), "check mode never restarts"
    refusal, shown = reconcile(old, CORE, False)
    assert refusal is None and "Core updated, 0 programs preserved" in shown, (refusal, shown)
    old.reap()
    replacement = Client(old).call("server.status")
    assert replacement["pid"] != before and METHOD in Client(old).call("hello")["methods"]
    stop_replacement(old)

    # The same Core with work the scan can see is deferred and never restarted.
    busy_old = Session(binary=OLD).launch()
    c = Client(busy_old)
    c.send("machine.exec", **busy_old.exec_script("old"))
    busy_old.started("old")
    for check in (True, False):
        refusal, _ = reconcile(busy_old, CORE, check)
        assert refusal and "drain before changing Core builds" in refusal, (check, refusal)
        assert alive(busy_old), "an old Core with visible work is never restarted"
    busy_old.release("old")
    assert out(c.read()) == b"finished"

    # A Core that lists the method is never restarted unconditionally. Work the scan
    # missed (its note is old) makes the guarded method answer busy: deferred.
    s = Session().launch()
    s.need_method()
    c = Client(s)
    c.send("machine.exec", **s.exec_script("h"))
    s.started("h")
    stale_note(s)
    assert reconcile(s, OLD, True) == (None, ""), "the check cannot see the work and allows"
    refusal, _ = reconcile(s, OLD, False)
    assert refusal and "drain before changing Core builds" in refusal, refusal
    assert alive(s), "busy defers; the Core must not have been restarted"
    s.release("h")
    assert out(c.read()) == b"finished"

    # A listed method that answers -32601 defers as well, without an unconditional restart.
    with socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(20)
        conn.connect(str(busy_old.sock))
        with conn.makefile("rb") as reader:
            lying = dict(names["request"](conn, reader, "hello"))
            lying["methods"] = lying["methods"] + [METHOD]
            try:
                names["restart_core"](conn, reader, "hc-serve-test", lying, False, {})
            except RuntimeError as exc:
                assert "cannot restart only when idle" in str(exc), exc
            else:
                raise AssertionError("-32601 from a listed method must defer")
    assert alive(busy_old), "-32601 defers; the Core must not have been restarted"

    # Idle and listing the method: the guarded restart replaces it.
    deadline = time.monotonic() + 8
    while True:
        refusal, shown = reconcile(s, OLD, False)
        if refusal is None:
            break
        assert "drain before changing Core builds" in refusal and time.monotonic() < deadline, refusal
        time.sleep(0.02)
    s.reap()
    assert "Core updated" in shown, shown
    stop_replacement(s)

    # A live program on a Core that lists the method, of the same version and another
    # build, needs no drain: the guarded restart replaces the Core and the program lives on.
    live = Session().launch()
    live.need_method()
    pid = live.program()
    assert reconcile(live, OLD, True) == (None, ""), "a live program needs no drain"
    refusal, shown = reconcile(live, OLD, False)
    assert refusal is None and "Core updated, 1 programs preserved" in shown, (refusal, shown)
    live.reap()
    c = Client(live)
    rows = c.call("terminal.list")["terminals"]
    assert [r["pid"] for r in rows] == [pid], rows
    # The kept program stays with the old build's holder; a new terminal starts beside it,
    # and each ends on its own.
    c.call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])
    rows = c.call("terminal.list")["terminals"]
    assert [r["state"] for r in rows] == ["live", "live"] and rows[1]["pid"] not in (None, pid), rows
    second = rows[1]
    os.kill(pid, signal.SIGTERM)
    waitfor(lambda: all(r["state"] != "live" for r in c.call("terminal.list")["terminals"]
                        if r["address"] == "t1"))
    rows = [r for r in c.call("terminal.list")["terminals"] if r["address"] == second["address"]]
    assert [(r["state"], r["pid"]) for r in rows] == [("live", second["pid"])], rows
    os.kill(second["pid"], 0)
    stop_replacement(live)


def start_interloper(s, program=False, binary=None):
    """A client of another build starts its own Core in the gap, as the app does.

    By default that build lists the guarded method, as a Core of an earlier
    generation of this change does; OLD is the one from before it.
    """
    waitfor(lambda: not s.sock.exists() or not Path(f"/proc/{s.server.pid}").exists(), 15)
    subprocess.run([binary or CORE, "ls", "--json"], env=s.env, check=True, capture_output=True, timeout=30)
    if program:
        Client(s).call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])


def stop_all(s):
    try:
        Client(s).call("server.stop")
    except Exception:  # noqa: BLE001, S110 - the Core may be gone already
        pass


def race_deterministic(program, losses, binary=None, scan_hook=None):
    """B's start loses to another Core on its first LOSSES attempts.

    `scan_hook(scans, s)` runs after a scan listed the terminals, as the work
    check starts, and is told how many scans there were: that is the moment a
    program can start after the snapshot that the restart decision is based on.
    """
    assert MANAGED, "needs --managed"
    rec = Reconciler()
    s = Session(binary=OLD).launch()
    first = s.server.pid
    lost = []
    scans = []
    if scan_hook:
        real = rec.names["connection_work"]

        def connection_work(path):
            scans.append(path)
            scan_hook(len(scans), s)
            return real(path)

        rec.names["connection_work"] = connection_work

    def before_ls(attempt):
        if attempt < losses:
            start_interloper(s, program and attempt == 0, binary)
            lost.append(Client(s).call("server.status")["pid"])

    refusal, shown, codes = rec.run(s, MANAGED, False, before_ls)
    if scan_hook:
        # The interloper's scan found it idle; the program came after, and the restart refused it.
        assert refusal and "drain before changing Core builds" in refusal, refusal
        assert codes == [5], codes
        assert len(scans) == 2, scans
        assert Client(s).call("server.status")["pid"] == lost[0], "the interloper must be left running"
        assert len(Client(s).call("terminal.list")["terminals"]) == 1
    elif binary == OLD:
        # Nothing makes its restart conditional: not restarted, even though it holds nothing.
        assert refusal and "Cannot verify replacement Core" in refusal, refusal
        assert codes == [5], codes
        assert Client(s).call("server.status")["pid"] == lost[0], "the interloper must be left running"
        assert METHOD not in Client(s).call("hello")["methods"]
    elif program:
        # A Core that holds a program is not ours to restart again.
        assert refusal and "drain before changing Core builds" in refusal, refusal
        assert codes == [5], codes
        assert Client(s).call("server.status")["pid"] == lost[0], "the interloper must be left running"
        assert len(Client(s).call("terminal.list")["terminals"]) == 1
    elif losses >= 5:
        # Bounded: five starts, five losses, then the existing refusal.
        assert refusal and "Cannot verify replacement Core" in refusal, refusal
        assert codes == [5] * 5, codes
    else:
        assert refusal is None and "Core updated, 0 programs preserved" in shown, (refusal, shown)
        assert codes == [5] * losses + [0], codes
        assert Client(s).call("server.status")["pid"] not in [first, *lost]
    stop_all(s)


def proves_nothing_started(reply):
    """Whether a start's error reply proves no program started.

    Only the errors that are given before anything is started count. The
    spawn_failed kind alone cannot tell whether a child started: the holder sends
    it before a spawn (while draining) and after one (it started the child and
    then exited, or could not set up its terminal). Those, a failure to persist
    the registry and anything unrecognized are settled against the owner's
    terminals.
    """
    error = reply.get("error") if isinstance(reply, dict) else None
    if not isinstance(error, dict):
        return False
    kind = (error.get("data") or {}).get("kind")
    message = error.get("message") or ""
    if kind in ("invalid_params", "invalid_template", "config", "name_taken", "not_found", "machine_unknown",
                "unknown_method"):
        return True
    return kind == "unavailable" and (
        message in ("the core is stopping", "the core is restarting", "this core has used every terminal id")
        or message.startswith("no holder:"))


def inject_into_interlopers(s, first, attempts, stop):
    """Starts a uniquely marked program in each Core of the loop's build that takes the socket.

    The owner is identified on the very connection that sends the start. An
    attempt is recorded before it is sent, with how it ended when that is known:
    "accepted", "refused" (an error that proves nothing started), "not_sent", or None
    when the reply was lost or does not say.
    """
    tried = set()
    while not stop.is_set():
        try:
            with socket.socket(socket.AF_UNIX) as c:
                c.settimeout(5)
                c.connect(str(s.sock))
                pid = struct.unpack("3i", c.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0]
                if pid == first or pid in tried or os.path.realpath(f"/proc/{pid}/exe") != os.path.realpath(CORE):
                    continue
                tried.add(pid)
                attempt = dict(pid=pid, marker=f"hcmark{os.urandom(8).hex()}", outcome=None)
                attempts.append(attempt)
                argv = ["/bin/sh", "-c", f"exec sleep 60 # {attempt['marker']}"]
                request = dict(jsonrpc="2.0", id=1, method="terminal.run", params=dict(argv=argv))
                try:
                    c.sendall(json.dumps(request).encode() + b"\n")
                except OSError:
                    attempt["outcome"] = "not_sent"
                    continue
                reply = json.loads(c.makefile("rb").readline())
                attempt["outcome"] = "accepted" if "result" in reply else "refused" if proves_nothing_started(reply) else None
        except Exception:  # noqa: BLE001, S110 - a lost connection leaves the attempt without an outcome
            pass
        finally:
            time.sleep(0.002)


def resolve_injections(s, attempts, wait=15):
    """Each attempt settled by the marker in the terminals of the Core that owns the socket now.

    A program has started when a live row with the marker has a program pid. A row
    without one is a start still pending (its holder has ten seconds): it is polled for
    up to `wait` seconds, and one that stays pending cannot be told. Returns the owner's
    pid, its rows, the attempts that started a program and those that cannot be told.
    """
    deadline = time.monotonic() + wait
    while True:
        owner = Client(s).call("server.status")["pid"]
        rows = Client(s).call("terminal.list")["terminals"]
        row = lambda a, rows=rows: next((r for r in rows if a["marker"] in " ".join(r["argv"]) and r["state"] == "live"), None)
        pending = [a for a in attempts if row(a) and not row(a)["pid"]]
        if not pending or time.monotonic() > deadline:
            break
        time.sleep(0.2)
    running = lambda a: bool(row(a) and row(a)["pid"])
    started, unresolved = [], []
    for a in attempts:
        if a in pending:
            unresolved.append(a)  # still no program: nothing says it will start, or that it did not
        elif a["outcome"] == "accepted":
            assert running(a) or owner != a["pid"], f"accepted but not running: {a}"
            started.append(a)
        elif a["outcome"] in ("refused", "not_sent"):
            assert not row(a), f"{a['outcome']} but its program is there: {a}"
        elif running(a):
            started.append(a)  # the reply was lost or did not say, the program is there
        elif owner == a["pid"]:
            pass  # its Core is still the owner and lists none: no restart can have taken a program
        else:
            unresolved.append(a)  # its Core is gone and nothing says what it did
    return owner, rows, started, unresolved


def race_loop(rounds, program, wanted=0):
    """Realistic: a loop of another build's own client reconnects every 20 ms.

    With `program`, a uniquely marked program is started in each such Core that
    is seen. Returns the outcomes counted by kind, and each round that broke a
    rule: every round ends with B owning the socket unless a program was started
    in an interloper, and then it ends in the refusal with that Core alive and
    holding exactly that program. A start whose reply was lost is settled by its
    marker in the owner's terminals, and one that cannot be settled breaks the round.
    More rounds than `rounds`, at most fifteen times as many, run until `wanted`
    of them had a program started: only a few rounds in a hundred lose the start.
    """
    assert MANAGED, "needs --managed"
    rec = Reconciler()
    outcomes, broken, injections, done = {}, [], 0, 0
    while done < rounds or (program and injections < wanted and done < 15 * rounds):
        done += 1
        s = Session(binary=OLD).launch()
        first = s.server.pid
        loop = subprocess.Popen(["/bin/sh", "-c", 'while :; do "$0" ls --json >/dev/null 2>&1; sleep 0.02; done', CORE],
                                env=s.env)
        attempts = []
        stop = threading.Event()
        thread = threading.Thread(target=inject_into_interlopers, args=(s, first, attempts, stop))
        if program:
            thread.start()
        try:
            refusal, _, codes = rec.run(s, MANAGED, False)
        finally:
            stop.set()
            loop.kill()
            loop.wait()
            if program:
                thread.join()
        kind = "ok" if refusal is None else "refused" if "drain before" in refusal else "failed"
        key = (kind, len(codes), tuple(c for c in codes if c))
        outcomes[key] = outcomes.get(key, 0) + 1
        owner, rows, started, unresolved = resolve_injections(s, attempts)  # polls a pending start
        injections += bool(started)
        if unresolved:
            broken.append(f"{len(unresolved)} injections cannot be settled: {unresolved}")
        if started:
            if kind != "refused":
                broken.append(f"{kind}: a Core with a program was restarted or the start failed: {refusal}")
            elif owner != started[0]["pid"] or len(rows) != 1 or len(started) != 1:
                broken.append(f"refused, but the Core with the program is gone or changed: {owner} {started} {rows}")
        elif kind != "ok":
            broken.append(f"{kind} without any program: {refusal}")
        elif codes[-1:] != [0]:
            broken.append(f"ok, but the last start was {codes}")
        stop_all(s)
    outcomes["injections"] = injections
    print("   ", outcomes, flush=True)
    return outcomes, broken


def stress(program):
    outcomes, broken = race_loop(ROUNDS, program, wanted=3)
    assert not broken, f"{len(broken)} rounds broke a rule, first: {broken[0]}"
    if program:
        assert outcomes["injections"] >= 3, f"a program reached only {outcomes['injections']} rounds"
    lost = sum(n for k, n in outcomes.items() if isinstance(k, tuple) and k[1] > 1)
    print(f"    {lost} rounds lost the start at least once and recovered", flush=True)


def injection_accounting():
    """A start is settled by its marker in a live row with a program pid, never by a refusal that proves nothing."""
    owner, rows, later = 100, [], []

    class Owner:
        def __init__(self, session):
            pass

        def call(self, method, **params):
            if method == "terminal.list":
                return {"terminals": later.pop(0) if later else rows}
            return {"pid": owner}

    real = globals()["Client"]
    globals()["Client"] = Owner
    try:
        row = lambda marker, pid=4242, state="live": dict(
            argv=["/bin/sh", "-c", f"exec sleep 60 # {marker}"], pid=pid, state=state)
        settle = lambda attempts: resolve_injections(None, attempts, wait=0.5)[2:]
        lost = dict(pid=100, marker="m1", outcome=None)
        # Its reply was lost and the owner lists it running: it started.
        rows = [row("m1")]
        assert settle([lost]) == ([lost], [])
        # Lost, and the owner is that same Core with no such program: it did not start.
        rows = []
        assert settle([lost]) == ([], [])
        # Lost, and its Core was replaced by one that lists nothing: nothing can say what it did.
        owner = 200
        assert settle([lost]) == ([], [lost])
        # Lost, and the replacement lists it: the program survived into it.
        rows = [row("m1")]
        assert settle([lost]) == ([lost], [])
        owner = 100
        # A row with no program pid is a start still pending: not a start, and it cannot be told when it stays so.
        rows = [row("m1", pid=None)]
        assert settle([lost]) == ([], [lost]), "a pending spawn must not count as an injection"
        accepted = dict(pid=100, marker="m1", outcome="accepted")
        assert settle([accepted])[1] == [accepted]
        # It settles when the program starts within the wait.
        rows, later = [row("m1")], [[row("m1", pid=None)]]
        assert settle([lost]) == ([lost], [])
        # A row that is not live is no program.
        rows = [row("m1", state="finished")]
        assert settle([lost]) == ([], [])
        # Refused replies must not have a program behind them; accepted ones must be running or gone with their Core.
        refused = dict(pid=100, marker="m1", outcome="refused")
        rows = [row("m1")]
        for bad in (refused, dict(refused, outcome="not_sent")):
            try:
                settle([bad])
            except AssertionError:
                pass
            else:
                raise AssertionError("a refused start with a program was accepted")
        rows = []
        try:
            settle([dict(pid=100, marker="m2", outcome="accepted")])
        except AssertionError:
            pass
        else:
            raise AssertionError("an accepted start with no program was accepted")
    finally:
        globals()["Client"] = real

    # Only an error given before anything starts proves nothing started.
    def failure(kind, message):
        return dict(error=dict(message=message, data=dict(kind=kind)))

    for proves, reply in [
        (True, failure("unavailable", "the core is restarting")),
        (True, failure("unavailable", "no holder: the holder disconnected")),
        (True, failure("invalid_params", "argv")),
        (False, failure("spawn_failed", "no such file")),
        (False, failure("spawn_failed", "the holder did not answer")),
        (False, failure("spawn_failed", "the holder exited")),
        (False, failure("spawn_failed", "cannot start \"/bin/sh\": Too many open files (os error 24)")),
        (False, failure("unavailable", "cannot save terminals: disk full")),
        (False, failure("internal", "timed out")),
        (False, dict(error="what")),
        (False, dict()),
    ]:
        assert proves_nothing_started(reply) is proves, reply

    # A start that failed after the child ran is not a refusal: with its Core gone and the
    # replacement listing nothing, the round cannot be settled and fails.
    real = globals()["Client"]
    globals()["Client"] = Owner
    try:
        for message in ("the holder exited", "cannot start \"/bin/sh\": Too many open files (os error 24)"):
            reply = failure("spawn_failed", message)
            attempt = dict(pid=100, marker="m1", outcome="refused" if proves_nothing_started(reply) else None)
            owner, rows = 200, []
            assert resolve_injections(None, [attempt], wait=0.5)[3] == [attempt], message
            owner = 100  # while its own Core still owns the socket and lists nothing, nothing was taken
            assert resolve_injections(None, [attempt], wait=0.5)[3] == [], message
            owner, rows = 200, [row("m1")]  # and a replacement that lists the program settles it as started
            assert resolve_injections(None, [attempt], wait=0.5)[2] == [attempt], message
    finally:
        globals()["Client"] = real


def interloper_gains_program():
    """A program that starts in the replacement Core after it was scanned idle: refused."""
    race_deterministic(
        False,
        1,
        scan_hook=lambda n, s: n == 2
        and Client(s).call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"]),
    )


def first_core_gains_program():
    """The same for the Core that was running: its scan said idle, then a program started."""
    rec = Reconciler()
    s = Session().launch()
    s.need_method()
    real = rec.names["connection_work"]

    def connection_work(path):
        Client(s).call("terminal.run", argv=["/bin/sh", "-c", "exec sleep 60"])
        return real(path)

    rec.names["connection_work"] = connection_work
    refusal, shown, codes = rec.run(s, OLD, False)
    assert refusal and "drain before changing Core builds" in refusal, (refusal, shown)
    assert s.server.poll() is None and Client(s).call("server.status")["pid"] == s.server.pid
    assert len(Client(s).call("terminal.list")["terminals"]) == 1
    assert codes == [], "nothing was started"
    stop_all(s)


CASES = [
    ("a exec admitted first: busy, exec completes, server usable", exec_first),
    ("a2 exec child gone, reply being written, plain: busy until read", reply_delivery),
    ("a3 same, framed: busy until read", lambda: reply_delivery(framed=True)),
    ("a4 same, plain, client gone: released", lambda: reply_delivery(drain=False)),
    ("a5 same, framed, client gone: released", lambda: reply_delivery(framed=True, drain=False)),
    ("k1 framed burst then close: no hold or subscription outlives it", disconnect_with_queued_requests),
    ("k2 programs precondition: exact set required, extra start refused", programs_precondition),
    ("k3 restart first: a start is refused", restart_first_run),
    ("k5 kept terminal recovered at the same address: refused throughout", kept_terminal_recovered),
    ("k6 restart reply never read: the Core still goes, both methods, plain and framed", stop_replies_not_read),
    ("k7 start forwarded to another machine: work, and refused after the restart", forwarded_run),
    ("k8 refused or local start with an unread reply: no work", refused_start_not_read),
    ("k4 transfer's terminal ended: restart allowed, connection still open", finished_terminal_releases_transfer),
    ("b restart first: new exec refused (framed)", restart_first_framed),
    ("b2 restart first: new exec refused (plain, pipelined)", restart_first_plain),
    ("c transfer 3 of 6 bytes: busy, then all 6 bytes publish", transfer_first),
    ("d restart first: new transfer refused", restart_first_transfer),
    ("e idle: restart succeeds, program survives", idle_restart),
    ("i abandoned transfer: busy until its connection ends", abandoned_transfer),
    ("f remote rows are not work; forwarded exec is", remote_rows_and_forwarded_exec),
    ("g1 unconditional restart still cuts an exec", unconditional_exec),
    ("g2 unconditional restart still cuts a transfer", unconditional_transfer),
]
if RECONCILE and OLD and MANAGED:
    CASES += [
        ("j1 start loses once to an old client: restarted again, then B owns the socket", lambda: race_deterministic(False, 1)),
        ("j2 start loses three times: still recovers", lambda: race_deterministic(False, 3)),
        ("j3 start always loses: five tries, then the refusal", lambda: race_deterministic(False, 5)),
        ("j4 interloper holds a program: refused, left running", lambda: race_deterministic(True, 1)),
        ("j5 interloper without the method: refused, left running", lambda: race_deterministic(False, 1, OLD)),
        ("j6 client loop at 20 ms: every round ends with B", lambda: stress(False)),
        ("j7 client loop plus a program injected: refused, never restarted", lambda: stress(True)),
        ("j8 program starts in the interloper after its scan: refused", interloper_gains_program),
    ]
if OLD:
    CASES.append(("l rollback: back to the first build, its draining holder kept, new terminals start", round_trip))
if RECONCILE and OLD:
    CASES.append(("j9 program starts in the first Core after its scan: refused", first_core_gains_program))
    CASES.append(("j10 injection accounting settles lost replies by their marker", injection_accounting))
    CASES.append(("h reconcile(): old idle Core migrates once; busy, visible-work and unsupported defer", reconcile_module))

failed = ran = 0
for title, case in CASES:
    if ONLY and not title.startswith(ONLY):
        continue
    ran += 1
    started = len(SESSIONS)
    try:
        case()
        print("PASS", title, flush=True)
    except BaseException as exc:  # noqa: BLE001 - each failed case is counted and the next one runs
        failed += 1
        print("FAIL", title, "->", type(exc).__name__, str(exc)[:300], flush=True)
        if os.environ.get("TRACE"):
            traceback.print_exc()
    for s in SESSIONS[started:]:
        try:
            s.server.kill()
        except Exception:  # noqa: BLE001, S110 - the Core may be gone already
            pass
print(f"{ran - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
