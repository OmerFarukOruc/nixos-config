#!/usr/bin/env python3
"""Stop hook: send a reply back once when a line of it opens with a label for unrun checks.

core.md (Verification) asks a session to run each check before it reports and to put a blocked check on the
`Needs you` or `Open` line. The hook reads `last_assistant_message` and prints
`hookSpecificOutput.additionalContext`, which makes Claude Code continue the turn, when a line with no indent
opens with one of LABELS outside a code fence, a quoted line, a table row, and the `Needs you` and `Open` lists.
A label that a message Omer typed in the session asks for as part of the reply's format is his format, so the
hook skips it. A typed message asks for a label when the label stands in quotes, before a word of FORMAT_NOUN
such as "group" or "list", or after "as", and no word of NEGATION, such as "not", "skip" or "drop", comes
before it in its sentence, as in a separate "unconfirmed" group or mark that check as not run. The hook finds
those messages in `transcript_path` as the user entries whose `origin.kind` is `human`, an undocumented field
Claude Code writes, and skips no label when the transcript cannot be read. It prints nothing inside a subagent, on any error, and while `stop_hook_active` is true, so a
chain of hook continuations gets the reminder at most once.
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
    r"[^A-Za-z]*(?:what i |things i )?(?P<label>"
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
HUMAN_KIND = "human"
FORMAT_NOUN = r"(?:groups?|sections?|headings?|headers?|lists?|labels?|columns?|buckets?|categor(?:y|ies)|blocks?)"
SEPARATOR = r"[ \t]{0,3}(?::[ \t]{0,3})?"
NEGATION = re.compile(
    r"\b(?:no|not|nor|never|none|nobody|without|cannot|\w+n't|avoid|instead\s+of|skip|drop|omit|remove"
    r"|exclude|leave\s+out|stop)\b",
    re.IGNORECASE,
)
SENTENCE_END = re.compile(r"[.!?](?=\s)|\n\s*\n|\n(?=\s*(?:[-*+#>]|\d+[.)]\s))")
SENTENCE_WINDOW = 300
TYPOGRAPHIC_QUOTES = str.maketrans(
    {"\u2018": "'", "\u2019": "'", "\u201c": '"', "\u201d": '"'}
)


def label_of(line):
    found = None if line.startswith(UNREAD_LINE_STARTS) else LABEL.match(line)
    if not found or not QUALIFIER.fullmatch(found["qualifier"].strip(" *_")):
        return None
    if found["after"].strip(" *_").isdigit():
        return None
    return found["label"].lower()


def closes(fence, line):
    found = FENCE.match(line)
    return bool(
        found
        and found["marks"][0] == fence[0]
        and len(found["marks"]) >= len(fence)
        and not found["info"].strip()
    )


def plain_quotes(text):
    return text.translate(TYPOGRAPHIC_QUOTES)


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
        label = None if in_settled_list else label_of(plain_quotes(line))
        if label:
            labels.append((label, line.strip()[:LABEL_LINE_CHARS]))
    return labels


def prompt_text(entry):
    origin = entry.get("origin")
    if entry.get("type") != "user" or not isinstance(origin, dict):
        return ""
    if origin.get("kind") != HUMAN_KIND:
        return ""
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, str):
        return content
    if not isinstance(content, list):
        return ""
    texts = [block.get("text") for block in content if isinstance(block, dict)]
    return "\n".join(text for text in texts if isinstance(text, str))


def typed_prompts(transcript_path):
    with open(transcript_path, encoding="utf-8", errors="replace") as transcript:
        for line in transcript:
            if f'"{HUMAN_KIND}"' not in line:
                continue
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):
                yield prompt_text(entry)


def format_request(label):
    words = re.escape(label).replace(r"\ ", r"[ \t]+")
    return re.compile(
        rf"(?P<quote>[\"'`]){words}{SEPARATOR}(?P=quote)"
        rf"|(?<![\w-]){words}{SEPARATOR}{FORMAT_NOUN}(?![\w-])"
        rf"|\bas[ \t]+{words}(?![\w-])",
        re.IGNORECASE,
    )


def sentence_before(text, end):
    window = text[max(0, end - SENTENCE_WINDOW) : end]
    ends = [found.end() for found in SENTENCE_END.finditer(window)]
    return window[ends[-1] :] if ends else window


def asks_for(text, label):
    return any(
        not NEGATION.search(sentence_before(text, found.start()))
        for found in format_request(label).finditer(text)
    )


def requested_labels(transcript_path, labels):
    if not transcript_path:
        return set()
    try:
        prompts = [plain_quotes(text) for text in typed_prompts(transcript_path)]
    except (OSError, ValueError):
        return set()
    return {label for label in labels if any(asks_for(text, label) for text in prompts)}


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
    found = unrun_check_labels(str(hook_input.get("last_assistant_message") or ""))
    if not found:
        return
    requested = requested_labels(
        str(hook_input.get("transcript_path") or ""), {label for label, _ in found}
    )
    labels = [line for label, line in found if label not in requested]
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
