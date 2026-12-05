"""The commands a Claude Code transcript shows ran, for the hooks that read a session's or a subagent's transcript.

A command ran when a Bash call of the transcript holds it and the call's result is in the transcript and is not an
error. Code Mode records each command a REPL script runs as such a Bash call, so a script's own text, which can hold
the same words in a fixture, is not read; Code Mode writes those calls when the script ends. The result holds one exit
code for the whole command line, so a command in a line that fails as a whole does not count, and a failed command
counts when `|| true` or a later command of the line hides its exit code.

`bash_call.commands_of` splits each line into the commands it runs, as the guard hooks do, also inside `$(...)`,
`bash -c` or a heredoc that a shell reads as its script, so words inside quotes, a comment or any other heredoc body are
not a command. A command that follows `||`, also after `(`, `{` or a comment, does not count, because it may not have
run; inside `bash -c` the `||` is not seen. A command behind a wrapper that `bash_call` does not unwrap, such as
`sandbox-run` or `nix develop -c`, is not seen, and one inside `bash -n -c` counts although bash only checks it.
"""

import json
import re

from bash_call import commands_of

AFTER_OR = re.compile(r"\|\|(?:\s|\\\n|[({]|#[^\n]*\n)*\Z")


def content_blocks(path):
    """Each (entry, block) of the transcript at path whose message content is a list of blocks."""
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


def ran_commands(path, mentions):
    """(timestamp, Command) for each command that ran in a Bash call whose line matches the regex mentions, in
    transcript order."""
    lines, succeeded = [], set()
    for entry, block in content_blocks(path):
        if entry.get("type") == "assistant" and block.get("type") == "tool_use" and block.get("name") == "Bash":
            tool_input = block.get("input")
            line = tool_input.get("command") if isinstance(tool_input, dict) else None
            if isinstance(line, str) and mentions.search(line):
                lines.append((block.get("id"), str(entry.get("timestamp")), line))
        elif block.get("type") == "tool_result" and block.get("is_error") is not True:
            succeeded.add(block.get("tool_use_id"))
    return [
        (at, ran)
        for use_id, at, line in lines
        if use_id in succeeded
        for ran in commands_of(line)
        if not AFTER_OR.search(line, 0, ran.span[0])
    ]
