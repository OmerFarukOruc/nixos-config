# Investigating a look row

A look row goes only after Omer has seen its evidence and a later message names it. Investigate read-only, then report for each row: what it is, the evidence (age, what uses it, what comes back and what does not), a recommendation, and what the deletion costs. One question follows the report.

Contents: [Nix store rows](#nix-store-rows), [Podman and Docker](#podman-and-docker), [Work containers and snapshot images](#work-containers-and-snapshot-images), [Package stores](#package-stores), [Backups and archived homes](#backups-and-archived-homes), [`/tmp/agents` folders](#tmpagents-folders), [Agent work folders](#agent-work-folders), [Copied login files](#copied-login-files), [Transcripts](#transcripts), [Unreadable directories](#unreadable-directories).

Before you quote what a deletion frees, check for hard links: `find PATH -type f -links 1 -printf '%s\n' | awk '{s+=$1} END{print s}'` sums the files only this path holds. On devbox on 15-12-2026 a 583 MB `node_modules` freed almost nothing, because pnpm links each file from its store, and a hard-link copy of 43 scratch folders freed 8.7 GiB against an estimate of 7.4 GiB, because the originals had expired in between. Report the `df` reading before and after each deletion beside the estimate.

## Nix store rows

- `Old system generations`: each generation is a rollback point. Keep the booted one (`readlink /run/booted-system`), because the running kernel's modules load from it. Before choosing how many to keep, read the host's bootloader generation limit and any retention service in its configuration. `sudo -n nix-env -p /nix/var/nix/profiles/system --delete-generations N...` removes them, then `nix-collect-garbage`.
- `Nix GC roots in project folders`: devenv and direnv pin each shell and each `.devenv/machine-plans/plan-*` folder with a symlink into `/nix/store`, and nothing removes the links. A project is idle when its files, git index and `HEAD` have not changed for 30 days and no process works in it (`readlink /proc/*/cwd`). Remove an idle project's store links under `.devenv` and `.direnv` (keep `.devenv/state`), and every machine plan older than 7 days that is not the newest of its machine. Where `devenv-roots-sweep` is installed, `devenv-roots-sweep --dry-run` lists exactly this and its weekly timer does it. Then run `nix-collect-garbage`.
- Dead paths (store paths no root keeps) accumulate between daily collections; builds since the last one can leave tens of GiB. `nix-store --gc --print-dead` takes minutes. After Omer approves, `nix-collect-garbage` removes them: it is the job the daily timer runs, and its last line prints the GiB freed. The sizes the survey shows for roots are estimates.

## Podman and Docker

- Files of a rootless engine belong to a subordinate uid, so the survey cannot read them as you. `podman unshare du -sh PATH` reads them.
- When the survey says `podman` is not on PATH, call a binary by its path (`ls -d /nix/store/*-podman-[0-9]*/bin/podman`; newest version) with `PATH=/run/wrappers/bin:$PATH`, because it needs the setuid `newuidmap`. Check that `CONTAINER_HOST` and `CONTAINER_CONNECTION` are unset and that `podman info --format '{{.Store.GraphRoot}}'` prints the path the survey named, so the command acts on this host's storage. Gather `system df`, `ps -a`, `images` and `volume ls`: names, ages, and whether any container runs.
- `podman system prune -a --volumes -f` removes every stopped container, unused image, unused volume, and also unused pods and networks and the build cache, in one command (`man podman-system-prune`). Run it only after Omer approves all of those; list pods and networks (`podman pod ls`, `podman network ls`) beside the other evidence. A volume's data does not come back; say what each volume held.
- A named Podman volume stays on look whatever its age. Show what it holds before Omer chooses: `podman unshare ls "$(podman volume inspect -f '{{.Mountpoint}}' NAME)"` lists it and `podman unshare du -sm` sizes it; `podman ps -a --filter volume=NAME` shows whether a container uses it. Name database files and login files by name and size only. On devbox on 15-12-2026, 13 named test volumes from November held an empty config folder for each agent CLI and a test database under 1 MiB; Omer deleted them with `podman volume rm NAME`, one name at a time.
- Docker: `docker system df` and `docker images` size what the survey could not (it prints "layer graph could not be read" for such an image). `docker builder prune -a -f` costs only rebuild time. `docker rmi` of a local build tag (such as `ci-*`) costs a rebuild; a pulled base image costs a pull.

## Work containers and snapshot images

`group:docker-work-containers` holds stopped containers whose name starts with a `work_containers` prefix of `tables.json`, such as an Amp orb (`amp-<thread ID>`). Each keeps a repository checkout in its own layer, so its age says nothing about whether it can go. Check each one, then report one line per container with its size:

1. Start it, read the git state of every checkout inside, and stop it again. For an orb the checkout is `/home/user/workspace/repo`; `docker exec NAME find / -maxdepth 4 -name .git -not -path '/proc/*'` finds others, such as one under `/tmp`.
2. In each checkout read `git status --short | wc -l` (changed files), `git log --oneline --branches --not --remotes | wc -l` (unpushed commits), and `git stash list | wc -l`.
3. A container where all three are 0 in every checkout is clean: `docker rm NAME` loses nothing a remote lacks. A container with any other count holds work; list its branch, changed files and unpushed commits, and leave it until Omer decides.

A container that does not start counts as holding work. On devbox on 15-12-2026, 29 of 35 exited orbs were clean and freed 28.0 GiB; the other 6 held a dirty tree, a stash, or 14 to 19 unpushed commits.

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

The row's reason names an open `TASKS.md` or unpushed repository. Read the folder's `TASKS.md` and any `REPORT.md`, and report what is unfinished. An open item means a session may resume the work, so the folder stays until Omer says it is done.

## Agent work folders

A folder directly in `~/handoffs`, `~/agent-runs`, `~/agent-reports`, the workspace or the Desktop that no table lists gets its evidence in the row: when it was last written, whether its `TASKS.md` has open items, and how much of it is capture output (screenshots, PDFs, traces, recordings, archives). Add three facts before recommending:

1. Whether the task ended: the owner's transcript (`find ~/.claude/projects -maxdepth 2 -name '*<last 8 of the ID in the folder name>.jsonl'`) and the merged PR or closed issue its `TASKS.md` names.
2. Which handoffs name it: `grep -rlF NAME ~/handoffs --include='*.md'`.
3. What it holds, by top-level folder and by file type, and whether a login file or a database copy is inside. List those by name, size and mode; leave their contents unread.

For a finished task, recommend deleting the capture output and keeping the text results, because the handoff cites the logs and reports while a rerun makes the captures again. Write the file list first and delete from it:

```
find FOLDER/SUB -type f ! \( -name '*.md' -o -name '*.log' -o -name '*.json' -o -name '*.txt' -o -name '*.tsv' -o -name '*.csv' \) -print0 > LIST
xargs -0 -a LIST rm -f --
```

On devbox on 15-12-2026 this took 31,381 files and 2.4 GiB out of one handoff folder and left its 541 text results. A folder Omer keeps gets a leave entry on that host: `learn.py leave PATH REASON`.

## Copied login files

`group:login-copies` lists files named `auth.json` or `.credentials.json` in the folders where agents keep run output. An agent that tests a CLI with a scratch config home copies the login there, and the copy stays valid as long as the login does. Report each file by path, size and mode, and the run it belongs to; leave its contents unread. Recommend deleting the copied config home once no process uses it (`holders.py PATH`) and the run's results sit outside it.

## Transcripts

The leave row `Agent transcripts last written 30+ days ago` gives each store's total and how much of it is that old, and Claude Code's own `cleanupPeriodDays`. They stay by default: on 15-12-2026 the handoffs on devbox named 605 session IDs, a dataset had been mined from the transcripts a week earlier, and a three-day-old transcript identified the command behind a disk problem. When Omer asks for an age cut, report by age band (under 14 days, 14 to 30, over 30), split main transcripts from `subagents/` and `tool-results/`, and count the files whose session ID a handoff names (`grep -rhoE '[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}' ~/handoffs --include='*.md' | sort -u`). A session that still runs keeps its transcript whatever its age.

## Unreadable directories

The survey's last line says who owns them. Root-owned `systemd-private-*` folders belong to services and are small; leave them. Files owned by a subordinate uid are container storage; read them with `podman unshare`.
