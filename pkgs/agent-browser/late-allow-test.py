"""Checks that a command waits for a late Allow click on one DevTools connection.

usage: late-allow-test.py [--delay SECONDS] [--stopped COUNT] [--queued] COMMAND...

A stand-in DevTools server holds each WebSocket handshake, as Brave does until
someone clicks Allow. {ws} in COMMAND becomes the server's address, and a HOME
with Brave Origin's DevToolsActivePort file and a systemctl that always succeeds
let COMMAND be a `box-browser --brave` call too. DELAY is 45, above the 5 seconds
of an unpatched daemon and the 40 seconds that an unpatched client waits for it
with the DEFAULT_TIMEOUT below. Only `wait` and `box-browser` prove the client,
because it asks again by itself for a command that only reads, such as `get url`.
Two cases run side by side:

1. The server answers after DELAY seconds. COMMAND must succeed on one
   connection, and print the page's address when it asks for the url.
2. The server never answers. COMMAND must fail when the DELAY seconds of
   AGENT_BROWSER_CONNECT_TIMEOUT are over, after one connection.

With --stopped, COUNT callers are stopped 2 seconds after their start before the
one that counts, as a tool's time limit does. With --queued, one more caller starts
first and keeps running, so the one that counts waits behind it. Neither may add a
connection.
"""

import argparse
import base64
import hashlib
import json
import os
import signal
import socketserver
import subprocess
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

URL = "http://late-allow.test/"
PAGE = "0123456789ABCDEF0123456789ABCDEF"
TARGET = {
    "targetId": PAGE,
    "type": "page",
    "title": "late",
    "url": URL,
    "attached": False,
    "canAccessOpener": False,
    "browserContextId": "context",
}


def reply(message: dict) -> dict:
    match message["method"]:
        case "Browser.getVersion":
            return {
                "protocolVersion": "1.3",
                "product": "Chrome/150.0.0.0",
                "revision": "",
                "userAgent": "",
                "jsVersion": "",
            }
        case "Target.getTargets":
            return {"targetInfos": [TARGET]}
        case "Target.createTarget":
            return {"targetId": PAGE}
        case "Target.getTargetInfo":
            return {"targetInfo": TARGET}
        case "Target.attachToTarget":
            return {"sessionId": "session"}
        case "Page.getFrameTree":
            return {"frameTree": {"frame": {"id": PAGE, "url": URL}}}
        case "Runtime.evaluate":
            # `wait --fn` reads {matched, value}; every other expression here asks for the address.
            if "matched:" in message["params"]["expression"]:
                return {"result": {"type": "object", "value": {"matched": True, "value": True}}}
            return {"result": {"type": "string", "value": URL}}
    return {}


class Devtools(socketserver.ThreadingTCPServer):
    daemon_threads = True
    delay: float | None = None
    connections = 0


