"""Rows for what coding agents leave outside /tmp; tables.json lists each class's paths.

agent_groups() returns groups of paths: empty folders of ended sessions and
empty worktree parents, tool versions older than the newest ones, old log
files, leftovers found by name, and copied login files. survey.py drops the
members a process uses and estimates the delete groups, as for every group.
A folder reached through a symlink is skipped (plain), and so is a path a
delete or leave entry already decides (listed); the empty session folders
are the one exception, because they sit in a config home, which is a leave
path; an entry below the config home still decides them. members_now() and
owner_alive() are remove.py's second look at a member.
describe_work_folders() says what an unlisted agent work folder holds, and
transcript_rows() reports the transcript stores by age.
"""

import glob
import json
import os
import re
import stat
import time
from collections.abc import Callable

from activity import (
    UUID,
    live_sessions,
    open_items,
    recent_codex_threads,
    session_mentions,
    unfinished,
)
from config import (
    CAPTURE,
    CLAUDE_TMP,
    DELETE,
    DELETE_BY_COMMAND,
    FLOOR,
    JUNK,
    KEEP_VERSIONS,
    LEAVE,
    LEFTOVERS,
    LOGIN_DEPTH,
    LOGIN_FILES,
    OLD_LOGS,
    OLD_VERSIONS,
    RECENT,
    SESSION_DIRS,
    SMALL_FLOOR,
    STALE,
    STORE_PARENTS,
    TRANSCRIPTS,
    WORK_FOLDERS,
    WORKSPACE,
    WORKTREES,
)
from git_rows import bundle_copies, finished_worktrees
from git_rows import forget as forget_git
from holders import HOME, inside, tilde
from measure import dead_link, lstat_tree, walk_tree
from rows import Row, day, size

VERSION = re.compile(r"\d+(?:\.\d+)+")
TMP_PID = re.compile(r"\.tmp\.(\d+)(?:\.|$)")
TASKS_NAME = re.compile(r"session-([0-9a-f]{8})")
SKIP = {".git", "node_modules"}
PROJECT_FILES = ("package.json", "pnpm-workspace.yaml", "node_modules")


def agent_groups() -> list[Row]:
    rows = []
    for group, find in FINDERS.items():
        members = find()
        if members and (group in NAMED_KEEPS or group == "group:claude-session-tmp"):
            named = session_mentions(sorted(members))
            members = {p: b for p, b in members.items() if p not in named}
        if members:
            kind, window, how, reason = JUNK[group]
            rows.append(Row(group, kind, reason, window=window, how=how, members=members,
                            alloc=sum(members.values())))
    return rows


def plain(path: str) -> bool:
    """Whether no part of path is a symlink, so the path is where its name says."""
    return os.path.realpath(path) == os.path.abspath(path)


def listed(path: str, below: str | None = None) -> bool:
    """Whether path sits in a delete or leave entry, which then decides it; with below, only an entry under that folder.

    An entry counts under the name the table gives it and under the folder that name links to.
    """
    keys = {form(os.path.expanduser(k)) for k in (*DELETE, *DELETE_BY_COMMAND, *LEAVE)
            for form in (os.path.abspath, os.path.realpath)}
    return any(inside(path, k) and (below is None or (k != below and inside(k, below))) for k in keys)


def session_runs(name: str) -> bool:
    """Whether a folder name is the ID of a running session, or `session-` and the first or last 8 characters of one."""
    ids = {s.sid for s in live_sessions()} | {t for t, _ in recent_codex_threads()}
    short = TASKS_NAME.fullmatch(name)
    return name in ids or bool(short and any(short[1] in (i[:8], i[-8:]) for i in ids))


def owner_alive(path: str) -> str | None:
    """Why a path stays at removal: a live session has its ID as the folder's name, or the pid in its name runs."""
    name, parent = os.path.basename(path), os.path.dirname(path)
    if (os.path.basename(parent) in SESSION_DIRS or os.path.dirname(parent) == CLAUDE_TMP) and session_runs(name):
        return "a live session owns it"
    if (pid := TMP_PID.search(name)) and os.path.exists(f"/proc/{pid[1]}"):
        return f"pid {pid[1]} runs"
    return None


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


def _hollow_since(path: str, cutoff: float) -> bool:
    """Whether path holds nothing but folders, at any depth, and none of them changed after cutoff."""
    return all(names is not None and st.st_ctime <= cutoff for _, st, names in lstat_tree(path))


