"""Git bundles whose commits GitHub also holds, and worktrees whose work GitHub shows as over; their branch stays.

A squash merge leaves no trace of a branch in the default branch, so the pull request decides, an idea from
https://github.com/seachicken/gh-poi (MIT; no code taken). GitHub keeps each pull request's final version under
refs/pull/<number>/head. Every lookup that fails counts as "GitHub does not hold it". The lookups go only to the
repositories that the checkouts under WORKSPACE have as origin, and send commit IDs, pull request numbers and branch
names.
"""

import functools
import glob
import json
import os
import re
import stat
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor

from activity import workspace_repos
from config import AGENT_RUNS, BUNDLE_ROOTS, HANDOFFS, RECENT, WORKTREE_BUILD, WORKTREES
from holders import inside
from measure import changed_at, dead_link, lstat_tree, walk_tree
from rows import CommandError, run

ORIGIN = re.compile(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?/?$")
# A file that can hold a secret or the only copy of some data, although git ignores it.
PRECIOUS = re.compile(r"\.env(\..+)?|\.envrc\.local|\.dev\.vars.*|.+\.(sqlite3?|db|pem|key|dump|sql|bundle)([-.].+)?")
# What devenv and Wrangler write in .devenv/state on their own; anything else there can be a service's data or a result.
DEVENV_STATE = {"prek", "venv", "git-hooks-install", "wrangler-registry", "files.json", "tasks.db", "tasks.db-shm",
                "tasks.db-wal", "tasks.db.init.lock"}
# The reflog entries that made no work of their own: a move to a commit made elsewhere, or a rebase's copy of one.
MOVED = re.compile(r"checkout:|reset:|rebase\b|pull [^:]*\((?:start|pick|finish|continue)\):")
PAGE = 100  # GitHub's largest page
PAUSED = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply")


def gh(path: str) -> object:
    """GitHub's answer to a GET of path, or None when it fails."""
    try:
        return json.loads(run(["gh", "api", path]))
    except (CommandError, ValueError):
        return None


@functools.cache
def pull_refs(repo: str) -> dict[str, list[int]] | None:
    """The final commit of each pull request of repo's origin, with the numbers of the pull requests."""
    if (listing := git(repo, "ls-remote", "origin", "refs/pull/*/head")) is None:
        return None
    out: dict[str, list[int]] = {}
    for line in listing.splitlines():
        sha, _, ref = line.partition("\t")
        out.setdefault(sha, []).append(int(ref.split("/")[2]))
    return out


def git(top: str, *args: str) -> str | None:
    try:
        return run(["git", "--no-optional-locks", "-C", top, *args])
    except CommandError:
        return None


@functools.cache
def origins() -> dict[str, str]:
    """Each GitHub repository that a checkout under WORKSPACE has as origin, with that checkout."""
    out: dict[str, str] = {}
    for repo in workspace_repos():
        if m := ORIGIN.search((git(repo, "remote", "get-url", "origin") or "").strip()):
            out.setdefault(m[1], repo)
    return out


@functools.cache
def default_branch(slug: str) -> str | None:
    info = gh(f"repos/{slug}")
    return info.get("default_branch") if isinstance(info, dict) else None


def reaches(slug: str, sha: str, tip: str | None) -> bool:
    """Whether tip, a branch or a commit on GitHub, holds sha."""
    if sha == tip:
        return True
    answer = gh(f"repos/{slug}/compare/{sha}...{tip}") if tip else None
    return isinstance(answer, dict) and answer.get("status") in ("ahead", "identical")


@functools.cache
def pulls_of(slug: str, sha: str) -> list[dict] | None:
    """The pull requests GitHub shows for sha, or None when it does not know sha, the lookup fails or the page is full.

    For a commit in the default branch that is the merged one only, so an open one has to be asked by branch.
    """
    found = gh(f"repos/{slug}/commits/{sha}/pulls?per_page={PAGE}")
    return found if isinstance(found, list) and len(found) < PAGE else None


@functools.cache
def merged(slug: str, sha: str) -> bool:
    """Whether the default branch, or the final version of a merged pull request, holds sha."""
    if (pulls := pulls_of(slug, sha)) is None:
        return False
    return reaches(slug, sha, default_branch(slug)) or any(
        p.get("merged_at") and reaches(slug, sha, p["head"]["sha"]) for p in pulls)


def finished(slug: str, repo: str, sha: str, branch: str) -> bool:
    """Whether the work that ends in sha is over: merged, or its pull request closed, and none open from branch."""
    pulls, refs = pulls_of(slug, sha), pull_refs(repo)
    if pulls is None or refs is None or any(p.get("state") != "closed" for p in pulls):
        return False
    head = urllib.parse.quote(f"{slug.partition('/')[0]}:{branch}", safe="", errors="surrogateescape")
    if gh(f"repos/{slug}/pulls?state=open&head={head}") != []:
        return False
    own = [gh(f"repos/{slug}/pulls/{n}") for n in refs.get(sha, ())]
    if any(not isinstance(p, dict) or p.get("state") != "closed" for p in own):
        return False
    return bool(own) or merged(slug, sha)


def forget() -> None:
    """Drop what the lookups cached, so remove.py asks GitHub again."""
    for cached in (origins, default_branch, pulls_of, merged):
        cached.cache_clear()
    if hasattr(pull_refs, "cache_clear"):
        pull_refs.cache_clear()


def bundle_files() -> list[str]:
    out = []
    for root in (r for pattern in BUNDLE_ROOTS for r in glob.glob(pattern) if os.path.realpath(r) == r):
        for top, dirs, files in os.walk(root):
            dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
            out += [p for f in files if f.endswith(".bundle") and not os.path.islink(p := os.path.join(top, f))]
    return sorted(set(out))


def named_bundles(files: list[str]) -> set[str] | None:
    """The file names among files that a Markdown file in HANDOFFS or AGENT_RUNS holds; None when one is unreadable.

    A linked folder counts too, and each folder is read once, so a link back up ends.
    """
    names, found, seen = {os.path.basename(p) for p in files}, set(), set()
    todo = [r for r in (HANDOFFS, AGENT_RUNS) if os.path.lexists(r)]
    try:
        while todo:
            if (top := os.path.realpath(todo.pop())) in seen:
                continue
            seen.add(top)
            for e in os.scandir(top):
                if e.is_symlink() and dead_link(e.path):
                    continue
                kind = os.stat(e.path).st_mode
                if stat.S_ISDIR(kind):
                    todo.append(e.path)
                elif stat.S_ISREG(kind) and e.name.endswith(".md"):
                    with open(e.path, errors="replace") as f:
                        text = f.read()
                    found |= {n for n in names - found if n in text}
    except OSError:
        return None
    return found


def bundle_held(path: str) -> bool:
    """Whether GitHub holds every commit the bundle's refs point at."""
    try:
        heads = {line.split()[0] for line in run(["git", "bundle", "list-heads", path]).splitlines() if line.strip()}
    except CommandError:
        return False
    return bool(heads) and all(any(merged(slug, sha) for slug in origins()) for sha in sorted(heads))


def bundle_copies() -> dict[str, int]:
    """Each bundle unchanged for RECENT that no document names and whose every commit GitHub holds."""
    if not (files := bundle_files()) or (named := named_bundles(files)) is None:
        return {}
    cutoff = time.time() - RECENT
    old = [p for p in files if os.path.basename(p) not in named and walk_tree(p).changed <= cutoff]
    origins()  # filled once, before the threads ask
    with ThreadPoolExecutor(max_workers=8) as pool:
        held = list(pool.map(bundle_held, old))
    return {p: walk_tree(p).alloc for p, ok in zip(old, held, strict=True) if ok}


def linked_worktrees(repo: str) -> dict[str, dict[str, str]]:
    """Each worktree of repo under WORKTREES, with the fields git worktree list prints; the main one comes first there."""
    blocks = (git(repo, "worktree", "list", "--porcelain", "-z") or "").split("\0\0")[1:]
    out = {}
    for block in blocks:
        fields = {line.partition(" ")[0]: line.partition(" ")[2] for line in block.split("\0") if line}
        if (path := fields.get("worktree", "")).startswith(WORKTREES + os.sep):
            out[path] = fields
    return out


def main_checkout(path: str) -> str | None:
    common = (git(path, "rev-parse", "--path-format=absolute", "--git-common-dir") or "").strip()
    return os.path.dirname(common) if os.path.basename(common) == ".git" else None


def build_output(name: str) -> bool:
    return name in WORKTREE_BUILD or name.endswith((".generated.json", ".tsbuildinfo"))


def ignored_state(path: str) -> str | None:
    """An ignored entry of the worktree at path that a build does not make again, or None."""
    if (listing := git(path, "status", "--porcelain", "--ignored", "-z")) is None:
        return "git status failed"
    for entry in (e[3:].rstrip("/") for e in listing.split("\0") if e.startswith("!! ")):
        name, full = os.path.basename(entry), os.path.join(path, entry)
        if not build_output(name):
            return entry
        if not os.path.isdir(full) or os.path.islink(full) or name in ("node_modules", ".venv"):
            continue
        if name in (".devenv", ".wrangler") and os.path.lexists(state := os.path.join(full, "state")):
            try:
                kept = [n for n in os.listdir(state) if name == ".wrangler" or n not in DEVENV_STATE]
            except OSError as e:
                kept = [f"({e.strerror})"]
            if kept:
                return f"{entry}/state/{kept[0]}"
        if name == ".devenv":  # devenv's own caches; choices.md says what this leaves unchecked
            continue
        for top, dirs, files in os.walk(full):
            dirs[:] = [d for d in dirs if d not in ("node_modules", ".venv")]
            if found := next((f for f in files if PRECIOUS.fullmatch(f)), None):
                return os.path.relpath(os.path.join(top, found), path)
    return None


def worktree_changed(path: str, git_dir: str) -> float:
    """When the worktree at path last changed.

    devenv-roots-sweep enters each .devenv daily, which renews its folders, its links and its evaluation cache, so in
    there only the other files count. A folder that cannot be read counts as changed now, since git leaves it out too.
    """
    devenv, times = os.path.join(path, ".devenv"), []
    for top, st, names in lstat_tree(path):
        if stat.S_ISDIR(st.st_mode) and names is None:
            return time.time()
        if not inside(top, devenv) or (
                stat.S_ISREG(st.st_mode) and not os.path.basename(top).startswith("nix-eval-cache")):
            times.append(changed_at(st))
    for f in ("HEAD", "logs/HEAD"):
        try:
            times.append(os.stat(os.path.join(git_dir, f)).st_mtime)
        except OSError:
            continue
    return max(times, default=time.time())


def lost_commits(path: str, git_dir: str) -> bool:
    """Whether a commit made in the worktree at path is only in its own HEAD log, which goes with it, or cannot be told.

    A commit made on a branch is also in the log of that branch, which stays in the main checkout.
    """
    common = os.path.dirname(os.path.dirname(git_dir))
    try:
        with open(os.path.join(git_dir, "logs/HEAD"), errors="replace") as f:
            entries = [line.partition("\t") for line in f]
        made = {e.split()[1] for e, _, why in entries if not MOVED.match(why)}
        for log in glob.glob(f"{glob.escape(common)}/logs/refs/heads/**", recursive=True, include_hidden=True) if made else ():
            if os.path.isfile(log):
                with open(log, errors="replace") as f:
                    made -= {sha for line in f for sha in line.split()[:2]}
    except (OSError, IndexError):
        return True
    return bool(made) and git(path, "rev-list", "--ignore-missing", "--max-count=1", *sorted(made),
                              "--not", "--branches", "--tags", "--remotes") != ""


def worktree_busy(path: str) -> str | None:
    """Why the worktree at path stays, from what this host alone shows, or None."""
    trees = linked_worktrees(repo) if (repo := main_checkout(path)) else {}
    if os.path.realpath(path) != path or (fields := trees.get(path)) is None:
        return "no repository lists it as a worktree"
    if "locked" in fields:
        return "it is locked"
    if "branch" not in fields:
        return "it is on no branch, so nothing would keep its commits"
    if any(p.startswith(path + os.sep) for p in trees):
        return "it holds another worktree"
    git_dir = (git(path, "rev-parse", "--absolute-git-dir") or "").strip()
    if not git_dir or (paused := next((p for p in PAUSED if os.path.lexists(os.path.join(git_dir, p))), None)):
        return f"a git operation is not finished ({paused})" if git_dir else "git cannot read it"
    if lost_commits(path, git_dir):
        return "its own log is the only one that holds a commit made there"
    if git(path, "status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none") != "":
        return "it has changes"
    if (flags := git(path, "ls-files", "-v")) is None or any(line[0].islower() or line[0] == "S"
                                                             for line in flags.splitlines()):
        return "git is told to overlook changes in some of its files"
    if kept := ignored_state(path):
        return f"git ignores `{kept}`, which no build makes again"
    if time.time() - worktree_changed(path, git_dir) < RECENT:
        return "it changed within 24 h"
    return None


def worktree_stays(path: str) -> str | None:
    """Why the worktree at path stays, or None when it is not busy and GitHub shows its work as over.

    What this host shows is read again after GitHub's answers, which can take minutes.
    """
    if why := worktree_busy(path):
        return why
    repo = main_checkout(path) or ""
    slug = next((s for s, r in origins().items() if r == repo), None)
    fields = linked_worktrees(repo).get(path, {})
    branch = fields.get("branch", "").removeprefix("refs/heads/")
    if not slug or not branch or not finished(slug, repo, fields.get("HEAD", ""), branch):
        return "GitHub does not show its work as merged or closed"
    if linked_worktrees(repo).get(path) != fields:
        return "its branch or commit changed just now"
    return worktree_busy(path)


def finished_worktrees() -> dict[str, int]:
    """Each worktree under WORKTREES that worktree_stays() gives no reason to keep."""
    return {path: walk_tree(path).alloc for repo in origins().values() for path in linked_worktrees(repo)
            if os.path.isdir(path) and worktree_stays(path) is None}
