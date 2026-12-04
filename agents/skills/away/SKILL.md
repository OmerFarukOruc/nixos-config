---
name: away
description: "Departure mode for the session the user is leaving: settles the queue and the questions before they go, works the queue inside caps, and with `back` merges every session's night file into one list."
disable-model-invocation: true
---

# Away

The user is leaving and this session keeps working. A **night** is one absence, whatever the hour. Each session the user leaves writes one **night file** into a shared **night folder**, and `back` merges those files when the user returns.

Before anything else, read the text after the skill's name. It picks the branch, and a mistyped word must not start a night:

- no text: run Departure below.
- exactly `back`: read [references/back.md](references/back.md) and follow it.
- any other text, a sensible word such as `tonight` included: print the two usages, `away` (prepare this session for the absence) and `away back` (merge the night's reports), and stop without running a step.

## Departure

The user is still here for these steps, and a question you skip now is a morning they lose. Do the steps in order.

1. **Queue.** List this session's open items from its task file and the conversation. The user adds, removes and orders them, and the result is the whole of the night's work. Give each item a check that shows it is done, and each experiment its measure and the result that kills it. Done when the user has confirmed the list.
2. **Questions.** Walk each item to its end and collect what only the user can supply:
   - the time they return;
   - a fact only they have;
   - a choice whose wrong guess would waste the night's work on that item;
   - their yes for each step that needs one, such as a deletion, a spend, a sent message, or an action the repository reserves for them;
   - whether sessions on another host work this night too, because the cap of 3 landings is counted on each host, so the user splits it between the hosts.

   Done when the return time is known and every item has its answers or is marked `waiting` with its step prepared.
3. **Pre-flight.** Run each check. Fix a failure now, or mark the item it blocks `waiting`. Done when every check passed or the item it blocks is `waiting`.
   - Run one call of each kind the queue needs that changes nothing, such as an edit of a scratch file, a shell command and `git push --dry-run`, and see that none asks for permission.
   - Each login the queue uses answers, for example `gh auth status`.
   - Write the account's usage and its reset time into the night file's Answers. Read them with the host's usage command when you know one; with none, ask the user to look.
   - When the repository has a profile, `docs/agents/away.md` ([references/profile.md](references/profile.md) says what it holds): read it and run its telemetry check.
4. **Night file.** Take every time stamp from `date -u +%FT%TZ`.
   - **Folder.** Look for a `~/handoffs/away-*/` folder that holds no `returned` file, so every session of one night shares a folder. When every night file in it has `Finished` set, it is an earlier night that was never merged: stop and tell the user to run `away back` first. With no such folder, run `mkdir ~/handoffs/away-$(date -u +%Y%m%dT%H%M%SZ)` without `-p`; when it fails because the folder exists, look again.
   - **File.** When the folder already holds `<session id>.md` (`CLAUDE_CODE_SESSION_ID`, `CODEX_THREAD_ID`), read it and continue from it. Otherwise copy [assets/night.md](assets/night.md) to that name and fill every field above `## Rules`. The template binds, because `back` reads its fields and headings.
   - Done when the file reads back with no `<placeholder>` left above `## Report`, and the folder still holds no `returned` file. When it holds one, a `back` closed the folder meanwhile: move the file into a new folder.
5. **Goal.** A goal starts the next turn when one ends; a plain request to keep working does not. Its condition, with the real path and return time:

   ```text
   This session has printed the filled Report of <night file path> in the conversation. The Report shows every Queue item as done with the command and result of its check, as killed with its reason, as waiting with its prepared step, or as unfinished because the time was past <Return> or the user had returned.
   ```

   With a goal tool (Codex: `get_goal`, `create_goal`), create the goal yourself unless the active goal already holds this condition, and write `Goal: armed` in the night file. In Claude Code only the user can set one, so end the turn on the line `/goal <condition>` for them to type, and write `Goal: armed` in the first turn that the goal starts. A caller with no goal leaves `Goal: unarmed` and tells the user that nothing restarts this session when a turn ends. Done when `Goal` in the file reads `armed` or `unarmed` as the case is, and the user has the line or that warning.

## The night

Read the night file again and work by its `## Rules`. They live in that file, and the goal names its path, so they survive a compaction or a resume on another account.
