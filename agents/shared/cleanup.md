# Scratch files and cleanup

Rules for the files and resources a task creates outside a repository's tracked files: where they go, what to record, what to remove at the end, and what to list for Omer instead. Each rule gives its reason, so apply the reason to cases the rule does not name.

## Where files go

- **Scratch.** `scratch-dir <task>` prints `/tmp/agents/<task>-<last 8 characters of the session ID>`. Put logs, evidence, temporary files and throwaway clones there. The name ties the folder to its session, so a later session and the `disk-cleanup` skill can tell whose it is, and tmpfiles expires it. A tool that insists on its own temporary folder gets `TMPDIR` set to the scratch folder.
- **Expiry.** tmpfiles deletes what sits under `/tmp` once it is old enough: on devbox a file under `/tmp/agents` goes 7 days after its last write, however often it is read (`mM:7d`), and `systemd-tmpfiles --cat-config | grep -E "/tmp|/var/tmp"` prints the rule of any host. What has to outlive that goes under `~/`: a handoff and the files it cites in `~/handoffs/<task>/`, a report a later session will read beside it. Copy the text results and the evidence the document cites, and leave the rest in scratch to expire.
- **Worktrees** go under `~/Desktop/workspace/worktrees/` through the `worktrees` skill. A checkout in a temporary folder loses files one by one as they age while `git worktree list` still names it. A shallow clone made only to read source can live in scratch.
- **Build and test output in a long-lived folder.** In a repository, a worktree, `~/agent-runs/<task>` or a handoff folder, let each tool write to its usual ignored folder (`node_modules`, `target`, `.venv`, `test-results`, `playwright-report`), which cleanup tools recognise and a command recreates. Send the output of repeated comparison runs (screenshots, PDFs, traces, recordings, archives) to scratch, and copy into the long-lived folder only what the report cites. On devbox on 15-12-2026 one handoff folder held 2.4 GiB of captures beside 9 MiB of text results, and one work folder held 8 GiB of test output from 15 runs. When the capture itself is the deliverable, it belongs with the deliverable.
- **Reading other tasks' scratch.** Search one named folder. To find a folder, match names: `ls -d /tmp/agents/*<word>*`. A recursive `grep` or `find` that reads file contents across all of `/tmp/agents` takes minutes, and on a host that ages by access time it postpones every file's expiry: one such `grep -r` kept 44 GiB alive on devbox on 12-12-2026.

## What to record

Keep a "Created" list in the `TASKS.md` of the scratch folder, one line for each thing the task makes outside that folder: worktrees and branches, containers, images and volumes, background processes, test resources on a service, folders under `~/`, copies of a config home or a login file, and large downloads. After a compaction, or in a session that takes the task over, this list is the only way to tell the task's own leftovers from someone else's. Tick each `TASKS.md` item when it is done, because `disk-cleanup` keeps a scratch folder whose `TASKS.md` has an open item.

## What to remove at the end

Before the final message, remove what the task created and a command can recreate, each by its exact path or name from the Created list:

- Processes, dev servers and containers the task started, and the images and volumes it built for itself.
- Worktrees, through the Finish section of the `worktrees` skill.
- Dependency installs, build output, test output, browser downloads and caches inside the scratch folder. These are the bulk of what tasks leave: 40 GiB in 287 folders on devbox on 15-12-2026.
- Copies of a login file or a config home (`auth.json`, `.credentials.json`), and a secret's temporary file once the secret is stored. A copied login stays valid for as long as the login does.
- Folders the task left empty.

Keep these, and say in the final message where they are: evidence a report, issue, pull request or handoff links to; the log of a failure whose cause is not yet known; a pending secret; and anything an agent that still runs is using. Small text evidence can stay in scratch, where tmpfiles expires it.

**Delete, rather than move to the Trash.** Use `rm` on the exact path, guarded as in `~/.claude/reference/tool-gotchas.md` (Background jobs and shared processes). Nothing empties the Trash and a move frees no space: on devbox on 15-12-2026 it held 1.6 GiB of agents' temporary folders. The Trash is the right place for a file of Omer's, or one whose owner you cannot establish, that you were asked to remove, because he may want it back. The `disk-cleanup` skill also sends stale `/tmp` folders there on purpose, and empties them 7 days later.

## What to suggest, with path and size

Leave these in place and list each in the final message with its exact path, its size (`du -sh`), why it may be removable and how it would come back:

- Anything another session, another agent or Omer made, and anything shared: a package store, the Docker build cache, images and volumes the task did not build, another task's scratch folder or worktree.
- Anything whose value you cannot judge: a checkout with uncommitted or unpushed work, the only copy of some data, a database copy, transcripts and history, a handoff folder.
- Anything that needs root to measure or remove.

Deleting these can lose work that only its owner can value, which is a hard gate in `core.md`. Omer runs the `disk-cleanup` skill for them, which checks each path again before it goes.

When you quote what a removal would free, count only files with one hard link (`find PATH -type f -links 1 -printf '%s\n' | awk '{s+=$1} END{print s}'`): a 583 MB `node_modules` that pnpm had linked from its store freed almost nothing.
