#!/usr/bin/env python3
"""SubagentStop hook: send a code-reviewer back once when its review ran no Codex pass.

The reviewer's definition runs `codex-ask ... review|advise|plain` for every review, a slice review included. The hook
reads `agent_transcript_path` and prints `{"decision": "block"}` with the step to run unless such a command ran, with
only the options `codex-ask` accepts (`--model M`, `--effort L`, `--search`) and the mode and three words after
them; `transcript_commands.py` says which commands count as run and what that reading misses.

It lets the reviewer stop when `stop_hook_active` is true, so it pushes once; when the report, taken from
`last_assistant_message` and from a SubagentHandback call, has TOO LARGE in its first five lines or names an empty
comparison or a failed `review-slices`, the ends of step 1 that review nothing; for any other agent type; and when the
transcript cannot be read.
"""

import json
import re
import sys

from transcript_commands import content_blocks, ran_commands

MENTION = re.compile(r"codex-ask")
VALUE_OPTIONS = ("--model", "--effort")
FLAGS = ("--search",)
WORDS_AFTER_OPTIONS = 4
MODES = {"review", "advise", "plain"}
ENDED_AT_STEP_1 = re.compile(r"slices 0|empty comparison|review-slices (?:exited|failed|is missing)", re.IGNORECASE)
VERDICT_LINES = 5
REASON = (
    "No Codex pass ran in this review. Step 2 of your definition runs "
    "`codex-ask --model gpt-6.2-astra --effort medium review <checkout> <tmp>/brief.md <tmp>/codex` "
    "for every review, a slice review included, whatever the prompt says (Rule sources). "
    "Run step 2 now, then step 9, and rewrite the report's Codex line before you stop. "
    "When step 1 ended the review, at an empty comparison or a review-slices error, say that in the report's first line and stop."
)


def mode(args):
    while args and args[0] in VALUE_OPTIONS + FLAGS:
        args = args[1:] if args[0] in FLAGS else args[2:]
    return args[0] if len(args) == WORDS_AFTER_OPTIONS else None


def codex_pass_ran(path: str) -> bool:
    return any(ran.program == "codex-ask" and mode(ran.args) in MODES for _, ran in ran_commands(path, MENTION))


def handback(path: str) -> str:
    message = ""
    for entry, block in content_blocks(path):
        tool_input = block.get("input")
        if (
            entry.get("type") == "assistant"
            and block.get("type") == "tool_use"
            and block.get("name") == "SubagentHandback"
            and isinstance(tool_input, dict)
            and isinstance(tool_input.get("message"), str)
        ):
            message = tool_input["message"]
    return message


def reviewed_nothing(report: object) -> bool:
    if not isinstance(report, str):
        return False
    return "TOO LARGE" in "\n".join(report.strip().splitlines()[:VERDICT_LINES]) or bool(ENDED_AT_STEP_1.search(report))


def main() -> int:
    event = json.load(sys.stdin)
    if event.get("agent_type") != "code-reviewer" or event.get("stop_hook_active"):
        return 0
    try:
        path = event["agent_transcript_path"]
        ran, handed_back = codex_pass_ran(path), handback(path)
    except (KeyError, OSError, TypeError):
        return 0
    if ran or reviewed_nothing(handed_back) or reviewed_nothing(event.get("last_assistant_message")):
        return 0
    print(json.dumps({"decision": "block", "reason": REASON}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
