#!/usr/bin/env python3
"""Stop hook: block the end of a turn while herdr agents this session started run with no watcher.

The session started an agent when a Bash call of its transcript ran `herdr agent start NAME` or
`claude-tools agent start NAME`, and stopped it when a later call ran `claude-tools agent stop NAME`. A call counts
only when its result is in the transcript and is not an error. That result holds one exit code for the whole command
line, so a start in a line that fails as a whole does not count, and a refused stop followed by `|| true` counts as
a stop. A step that follows `||` does not count, because it may not have run; inside `bash -c` the hook does not see
the `||`.

`bash_call.commands_of` splits each command line into the commands it runs, as the guard hooks do, so the words count
only as a command, also inside `$(...)` or `bash -c`. Inside quotes, a comment or a heredoc body they do not count.
Code Mode records each command a REPL script runs as such a Bash call, so the script's own text, which can hold the
same words in a fixture, is not read. Code Mode writes those calls when the script ends, so a start in a script that
still runs counts at the first end of a turn after the script ends.

A watcher is a `monitor` task in the Stop input's `background_tasks` whose command holds `claude-tools agent watch`.
When no watcher runs and `herdr agent list` still shows a started agent in a pane other than the session's own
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

from bash_call import commands_of

NAME = re.compile(r"[a-z][a-z0-9_-]{0,31}")
STEP_WORDS = re.compile(r"agent(?:\s|\\\n)+(?:start|stop)")
AFTER_OR = re.compile(r"\|\|(?:\s|\\\n)*\Z")
VALUE_OPTIONS = {
    ("herdr", "start"): {"--kind", "--pane", "--timeout"},
    ("claude-tools", "start"): {
        "--cwd", "--kind", "--agent", "--account", "--model", "--effort", "--permission-mode", "--brief",
    },
    ("claude-tools", "stop"): {"--wait"},
}
WATCH = "claude-tools agent watch"


def content_blocks(path):
    with open(path, encoding="utf-8", errors="replace") as transcript:
        for line in transcript:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            message = entry.get("message") if isinstance(entry, dict) else None
            content = message.get("content") if isinstance(message, dict) else None
            for block in content if isinstance(content, list) else []:
                if isinstance(block, dict):
                    yield entry, block


def ran_commands(path):
    commands, succeeded = [], set()
    for entry, block in content_blocks(path):
        if entry.get("type") == "assistant" and block.get("type") == "tool_use" and block.get("name") == "Bash":
            tool_input = block.get("input")
            command = tool_input.get("command") if isinstance(tool_input, dict) else None
            if isinstance(command, str) and STEP_WORDS.search(command):
                commands.append((block.get("id"), str(entry.get("timestamp")), command))
        elif block.get("type") == "tool_result" and block.get("is_error") is not True:
            succeeded.add(block.get("tool_use_id"))
    return [(at, command) for use_id, at, command in commands if use_id in succeeded]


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


def steps(command):
    for ran in commands_of(command):
        step = ran.args[1] if ran.args[:1] == ["agent"] and len(ran.args) > 1 else None
        values = VALUE_OPTIONS.get((ran.program, step))
        if values is None or AFTER_OR.search(command, 0, ran.span[0]):
            continue
        if name := agent_name(values, ran.args[2:]):
            yield step, name


def started_agents(path):
    started = {}
    for at, command in ran_commands(path):
        for step, name in steps(command):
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
