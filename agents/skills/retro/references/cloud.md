# Sessions that ran in the cloud

A Claude Code cloud session, such as a project thread on claude.ai, leaves no transcript that `session-digest` can find, but the `list_events` tool of the `claude-code-remote` MCP server returns every event of it. `scripts/cloud-transcript` turns those events into a transcript. A session on the user's PC has that tool only when the server is connected; without it, run the retro in a cloud session.

1. Get the session's id (`session_...`): `list_sessions` or a link to the session names it; for the current session, `CLAUDE_CODE_REMOTE_SESSION_ID` holds it with the prefix `cse_` instead of `session_`.
2. Call `list_events` with that id, `limit: 100` and `kinds: ["user", "assistant", "result", "system", "other"]`. The answer is nearly always too long, so Claude Code saves it and names the file. Write an answer that came back whole to a file yourself, unchanged.
3. Run `<this skill's directory>/scripts/cloud-transcript <file>...` with every page saved so far. It prints the `before_id` of the next older page. Repeat steps 2 and 3 with it until the script prints `the first event is there`, or until the pages reach back past the work under review; say in the report where they stop.
4. Continue with step 1 of `SKILL.md` and the id that the script printed, which is not the `session_...` id. For the current session, `session-digest --out` needs no id.

What the transcript lacks, so its absence proves nothing:

- The digest prints `none recorded` for steering files. Search the transcript for the call that read a file before you say that it loaded.
- Thinking is empty, and a subagent shows `no final message`. Its answer is in the main transcript, in the result of the `Agent` call or in a later task notification.
- The pages are a snapshot. For the current session, everything after the newest page is missing, this retro included, so `--since-retro` finds nothing; write the skill notes from what you saw and say so.
