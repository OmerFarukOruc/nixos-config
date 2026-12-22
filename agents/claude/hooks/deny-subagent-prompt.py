#!/usr/bin/env python3
"""PermissionRequest hook: refuse a Bash permission prompt raised by a subagent.

A subagent's prompt waits for a person who is often away, and the subagent and its parent wait with it. The hook input
carries `agent_id` only inside a subagent, so prompts of the main session still reach the person. The hook prints the
refusal as a decision, because Claude Code reads no other form as an answer to a PermissionRequest.
"""

import json
import sys

MESSAGE = (
    "Nothing ran: this command needs a person's permission, and a subagent does not wait for one. "
    "Split the call into plain commands with literal paths and values, or use an equivalent that needs no permission. "
    "When the action itself needs a person's approval, leave it undone and name the exact command in your report."
)


def answer(hook_input):
    if not isinstance(hook_input, dict) or not hook_input.get("agent_id"):
        return None
    return {
        "hookSpecificOutput": {
            "hookEventName": "PermissionRequest",
            "decision": {"behavior": "deny", "message": MESSAGE},
        }
    }


if __name__ == "__main__":
    decision = answer(json.load(sys.stdin))
    if decision:
        json.dump(decision, sys.stdout)
