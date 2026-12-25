"""What running agents hold: unfinished work in a folder, its owner, and the sessions that named a word."""

import datetime
import functools
import glob
import hashlib
import json
import os
import re
import stat
import time
from typing import NamedTuple

from config import (
    AGENT_RUNS,
    AGENTS_TMP,
    CLAUDE_TMP,
    DOC_MAX,
    HANDOFFS,
    PLAN_NAME,
    RECENT,
    UNFINISHED_DEPTH,
    WATCH_EVERY,
    WORKSPACE,
    WORKTREE_CACHES,
)
from holders import HOME, inside, tilde
from rows import CommandError, run


def forget() -> None:
    """Drop what unfinished() and the session and document lookups cached, so the next look reads the disk again."""
    for cached in (unfinished, doc_index, live_sessions, recent_codex_threads):
        cached.cache_clear()


@functools.cache
def unfinished(path: str) -> str | None:
    """Why a /tmp folder holds work an agent may still need, or None.

    An agent ticks the items in its TASKS.md as it finishes them, so an
    unticked one means the task is open. A git repo or worktree that holds
    work (holds_work) holds the only copy of it. A worktree's `.git` is a
    file. An agent names its scratch folder with its session ID or 8 of that
    ID's characters, so a folder whose name holds the ID of a running agent
    (owner_reason) belongs to that agent, and a document that names the folder
    (naming_doc) passes it to the next one. A document that names one of CLAUDE_TMP's project folders itself keeps
    each session's folder in it.
    """
    items, repos = 0, 0
    for top, dirs, files in os.walk(path):
        if ".git" in dirs or ".git" in files:
            repos += holds_work(top)
        if "TASKS.md" in files:
            items += 1 if (found := open_items(os.path.join(top, "TASKS.md"))) is None else found
        depth = 0 if top == path else os.path.relpath(top, path).count(os.sep) + 1
        dirs[:] = [d for d in dirs if d not in (".git", "node_modules")] if depth < UNFINISHED_DEPTH else []
    why = ([f"`TASKS.md` has {items} open item{'s' * (items > 1)}"] if items else []) + (
        [f"{repos} git repo{'s' * (repos > 1)} {'hold' if repos > 1 else 'holds'} changes or commits no remote has"]
        if repos else [])
    name = os.path.basename(path)
    if owner := owner_reason(name):
        why.append(owner)
    project = os.path.dirname(path)
    if doc := naming_doc(path) or (naming_doc(f"{project}/") if os.path.dirname(project) == CLAUDE_TMP else None):
        why.append(f"`{tilde(doc)}` names it")
    return "; ".join(why) or None


def open_items(tasks: str) -> int | None:
    """The unticked `- [ ]` lines of a TASKS.md, or None when it cannot be read, which callers count as open."""
    try:
        with open(tasks, errors="replace") as f:
            return sum(1 for line in f if re.match(r"\s*- \[ \]", line))
    except OSError:
        return None


def holds_work(top: str) -> bool:
    """Whether the git repo at top holds work no other copy on this host or a remote has.

    It does when it has changes, when git cannot read it, or when a commit
    that HEAD, a local branch, a tag, or the stash reaches is on no branch of
    a hosted remote (hosted_remotes), is not the commit a depth-1 clone of a
    hosted remote fetched (shallow_commits), and no ref of a repo under
    WORKSPACE reaches it (in_workspace). --single-worktree leaves out the HEADs of the repo's
    other worktrees, which they hold themselves. --no-optional-locks keeps
    `git status` from rewriting the index, which would make the folder look
    changed today.
    """
    if _git(top, "--no-optional-locks", "status", "--porcelain") != "":
        return True
    commits = _git(top, "rev-list", "--single-worktree", "HEAD", "--all", "--not",
                   *(f"--remotes={name}" for name in hosted_remotes(top)))
    if commits is None:
        return True
    local = set(commits.split()) - shallow_commits(top)
    return bool(local - in_workspace(local, top))


def hosted_remotes(top: str) -> list[str]:
    """The remotes of the repo at top whose URL names another host.

    A remote that is a local path proves nothing: the path, and the only copy
    of its commits, may be gone.
    """
    listing = _git(top, "config", "--get-regexp", r"^remote\..*\.url$") or ""
    return [key.removeprefix("remote.").removesuffix(".url")
            for key, _, url in (line.partition(" ") for line in listing.splitlines()) if hosted(url)]


def hosted(url: str) -> bool:
    return bool(url) and not url.startswith(("/", ".", "~", "file:")) and not os.path.exists(url)