def empty_dirs() -> dict[str, int]:
    """Empty session folders no live session owns, hollow Codex chats, and empty folders directly under WORKTREES.

    Codex makes `~/Documents/Codex/<date>/<chat>` with empty `outputs` and `work` folders for a chat.
    Claude Code makes `session-env/<session ID>` and `tasks/session-<8 characters of the ID>` for a
    session and leaves them when it ends; several config homes can link to one
    folder, so each is read once by its real path, and only when that path
    is a session folder directly in a config home that is itself no link.
    `wt remove` leaves the `worktrees/<repo>` folder when it removes a
    repo's last worktree. An entry below the config home or the workspace
    that covers a folder still decides it.
    """
    cutoff = time.time() - RECENT
    homes = {p for p in glob.glob(f"{HOME}/.claude*") if os.path.isdir(p) and plain(p)}
    folders = {os.path.realpath(f"{home}/{sub}") for home in homes for sub in SESSION_DIRS}
    bases = {f: os.path.dirname(f) for f in folders
             if os.path.dirname(f) in homes and os.path.basename(f) in SESSION_DIRS}
    if plain(WORKTREES):
        bases[WORKTREES] = WORKSPACE
    out = {e.path: 0 for folder, base in sorted(bases.items()) for e in _entries(folder)
           if not session_runs(e.name) and e.is_dir(follow_symlinks=False) and _empty_since(e.path, cutoff)
           and not listed(e.path, base)}
    chats = glob.glob(f"{HOME}/Documents/Codex/[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/*")
    return out | {p: 0 for p in sorted(chats) if plain(p) and _hollow_since(p, cutoff) and not listed(p)}


def session_tmp() -> dict[str, int]:
    """Each session's folder in a project folder of CLAUDE_TMP, when the session ended and nothing changed for RECENT.

    One that holds unfinished work, or that a document names, stays, as every other folder in /tmp does.
    """
    cutoff, out = time.time() - RECENT, {}
    for project in _entries(CLAUDE_TMP) if plain(CLAUDE_TMP) else []:
        if not project.name.startswith("-") or not project.is_dir(follow_symlinks=False):
            continue
        for e in _entries(project.path):
            if UUID.fullmatch(e.name) and e.is_dir(follow_symlinks=False) and not session_runs(e.name):
                tree = walk_tree(e.path)
                if tree.changed <= cutoff and not tree.socket and not unfinished(e.path):
                    out[e.path] = tree.alloc
    return out


def projects_gone(store: str) -> bool:
    """Whether the pnpm store names projects and each is gone; False when a part of the lists cannot be read."""
    try:
        lists = [os.path.join(v.path, "projects") for v in os.scandir(store) if re.fullmatch(r"v\d+", v.name)]
        links = [e.path for d in lists for e in os.scandir(d)]
    except OSError:
        return False
    return bool(links) and all(map(dead_link, links))


def pnpm_stores() -> dict[str, int]:
    """Each `.pnpm-store` in a STORE_PARENTS folder whose projects are all gone.

    pnpm links each project that uses a store in `<store>/v<n>/projects`, but not the project that holds the store
    itself. A store in a project folder, and one that names no project, such as one an older pnpm made, prove nothing
    and stay.
    """
    cutoff, out = time.time() - RECENT, {}
    for store in (s for parent in STORE_PARENTS for s in glob.glob(f"{parent}/.pnpm-store")):
        project = any(os.path.lexists(os.path.join(os.path.dirname(store), f)) for f in PROJECT_FILES)
        if project or not plain(store) or listed(store) or not projects_gone(store):
            continue
        if (tree := walk_tree(store)).changed <= cutoff:
            out[store] = tree.alloc
    return out


def unlisted(find: Callable[[], dict[str, int]]) -> dict[str, int]:
    return {p: b for p, b in find().items() if not listed(p)}


def old_versions() -> dict[str, int]:
    """Every version folder in an OLD_VERSIONS folder except the newest KEEP_VERSIONS.

    A version a process still runs drops out in survey.py, with every other member in use,
    and one that changed within the group's window stays here.
    """
    cutoff, out = time.time() - JUNK["group:old-versions"].window, {}
    for folder in map(os.path.expanduser, OLD_VERSIONS):
        if not plain(folder) or listed(folder):
            continue
        versions = sorted((e.path for e in _entries(folder)
                           if e.is_dir(follow_symlinks=False) and VERSION.fullmatch(e.name)),
                          key=lambda p: tuple(map(int, os.path.basename(p).split("."))))
        for p in versions[:-KEEP_VERSIONS]:
            if not listed(p) and (tree := walk_tree(p)).changed <= cutoff:
                out[p] = tree.alloc
    return out


def old_logs() -> dict[str, int]:
    cutoff, out = time.time() - JUNK["group:old-logs"].window, {}
    for folder in map(os.path.expanduser, OLD_LOGS):
        if not plain(folder) or listed(folder):
            continue
        for e in _entries(folder):
            try:
                st = e.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_ctime <= cutoff and not listed(e.path):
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
            if os.path.islink(path) or not plain(os.path.dirname(path)) or listed(path) or owner_alive(path):
                continue
            if (tree := walk_tree(path)).changed <= cutoff:
                out[path] = tree.alloc
    return out