class Connection(socketserver.StreamRequestHandler):
    server: Devtools

    def handle(self) -> None:
        headers = {}
        self.rfile.readline()
        while line := self.rfile.readline().strip():
            name, _, value = line.decode().partition(":")
            headers[name.lower()] = value.strip()
        self.server.connections += 1
        if self.server.delay is None:
            self.rfile.read()
            return
        time.sleep(self.server.delay)
        accept = hashlib.sha1((headers["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode())
        self.wfile.write(
            b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            b"Sec-WebSocket-Accept: " + base64.b64encode(accept.digest()) + b"\r\n\r\n"
        )
        while (text := self.read_frame()) is not None:
            message = json.loads(text)
            answer = {"id": message["id"], "result": reply(message)}
            if message["method"] == "session.status":
                answer = {"id": message["id"], "error": {"code": -32601, "message": "'session.status' wasn't found"}}
            if "sessionId" in message:
                answer["sessionId"] = message["sessionId"]
            self.write_text(json.dumps(answer).encode())

    def read_frame(self) -> bytes | None:
        """Returns the next text frame, or None when the client closes; skips agent-browser's pings."""
        while len(head := self.rfile.read(2)) == 2 and head[0] & 15 != 8:
            size = head[1] & 127
            if size > 125:
                size = int.from_bytes(self.rfile.read(2 if size == 126 else 8))
            mask = self.rfile.read(4)
            payload = bytes(byte ^ mask[i % 4] for i, byte in enumerate(self.rfile.read(size)))
            if head[0] & 15 == 1:
                return payload
        return None

    def write_text(self, text: bytes) -> None:
        size = bytes([len(text)]) if len(text) < 126 else b"\x7e" + len(text).to_bytes(2)
        self.wfile.write(b"\x81" + size + text)


def run(
    command: list[str], stopped: int, queued: bool, delay: float | None, limit: float
) -> tuple[subprocess.CompletedProcess, float, int]:
    with (
        tempfile.TemporaryDirectory(prefix="late-allow-") as folder,
        Devtools(("127.0.0.1", 0), Connection) as server,
    ):
        server.delay = delay
        threading.Thread(target=server.serve_forever, daemon=True).start()
        port = server.server_address[1]
        root = Path(folder)
        profile = root / ".config/BraveSoftware/Brave-Origin"
        profile.mkdir(parents=True)
        (profile / "DevToolsActivePort").write_text(f"{port}\n/devtools/browser/late")
        systemctl = root / "bin/systemctl"
        systemctl.parent.mkdir()
        systemctl.write_text("#!/bin/sh\n")
        systemctl.chmod(0o755)
        env = {name: value for name, value in os.environ.items() if not name.startswith("AGENT_BROWSER_")}
        env |= {
            "HOME": folder,
            "XDG_RUNTIME_DIR": folder,
            "PATH": f"{systemctl.parent}:{env['PATH']}",
            "AGENT_BROWSER_SESSION": "late",
            "AGENT_BROWSER_CONNECT_TIMEOUT": str(int(limit * 1000)),
            "AGENT_BROWSER_DEFAULT_TIMEOUT": "5000",
            "AGENT_BROWSER_IDLE_TIMEOUT_MS": "5000",
        }
        address = f"ws://127.0.0.1:{port}/devtools/browser/late"
        command = [word.replace("{ws}", address) for word in command]
        started = time.monotonic()
        callers = []
        for number in range(stopped + queued):
            caller = subprocess.Popen(
                command, env=env, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )
            callers.append(caller)
            time.sleep(2)
            if number < stopped:
                os.killpg(caller.pid, signal.SIGKILL)
        result = subprocess.run(
            command,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=limit + 60,
            check=False,
        )
        seconds = time.monotonic() - started
        for caller in callers:
            caller.wait(timeout=60)
        time.sleep(2)  # A request the daemon still held would open its connection now.
        connections = server.connections
        for session in ("late", "brave_late"):
            subprocess.run(
                ["agent-browser", "--session", session, "close"], env=env, capture_output=True, timeout=60, check=False
            )
        server.shutdown()
        return result, seconds, connections


def main() -> None:
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--delay", type=float, default=45)
    parser.add_argument("--stopped", type=int, default=0)
    parser.add_argument("--queued", action="store_true")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    with ThreadPoolExecutor() as pool:
        late_run = pool.submit(
            run, options.command, options.stopped, options.queued, options.delay, options.delay + 20
        )
        never_run = pool.submit(run, options.command, options.stopped, options.queued, None, options.delay)
    late, late_seconds, late_connections = late_run.result()
    print(f"late click: exit {late.returncode} after {late_seconds:.1f} s, {late_connections} connection(s)")
    print(late.stdout)
    never, never_seconds, never_connections = never_run.result()
    print(f"no click: exit {never.returncode} after {never_seconds:.1f} s, {never_connections} connection(s)")
    print(never.stdout)
    assert late.returncode == 0, "the late click must succeed"
    assert "url" not in options.command or URL in late.stdout, "the command must reach the page"
    assert late_seconds >= options.delay
    assert late_connections == 1, "a second connection shows a second dialog"
    assert never.returncode != 0, "no click must fail"
    assert options.delay <= never_seconds < options.delay + 15, "no click must fail when the wait is over"
    assert never_connections == 1, "a second connection shows a second dialog"


if __name__ == "__main__":
    main()
