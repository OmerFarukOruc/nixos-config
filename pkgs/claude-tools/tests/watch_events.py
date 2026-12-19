import json
import re
import socket
import threading
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

from claude_tools.watch import Watcher

AGENT = {"address": "t7", "name": "demo", "state": "live", "turn": 1, "labels": {}, "status": {"state": "idle"}}


class FakeCore:
    def __init__(self, folder: Path, events: list[dict], hang_up: bool):
        self.socket = folder / "core.sock"
        self.events = events
        self.hang_up = hang_up
        self.subscriptions = 0
        self.open: list[socket.socket] = []
        self.stopped = threading.Event()
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(str(self.socket))
        self.listener.listen()
        self.listener.settimeout(0.1)
        self.thread = threading.Thread(target=self.serve)
        self.thread.start()

    def serve(self) -> None:
        while not self.stopped.is_set():
            try:
                conn, _ = self.listener.accept()
            except TimeoutError:
                continue
            self.open.append(conn)
            conn.settimeout(5)
            json.loads(conn.makefile().readline())
            self.subscriptions += 1
            lines = [{"jsonrpc": "2.0", "id": 1, "result": {"seq": 42, "terminals": [AGENT]}}]
            if self.subscriptions == 1:
                lines += [{"jsonrpc": "2.0", "method": "event", "params": event} for event in self.events]
            conn.sendall(b"".join(json.dumps(line).encode() + b"\n" for line in lines))
            if self.hang_up:
                conn.close()

    def stop(self) -> None:
        self.stopped.set()
        self.thread.join()
        self.listener.close()
        for conn in self.open:
            conn.close()


class WatcherEventTests(unittest.TestCase):
    def follow(self, events: list[dict], steps: int, hang_up: bool = False) -> tuple[list[str], int]:
        folder = Path(self.enterContext(TemporaryDirectory()))
        core = FakeCore(folder, events, hang_up)
        self.addCleanup(core.stop)
        say = self.enterContext(patch("claude_tools.watch.say"))
        self.enterContext(patch("claude_tools.watch.time.sleep"))
        watcher = Watcher(SimpleNamespace(socket=core.socket), re.compile("demo"), False, folder)
        self.addCleanup(watcher.drop_stream)
        for _ in range(steps):
            watcher.step()
        return [call.args[0] for call in say.call_args_list], core.subscriptions

    def test_document_changes_pass_without_an_alert_and_the_next_turn_shows(self):
        said, subscriptions = self.follow([
            {"seq": 43, "type": "doc", "data": {"name": "herdr-app", "version": 2}},
            {"seq": 44, "type": "doc", "machine": "rohan", "data": {"name": "herdr-app", "version": 7}},
            {"seq": 45, "type": "turn", "terminal": "t7", "data": {"turn": 2, "state": "idle"}},
        ], steps=3)
        self.assertEqual(said, ["demo is idle", "demo finished a turn, now idle"])
        self.assertEqual(subscriptions, 1)

    def test_a_closed_stream_alerts(self):
        said, _ = self.follow([], steps=1, hang_up=True)
        self.assertEqual(said, ["demo is idle",
                                "ALERT watcher cannot follow core (CoreError: Core event stream ended); retrying every 5 s"])

    def test_a_terminal_event_without_its_terminal_alerts(self):
        said, _ = self.follow([{"seq": 43, "type": "turn", "data": {"turn": 2, "state": "idle"}}], steps=1)
        self.assertEqual(said, ["demo is idle", "ALERT watcher cannot follow core (KeyError: 'terminal'); retrying every 5 s"])


if __name__ == "__main__":
    unittest.main()
