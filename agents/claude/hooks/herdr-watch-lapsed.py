#!/usr/bin/env python3
"""Stop hook: block the end of a turn while herdr agents this session started run with no watcher.

The session started an agent when a Bash command or a REPL script of its transcript holds `herdr agent start NAME`
or `claude-tools agent start NAME`, and stopped it when a later one holds `claude-tools agent stop NAME`. A watcher
is a `monitor` task in the Stop input's `background_tasks` whose command holds `claude-tools agent watch`. When no
watcher runs and `herdr agent list` still shows a started agent in a pane other than the session's own
(`HERDR_PANE_ID`, when set), the hook blocks once per set of names and start times. It prints nothing inside a
subagent, while stop_hook_active is true, and on any error.
"""

import contextlib
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

MENTION = re.compile(r"agent +(?:start|stop)")
STEP = re.compile(
    r"""(herdr|claude-tools)\s+agent\s+(start|stop)\s+(?:--force\s+|--wait\s+\d+\s+)*["']?([a-z][a-z0-9_-]{0,31})(?![a-z0-9_-])"""
)
SHELL_TEXT = {"Bash": "command", "REPL": "code"}
WATCH = "claude-tools agent watch"


def shell_texts(path):
    with open(path, encoding="utf-8", errors="replace") as transcript:
        for line in transcript:
            if not MENTION.search(line):
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            message = entry.get("message") if isinstance(entry, dict) and entry.get("type") == "assistant" else None
            content = message.get("content") if isinstance(message, dict) else None
            for block in content if isinstance(content, list) else []:
                tool_input = block.get("input") if isinstance(block, dict) and block.get("type") == "tool_use" else None
                text = tool_input.get(SHELL_TEXT.get(block.get("name"), "")) if isinstance(tool_input, dict) else None
                if isinstance(text, str):
                    yield str(entry.get("timestamp")), text


def started_agents(path):
    started = {}
    for at, text in shell_texts(path):
        for tool, step, name in STEP.findall(text):
            if step == "start":
                started[name] = at
            elif tool == "claude-tools":
                started.pop(name, None)
    return started


def watched(hook_input):
    tasks = hook_input.get("background_tasks")
    return any(
        isinstance(task, dict) and task.get("type") == "monitor" and WATCH in str(task.get("command"))
        for task in (tasks if isinstance(tasks, list) else [])
    )


def listed_agents():
    raw = subprocess.run(["herdr", "agent", "list"], capture_output=True, text=True, timeout=5, check=True).stdout
    agents = json.loads(raw).get("result", {}).get("agents", [])
    own_pane = os.environ.get("HERDR_PANE_ID")
    return {
        a["name"]: a.get("agent_status", "?")
        for a in agents
        if isinstance(a, dict) and a.get("name") and (own_pane is None or a.get("pane_id") != own_pane)
    }


def first_block(session, open_agents):
    key = hashlib.sha256("\0".join(f"{name}@{at}" for name, at in sorted(open_agents.items())).encode()).hexdigest()
    root = Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".local/state")
    marker = root / "claude-hooks/herdr-watch-lapsed" / re.sub(r"[^A-Za-z0-9-]", "_", session) / key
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
        f"herdr agents you started still run and no Monitor on claude-tools agent watch is armed "
        f"(a Monitor lasts at most 30 minutes): {names}. "
        "Arm one Monitor on claude-tools agent watch with a regex of their names before you end the turn. "
        "It prints each agent's state when it starts, so an agent that ended its turn without a DONE or NEED shows now."
    )
    print(json.dumps({"decision": "block", "reason": reason}))


if __name__ == "__main__":
    with contextlib.suppress(OSError, ValueError, TypeError, AttributeError, KeyError, subprocess.SubprocessError):
        main()
    sys.exit(0)
