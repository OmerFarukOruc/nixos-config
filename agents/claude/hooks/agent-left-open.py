#!/usr/bin/env python3
"""Stop hook: name each subagent that ended its turn while background work of its own still runs.

Claude Code sends the session the notice `Agent "<description>" is waiting on its own background work` for such a
subagent. The hook prints `hookSpecificOutput.additionalContext` that names the subagent, once per notice, when no
`TaskStop` or `SendMessage` to it followed the notice and `background_tasks` in the hook input still lists a task that
the subagent's own transcript shows it started: a `shell` task whose id a tool result of the subagent records as
`toolUseResult.backgroundTaskId`, or a Code Mode `code` task whose description is the label Claude Code makes from
the `description` of one of the subagent's `REPL` calls, because Claude Code 2.1.332 records no id of a `code` task
in any transcript. Every subagent that gave a `REPL` call the same description is named while one such task runs.
It prints nothing inside a subagent, while `stop_hook_active` is true, when the input has no `background_tasks`, and
on any error.
"""

import contextlib
import json
import os
import re
import sys
import unicodedata
from pathlib import Path

NOTICE = re.compile(
    r"<task-notification>\s*<task-id>(?P<id>[^<]+)</task-id>.*?<summary>(?P<summary>[^<]*)</summary>",
    re.DOTALL,
)
WAITING = re.compile(r'^Agent "(?P<label>.*)" is waiting on its own background work$')
MARKERS = ("<task-notification>", '"TaskStop"', '"SendMessage"')
OWN_WORK_MARKERS = ('"backgroundTaskId"', '"REPL"')
UNNAMED_SCRIPT = "started by Claude"
LABEL_CHARS = 200
HIDDEN_CATEGORIES = {"Cc", "Cf", "Cs", "Mn", "Me", "Zl", "Zp"}


def records(path):
    with open(path, encoding="utf-8", errors="replace") as transcript:
        for number, line in enumerate(transcript, 1):
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):
                yield number, line, entry


def arrived_notice(entry):
    if entry.get("type") != "queue-operation" or entry.get("operation") != "enqueue":
        return None
    content = entry.get("content")
    return NOTICE.match(content) if isinstance(content, str) else None


def tool_calls(entry):
    if entry.get("type") != "assistant":
        return []
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if not isinstance(content, list):
        return []
    return [
        block
        for block in content
        if isinstance(block, dict) and block.get("type") == "tool_use"
    ]


def settled_ids(entry):
    ids = []
    for call in tool_calls(entry):
        raw_input = call.get("input")
        tool_input = raw_input if isinstance(raw_input, dict) else {}
        if call.get("name") == "TaskStop":
            ids.append(tool_input.get("task_id") or tool_input.get("shell_id"))
        elif call.get("name") == "SendMessage":
            ids.append(str(tool_input.get("to", "")).split(" [")[0])
    return [agent_id for agent_id in ids if isinstance(agent_id, str) and agent_id]


def script_label(description):
    text = (
        description.replace("\r\n", " ").replace("\n", " ")
        if isinstance(description, str)
        else ""
    )
    if not text.strip() or any(
        unicodedata.category(char) in HIDDEN_CATEGORIES for char in text
    ):
        return UNNAMED_SCRIPT
    return text.strip()


def same_script(called, listed):
    shown = listed.removesuffix("…").rstrip()
    return called == listed or (len(called) > LABEL_CHARS and called.startswith(shown))


def waiting_agents(transcript_path):
    waiting = {}
    for number, line, entry in records(transcript_path):
        if not any(marker in line for marker in MARKERS):
            continue
        notice = arrived_notice(entry)
        if notice:
            state = WAITING.match(notice["summary"].strip())
            if state:
                waiting[notice["id"]] = (state["label"], number)
            else:
                waiting.pop(notice["id"], None)
        for agent_id in settled_ids(entry):
            waiting.pop(agent_id, None)
    return waiting


def started_work(entry):
    result = entry.get("toolUseResult") if entry.get("type") == "user" else None
    task_id = result.get("backgroundTaskId") if isinstance(result, dict) else None
    keys = {("shell", task_id)} if isinstance(task_id, str) else set()
    for call in tool_calls(entry):
        raw_input = call.get("input")
        if call.get("name") == "REPL" and isinstance(raw_input, dict):
            keys.add(("code", script_label(raw_input.get("description"))))
    return keys


def own_work(transcript_path, agent_id):
    agent_transcript = (
        Path(transcript_path).with_suffix("") / "subagents" / f"agent-{agent_id}.jsonl"
    )
    keys = set()
    try:
        for _, line, entry in records(agent_transcript):
            if any(marker in line for marker in OWN_WORK_MARKERS):
                keys |= started_work(entry)
    except OSError:
        return set()
    return keys


def running_work(hook_input):
    tasks = hook_input.get("background_tasks")
    if not isinstance(tasks, list):
        return set()
    keys = set()
    for task in tasks:
        if not isinstance(task, dict):
            continue
        if task.get("type") == "shell":
            keys.add(("shell", str(task.get("id"))))
        elif task.get("type") == "code" and isinstance(task.get("description"), str):
            keys.add(("code", task["description"]))
    return keys


def shares_work(own, running):
    return any(
        own_kind == run_kind
        and (
            same_script(own_key, run_key) if own_kind == "code" else own_key == run_key
        )
        for own_kind, own_key in own
        for run_kind, run_key in running
    )


def left_open(hook_input):
    if hook_input.get("stop_hook_active") or hook_input.get("agent_id"):
        return {}
    running = running_work(hook_input)
    if not running:
        return {}
    transcript_path = str(hook_input.get("transcript_path") or "")
    return {
        agent_id: notice
        for agent_id, notice in waiting_agents(transcript_path).items()
        if shares_work(own_work(transcript_path, agent_id), running)
    }


def first_naming(hook_input, agent_id, notice_line):
    root = Path(
        os.environ.get("XDG_RUNTIME_DIR")
        or os.environ.get("XDG_STATE_HOME")
        or Path.home() / ".local/state"
    )
    session = re.sub(
        r"[^A-Za-z0-9-]", "_", str(hook_input.get("session_id") or "unknown")
    )
    marker = (
        root / "claude-hooks/agent-left-open" / session / f"{agent_id}-{notice_line}"
    )
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.open("x").close()
    except OSError:
        return False
    return True


def feedback(agents):
    lines = [f'- {agent_id} "{label}"' for agent_id, label in agents.items()]
    return (
        "These subagents ended their turn while a command or REPL script of theirs still ran in the background. "
        "Each one stays alive, with its context and any worktree it made, until that work ends:\n"
        + "\n".join(lines)
        + "\nFor each one whose report you have accepted, or whose result you no longer need, "
        "call TaskStop with its id as task_id now. "
        "Leave one whose report is still missing; it resumes when its work ends and notifies you again. "
        "This reminder comes once for each such notice."
    )


def main():
    hook_input = json.load(sys.stdin)
    if not isinstance(hook_input, dict):
        return
    agents = {
        agent_id: label
        for agent_id, (label, notice_line) in left_open(hook_input).items()
        if re.fullmatch(r"[A-Za-z0-9_-]+", agent_id)
        and first_naming(hook_input, agent_id, notice_line)
    }
    if agents:
        json.dump(
            {
                "hookSpecificOutput": {
                    "hookEventName": "Stop",
                    "additionalContext": feedback(agents),
                }
            },
            sys.stdout,
        )


if __name__ == "__main__":
    with contextlib.suppress(OSError, ValueError, TypeError, AttributeError, KeyError):
        main()
    sys.exit(0)
