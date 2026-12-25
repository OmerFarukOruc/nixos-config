"""The floor, the windows, the directories, and the class tables every survey module reads.

references/choices.md holds the reason for each window and path set.
"""

import functools
import os
import re
import shlex
import subprocess
import tempfile
from typing import NamedTuple

from holders import HOME
from learn import load_tables

FLOOR = 100 * 2**20
LOOK_CAP, LEAVE_CAP = 10, 8
SCAN = [HOME, "/tmp", "/var/tmp"]
CLAUDE_TMP = f"/tmp/claude-{os.getuid()}"
AGENTS_TMP = "/tmp/agents"
TMP_DIRS = ("/tmp", "/var/tmp", CLAUDE_TMP, AGENTS_TMP)
HANDOFFS = f"{HOME}/handoffs"
AGENT_RUNS = f"{HOME}/agent-runs"
AGENT_REPORTS = f"{HOME}/agent-reports"
WORK_FOLDERS = (HANDOFFS, AGENT_RUNS, AGENT_REPORTS)
SMALL_FLOOR = 10 * 2**20
BUNDLE_ROOTS = (*WORK_FOLDERS, f"{HOME}/.local/share/*bundles*", f"{HOME}/.local/state/*bundles*",
                f"{HOME}/.local/share/agent-artifacts", f"{HOME}/Desktop/archive")
GROUP_DIRS = {HOME, *TMP_DIRS} | {
    f"{HOME}/{d}"
    for d in (".cache", ".config", ".local", ".local/share", ".local/state",
              "Desktop", "Desktop/workspace", "Documents")
}
RECENT = 24 * 3600
# How old remove.py lets the documents and sessions it checks a temp path against grow during one row (activity.Watch).
WATCH_EVERY = 5
STALE = 30 * 86400
BUILD_TREES = (f"{HOME}/Desktop", "/tmp", "/var/tmp")


class BuildOutput(NamedTuple):
    marker: str
    comes_back: str
    window: int


# remove.py refuses a survey.json of another format; raise it when a path class leaves the delete rows.
SURVEY_FORMAT = 2

BUILD_OUTPUT = {
    "node_modules": BuildOutput("package.json", "the project's install command, such as `pnpm install`", RECENT),
    "target": BuildOutput("Cargo.toml", "the next `cargo build`", 0),
}


class Area(NamedTuple):
    window: int
    why: str


@functools.cache
def tmpfiles_rules() -> dict[str, str]:
    """Each path's age in `systemd-tmpfiles --cat-config`, `-` for a line without one; the first line for a path wins."""
    try:
        out = subprocess.run(["systemd-tmpfiles", "--cat-config"], capture_output=True, text=True, timeout=30,
                             check=True).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    rules: dict[str, str] = {}
    for line in out.splitlines():
        try:
            fields = shlex.split(line, comments=True)
        except ValueError:
            continue
        if len(fields) >= 2 and fields[0].rstrip("!+-=~^") in ("q", "Q", "d", "D", "v", "e"):
            rules.setdefault(fields[1], fields[5] if len(fields) > 5 else "-")
    return rules


def tmpfiles_why(path: str) -> str:
    """When tmpfiles deletes an entry of path, from the rule for path or the nearest folder above it.

    An age such as `mM:7d` counts the modification time alone, so reading a file does not keep it.
    """
    rules = tmpfiles_rules()
    if not rules:
        return "the tmpfiles rules could not be read"
    while path not in rules and path != "/":
        path = os.path.dirname(path)
    if rules.get(path, "-") == "-":
        return "tmpfiles has no age rule for it"
    by, _, age = rules[path].rpartition(":")
    age = re.sub(r"(\d+)d$", r"\1 days", age)
    return f"tmpfiles deletes it {age} after its last {'write' if by and set(by) <= set('mM') else 'use'}"


AREAS = {
    f"{HOME}/.cache": Area(STALE, "an app rebuilds its cache"),
    "/tmp": Area(RECENT, tmpfiles_why("/tmp")),
    "/var/tmp": Area(RECENT, tmpfiles_why("/var/tmp")),
    CLAUDE_TMP: Area(RECENT, tmpfiles_why(CLAUDE_TMP)),
    AGENTS_TMP: Area(RECENT, tmpfiles_why(AGENTS_TMP)),
}
TRASH_SUFFIX = "Trash when named"
TRASH_DIR = f"{HOME}/.local/share/Trash"
TRASH_AGE = 7 * 86400


class Junk(NamedTuple):
    kind: str
    window: int
    how: str
    reason: str


