from __future__ import annotations

import json
import os
import re
import time
from dataclasses import dataclass, replace
from datetime import UTC, datetime
from pathlib import Path

from claude_tools.core import Core, Stream, session_of, status
from claude_tools.errors import Failed

TICK_S = 5
LOAD_PER_CORE = 2
SWAP_MAX = 80
INODES_MAX = 70
METERS = {"load": "load1", "swap": "swap used %", "inodes": "/tmp inodes used %"}
STALL_S = 600
TURN_ENDS = ("task_complete", "turn_aborted")
LAST_ENTRY_BYTES = 1 << 20


@dataclass(frozen=True)
class Seen:
    pane: str
    status: str
    completion: int | None
    session: str | None
    kind: str


def say(msg: str) -> None:
    print(f"{datetime.now(UTC).strftime('%H:%M:%S')} {msg}", flush=True)


def snapshot(rows: list[dict], names: re.Pattern) -> dict[str, Seen]:
    return {r["name"]: Seen(r["address"], status(r), r["turn"], session_of(r),
                            r["labels"].get("claude-tools.kind", ""))
            for r in rows if "/" not in r["address"] and r["state"] == "live"
            and r.get("name") and names.fullmatch(r["name"])}


def entered(name: str, was: str, status: str) -> list[str]:
    if status == was:
        return []
    if status == "blocked":
        return [f"{name} BLOCKED at a question or approval; `hc read {name}` shows it"]
    if status == "unknown":
        return [f"{name} ALERT state unknown; check its pane"]
    return []


def changes(prev: dict[str, Seen] | None, now: dict[str, Seen]) -> list[str]:
    if prev is None:
        return [f"{name} is {seen.status}" for name, seen in sorted(now.items())]
    lines = []
    for name, seen in sorted(now.items()):
        was = prev.get(name)
        if was is None:
            lines.append(f"{name} appeared, {seen.status}")
            continue
        if was.pane != seen.pane or (was.session and seen.session and was.session != seen.session):
            lines.append(f"{name} is a new agent with another session, {seen.status}")
            continue
        if was.completion is not None and seen.completion and seen.completion != was.completion:
            lines.append(f"{name} finished a turn, now {seen.status}")
        lines += entered(name, was.status, seen.status)
    lines += [f"{name} ALERT left the agent list (was {prev[name].status})" for name in sorted(prev.keys() - now)]
    return lines


def last_record_type(rollout: Path) -> str | None:
    with rollout.open("rb") as f:
        start = max(0, os.fstat(f.fileno()).st_size - LAST_ENTRY_BYTES)
        f.seek(start)
        *whole, _unfinished = f.read().split(b"\n")
    records = [line for line in whole[1 if start else 0:] if line.strip()]
    try:
        record = json.loads(records[-1]) if records else None
    except ValueError:
        return None
    payload = record.get("payload") if isinstance(record, dict) else None
    kind = payload.get("type") if isinstance(payload, dict) else None
    return kind if isinstance(kind, str) else None


def codex_quiet(codex_dir: Path, session: str, now: float) -> bool:
    try:
        rollouts = [(path.stat().st_mtime, path) for path in codex_dir.glob(f"sessions/*/*/*/rollout-*-{session}.jsonl")]
        if not rollouts or now - max(rollouts)[0] < STALL_S:
            return False
        kind = last_record_type(max(rollouts)[1])
    except OSError:
        return False
    return kind is not None and kind not in TURN_ENDS


def swap_percent(meminfo: str) -> float | None:
    kb = {k: int(v) for k, v in re.findall(r"^(SwapTotal|SwapFree):\s+(\d+) kB$", meminfo, re.MULTILINE)}
    return 100 * (kb["SwapTotal"] - kb["SwapFree"]) / kb["SwapTotal"] if kb.get("SwapTotal") else None


def meters() -> dict[str, tuple[float, float] | None]:
    swap = swap_percent(Path("/proc/meminfo").read_text())
    fs = os.statvfs("/tmp")
    inodes = 100 * (fs.f_files - fs.f_ffree) / fs.f_files if fs.f_files else None
    return {
        "load": (os.getloadavg()[0], LOAD_PER_CORE * (os.cpu_count() or 1)),
        "swap": None if swap is None else (swap, SWAP_MAX),
        "inodes": None if inodes is None else (inodes, INODES_MAX),
    }


