# Investigating a look row

A look row goes only after Omer has seen its evidence and a later message names it. Investigate read-only, then report for each row: what it is, the evidence (age, what uses it, what comes back and what does not), a recommendation, and what the deletion costs. One question follows the report.

Contents: [Nix store rows](#nix-store-rows), [Podman and Docker](#podman-and-docker), [Work containers and snapshot images](#work-containers-and-snapshot-images), [Package stores](#package-stores), [Backups and archived homes](#backups-and-archived-homes), [`/tmp/agents` folders](#tmpagents-folders), [Agent work folders](#agent-work-folders), [Copied login files](#copied-login-files), [Transcripts](#transcripts), [Unreadable directories](#unreadable-directories), [Other rows](#other-rows).

Before you quote what a deletion frees, check for hard links: `find PATH -type f -links 1 -printf '%s\n' | awk '{s+=$1} END{print s}'` sums the files only this path holds. Links from a package store keep files on disk, and links outside the folder can expire between measurement and deletion. Report the `df` reading before and after each deletion beside the estimate.

## Nix store rows

- `Old system generations`: each generation is a rollback point. Keep the booted one (`readlink /run/booted-system`), because the running kernel's modules load from it. Before choosing how many to keep, read the host's bootloader generation limit and any retention service in its configuration. `sudo -n nix-env -p /nix/var/nix/profiles/system --delete-generations N...` removes them, then `nix-collect-garbage`.
- `Nix GC roots in project folders`: devenv and direnv pin each shell and each `.devenv/machine-plans/plan-*` folder with a symlink into `/nix/store`, and nothing removes the links. A project is idle when its files, git index and `HEAD` have not changed for 30 days and no process works in it (`readlink /proc/*/cwd`). Remove an idle project's store links under `.devenv` and `.direnv` (keep `.devenv/state`), and every machine plan older than 7 days that is not the newest of its machine. Where `devenv-roots-sweep` is installed, `devenv-roots-sweep --dry-run` lists this and its daily timer does it, together with old `.devenv/shell-<hash>.sh` files and corrupt evaluation caches. Then run `nix-collect-garbage`.
- Dead paths (store paths no root keeps) accumulate between daily collections; builds since the last one can leave tens of GiB. `nix-store --gc --print-dead` takes minutes. After Omer approves, `nix-collect-garbage` removes them: it is the job the daily timer runs, and its last line prints the GiB freed. The sizes the survey shows for roots are estimates.

## Podman and Docker

- Files of a rootless engine belong to a subordinate uid, so the survey cannot read them as you. `podman unshare du -sh PATH` reads them.
- When the survey says `podman` is not on PATH, call a binary by its path (`ls -d /nix/store/*-podman-[0-9]*/bin/podman`; newest version) with `PATH=/run/wrappers/bin:$PATH`, because it needs the setuid `newuidmap`. Check that `CONTAINER_HOST` and `CONTAINER_CONNECTION` are unset and that `podman info --format '{{.Store.GraphRoot}}'` prints the path the survey named, so the command acts on this host's storage. Gather `system df`, `ps -a`, `images` and `volume ls`: names, ages, and whether any container runs.
- `podman system prune -a --volumes -f` removes every stopped container, unused image, unused volume, and also unused pods and networks and the build cache, in one command (`man podman-system-prune`). Run it only after Omer approves all of those; list pods and networks (`podman pod ls`, `podman network ls`) beside the other evidence. A volume's data does not come back; say what each volume held.
- A named Podman volume stays on look whatever its age. Show what it holds before Omer chooses: `podman unshare ls "$(podman volume inspect -f '{{.Mountpoint}}' NAME)"` lists it and `podman unshare du -sm` sizes it; `podman ps -a --filter volume=NAME` shows whether a container uses it. Name database files and login files by name and size only.
- Docker: when the survey cannot read the layer graph, one `Docker images` look row says so and stands in for every image row; `docker system df` and `docker images` then give the sizes. `docker builder prune -a -f` costs only rebuild time. `docker rmi` of a local build tag (such as `ci-*`) costs a rebuild; a pulled base image costs a pull.

## Work containers and snapshot images

`group:docker-work-containers` holds stopped containers whose name starts with a `work_containers` prefix of `tables.json`, such as an Amp orb (`amp-<thread ID>`). Each keeps a repository checkout in its own layer, so its age says nothing about whether it can go. Check each one, then report one line per container with its size:

1. List every checkout while the container is still stopped: `bash -o pipefail -c "docker export NAME | tar -tf - | grep -E '(^|/)\.git(/HEAD)?$'"` reads the whole layer at any depth, and the list counts only when the command exits 0. A line that ends in `.git/HEAD` is a repository, and one that ends in `.git` is the pointer file of a linked worktree, whose folder is a checkout of its own. For an orb the checkout is `home/user/workspace/repo`; others turn up elsewhere, such as one under `tmp`. Skip a path under `node_modules`.
2. Report the checkouts and ask Omer before you start any container: starting runs the container's own entrypoint, so it is the one step here that is not read-only (for an orb the entrypoint is its idle sandbox process). For each container he agrees to, start it, run the commands of step 3 in each checkout with `docker exec`, and stop it again. One he leaves out stays, and its git state is reported as unchecked.
3. In each checkout keep each command's exit code: `git remote -v`, `git status --porcelain` (changed and untracked files), `git stash list`, and `git log --oneline HEAD --branches --tags --not --remotes=REMOTE` with one `--remotes=REMOTE` for each remote whose URL names a host (commits no hosted remote has, a detached `HEAD` and tags included). A remote that is a path on the container holds nothing elsewhere, so it gets no `--remotes`; when a remote's name has a `/` in it, its branches can sit among another remote's, so that checkout counts as holding work.
4. A container is clean when, in every checkout, a remote names a host and the other three commands exited 0 and printed nothing: `docker rm NAME` then loses nothing a remote lacks. A checkout with no hosted remote holds work. Any output holds work; list the branch, the changed files and the commits, and leave the container until Omer decides.

A container whose export fails or lists no checkout, one that does not start, and a `git` command that fails each count as holding work. A Podman work container (`group:podman-work-containers`) takes the same steps with `podman`.

A snapshot image (`snapshot_images` prefix, such as `snap-<project>-<hash>`) is what a new work container of that project starts from. Its row says how many newer snapshots of the project exist. One with a newer sibling serves only containers that still exist, and `docker rmi` refuses an image a container uses, so it can go once Omer names it. The newest of a project costs the next container a start from the base image, which is slower and loses what the snapshot had installed.

## Package stores

`~/.local/share/pnpm/store` and `~/.cache/npm` hold downloads. A `node_modules` folder keeps its own hard links, so removing the store costs re-downloads only. Check that no install runs (`ps -eo pid,args | grep -E '[p]npm|[n]pm '`), because an install in flight reads the store.

## Backups and archived homes

A folder under `~/backups` copies another machine. Establish four facts before recommending:

1. What it holds: read its manifest.
2. What git work no remote holds: `python3 ~/.claude/skills/disk-cleanup/scripts/repo_rescue.py FOLDER --check-github` prints a table; the repositories listed carry commits, changes, untracked files or stashes.
3. Which secrets it carries (`.ssh`, `.aws`, `.gnupg`, `.netrc`, `.config/gh`): compare its key files with the live ones, and report each key the backup alone holds before Omer approves, because deleting the copy ends that key.
4. What already moved elsewhere (the manifest names it).

Save what is left before deleting: add `--save ~/Documents/backup-rescue-DD-MM-YYYY`, which writes a verified bundle of the commits, binary-safe patches, stashes with their untracked files and small untracked files, mode 0700, and tell Omer to look. The script finds repositories at any depth and exits 2 when the folder is missing, a repository is unreadable or a save fails; an exit 2 means nothing is known to be safe to delete, so report it instead of deleting. Remote-tracking branches in a copy can be stale, and a commit that only a stale one reaches is not listed, so `--check-github` is the stronger test for the commits that are. The script also lists a mount inside FOLDER and a bare repository, which count as exit 2, because a recursive chmod and rm would cross a mount. Before the delete, confirm the rescue folder lies outside FOLDER. Delete with `chmod -R u+w FOLDER && rm -rf -- FOLDER`, because a copy of `/etc` holds read-only directories.

A backup of a shell home holds `.zcompdump*` files whose text contains `kill`, so bash-guard refuses a Bash call that scans the folder; run such a scan as `sandbox-run --ro FOLDER -- COMMAND`.

## /tmp/agents folders

The row's reason names what `unfinished()` in `activity.py` found: open items in a `TASKS.md`, a git repository with changes or commits no remote has, a running agent whose ID is in the folder's name, or a document, such as a handoff, that names the folder. Read that document when there is one, the folder's `TASKS.md` and any `REPORT.md`, and report what is unfinished. An open item means a session may resume the work, so the folder stays until Omer says it is done.

## Agent work folders

A folder directly in `~/handoffs`, `~/agent-runs`, `~/agent-reports`, the workspace or the Desktop that no table lists gets its evidence in the row: when it was last written, whether its `TASKS.md` has open items, and how much of it is capture output (screenshots, PDFs, traces, recordings, archives). Add three facts before recommending:

1. Whether the task ended: the owner's transcript (`find ~/.claude/projects -maxdepth 2 -name '*<last 8 of the ID in the folder name>.jsonl'`) and the merged PR or closed issue its `TASKS.md` names.
2. Which handoffs name it: `grep -rlF NAME ~/handoffs --include='*.md'`.
3. What it holds, by top-level folder and by file type, and whether a login file or a database copy is inside. List those by name, size and mode; leave their contents unread.

`group:small-work-folders` names the folders from 10 MiB up to the size that gives a folder its own row; its reason holds the evidence for each, and the same three facts apply. `remove.py` refuses them.

A git bundle in such a folder that is not in `group:bundle-copies` holds a commit GitHub did not confirm, changed within 24 hours, is in use, or is named by a document or a running agent. `git bundle list-heads FILE` prints the commit of each branch in it. Say which are missing from a merged pull request, and keep the bundle unless Omer names it, because it can be the only copy.

For a finished task, recommend deleting the capture output and keeping everything else, because the handoff cites the logs and reports while a rerun makes the captures again. Work in this order:

1. Find the checkouts: `git -C FOLDER rev-parse --show-toplevel` prints one when FOLDER itself sits in a checkout, and `find FOLDER -name .git` lists the ones inside it. In a checkout a `.png` or `.pdf` can be a tracked source file, so its files go only through git (`git -C CHECKOUT clean -ndX` lists what git ignores), and each SUB below lies outside every checkout.
2. Show Omer the count and size of each capture type in each SUB. The types he can name are `CAPTURE` in `config.py`.
3. Build the list once, with one `-iname` for each type he named and no other, here `.png` and `.webm`:

```
find FOLDER/SUB -type f \( -iname '*.png' -o -iname '*.webm' \) -print0 > LIST
```

4. Read the list before anything goes: its count per type against what he approved, the folders it reaches, and the file names in each:

```
tr '\0' '\n' < LIST | sed 's/.*\.//' | sort | uniq -c
xargs -0 -a LIST dirname | sort | uniq -c
tr '\0' '\n' < LIST
```

   A folder of numbered frames or per-step screenshots is capture output. A file that is a result, such as a final image, an export or a report, stays whether or not a document names it; write the list again without it (`grep -zv`) and read it again.
5. Delete from the list you read, in a command of its own:

```
xargs -0 -a LIST rm -f --
```

A file of any other type stays unless Omer names it after seeing what it is: a `.jsonl`, `.html`, database or source file can be the run's only record. A folder Omer keeps gets a leave entry on that host: `learn.py leave PATH REASON`.

## Copied login files

`group:login-copies` lists files named `auth.json` or `.credentials.json` in the folders where agents keep run output. An agent that tests a CLI with a scratch config home copies the login there, and the copy stays valid as long as the login does. Report each file by path, size and mode, and the run it belongs to; leave its contents unread. Recommend deleting the copied config home once no process uses it (`holders.py PATH`) and the run's results sit outside it.

## Transcripts

The leave row `Agent transcripts last written 30+ days ago` gives each store's total and how much of it is that old, and Claude Code's own `cleanupPeriodDays`. Keep transcripts by default. Handoffs can depend on them for evidence. When Omer asks for an age cut, report by age band (under 14 days, 14 to 30, over 30), split main transcripts from `subagents/` and `tool-results/`, and count the files whose session ID a handoff names (`grep -rhoE '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' ~/handoffs --include='*.md' | sort -u`). A session that still runs keeps its transcript whatever its age.

## Unreadable directories

The survey's line that counts the unreadable directories, above `Full list`, says who owns them. Root-owned `systemd-private-*` folders belong to services and are small; leave them. Files owned by a subordinate uid are container storage; read them with `podman unshare`.

## Other rows

A row whose class has no section above is on look for the cause its reason gives:

- `Trash when named` (`group:swap`, `group:backups`, an old file of Omer's, container storage in a backed-up home): list the paths with size and date. For a swap file or a backup, say whether the file it belongs to still exists and which of the two is newer, because the swap file or backup can hold the only copy of some text.
- `in use`, `changed` within its window, or `protected`: a path that is otherwise a delete row. Name the process, the change or the rule that holds it. For the first two recommend a new survey once the work has ended, which offers the path again.
- `belongs to another user`: name the owner and the path, and leave the removal to Omer.
- A `versions/` folder or a clonedeps repository: the reason names the condition for deletion. Check that condition: which command or project still uses the folder.
- `Brave`: a browser setting, with nothing to delete. Report what the row says about it.
- `unlisted`: find what wrote it, when it last changed, which process uses it (`python3 ~/.claude/skills/disk-cleanup/scripts/holders.py PATH`) and how its contents come back. `remove.py` refuses it, so it goes by hand once Omer names it.
- A reason that quotes a failed command: that tool's space was not measured. Report the error and what would fix it.
