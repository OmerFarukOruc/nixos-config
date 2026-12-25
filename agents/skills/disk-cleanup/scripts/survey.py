#!/usr/bin/env python3
"""Measure disk use on this host and print the disk-cleanup proposal.

Prints Markdown: the pool line, then the delete, look, and leave tables, with
look and leave capped for a phone screen, then a "Skill updates" section when
a learn.py rule fires. Writes every row, uncapped, with allocated, exclusive,
shared, and expected-drop bytes and each group's paths, to
$TMPDIR/disk-cleanup/survey.md, the same rows as JSON to survey.json beside it
for remove.py, and a run record for learn.py. Reads only: du, also as the
owner of another user's home through `sudo -n -u`, /proc, FIEMAP, which
first writes a file's unwritten data to disk, SQLite file headers, TASKS.md
files, the documents in ~/handoffs, ~/agent-runs, plans folders, and
/tmp/agents, git status, rev-list, cat-file, ls-files, bundle list-heads, and worktree list, GitHub through `gh api` and git ls-remote, docker and its socket,
Claude Code session files, the system profile links, nix-store --gc --print-roots (which also drops root links with no target) and nix path-info, /sys/fs/btrfs, stat,
and df.

A delete row's "Frees" is the expected `df` drop, from the facts of the
filesystem each path is on (filesystem()). `du` and `btrfs filesystem du`
count a compressed extent at its uncompressed size, so on a zstd mount the
estimate compresses each compressed extent again at the mount's zstd level
in 128 KiB chunks. Extents shared with another file, reflink, or snapshot
free nothing, and neither does a file with a hard link outside the path. On
btrfs, metadata counts too: inline file data plus the type's inode_metadata
bytes per inode, times the copies its metadata profile keeps, 2 for DUP.
ext4 allocates its inode tables at mkfs, so a delete there frees its file
data and directory blocks only.

A look or leave row names each SQLite file in it whose free pages, the space
a VACUUM returns, reach the floor.

A group row, such as `group:stale-cache`, gathers the paths under the floor
that one rule finds; remove.py checks and removes each of them on its own.
"""

import argparse
import dataclasses
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

from activity import approve_plan
from agent_rows import (
    agent_groups,
    claim,
    describe_work_folders,
    small_work_folders,
    transcript_rows,
)
from classify import (
    build_rows,
    date_tmp,
    demote_used,
    estimate,
    junk_rows,
    leave_paths,
    not_yours,
    note_sqlite,
    protected,
    scanned_engine_root,
    split_trash,
    trash_rows,
    worktree_rows,
)
from config import (
    AREAS,
    DELETE,
    DELETE_BY_COMMAND,
    LEAVE,
    NEEDS_PASSWORD,
    OUT_DIR,
    SURVEY_FORMAT,
    TMP_DIRS,
)
from docker import Engine, docker, engine_root_rows
from holders import HOME, inside, users
from host_rows import boot_rows, brave_rows, home_rows, nix_rows, side_rows
from learn import record, section, updates
from measure import area_walk, name_walk, scan
from nixroots import nix_root_rows
from podman import podman
from report import full_table, pool_line, proposal


