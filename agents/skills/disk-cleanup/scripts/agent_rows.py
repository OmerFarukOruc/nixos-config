"""Rows for what coding agents leave outside /tmp; tables.json lists each class's paths.

agent_groups() returns groups of paths: empty folders of ended sessions and
empty worktree parents, tool versions older than the newest ones, old log
files, leftovers found by name, and copied login files. survey.py drops the
members a process uses and estimates the delete groups, as for every group.
describe_work_folders() says what an unlisted agent work folder holds, and
transcript_rows() reports the transcript stores by age.
"""

import glob
import json
import os
import re
import stat
import time

from activity import live_sessions, open_items
from config import (
    AGENTS_TMP,
    CAPTURE,
    FLOOR,
    JUNK,
    KEEP_VERSIONS,
    LEFTOVERS,
    LOGIN_DEPTH,
    LOGIN_FILES,
    OLD_LOGS,
    OLD_VERSIONS,
    RECENT,
    SESSION_DIRS,
    STALE,
    TRANSCRIPTS,
    WORK_FOLDERS,
    WORKSPACE,
    WORKTREES,
)
from holders import HOME, tilde
from measure import walk_tree
from rows import Row, day, size

VERSION = re.compile(r"\d+(?:\.\d+)+")
TMP_PID = re.compile(r"\.tmp\.(\d+)\.")
SKIP = {".git", "node_modules"}


def agent_groups() -> list[Row]:
    found = {"group:agent-empty-dirs": empty_dirs(), "group:old-versions": old_versions(),
             "group:old-logs": old_logs(), "group:agent-leftovers": leftovers(),
             "group:login-copies": login_copies()}
    rows = []
    for group, members in found.items():
        if members:
            kind, window, how, reason = JUNK[group]
            rows.append(Row(group, kind, reason, window=window, how=how, members=members,
                            alloc=sum(members.values())))
    return rows


def _entries(folder: str) -> list[os.DirEntry]:
    try:
        return list(os.scandir(folder))
    except OSError:
        return []


def _empty_since(path: str, cutoff: float) -> bool:
    try:
        return not os.listdir(path) and os.lstat(path).st_ctime <= cutoff
    except OSError:
        return False


def empty_dirs() -> dict[str, int]:
    """Empty session folders no live session owns, and empty folders directly under WORKTREES.

    Claude Code makes `session-env/<session ID>` and `tasks/<session ID>` for a
    session and leaves them when it ends; several config homes can link to one
    folder, so each is read once by its real path. `wt remove` leaves the
    `worktrees/<repo>` folder when it removes a repo's last worktree.
    """
    live, cutoff = {s.sid for s in live_sessions()}, time.time() - RECENT
    folders = {os.path.realpath(f"{home}/{sub}") for home in glob.glob(f"{HOME}/.claude*") for sub in SESSION_DIRS}
    return {e.path: 0 for folder in sorted(folders | {WORKTREES}) for e in _entries(folder)
            if e.name not in live and e.is_dir(follow_symlinks=False) and _empty_since(e.path, cutoff)}


def old_versions() -> dict[str, int]:
    """Every version folder in an OLD_VERSIONS folder except the newest KEEP_VERSIONS.

    A version a process still runs drops out in survey.py, with every other member in use.
    """
    out = {}
    for key in OLD_VERSIONS:
        versions = sorted((e.path for e in _entries(os.path.expanduser(key))
                           if e.is_dir(follow_symlinks=False) and VERSION.fullmatch(e.name)),
                          key=lambda p: tuple(map(int, os.path.basename(p).split("."))))
        out |= dict.fromkeys(versions[:-KEEP_VERSIONS], 0)
    return out


def old_logs() -> dict[str, int]:
    cutoff, out = time.time() - JUNK["group:old-logs"].window, {}
    for key in OLD_LOGS:
        for e in _entries(os.path.expanduser(key)):
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_ctime <= cutoff:
                out[e.path] = st.st_blocks * 512
    return out


def leftovers() -> dict[str, int]:
    """Paths that match a LEFTOVERS pattern and have not changed within the group's window.

    A name such as `.claude.json.tmp.<pid>.<random>` holds the pid of the process that wrote it; a pid that still
    runs keeps the file.
    """
    cutoff, out = time.time() - JUNK["group:agent-leftovers"].window, {}
    for pattern in LEFTOVERS:
        for path in glob.glob(os.path.expanduser(pattern)):
            pid = TMP_PID.search(os.path.basename(path))
            if os.path.islink(path) or (pid and os.path.exists(f"/proc/{pid[1]}")):
                continue
            if walk_tree(path).changed <= cutoff:
                out[path] = 0
    return out


