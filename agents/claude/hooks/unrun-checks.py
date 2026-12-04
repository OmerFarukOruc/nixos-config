#!/usr/bin/env python3
"""Stop hook: send a reply back once when a line of it opens with a label for unrun checks.

core.md (Verification) asks a session to run each check before it reports and to put a blocked check on the
`Needs you` or `Open` line. The hook reads `last_assistant_message` and prints
`hookSpecificOutput.additionalContext`, which makes Claude Code continue the turn, when a line with no indent
opens with one of LABELS outside a code fence, a quoted line, a table row, and the `Needs you` and `Open` lists.
It prints nothing inside a subagent, on any error, and while `stop_hook_active` is true, so a chain of
hook continuations gets the reminder at most once.
"""

import contextlib
import json
import re
import sys

LABELS = (
    "not checked",
    "unchecked",
    "not verified",
    "unverified",
    "unconfirmed",
    "not run",
    "not tested",
    "untested",
    "unsettled checks",
    "did not check",
    "didn't check",
    "could not check",
    "couldn't check",
    "could not verify",
    "couldn't verify",
)
LABEL = re.compile(
    r"[^A-Za-z]*(?:what i |things i )?(?:"
    + "|".join(map(re.escape, LABELS))
    + r")(?![A-Za-z])(?P<qualifier>[^:.]{0,40}?)[*_]*(?P<end>\s[-–—]\s|\s*[:.]|\s*$)(?P<after>.*)",
    re.IGNORECASE,
)
QUALIFIER = re.compile(
    r"(?:|[,(].*|(?:by|yet|in|on|for|here|anywhere|so far|this)\b.*|items|checks)",
    re.IGNORECASE,
)
SETTLED_LIST = re.compile(r"[^A-Za-z]*(?:Needs you|Open)[*_]*(?::|\s*$)")
LIST_ITEM = re.compile(r"\s+\S|[-*+]\s|\d+[.)]\s")
FENCE = re.compile(r"\s*(?P<marks>`{3,}|~{3,})(?P<info>.*)")
UNREAD_LINE_STARTS = (" ", "\t", ">", "|")
LABEL_LINE_CHARS = 80


def is_label(line):
    found = None if line.startswith(UNREAD_LINE_STARTS) else LABEL.match(line)
    if not found or not QUALIFIER.fullmatch(found["qualifier"].strip(" *_")):
        return False
    return not found["after"].strip(" *_").isdigit()


def closes(fence, line):
    found = FENCE.match(line)
    return bool(
        found
        and found["marks"][0] == fence[0]
        and len(found["marks"]) >= len(fence)
        and not found["info"].strip()
    )


def unrun_check_labels(message):
    labels = []
    fence = ""
    in_settled_list = after_blank = False
    for line in message.splitlines():
        if fence:
            if closes(fence, line):
                fence = ""
            continue
        opened = FENCE.match(line)
        if opened:
            fence = opened["marks"]
            continue
        if not line.strip():
            after_blank = True
            continue
        if SETTLED_LIST.match(line):
            in_settled_list = True
        elif line.startswith("#") or (after_blank and not LIST_ITEM.match(line)):
            in_settled_list = False
        after_blank = False
        if not in_settled_list and is_label(line):
            labels.append(line.strip()[:LABEL_LINE_CHARS])
    return labels


def feedback(labels):
    return (
        "A line of this reply opens with a label for checks that did not run:\n"
        + "\n".join(f"- {label}" for label in labels)
        + "\nWhen it heads such checks, run each one that this session can run now, and state its result as a finding "
        "(core.md, Verification). Move a blocked check to the Open line, or to Needs you when only Omer can clear it, "
        "with its proof: the probe you ran and its error for missing access, or the rule or Omer's sentence, quoted, "
        "for a hard gate, with no attempt at the gated action. Leave out a check that Omer's message put out of scope, "
        "and keep a limit that no check can remove as one clause beside the finding it limits. "
        "When the line heads no such checks, end the turn as it is. This reminder comes once."
    )


def main():
    hook_input = json.load(sys.stdin)
    if not isinstance(hook_input, dict):
        return
    if hook_input.get("stop_hook_active") or hook_input.get("agent_id"):
        return
    labels = unrun_check_labels(str(hook_input.get("last_assistant_message") or ""))
    if labels:
        json.dump(
            {
                "hookSpecificOutput": {
                    "hookEventName": "Stop",
                    "additionalContext": feedback(labels),
                }
            },
            sys.stdout,
        )


if __name__ == "__main__":
    with contextlib.suppress(OSError, ValueError, TypeError, AttributeError, KeyError):
        main()
    sys.exit(0)
