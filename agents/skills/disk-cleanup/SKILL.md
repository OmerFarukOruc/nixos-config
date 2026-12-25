---
name: disk-cleanup
description: "Proposes what to delete, what to look at, and what to leave on this host's disk, each with a measured size, then deletes what Omer names and investigates a look row he asks about."
disable-model-invocation: true
---

# Disk cleanup

Build a disk-reclaim **proposal** for this host: three lists (delete, look, and leave), then one question. Deleting waits for a later message that names what to delete.

`scripts/survey.py` is the command; each module beside it opens with a docstring that says what it owns. `scripts/tables.json`, merged with this host's overlay `${XDG_STATE_HOME:-~/.local/state}/disk-cleanup/tables.<hostname>.json`, and `own_class` in `classify.py` are the class list, so a class change is an edit there. A person edits `tables.json`, which every host shares; only `learn.py` writes the overlay, and the overlay stays on its host. `agent_rows.py` owns the classes agents leave behind; their paths and name prefixes are the remaining tables of `tables.json`. `git_rows.py` owns the git bundles whose commits GitHub also holds and the worktrees whose pull request is over. [references/choices.md](references/choices.md) holds the measurements and choices behind each window and path set. `remove.py` owns the delete checks, in the order its docstring lists, and `holders.py` owns the process check both scripts use.

## 1. Survey

Run the survey in one Bash call with a 600000 ms timeout:

```
python3 ~/.claude/skills/disk-cleanup/scripts/survey.py
```

A traceback is the survey failing; quote its last line and stop.

When Omer has approved a plan that names paths to delete, add `--plan FILE` with that plan's path to this command and to every `remove.py` command. A plan in `~/.claude*/plans` otherwise counts as a handoff, and each `/tmp` path it names stays. The option leaves out that one plan only; every other plan and handoff still counts.

When Omer asks for a plan first (plan mode), read `${TMPDIR:-/tmp}/disk-cleanup/survey.md` when it is from today; otherwise ask him to leave plan mode for the survey, because it writes that file. The plan then lists the rows he can approve.

The survey removes nothing (`nix-store --gc --print-roots`, which it runs, also drops root links whose target is gone, as nix-gc does). It takes 1 to 6 minutes, longer when the delete rows hold many GiB (the estimate reads every compressed byte once) or when `/tmp/claude-<uid>` holds many agent folders. On a host where other agents run tests it can pass the 10 minutes, most of it `du` over the Nix store; a call that moves to the background then still finishes, so wait for its completion instead of starting it again. It asks GitHub about each bundle and idle worktree through `gh`; when `gh` is logged out or offline, those stay off the delete list. It prints the proposal draft in Markdown and writes the uncapped list, with every group's paths, to the path on its last line.

Done when the survey printed its three lists.

## 2. Reply with the proposal

The survey's text, tables, order, sizes, and reasons are the proposal. Reply with that draft as printed, and end with one question as numbered options:

1. Delete all delete rows (recommended, because each delete row's Comes back cell says what returns and what does not)
2. Delete only the rows you name
3. Stop

When the delete list is empty, ask whether to look into the largest look row instead.

The reply is the last message of the turn. Omer reads in focus mode, where only the final message shows, so the lists and the question travel in that one message.

Done when the reply holds the three lists and ends on the question.

## Investigate a look row

Run this when Omer asks about a look row, instead of or before the delete answer. A look row goes only after Omer has seen its evidence and a later message names it (a row whose reason says "Trash when named" goes to the Trash by remove.py), so investigate read-only: open [references/look-rows.md](references/look-rows.md) and read the section for the row's class. Reply with what the row is, the evidence, a recommendation and what its deletion costs, then one question.

Done when each row Omer named has its evidence, recommendation and cost in the reply.

## 3. Delete

Run this step only after a later message says to delete all delete rows or names some. Run one of these in one Bash call, a background one in Claude Code (see below):

```
python3 ~/.claude/skills/disk-cleanup/scripts/remove.py --all
python3 ~/.claude/skills/disk-cleanup/scripts/remove.py PATH...
```

A PATH is a row's path, a group such as `group:stale-cache`, or one entry from a group's full list, such as a path, a Docker or Podman image reference, a volume name, or a container name. A Docker look row, such as a local build, a snapshot image, a stopped work container, an untagged image a live session named, or a young volume, and a Podman look row, such as a young image or a named volume, goes only by hand after Omer checks its evidence. So does a file in `group:login-copies`, and the capture output of an agent work folder, which goes by a file list as [references/look-rows.md](references/look-rows.md) describes. A look row whose reason includes "Trash when named" goes to the Trash, and a later survey's `~/.local/share/Trash` row frees its space. A stale `/tmp` folder goes to the Trash too, and a survey 7 days later offers it as `group:tmp-trash`.

The script takes its rows from the latest survey, so when this session has not run the survey, run step 1 first. `--dry-run` runs the checks and removes nothing. Exit 1 means a check or the removal kept a path; the table names the cause, and the path stays.

`remove.py --all` can take about 18 minutes when the delete rows hold GiB of Trash and thousands of stale `/tmp` folders, longer than the 600000 ms Bash timeout. In Claude Code, start it in the background, with the Bash tool's `run_in_background` or, in Code Mode, with a short `.timeout()` on the `$` command, which moves it to the background. Log its output to a file that ends with an exit line, and end the turn with one line that says it is running; the completion notice starts the turn that reads the table and runs step 4. In another harness, run it in the foreground with a timeout above that time, or poll the log with `wait-exit`.

A `ghcr.io` image that remove.py keeps with `check 6` and `403` needs the steps in [references/ghcr-login.md](references/ghcr-login.md).

`group:finished-worktrees` goes by `wt remove` without force, and the branch stays. To remove one path of a group, name the path. The command guard also reads the files a command names, and a bundle's packed bytes can look like a `kill` to it. When it refuses a list of bundle paths, compare the members of `group:bundle-copies` in `survey.json` with the approved list, and name the group when it holds nothing else.

After a removal that dropped worktree folders, `.direnv` or `result` links, or system generations, run `nix-collect-garbage`: `df` shows the space only after it, and its last line prints the GiB freed.

Done when remove.py printed its table, and `nix-collect-garbage` printed its total when the removal called for it.

## 4. Update the skill and reply

Run this step in the turn that answers the proposal's question, after step 3 when it runs; when step 3 ran in the background, run it in the turn that the completion notice starts, after remove.py's table is read. When the survey printed a Skill updates section:

1. Run every edit marked "applies now" in one Bash call, each as `python3 ~/.claude/skills/disk-cleanup/scripts/learn.py ARGS`. Each prints the diff of this host's overlay, which learn.py creates on the first edit. Commit and push nothing: the overlay lives outside the repository.
2. An edit marked "asks" allows more deletion, so it waits for Omer. For an `unlisted` rule, replace REASON with how the path's bytes come back.

The edits change this host's overlay only; the checks in holders.py and remove.py, and this step list, stay as they are.

Reply with remove.py's table as printed, then each applied edit's diff, then, when an edit asks, one question as numbered options: 1. apply it, 2. decline it. On a yes, apply it as in item 1. On a no, run `learn.py decline` followed by the edit's arguments.

Done when the reply holds each result this step produced.
