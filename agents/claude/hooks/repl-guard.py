#!/usr/bin/env python3
"""PreToolUse hook for REPL (Claude Code's Code Mode): deny a script before it starts when one of its shell commands is a
`pgrep -f` or `pkill -f`.

bash-guard.py refuses that command anyway, but only once the script runs it. A wait loop with `.nothrow()` reads the
refusal as "still running" and goes on to its limit, because the model sees the refusal only when the loop ends.

The hook reads the shell text of each `$` template and of each `$(...)` call that starts with a string, and asks the
same check as bash-guard.py about it. Other strings, such as the text a script passes to `write()`, are not commands and
pass. A command held in a variable or passed to a helper function passes too, and bash-guard.py still refuses it when it
runs. Any error lets the script through.
"""
import json
import re
import sys
import time

DEADLINE_SECONDS = 5.0
REASON = (
    "Nothing in this script ran. It holds a `pgrep -f` or `pkill -f` command, which the command guard refuses in every "
    "call, and a loop that waits on a refused call reads it as \"still running\". To wait for a command you started, await "
    "it. For another process, find its PID once with `ps -eo pid,args | grep <word>`, then check `ps -p <pid>` in the "
    "loop, or stop it with `kill <pid>`. When a command only writes this text to a file, write the file with `write()`."
)
MENTION = re.compile(r"\bp(?:grep|kill)\b")
# Before a `/`, these start a regular expression; after a name, a number or a closing bracket it divides.
REGEX_LEAD = re.compile(r"(?:^|[=(\[{,;:!&|?+*%~^<>-]|\b(?:return|typeof|case|await|in|of))\s*\Z")
REGEX = re.compile(r"/(?:[^/\\\[\n]|\\.|\[(?:[^\]\\\n]|\\.)*\])+/")
SPACE = re.compile(r"(?:\s|//[^\n]*|/\*.*?\*/)*", re.DOTALL)
# The end of a name or of a member access such as `x.`, but not of the spread `...`.
MEMBER = re.compile(r"[\w$]\Z|(?:\A|[^.])\.\Z")
CALL = re.compile(r"\$\s*\(\s*(?=[\"'`])")
ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "\n": ""}


class Script:
    """The shell commands that a script's code holds as text."""

    def __init__(self, code):
        self.code, self.commands = code, []
        self._code(0, "")

    def _code(self, i, closer):
        """Read code from i up to an unmatched closer, and return the offset after it."""
        code, depth, start = self.code, 0, i
        while i < len(code):
            c = code[i]
            if c == "/":
                after = SPACE.match(code, i).end()
                regex = after == i and REGEX_LEAD.search(code[max(start, i - 12):i]) and REGEX.match(code, i)
                i = regex.end() if regex else max(after, i + 1)
            elif c == "$" and not (i and MEMBER.search(code[max(i - 3, 0):i])):
                call = CALL.match(code, i)
                if code.startswith("`", i + 1) or call:
                    i, text = self._string(call.end() if call else i + 1, raw=not call)
                    self.commands.append(text)
                else:
                    i += 1
            elif c in "\"'`":
                i, _ = self._string(i, raw=False)
            elif c == closer and not depth:
                return i + 1
            else:
                depth += (c == "{") - (c == "}")
                i += 1
        return i

    def _string(self, i, raw):
        """Read the string or template that starts at i, and return the offset after it and its text. A raw template, as
        in $`...`, keeps each backslash except before a backtick or a dollar sign. An interpolated value becomes `_`."""
        code, quote, out = self.code, self.code[i], []
        i += 1
        while i < len(code):
            c = code[i]
            if c == "\n" and quote != "`":
                break  # a quote inside a regular expression that was read as a division
            if c == quote:
                return i + 1, "".join(out)
            if c == "\\":
                e = code[i + 1:i + 2]
                out.append(("" if e in "`$" else c) + e if raw else ESCAPES.get(e, e))
                i += 2
            elif quote == "`" and code.startswith("${", i):
                out.append("_")
                i = self._code(i + 2, "}")
            else:
                out.append(c)
                i += 1
        return i, "".join(out)


def refuses(data):
    code = data["tool_input"]["code"]
    if not MENTION.search(code):
        return False
    from bash_call import parse
    from process_checks import _process_match_reason

    deadline = time.monotonic() + DEADLINE_SECONDS
    return any(MENTION.search(command) and _process_match_reason(parse(command, data, deadline))
               for command in Script(code).commands)


def main():
    try:
        refused = refuses(json.load(sys.stdin))
    except Exception:
        import logging
        logging.getLogger("repl-guard").exception("the script was not checked")
        return
    if refused:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": REASON,
        }}))


if __name__ == "__main__":
    main()
