# Investigating a look row

A look row goes only after Omer has seen its evidence and a later message names it. Investigate read-only, then report for each row: what it is, the evidence (age, what uses it, what comes back and what does not), a recommendation, and what the deletion costs. One question follows the report.

Contents: [Nix store rows](#nix-store-rows), [Podman and Docker](#podman-and-docker), [Package stores](#package-stores), [Backups and archived homes](#backups-and-archived-homes), [`/tmp/agents` folders](#tmpagents-folders), [Unreadable directories](#unreadable-directories).

## Nix store rows

- `Old system generations`: each generation is a rollback point. Keep the booted one (`readlink /run/booted-system`), because the running kernel's modules load from it. Before choosing how many to keep, read the host's bootloader generation limit and any retention service in its configuration. `sudo -n nix-env -p /nix/var/nix/profiles/system --delete-generations N...` removes them, then `nix-collect-garbage`.
- `Nix GC roots in project folders`: devenv and direnv pin each shell and each `.devenv/machine-plans/plan-*` folder with a symlink into `/nix/store`, and nothing removes the links. A project is idle when its files, git index and `HEAD` have not changed for 30 days and no process works in it (`readlink /proc/*/cwd`). Remove an idle project's store links under `.devenv` and `.direnv` (keep `.devenv/state`), and every machine plan older than 7 days that is not the newest of its machine. Where `devenv-roots-sweep` is installed, `devenv-roots-sweep --dry-run` lists exactly this and its weekly timer does it. Then run `nix-collect-garbage`.
- Dead paths (store paths no root keeps) accumulate between daily collections; builds since the last one can leave tens of GiB. `nix-store --gc --print-dead` takes minutes. After Omer approves, `nix-collect-garbage` removes them: it is the job the daily timer runs, and its last line prints the GiB freed. The sizes the survey shows for roots are estimates.

## Podman and Docker

- Files of a rootless engine belong to a subordinate uid, so the survey cannot read them as you. `podman unshare du -sh PATH` reads them.
- When the survey says `podman` is not on PATH, call a binary by its path (`ls -d /nix/store/*-podman-[0-9]*/bin/podman`; newest version) with `PATH=/run/wrappers/bin:$PATH`, because it needs the setuid `newuidmap`. Check that `CONTAINER_HOST` and `CONTAINER_CONNECTION` are unset and that `podman info --format '{{.Store.GraphRoot}}'` prints the path the survey named, so the command acts on this host's storage. Gather `system df`, `ps -a`, `images` and `volume ls`: names, ages, and whether any container runs.
- `podman system prune -a --volumes -f` removes every stopped container, unused image, unused volume, and also unused pods and networks and the build cache, in one command (`man podman-system-prune`). Run it only after Omer approves all of those; list pods and networks (`podman pod ls`, `podman network ls`) beside the other evidence. A volume's data does not come back; say what each volume held.
- Docker: `docker system df` and `docker images` size what the survey could not (it prints "layer graph could not be read" for such an image). `docker builder prune -a -f` costs only rebuild time. `docker rmi` of a local build tag (such as `ci-*`) costs a rebuild; a pulled base image costs a pull.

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

## Unreadable directories

The survey's last line says who owns them. Root-owned `systemd-private-*` folders belong to services and are small; leave them. Files owned by a subordinate uid are container storage; read them with `podman unshare`.
