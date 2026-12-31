#!/usr/bin/env python3
import contextlib
import hashlib
import json
import os
import re
import socket
import sys
from pathlib import Path

from transcript_commands import ran_commands

NAME = re.compile(r"[a-z][a-z0-9_-]{0,31}")
STEP_WORDS = re.compile(r"agent(?:\s|\\\n)+(?:start|stop)")
VALUE_OPTIONS = {
    ("claude-tools", "start"): {
        "--cwd", "--kind", "--agent", "--account", "--model", "--effort", "--permission-mode", "--brief", "--role", "--parent", "--space", "--api-key-settings", "--receipt",
    },
    ("claude-tools", "stop"): {"--wait", "--task"},
}
WATCH = "claude-tools agent watch"


def agent_name(values, args):
    args = iter(args)
    for arg in args:
        if arg == "--":
            arg = next(args, "")
        elif arg in values:
            next(args, None)
            continue
        elif arg.startswith("-"):
            continue
        return arg if NAME.fullmatch(arg) else None
    return None


def agent_step(ran):
    step = ran.args[1] if ran.args[:1] == ["agent"] and len(ran.args) > 1 else None
    values = VALUE_OPTIONS.get((ran.program, step))
    name = agent_name(values, ran.args[2:]) if values is not None else None
    return (step, name) if name else None


def started_agents(path):
    started = {}
    for at, ran in ran_commands(path, STEP_WORDS):
        if (found := agent_step(ran)) is None:
            continue
        step, name = found
        if step == "start":
            started[name] = at
        else:
            started.pop(name, None)
    return started


def watched(hook_input):
    tasks = hook_input.get("background_tasks")
    return any(
        isinstance(task, dict) and task.get("type") == "monitor" and WATCH in str(task.get("command"))
        for task in (tasks if isinstance(tasks, list) else [])
    )


def listed_agents():
    session = os.getenv("HC_SESSION", "").strip() or "default"
    if session in (".", "..") or "/" in session:
        return {}
    runtime = Path(os.getenv("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
    path = runtime / "herdr-core" / f"{session}.sock"
    if os.getenv("HC_SOCKET") not in (None, "", str(path)) or os.getenv("HC_TERMINAL_SOCKET", str(path)) != str(path):
        return {}
    with socket.socket(socket.AF_UNIX) as conn:
        conn.settimeout(5)
        conn.connect(str(path))
        conn.sendall(b'{"jsonrpc":"2.0","id":1,"method":"terminal.list","params":{}}\n')
        with conn.makefile("rb") as reader:
            rows = json.loads(reader.readline())["result"]["terminals"]
    return {
        row["name"]: (row.get("status") or {}).get("state", "?")
        for row in rows
        if row.get("name") and row["state"] == "live" and "/" not in row["address"]
        and row["address"] != os.environ.get("HC_TERMINAL_ID")
        and row.get("foreground") and row["foreground"]["pid"] != row["pid"]
    }


def first_block(session, open_agents):
    key = hashlib.sha256("\0".join(f"{name}@{at}" for name, at in sorted(open_agents.items())).encode()).hexdigest()
    root = Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".local/state")
    marker = root / "claude-hooks/core-watch-lapsed" / re.sub(r"[^A-Za-z0-9-]", "_", session) / key
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.open("x").close()
    except OSError:
        return False
    return True


def main():
    hook_input = json.load(sys.stdin)
    if hook_input.get("stop_hook_active") or hook_input.get("agent_id") or watched(hook_input):
        return
    started = started_agents(hook_input["transcript_path"])
    if not started:
        return
    listed = listed_agents()
    open_agents = {name: at for name, at in started.items() if name in listed}
    if not open_agents or not first_block(str(hook_input.get("session_id")), open_agents):
        return
    names = ", ".join(f"{name} ({listed[name]})" for name in sorted(open_agents))
    reason = (
        f"Core agents you started still run and no Monitor on claude-tools agent watch is armed "
        f"(a Monitor lasts at most 30 minutes): {names}. "
        "Arm one Monitor on claude-tools agent watch with a regex of their names before you end the turn. "
        "It prints each agent's state when it starts, so an agent that ended its turn without a DONE or NEED shows now."
    )
    print(json.dumps({"decision": "block", "reason": reason}))


if __name__ == "__main__":
    with contextlib.suppress(OSError, ValueError, TypeError, AttributeError, KeyError):
        main()
    sys.exit(0)
