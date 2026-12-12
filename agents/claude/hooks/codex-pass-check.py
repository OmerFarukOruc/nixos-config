#!/usr/bin/env python3
"""SubagentStop hook: send a code-reviewer back once when its review ran no Codex pass or made no successful Skill call for a rule skill.

The reviewer's definition runs `codex-ask ... review|advise|plain` for every review, a slice review included, and calls the
Skill tool for `ub-mode` and `thermo-nuclear-code-quality-review` in step 3, whatever the prompt scopes and whatever the
diff holds. The hook reads `agent_transcript_path` and prints `{"decision": "block"}` with the steps to run unless such a
command ran, with only the options `codex-ask` accepts (`--model M`, `--effort L`, `--search`) and the mode and three
words after them, and each of those skills has a Skill call whose result is not an error;
`transcript_commands.py` says which commands count as run and what that reading misses.

It lets the reviewer stop when `stop_hook_active` is true, so it pushes once; when the report, taken from
`last_assistant_message` and from a SubagentHandback call, opens with TOO LARGE or `Step 1 ended:` on its first
line, after punctuation, a list number and a "Verdict" label, the ends of step 1 that review nothing; for any
other agent type; and when the transcript cannot be read.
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
STEP_1_END = "Step 1 ended:"
VERDICT_PREFIX = re.compile(r"[\W_]*(?:\d+[\W_]+)?(?:verdict\b[\W_]*)?", re.IGNORECASE)
REQUIRED_SKILLS = ("ub-mode", "thermo-nuclear-code-quality-review")
CODEX_REASON = (
    "No Codex pass ran in this review. Step 2 of your definition runs "
    "`codex-ask --model gpt-6.3-astra --effort medium review <checkout> <tmp>/brief.md <tmp>/codex` "
    "for every review, a slice review included, whatever the prompt says (Rule sources). "
    "Run step 2 now, then step 9, and rewrite the report's Codex line before you stop."
)
SKILLS_REASON = (
    "Step 3 of your definition calls the Skill tool for {missing} in every review, whatever the prompt scopes "
    "and whatever the diff holds. Make each missing call now, apply the skill to the diff, "
    "and rewrite item 6 of the report before you stop."
)
STEP_1_REASON = (
    "When step 1 ended the review, at an empty comparison or a review-slices error, "
    f"open the report and the first line of its summary with `{STEP_1_END}` and the reason, and stop."
)


def mode(args):
    while args and args[0] in VALUE_OPTIONS + FLAGS:
        args = args[1:] if args[0] in FLAGS else args[2:]
    return args[0] if len(args) == WORDS_AFTER_OPTIONS else None


def codex_pass_ran(path: str) -> bool:
    return any(ran.program == "codex-ask" and mode(ran.args) in MODES for _, ran in ran_commands(path, MENTION))


def tool_uses(path: str, name: str):
    for entry, block in content_blocks(path):
        tool_input = block.get("input")
        if (
            entry.get("type") == "assistant"
            and block.get("type") == "tool_use"
            and block.get("name") == name
            and isinstance(tool_input, dict)
        ):
            yield block.get("id"), tool_input


def loaded_skills(path: str) -> set[str]:
    succeeded = {
        block.get("tool_use_id")
        for _, block in content_blocks(path)
        if block.get("type") == "tool_result" and block.get("is_error") is not True
    }
    return {
        tool_input["skill"].split(":")[-1]
        for use_id, tool_input in tool_uses(path, "Skill")
        if use_id in succeeded and isinstance(tool_input.get("skill"), str)
    }


def handback(path: str) -> str:
    message = ""
    for _, tool_input in tool_uses(path, "SubagentHandback"):
        if isinstance(tool_input.get("message"), str):
            message = tool_input["message"]
    return message


def reviewed_nothing(report: object) -> bool:
    if not isinstance(report, str):
        return False
    lines = report.strip().splitlines()
    if not lines:
        return False
    return VERDICT_PREFIX.sub("", lines[0], count=1).startswith(("TOO LARGE", STEP_1_END))


def main() -> int:
    event = json.load(sys.stdin)
    if event.get("agent_type") != "code-reviewer" or event.get("stop_hook_active"):
        return 0
    try:
        path = event["agent_transcript_path"]
        ran, skills, handed_back = codex_pass_ran(path), loaded_skills(path), handback(path)
    except (KeyError, OSError, TypeError):
        return 0
    if reviewed_nothing(handed_back) or reviewed_nothing(event.get("last_assistant_message")):
        return 0
    missing = [f"`{skill}`" for skill in REQUIRED_SKILLS if skill not in skills]
    reasons = ([] if ran else [CODEX_REASON]) + (
        [SKILLS_REASON.format(missing=" and ".join(missing))] if missing else []
    )
    if not reasons:
        return 0
    print(json.dumps({"decision": "block", "reason": " ".join([*reasons, STEP_1_REASON])}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