def shallow_commits(top: str) -> set[str]:
    """The commits a depth-1 clone fetched, when its origin is a hosted remote."""
    if not hosted(_git(top, "config", "--get", "remote.origin.url") or ""):
        return set()
    rel = _git(top, "rev-parse", "--git-path", "shallow")
    try:
        with open(os.path.join(top, rel or "")) as f:
            return set(f.read().split())
    except OSError:
        return set()


@functools.cache
def workspace_repos() -> tuple[str, ...]:
    """The checkouts under WORKSPACE; a worktree's `.git` is a file."""
    try:
        return tuple(e.path for e in os.scandir(WORKSPACE) if os.path.lexists(f"{e.path}/.git"))
    except OSError:
        return ()


def in_workspace(commits: set[str], top: str) -> set[str]:
    """The commits that a branch, tag, or remote branch of a repo under WORKSPACE reaches.

    A commit only a worktree's HEAD or the reflog reaches goes when that
    worktree goes. A repo that borrows objects from top (its
    `objects/info/alternates`) shows top's own commits, and a lookup that
    fails counts as no copy.
    """
    found: set[str] = set()
    for repo in workspace_repos():
        if not (wanted := commits - found):
            break
        if borrows_from(repo, top):
            continue
        try:
            listed = run(["git", "-C", repo, "cat-file", "--batch-check"], "\n".join(wanted))
            present = [line.split()[0] for line in listed.splitlines() if line.split()[1:2] == ["commit"]]
            if present:
                loose = run(["git", "-C", repo, "rev-list", *present, "--not", "--branches", "--tags", "--remotes"])
                found |= set(present) - set(loose.split())
        except CommandError:
            continue
    return found


def borrows_from(repo: str, top: str) -> bool:
    common = common_dir(repo)
    try:
        with open(f"{common}/objects/info/alternates") as f:
            return any(inside(os.path.realpath(line.strip()), os.path.realpath(top)) for line in f if line.strip())
    except OSError:
        return common is None


@functools.cache
def common_dir(repo: str) -> str | None:
    return _git(repo, "rev-parse", "--path-format=absolute", "--git-common-dir")


PATH_TOKEN = re.compile(r"/(?:var/)?tmp/[^\s\"\\`]+")


def path_names(text: str) -> set[str]:
    """Every /tmp or /var/tmp path the text names, with each folder above it, and the path itself with a `/` at its end.

    A period, comma, colon, or closing bracket after a path ends the
    sentence; `/tmp/x.bak` and `/tmp/x-1` name other paths than `/tmp/x`.
    """
    out = set()
    for token in PATH_TOKEN.findall(text):
        token = token.rstrip(".,:;)]}>'")
        out |= {token, f"{token.rstrip('/')}/"}
        out.update(token[:i] for i in range(len(token)) if token[i] == "/")
    return out


def naming_doc(path: str) -> str | None:
    """The first document outside path that names path or a path under it, or None."""
    return next((f for f in doc_index().get(path, ()) if not inside(f, path)), None)


@functools.cache
def doc_index() -> dict[str, list[str]]:
    """For each /tmp path the documents name, those documents in order (doc_files)."""
    index: dict[str, list[str]] = {}
    for f in doc_files():
        try:
            with open(f, errors="replace") as fh:
                names = path_names(fh.read())
        except OSError:
            continue
        for name in names:
            index.setdefault(name, []).append(f)
    return index


def doc_files() -> list[str]:
    """The documents that pass work on: every file in HANDOFFS, the Markdown in AGENT_RUNS and in
    each config home's plans folder, and the open documents in AGENTS_TMP (agent_docs). Only
    regular files count, and outside HANDOFFS only those up to DOC_MAX, or a plan edited since Omer approved it."""
    return [f for f in doc_globs()
            if readable_doc(f, inside(f, HANDOFFS) or os.path.realpath(f) in APPROVED_PLANS)] + agent_docs()


# The real path and SHA-256 of each plan Omer approved, which names what goes and hands nothing on (--plan of survey.py
# and remove.py). A plan edited since counts as a document again.
APPROVED_PLANS: dict[str, str] = {}


def approve_plan(path: str) -> list[str]:
    """Leave this one plan out of the documents, and give its real path and SHA-256.

    ValueError when it is no file in a config home's plans folder.
    """
    real = os.path.realpath(os.path.expanduser(path))
    folders = {os.path.realpath(f) for f in glob.glob(f"{HOME}/.claude*/plans")}
    if os.path.dirname(real) not in folders or not real.endswith(".md") or not (digest := file_digest(real)):
        raise ValueError(f"{path} is no plan in ~/.claude*/plans")
    APPROVED_PLANS[real] = digest
    return [real, digest]


