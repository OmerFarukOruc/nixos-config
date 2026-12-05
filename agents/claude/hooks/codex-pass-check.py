#!/usr/bin/env python3
"""SubagentStop hook: send a code-reviewer back once when its review ran no Codex pass.

The reviewer's definition runs `codex-ask ... review|advise|plain` for every review, a slice review included. The hook
reads `agent_transcript_path` and prints `{"decision": "block"}` with the step to run when no Bash command and no REPL
script of the transcript holds such a command. It lets the reviewer stop when `stop_hook_active` is true, so it pushes
once; when the report, taken from `last_assistant_message` and from a SubagentHandback call, has TOO LARGE in its first
five lines or names an empty comparison or a failed `review-slices`, the ends of step 1 that review nothing; for any
other agent type; and when the transcript cannot be read.
"""

import json
import re
import sys

CALL = re.compile(r"codex-ask(?:\s+--model\s+\S+|\s+--effort\s+\S+|\s+--search)*\s+(?:review|advise|plain)\s")
ENDED_AT_STEP_1 = re.compile(r"slices 0|empty comparison|review-slices (?:exited|failed|is missing)", re.IGNORECASE)
SHELL_TEXT = {"Bash": "command", "REPL": "code"}
VERDICT_LINES = 5
REASON = (
    "No Codex pass ran in this review. Step 2 of your definition runs "
    "`codex-ask --model gpt-6.2-astra --effort medium review <checkout> <tmp>/brief.md <tmp>/codex` "
    "for every review, a slice review included, whatever the prompt says (Rule sources). "
    "Run step 2 now, then step 9, and rewrite the report's Codex line before you stop. "
    "When step 1 ended the review, at an empty comparison or a review-slices error, say that in the report's first line and stop."
)


def tool_calls(path: str):
    with open(path, encoding="utf-8") as transcript:
        for line in transcript:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            message = entry.get("message") if isinstance(entry, dict) else None
            content = message.get("content") if isinstance(message, dict) else None
            if entry.get("type") == "assistant" and isinstance(content, list):
                yield from (block for block in content if isinstance(block, dict) and block.get("type") == "tool_use")


def review(path: str) -> tuple[bool, str]:
    ran, handed_back = False, ""
    for call in tool_calls(path):
        tool_input = call.get("input") if isinstance(call.get("input"), dict) else {}
        text = tool_input.get(SHELL_TEXT.get(call.get("name"), ""))
        ran = ran or (isinstance(text, str) and bool(CALL.search(text + "\n")))
        if call.get("name") == "SubagentHandback" and isinstance(tool_input.get("message"), str):
            handed_back = tool_input["message"]
    return ran, handed_back


def reviewed_nothing(report: object) -> bool:
    if not isinstance(report, str):
        return False
    return "TOO LARGE" in "\n".join(report.strip().splitlines()[:VERDICT_LINES]) or bool(ENDED_AT_STEP_1.search(report))


def main() -> int:
    event = json.load(sys.stdin)
    if event.get("agent_type") != "code-reviewer" or event.get("stop_hook_active"):
        return 0
    try:
        ran, handed_back = review(event["agent_transcript_path"])
    except (KeyError, OSError):
        return 0
    if ran or reviewed_nothing(handed_back) or reviewed_nothing(event.get("last_assistant_message")):
        return 0
    print(json.dumps({"decision": "block", "reason": REASON}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