JUNK = {
    "group:stale-cache": Junk("delete", STALE, "rm", "unchanged 30+ days; an app rebuilds its cache"),
    "group:stale-tmp": Junk("delete", RECENT, "rm",
                            "files of yours, unchanged 24+ h; tmpfiles would delete them anyway"),
    "group:stale-tmp-dirs": Junk("delete", RECENT, "tmp-trash",
                                 "folders of yours, unchanged 24+ h; to the Trash, which frees them 7 days later"),
    "group:tmp-trash": Junk("delete", TRASH_AGE, "trash-purge",
                            "`/tmp` folders disk-cleanup moved to the Trash 7+ days ago"),
    "group:empty-dirs": Junk("delete", RECENT, "rmdir", "in `~/.cache`, `/tmp`, `/var/tmp`; tidiness only"),
    "group:downloads": Junk("delete", RECENT, "rm", "incomplete downloads unchanged 24+ h; the download starts over"),
    "group:pycache": Junk("delete", 0, "rm", "outside git work trees; Python rebuilds them on import"),
    "group:orphan-worktrees": Junk("delete", RECENT, "worktree-rm",
                                   "worktree folders no `git worktree list` names that hold only tool caches; "
                                   "`wt switch --create` makes the folder again"),
    "group:finished-worktrees": Junk("delete", 0, "worktree-finish",
                                     "clean worktrees whose pull request is merged or closed; the branch stays, "
                                     "`wt switch` makes the folder again, and ignored build output needs a new build"),
    "group:bundle-copies": Junk("delete", RECENT, "rm",
                                "git bundles whose every commit GitHub holds, in the default branch or a merged pull "
                                "request; `git bundle create` makes one again"),
    "group:pnpm-stores": Junk("delete", RECENT, "rm",
                              "package stores whose projects are all gone; pnpm downloads the packages again"),
    "group:claude-session-tmp": Junk("delete", RECENT, "rm",
                                     "Claude Code's temporary folders of ended sessions; their task output does not "
                                     "come back"),
    "group:agent-empty-dirs": Junk("delete", RECENT, "rmdir-tree",
                                   "empty folders of ended Claude Code sessions and Codex chats, and empty worktree parents; "
                                   "the tool makes each again when it needs it"),
    "group:old-versions": Junk("delete", RECENT, "rm",
                               "tool versions older than the newest 2 that no process runs"),
    "group:old-logs": Junk("delete", 7 * 86400, "rm", "log files unchanged 7+ days; they do not come back"),
    "group:agent-leftovers": Junk("delete", RECENT, "rm",
                                  "installer copies and temp files of ended processes, unchanged 24+ h"),
    "group:login-copies": Junk("look", 0, "rm",
                               "copies of a tool's login file in an agent's run folder; each stays valid as long as "
                               "the login does; delete it by hand once no run reads it"),
    "group:swap": Junk("look", 0, "trash", f"editor swap files; one can hold unsaved text; {TRASH_SUFFIX}"),
    "group:backups": Junk("look", 0, "trash", f"`*~` and `*.bak` backups; {TRASH_SUFFIX}"),
}
GROUP_BY_NAME = {
    re.compile(r".+\.(crdownload|part)"): "group:downloads",
    re.compile(r"\..+\.sw[nop]|#.+#"): "group:swap",
    re.compile(r".+~|.+\.bak"): "group:backups",
}
# A tool's data folder copied aside before an upgrade, such as `opencode.bak-20261028`.
BACKUP_DIR = re.compile(r".+\.bak(?:[-.]\d{6,}.*)?")
NAME_SEARCH_DEPTH = 12
UNFINISHED_DEPTH = 3
BACKUP_HOME = re.compile(re.escape(f"{HOME}/backups/") + r"(?:[^/]+/)*?home/(.+)")
USER_DIRS = [f"{HOME}/Downloads", f"{HOME}/Documents", f"{HOME}/Desktop"]
PLAN_NAME = re.compile(r"(?i).*(tasks|plan|brief|handoff|queue|work-order).*\.md")
DOC_MAX = 2 * 2**20
WORKSPACE = f"{HOME}/Desktop/workspace"
WORKTREES = f"{WORKSPACE}/worktrees"
WORKTREE_CACHES = {".devenv/state/prek", ".vite/deps", ".wrangler/cache"}
OUT_DIR = os.path.join(tempfile.gettempdir(), "disk-cleanup")
RUNTIME_PREFIXES = ("systemd-private-", ".X11-unix", "pulse-")
NEEDS_PASSWORD = ["/var/log", "/var/cache"]
NIX_STORE = "/nix/store"
KEEP_GENERATIONS = 5
STORE_PARENTS = (HOME, "/tmp", f"{WORKTREES}/*")
# Ignored entries of a worktree that an install, a build or a test run makes again.
WORKTREE_BUILD = {"node_modules", ".venv", ".devenv", ".direnv", ".wrangler", ".next", ".vinext", ".vite", ".turbo", ".astro",
                  ".svelte-kit", "dist", "build", "target", "coverage", "next-env.d.ts", "__pycache__", ".pytest_cache",
                  ".ruff_cache", ".mypy_cache", ".pre-commit-config.yaml", ".devenv.flake.nix"}
# What git's is_git_directory() checks.
GIT_DIR = {"HEAD", "objects", "refs"}

TABLES = load_tables()
DELETE, DELETE_BY_COMMAND, LEAVE = TABLES["delete"], TABLES["delete_by_command"], TABLES["leave"]
BACKUP_DELETE, BACKUP_TRASH = TABLES["backup_delete"], TABLES["backup_trash"]
OLD_VERSIONS, OLD_LOGS, LEFTOVERS = TABLES["old_versions"], TABLES["old_logs"], TABLES["leftovers"]
TRANSCRIPTS = TABLES["transcripts"]
WORK_CONTAINERS, SNAPSHOT_IMAGES = TABLES["work_containers"], TABLES["snapshot_images"]
KEEP_VERSIONS = 2
SESSION_DIRS = ("session-env", "tasks")
LOGIN_FILES = {"auth.json", ".credentials.json"}
LOGIN_DEPTH = 5
CAPTURE = {".png", ".jpg", ".jpeg", ".webp", ".avif", ".gif", ".pdf", ".zip", ".trace", ".network", ".har",
           ".webm", ".mp4"}