def file_digest(path: str) -> str | None:
    try:
        with open(path, "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()
    except OSError:
        return None


def approved(plan: str) -> bool:
    return (real := os.path.realpath(plan)) in APPROVED_PLANS and APPROVED_PLANS[real] == file_digest(real)


def doc_globs() -> list[str]:
    files = glob.glob(f"{HANDOFFS}/**", recursive=True, include_hidden=True)
    files += glob.glob(f"{AGENT_RUNS}/**/*.md", recursive=True, include_hidden=True)
    files += [f for f in glob.glob(f"{HOME}/.claude*/plans/*.md", include_hidden=True) if not approved(f)]
    return sorted(files)


def readable_doc(path: str, any_size: bool = False) -> bool:
    try:
        st = os.stat(path)
    except OSError:
        return False
    return stat.S_ISREG(st.st_mode) and (any_size or st.st_size <= DOC_MAX)


def agent_docs() -> list[str]:
    """The TASKS.md files with an open item in AGENTS_TMP, and the plans, briefs, and handoffs there
    whose entry is still open: it has an open TASKS.md, a running agent owns it, or a file in it
    changed within RECENT. A file directly in AGENTS_TMP is an entry of its own."""
    docs: dict[str, list[str]] = {}
    for top, dirs, files in os.walk(AGENTS_TMP):
        depth = os.path.relpath(top, AGENTS_TMP).count(os.sep) + (top != AGENTS_TMP)
        dirs[:] = [d for d in dirs if d not in (".git", "node_modules")] if depth <= UNFINISHED_DEPTH else []
        for f in files:
            if PLAN_NAME.fullmatch(f) and readable_doc(path := os.path.join(top, f)):
                docs.setdefault(path if top == AGENTS_TMP else entry_of(top), []).append(path)
    out = []
    for entry, found in docs.items():
        tasks = [f for f in found if os.path.basename(f) == "TASKS.md" and open_items(f) != 0]
        rest = [f for f in found if os.path.basename(f) != "TASKS.md"]
        if rest and (tasks or owner_reason(os.path.basename(entry)) or changed_within(entry, RECENT)):
            out += rest
        out += tasks
    return out


def entry_of(path: str) -> str:
    return os.path.join(AGENTS_TMP, os.path.relpath(path, AGENTS_TMP).split(os.sep)[0])


def changed_within(entry: str, seconds: int) -> bool:
    """Whether a file in entry, down to UNFINISHED_DEPTH, changed in the last seconds."""
    since = time.time() - seconds
    if not os.path.isdir(entry):
        return _mtime(entry) >= since
    for top, dirs, files in os.walk(entry):
        if any(_mtime(os.path.join(top, f)) >= since for f in files):
            return True
        dirs[:] = [d for d in dirs if d not in (".git", "node_modules")] if (
            os.path.relpath(top, entry).count(os.sep) + (top != entry) < UNFINISHED_DEPTH) else []
    return False


def _mtime(path: str) -> float:
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0.0


def worktree_use(path: str) -> str | None:
    """Why a folder under WORKTREES is not a leftover worktree folder, or None.

    `wt remove` deletes a work tree, and a tool that still runs there writes
    its cache again, such as `.devenv/state/prek`. A folder that `git
    worktree list` names, that holds anything outside WORKTREE_CACHES and
    the folders above them, or that has a symlink in the path of a cache
    (linked_part), stays.
    """
    if (names := registered_worktrees()) is None:
        return "`git worktree list` failed in a repo under the workspace"
    if path in names:
        return "`git worktree list` names it"
    for rel in sorted(WORKTREE_CACHES):
        if link := linked_part(path, rel):
            return f"`{link}` is a symlink, so a removal in `{rel}` would reach another folder"
    above = {os.path.dirname(c) for c in WORKTREE_CACHES} - {""}
    above |= {os.path.dirname(a) for a in above} - {""}
    errors: list[OSError] = []
    for top, dirs, files in os.walk(path, onerror=errors.append):
        rel = os.path.relpath(top, path)
        if rel in WORKTREE_CACHES:
            dirs[:] = []
            continue
        stray = [os.path.normpath(os.path.join(rel, n)) for n in files + dirs]
        if extra := [s for s in stray if s not in WORKTREE_CACHES and s not in above]:
            return f"it holds `{extra[0]}`, which is no tool cache"
    if errors:
        return f"unreadable: {errors[0].strerror}"
    return None


def linked_part(path: str, rel: str) -> str | None:
    """The first part of the cache folder rel, below path, that is a symlink, or None.

    `rm` follows a symlink in every part of a path but the last, so a linked `.vite` sends the removal of
    `.vite/deps` into the folder it points to.
    """
    parts = rel.split("/")
    return next(("/".join(parts[:i + 1]) for i in range(len(parts))
                 if os.path.islink(os.path.join(path, *parts[:i + 1]))), None)


@functools.cache
def registered_worktrees() -> frozenset[str] | None:
    """Every worktree `git worktree list` names in the repos under WORKSPACE, or None when one listing fails."""
    out = set()
    for repo in workspace_repos():
        if (listing := _git(repo, "worktree", "list", "--porcelain")) is None:
            return None
        out |= {line.removeprefix("worktree ") for line in listing.splitlines() if line.startswith("worktree ")}
    return frozenset(out)


def _git(top: str, *args: str) -> str | None:
    """git's output in top, or None when it fails or takes over 120 s."""
    try:
        return run(["git", "-C", top, *args]).strip()
    except CommandError:
        return None


def home_names(paths: set[str]) -> dict[str, tuple[str, re.Pattern[str]]]:
    """For each path under ~, the text that stands for it in a transcript line and what finds that text as a whole name.

    An agent writes such a path in full, with `~/`, or from any folder above it, so its last two parts stand for it. A
    path directly in ~ has one part, so what comes before it must be ~. A longer name, such as `x-1` or `x.bak` for
    `x`, is another path. A line is raw JSON, so a `\\n` can stand before the path.
    """
    home, out = re.escape(HOME.strip("/")), {}
    for p in paths:
        tail = "/".join(p[len(HOME) + 1:].split("/")[-2:])
        before = r"[^\w.-]" if "/" in tail else rf"[^\w./-]|~/|\$HOME/|\$\{{HOME\}}/|\./|{home}/|home/"
        out[p] = tail, re.compile(rf"(?:^|\\[nt]|{before}){re.escape(tail)}(?![\w-]|\.\w)")
    return out


def session_mentions(words: list[str], read: dict[str, int] | None = None) -> dict[str, str]:
    """For each word a running agent wrote in the last RECENT seconds, which agent.

    A word is a path in a temp area (path_names), a path under ~ (home_names), or any other text, such as an image ID.

    The agent that runs this script is left out: it names every row when it
    reads the survey, and would keep each of them. read, when given, holds how
    far each transcript was read: only what was written after that is read,
    and read moves to the end of its last whole line.
    """
    found: dict[str, str] = {}
    homes = home_names({w for w in words if inside(w, HOME) and w != HOME})
    paths = {w for w in words if w.startswith("/")} - set(homes)
    others = [w for w in words if w not in paths and w not in homes]
    since = time.time() - RECENT
    cutoff = datetime.datetime.fromtimestamp(since, datetime.UTC).isoformat()
    me = {os.environ.get("CLAUDE_CODE_SESSION_ID"), os.environ.get("CODEX_THREAD_ID")} - {None}
    transcripts = [(f"live session {s.label}", t) for s in live_sessions() if words and s.sid not in me
                   for t in glob.glob(f"{s.config_home}/projects/*/{s.sid}.jsonl")]
    transcripts += [(codex_label(t), rollout) for t, rollout in recent_codex_threads() if words and t not in me]
    for label, transcript in transcripts:
        try:
            if os.stat(transcript).st_mtime < since:
                continue
            with open(transcript, "rb") as f:
                end = f.seek(read.get(transcript, 0) if read is not None else 0)
                for raw in f:
                    if raw.endswith(b"\n") and read is not None:
                        read[transcript] = end = end + len(raw)
                    line = raw.decode(errors="replace")
                    hits = [w for w in path_names(line) & paths if w not in found] if paths else []
                    hits += [w for w in others if w not in found and w in line]
                    hits += [w for w, (tail, name) in homes.items()
                             if w not in found and tail in line and name.search(line)]
                    if hits and line_time(line) >= cutoff:
                        found |= dict.fromkeys(hits, f"{label} named it")
        except OSError:
            continue
    return found


def line_time(line: str) -> str:
    """The timestamp of a transcript line, or "" for a line that is no JSON object, such as one still being written."""
    try:
        return json.loads(line).get("timestamp", "")
    except (ValueError, AttributeError):
        return ""


class Watch:
    """The lookups that keep a temp path, kept at most WATCH_EVERY seconds old while one row removes its members.

    A group row can take minutes, and building doc_index() again for each
    member takes seconds, so look() lists the documents and sessions again
    only once WATCH_EVERY has passed. It drops every lookup when a document or
    session came, went or changed, and the TASKS.md readings each time, and it
    adds what the running sessions wrote since its last look.
    """

    def __init__(self, words: list[str]) -> None:
        self.words, self.read = words, {}
        self.stamps = doc_stamps(), session_stamps()
        self.named = session_mentions(words, self.read)
        self.at = time.monotonic()

    def look(self) -> dict[str, str]:
        """session_mentions() for the words, brought up to date when WATCH_EVERY has passed."""
        if time.monotonic() - self.at >= WATCH_EVERY:
            if (stamps := (doc_stamps(), session_stamps())) != self.stamps:
                forget()
                self.stamps = stamps
            else:
                unfinished.cache_clear()
            self.named |= session_mentions(self.words, self.read)
            self.at = time.monotonic()
        return self.named


def doc_stamps() -> dict[str, tuple[int, int]]:
    """Each file doc_index() reads, with its modification time and size.

    The handoffs folder counts whole, and the documents in AGENTS_TMP as agent_docs() picks them, since a
    brief there starts to count when its folder changes or its TASKS.md gains an open item.
    """
    stamps = {}
    for f in [*doc_globs(), *agent_docs()]:
        try:
            st = os.stat(f)
        except OSError:
            continue
        stamps[f] = (st.st_mtime_ns, st.st_size)
    return stamps


def session_stamps() -> tuple[set[str], set[str]]:
    """The files that live_sessions() and recent_codex_threads() find sessions by."""
    return set(glob.glob(f"{HOME}/.claude*/sessions/*.json")), {f for _, f in recent_codex_threads.__wrapped__()}


UUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")


@functools.cache
def recent_codex_threads() -> tuple[tuple[str, str], ...]:
    """Each Codex thread whose rollout file changed in the last RECENT seconds, as (ID, rollout path).

    Codex keeps no file per running process, so a recent write stands in for
    a live thread; the ID is the CODEX_THREAD_ID its commands see.
    """
    since = time.time() - RECENT
    out = []
    for f in glob.glob(f"{HOME}/.codex/sessions/*/*/*/rollout-*.jsonl"):
        ids = UUID.findall(os.path.basename(f))
        try:
            if ids and os.stat(f).st_mtime >= since:
                out.append((ids[-1], f))
        except OSError:
            continue
    return tuple(out)


def codex_label(thread: str) -> str:
    return f"Codex thread `{thread[:8]}` (written in the last 24 h)"


def owner_reason(name: str) -> str | None:
    """Why a folder name ties the folder to a running agent, or None.

    A full ID in the name names one agent, and so do its last 8 characters,
    which scratch-dir puts in the name and which are random. Its first 8
    characters, which older folders hold, may name several: a Codex thread ID
    is a UUIDv7, whose first 8 characters are a timestamp that changes about
    once a minute.
    """
    owners = [(f"live session {s.label}", s.sid) for s in live_sessions()]
    owners += [(codex_label(t), t) for t, _ in recent_codex_threads()]
    full = set(UUID.findall(name))
    return (next((f"its name holds the ID of {label}" for label, sid in owners if sid in full), None)
            or next((f"its name holds the last 8 characters of the ID of {label}"
                     for label, sid in owners if name.endswith(f"-{sid[-8:]}")), None)
            or next((f"its name holds the first 8 characters of the ID of {label}"
                     for label, sid in owners if sid[:8] in name), None))


class Session(NamedTuple):
    label: str
    sid: str
    config_home: str


@functools.cache
def live_sessions() -> tuple[Session, ...]:
    """Each Claude Code session whose process still runs.

    Each config home, such as ~/.claude or ~/.claude-work1, keeps
    sessions/<pid>.json; a procStart that differs from /proc/<pid>/stat means
    the pid was reused.
    """
    out = []
    for f in glob.glob(f"{HOME}/.claude*/sessions/*.json"):
        try:
            with open(f) as fh:
                s = json.load(fh)
            pid, sid = s["pid"], s["sessionId"]
            if not isinstance(sid, str) or not UUID.fullmatch(sid):
                continue
            with open(f"/proc/{pid}/stat") as fh:
                start = fh.read().rpartition(")")[2].split()[19]
        except (OSError, ValueError, KeyError, TypeError, IndexError):
            continue
        if start != str(s.get("procStart")):
            continue
        out.append(Session(f"`{s.get('name') or sid[:8]}` (pid {pid})", sid, os.path.dirname(os.path.dirname(f))))
    return tuple(out)