def login_copies() -> dict[str, int]:
    """Login files in the folders under `~` where agents keep run output, LOGIN_DEPTH folders deep.

    A tool keeps its own login directly in its data folder, such as `~/.local/share/<tool>/auth.json`, so under
    `~/.local/share` only a file two or more folders down counts: a config home an agent copied for a test run.
    A copy in a `/tmp` scratch folder or in the Trash is left to the rows that remove it with its folder.
    """
    roots = [(p, 0) for p in WORK_FOLDERS if plain(p)]
    roots += [(e.path, 0) for tool in (_entries(f"{HOME}/.local/share") if plain(f"{HOME}/.local/share") else [])
              if tool.is_dir(follow_symlinks=False) and tool.name != "Trash"
              for e in _entries(tool.path) if e.is_dir(follow_symlinks=False)]
    out = {}
    while roots:
        top, depth = roots.pop()
        for e in _entries(top):
            if e.is_dir(follow_symlinks=False):
                if e.name not in SKIP and depth < LOGIN_DEPTH:
                    roots.append((e.path, depth + 1))
            elif e.name in LOGIN_FILES:
                try:
                    st = e.stat(follow_symlinks=False)
                except OSError:
                    continue
                if stat.S_ISREG(st.st_mode):
                    out[e.path] = st.st_blocks * 512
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
    written, capture, tasks, items, unread, now = 0.0, 0, 0, 0, 0, time.time()
    for top, dirs, files in os.walk(path):
        dirs[:] = [d for d in dirs if d not in SKIP]
        for name in files:
            if name == "TASKS.md":
                found = open_items(os.path.join(top, name))
                tasks, items, unread = tasks + 1, items + (found or 0), unread + (found is None)
            try:
                st = os.lstat(os.path.join(top, name))
            except OSError:
                continue
            written = max(written, min(st.st_mtime, now))
            if os.path.splitext(name)[1].lower() in CAPTURE and st.st_nlink == 1:
                capture += st.st_blocks * 512
    parts = [f"an agent's work folder, last written {day(written)}" if written else "an agent's work folder",
             "no `TASKS.md`" if not tasks else "a `TASKS.md` could not be read" if unread
             else f"`TASKS.md` has {items} open item{'s' * (items != 1)}" if items
             else "every `TASKS.md` item is ticked"]
    if capture >= FLOOR:
        parts.append(f"{size(capture)} is capture output, which a rerun makes again while the text results stay")
    return "; ".join(parts)


FINDERS = {"group:agent-empty-dirs": empty_dirs, "group:old-versions": old_versions, "group:old-logs": old_logs,
           "group:agent-leftovers": leftovers, "group:login-copies": login_copies,
           "group:claude-session-tmp": session_tmp, "group:pnpm-stores": pnpm_stores,
           "group:bundle-copies": lambda: unlisted(bundle_copies),
           "group:finished-worktrees": lambda: unlisted(finished_worktrees)}
# Groups of paths under ~ that stay while a running agent names them; remove.py looks at the sessions for these.
NAMED_KEEPS = {"group:pnpm-stores", "group:bundle-copies", "group:finished-worktrees"}


def claim(rows: dict[str, Row], members: dict[str, int]) -> None:
    """Take the members' bytes out of the rows, so they count once: a row at or under a member goes."""
    for path, alloc in members.items():
        for p in [p for p in rows if inside(p, path)]:
            alloc -= rows.pop(p).alloc
        up = path
        while up not in ("/", "") and up not in rows:
            up = os.path.dirname(up)
        if up in rows:
            rows[up].alloc -= max(alloc, 0)


def members_now(group: str) -> set[str] | None:
    """A group's members by a fresh read of the sessions, links and tables, or None for a group of another module.

    remove.py keeps a surveyed member only while it is still one: a session can resume, a folder can become a
    link, and a leave entry can arrive between the survey and the removal.
    """
    if group not in FINDERS:
        return None
    live_sessions.cache_clear()
    recent_codex_threads.cache_clear()
    forget_git()
    return set(FINDERS[group]())


def describe_work_folders(rows: dict[str, Row]) -> None:
    for path, row in rows.items():
        if row.kind == "look" and row.reason.startswith("unlisted") and work_folder(path):
            row.reason += f"; {work_evidence(path)}"


def small_work_folders(rows: dict[str, Row]) -> Row | None:
    """One look row that names each agent work folder from SMALL_FLOOR up to the size that gives it a row of its own."""
    members = {e.path: walk_tree(e.path).alloc for top in WORK_FOLDERS if plain(top) for e in _entries(top)
               if e.is_dir(follow_symlinks=False) and e.path not in rows and not listed(e.path)}
    members = {p: b for p, b in sorted(members.items(), key=lambda m: -m[1]) if b >= SMALL_FLOOR}
    if not members:
        return None
    why = "; ".join(f"`{tilde(p)}` {size(b)} ({work_evidence(p)})" for p, b in members.items())
    return Row("group:small-work-folders", "look", why, members=members)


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
    the stores stay; the row gives Omer the size an age cut would free. It
    carries no size of its own, because the leave rows of the stores count
    these bytes already.
    """
    cutoff, parts = time.time() - STALE, []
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
    if not parts:
        return []
    days = cleanup_days()
    own = f"Claude Code removes its own after {days} days (`cleanupPeriodDays`)" if days else \
        "Claude Code's `cleanupPeriodDays` is unset"
    stay = "handoffs name sessions and later sessions read them, so an age cut is Omer's choice"
    return [Row("Agent transcripts last written 30+ days ago", "leave", "; ".join([*parts, own, stay]))]