def edges(state: dict[str, bool], now: dict[str, tuple[float, float] | None]) -> list[str]:
    lines = []
    for key, reading in now.items():
        if reading is None:
            continue
        value, limit = reading
        over = value > limit
        if over != state.get(key, False):
            lines.append(f"ALERT host {METERS[key]} {value:.1f}, limit {limit:g}" if over
                         else f"host {METERS[key]} recovered ({value:.1f}, limit {limit:g})")
        state[key] = over
    return lines


class Watcher:
    def __init__(self, core: Core, names: re.Pattern, host: bool, codex_dir: Path):
        self.core = core
        self.codex_dir = codex_dir
        self.names = names
        self.host = host
        self.known: dict[str, Seen] | None = None
        self.stream: Stream | None = None
        self.rows: dict[str, dict] = {}
        self.seq = 0
        self.over: dict[str, bool] = {}
        self.failing: str | None = None
        self.stalled: dict[str, str] = {}

    def refresh(self) -> None:
        now = snapshot(list(self.rows.values()), self.names)
        for line in changes(self.known, now):
            say(line)
        for name, old in (self.known or {}).items():
            current = now.get(name)
            if current and current.pane == old.pane and not current.session:
                now[name] = replace(current, session=old.session)
        self.known = now

    def seed(self, data: dict) -> None:
        self.rows = {r["address"]: r for r in data["terminals"]}
        self.seq = data["seq"]
        self.refresh()

    def drop_stream(self) -> None:
        if self.stream:
            self.stream.close()
        self.stream = None

    def apply(self, msg: dict) -> None:
        if not msg or msg["method"] == "heartbeat":
            return
        if msg["method"] == "missed":
            self.drop_stream()
            return
        event = msg["params"]
        if event["seq"] <= self.seq:
            return
        self.seq = event["seq"]
        if event["type"] == "doc":
            return
        address, kind, data = event["terminal"], event["type"], event["data"]
        if "/" in address:
            return
        if kind in ("created", "restarted"):
            self.rows[address] = data
        elif kind in ("finished", "removed", "lost"):
            self.rows.pop(address, None)
        elif address in self.rows:
            row = self.rows[address]
            if kind == "turn":
                row["turn"] = data["turn"]
                row["status"] = {"state": data["state"]}
            elif kind == "foreground":
                row["foreground"] = data
            elif kind in ("status", "labels"):
                row.update(data)
        self.refresh()

    def step(self) -> None:
        try:
            if self.stream is None:
                self.stream = Stream(self.core.socket)
                self.seed(self.stream.snapshot)
            self.apply(self.stream.receive(TICK_S))
        except (Failed, OSError, KeyError, TypeError, ValueError) as e:
            self.drop_stream()
            self.lost(e)
        else:
            if self.failing:
                say("watcher follows core again")
            self.failing = None
        for line in self.stalls(time.time()):
            say(line)
        if self.host:
            for line in edges(self.over, meters()):
                say(line)

    def stalls(self, now: float) -> list[str]:
        quiet = {name: seen.session for name, seen in (self.known or {}).items()
                 if seen.kind == "codex" and seen.status == "working" and seen.session
                 and codex_quiet(self.codex_dir, seen.session, now)}
        new = sorted(name for name, session in quiet.items() if self.stalled.get(name) != session)
        self.stalled = quiet
        return [f"{name} ALERT codex wrote nothing to its rollout for {STALL_S // 60} min while working; read its pane"
                for name in new]

    def lost(self, e: Exception) -> None:
        msg = f"{type(e).__name__}: {e}"
        if msg != self.failing:
            say(f"ALERT watcher cannot follow core ({msg}); retrying every {TICK_S} s")
        self.failing = msg
        time.sleep(TICK_S)


def watch(core: Core, pattern: str, host: bool, codex_dir: Path) -> None:
    watcher = Watcher(core, re.compile(pattern), host, codex_dir)
    say(f"watching core agents named {pattern!r}")
    while True:
        watcher.step()