def login_copies() -> dict[str, int]:
    """Login files in the folders where agents keep run output, LOGIN_DEPTH folders deep.

    A tool keeps its own login directly in its data folder, such as `~/.local/share/<tool>/auth.json`, so under
    `~/.local/share` only a file two or more folders down counts: a config home an agent copied for a test run.
    """
    roots = [(p, 0) for p in (*WORK_FOLDERS, AGENTS_TMP)]
    roots += [(e.path, 0) for tool in _entries(f"{HOME}/.local/share") if tool.is_dir(follow_symlinks=False)
              for e in _entries(tool.path) if e.is_dir(follow_symlinks=False)]
    out = {}
    while roots:
        top, depth = roots.pop()
        for e in _entries(top):
            if e.is_dir(follow_symlinks=False):
                if e.name not in SKIP and depth < LOGIN_DEPTH:
                    roots.append((e.path, depth + 1))
            elif e.name in LOGIN_FILES and e.is_file(follow_symlinks=False):
                out[e.path] = e.stat(follow_symlinks=False).st_blocks * 512
    return out


def work_folder(path: str) -> bool:
    """A folder directly in a WORK_FOLDERS folder, in WORKSPACE, or on the Desktop; never WORKSPACE or WORKTREES."""
    parent = os.path.dirname(path)
    return (os.path.isdir(path) and path not in (WORKSPACE, WORKTREES)
            and (parent in WORK_FOLDERS or parent in (WORKSPACE, f"{HOME}/Desktop")))


def work_evidence(path: str) -> str:
    """When an agent's work folder was last written, whether its TASKS.md is done, and its capture output.

    Capture output is screenshots, PDFs, traces, and archives (CAPTURE) that a
    rerun of the task makes again, while its text results stay. A file with
    a hard link elsewhere frees nothing, so it does not count.
    """
    written, capture, tasks, items, now = 0.0, 0, 0, 0, time.time()
    for top, dirs, files in os.walk(path):
        dirs[:] = [d for d in dirs if d not in SKIP]
        for name in files:
            try:
                st = os.lstat(os.path.join(top, name))
            except OSError:
                continue
            written = max(written, min(st.st_mtime, now))
            if os.path.splitext(name)[1].lower() in CAPTURE and st.st_nlink == 1:
                capture += st.st_blocks * 512
            if name == "TASKS.md":
                tasks, items = tasks + 1, items + open_items(os.path.join(top, name))
    parts = [f"an agent's work folder, last written {day(written)}" if written else "an agent's work folder",
             "no `TASKS.md`" if not tasks else f"`TASKS.md` has {items} open item{'s' * (items != 1)}" if items
             else "every `TASKS.md` item is ticked"]
    if capture >= FLOOR:
        parts.append(f"{size(capture)} is capture output, which a rerun makes again while the text results stay")
    return "; ".join(parts)


def describe_work_folders(rows: dict[str, Row]) -> None:
    for path, row in rows.items():
        if row.kind == "look" and row.reason.startswith("unlisted") and work_folder(path):
            row.reason += f"; {work_evidence(path)}"


def cleanup_days() -> int | None:
    """Claude Code's `cleanupPeriodDays`, after which it removes its own transcripts."""
    try:
        with open(f"{HOME}/.claude/settings.json") as f:
            days = json.load(f).get("cleanupPeriodDays")
    except (OSError, ValueError, AttributeError):
        return None
    return days if isinstance(days, int) else None


def transcript_rows() -> list[Row]:
    """One leave row: what each transcript store holds, and how much of it was last written STALE or longer ago.

    Handoffs name sessions by ID and later sessions read old transcripts, so
    the stores stay; the row gives Omer the size an age cut would free.
    """
    cutoff, parts, old_total = time.time() - STALE, [], 0
    for key, label in TRANSCRIPTS.items():
        total = old = 0
        for top, _, files in os.walk(os.path.expanduser(key)):
            for name in files:
                try:
                    st = os.lstat(os.path.join(top, name))
                except OSError:
                    continue
                total += st.st_blocks * 512
                old += st.st_blocks * 512 if st.st_mtime <= cutoff else 0
        if total:
            parts.append(f"{label} `{tilde(os.path.expanduser(key))}` {size(old)} of {size(total)}")
            old_total += old
    if not parts:
        return []
    days = cleanup_days()
    own = f"Claude Code removes its own after {days} days (`cleanupPeriodDays`)" if days else \
        "Claude Code's `cleanupPeriodDays` is unset"
    stay = "handoffs name sessions and later sessions read them, so an age cut is Omer's choice"
    return [Row("Agent transcripts last written 30+ days ago", "leave", "; ".join([*parts, own, stay]),
                alloc=old_total)]