def main() -> int:
    parser = argparse.ArgumentParser(description="Measure disk use and print the disk-cleanup proposal.")
    parser.add_argument("--plan", metavar="FILE", help="an approved plan, which keeps none of the paths it names")
    args = parser.parse_args()
    try:
        plan = approve_plan(args.plan) if args.plan else None
    except ValueError as e:
        parser.error(str(e))
    dock, pod = docker(), podman()
    if pod.root and pod.root == dock.root:
        pod = Engine(None, None, list)
    root, pod_root = scanned_engine_root(dock.root), scanned_engine_root(pod.root)
    prune = ({os.path.expanduser(k) for k in (*DELETE, *DELETE_BY_COMMAND, *LEAVE)}
             | {a for a in AREAS if inside(a, HOME)} | {r for r in (root, pod_root) if r})
    with ThreadPoolExecutor(max_workers=8) as pool:
        side = [pool.submit(side_rows, label, f) for label, f in (
            ("Docker", dock.source), ("Podman", pod.source), ("Nix store", nix_rows),
            ("Nix roots", nix_root_rows), ("Transcripts", transcript_rows),
            ("Boot", boot_rows), ("Brave", brave_rows))]
        header = pool.submit(pool_line, dock.root, pod.root)
        others = [f"/home/{u}" for u in os.listdir("/home") if f"/home/{u}" != HOME]
        homes = pool.submit(home_rows, [p for p in others if not os.access(p, os.R_OK | os.X_OK)])
        names = pool.submit(name_walk, prune)
        areas = pool.submit(area_walk)
        sizes, unreadable = scan()
        root_rows = (engine_root_rows(sizes, root) if root else []) + (
            engine_root_rows(sizes, pod_root, "Podman") if pod_root else [])
        found, stale_files = names.result()
        rows = build_rows(sizes, stale_files) | {r.path: r for r in root_rows}
        note_sqlite(sizes, rows)
        split_trash(rows, sizes)
        describe_work_folders(rows)
        leaves = leave_paths(rows.values(), root, pod_root)
        stale, empties = areas.result()
        orphans = worktree_rows(rows)
        agents = agent_groups()
        taken = [p for g in orphans + agents if g.kind == "delete" for p in g.members]
        groups = junk_rows(rows, stale, list(empties), found, leaves, taken) + trash_rows() + orphans + agents
        cands = [r for r in rows.values() if r.kind == "delete"]
        tmp = [r for r in rows.values()
               if r.kind == "look" and os.path.dirname(r.path) in TMP_DIRS]
        held = users([r.path for r in cands + tmp] + [p for g in groups for p in g.members]
                     + list(set(empties.values())))
        demote_used(cands, held, leaves)
        for g in groups:
            g.members = {p: b for p, b in g.members.items()
                         if not held[p] and not held.get(empties.get(p), ()) and not not_yours(p, g.how)
                         and not protected(p, leaves)}
            g.alloc = sum(g.members.values())
        groups = [g for g in groups if g.members]
        for g in agents:
            if g.kind == "delete":
                claim(rows, g.members)
        cands, tmp = ([r for r in rs if rows.get(r.path) is r] for rs in (cands, tmp))
        estimate([r for r in cands + groups if r.kind == "delete"])
        date_tmp(tmp, held)
    home_leaves, locked_homes = homes.result()
    small = small_work_folders(rows)
    everything = list(rows.values()) + groups + ([small] if small else []) + [r for f in side for r in f.result()] + home_leaves
    lists = {k: sorted((r for r in everything if r.kind == k),
                       key=lambda r: -(r.frees if k == "delete" else r.alloc))
             for k in ("delete", "look", "leave")}
    locked = NEEDS_PASSWORD + locked_homes

    generated = time.time()
    ordered = lists["delete"] + lists["look"] + lists["leave"]
    os.makedirs(OUT_DIR, exist_ok=True)
    full = os.path.join(OUT_DIR, "survey.md")
    with open(full, "w", errors="backslashreplace") as f:  # a path that is not UTF-8 shows its bytes escaped
        f.write("\n".join(full_table(ordered)) + "\n")
    with open(os.path.join(OUT_DIR, "survey.json"), "w") as f:
        json.dump({"format": SURVEY_FORMAT, "generated": generated, "docker_host": dock.host, "docker_root": dock.root,
                   "podman_root": pod.root, "plan": plan,
                   "rows": [dataclasses.asdict(r) for r in ordered]}, f)
    absent = [k for k in (*DELETE, *DELETE_BY_COMMAND, *LEAVE) if not os.path.lexists(os.path.expanduser(k))]
    record("survey", {"time": generated, "absent": absent,
                      "rows": [{"path": r.path, "kind": r.kind, "frees": r.frees} for r in ordered]})

    print(proposal(lists, header.result(), locked, unreadable, section(updates()), full))
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(errors="backslashreplace")  # a path that is not UTF-8 shows its bytes escaped
    sys.exit(main())
