"""Helpers for the hook tests: throwaway git repositories, and bash-guard.py run as Claude Code runs it. The tests run
from the hooks folder, which puts its modules on sys.path: `python3 -m unittest discover -s tests -t .`.

A repository counts as a shared main checkout only outside /tmp and $TMPDIR (checkouts.is_shared_checkout), so the
repositories live under $XDG_RUNTIME_DIR, or under ~/.cache when it is not set.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

HOOKS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

GIT_ENV = {
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_AUTHOR_NAME": "test",
    "GIT_AUTHOR_EMAIL": "test@example.invalid",
    "GIT_COMMITTER_NAME": "test",
    "GIT_COMMITTER_EMAIL": "test@example.invalid",
}
os.environ.update(GIT_ENV)


def git(directory, *args):
    subprocess.run(["git", "-C", directory, *args], check=True, capture_output=True)


def scratch_root():
    """A new directory outside /tmp, which the caller removes."""
    base = os.environ.get("XDG_RUNTIME_DIR")
    if not base or not os.path.isdir(base):
        base = os.path.join(os.path.expanduser("~"), ".cache")
        os.makedirs(base, exist_ok=True)
    return tempfile.mkdtemp(prefix="hook-tests-", dir=base)


def make_repository(root):
    """A main checkout at root/main with a.txt, sub/b.txt and sub/deeper/c.txt committed and each file edited, and a
    linked worktree of it at root/worktree."""
    main = os.path.join(root, "main")
    os.makedirs(os.path.join(main, "sub", "deeper"))
    git(main, "init", "-q", "-b", "main")
    for name in ("a.txt", "sub/b.txt", "sub/deeper/c.txt"):
        with open(os.path.join(main, name), "w") as f:
            f.write("committed\n")
    git(main, "add", "--", ".")
    git(main, "-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", "init")
    worktree = os.path.join(root, "worktree")
    git(main, "worktree", "add", "-q", "-b", "task", worktree)
    for checkout in (main, worktree):
        for name in ("a.txt", "sub/b.txt", "sub/deeper/c.txt"):
            with open(os.path.join(checkout, name), "a") as f:
                f.write("edited\n")
    return main, worktree


def remove(root):
    shutil.rmtree(root, ignore_errors=True)


def run_guard(command, cwd, raw=None):
    """bash-guard.py's exit code and its answer (the parsed JSON, or None when it printed nothing) for a Bash call of
    command run in cwd. raw replaces the whole hook input."""
    data = raw if raw is not None else json.dumps(
        {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": command}, "cwd": cwd})
    p = subprocess.run([sys.executable, os.path.join(HOOKS, "bash-guard.py")], input=data, capture_output=True,
                       text=True, timeout=30, check=False, env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
    out = p.stdout.strip()
    return p.returncode, json.loads(out) if out else None, p.stderr


def deny_reason(answer):
    if not answer:
        return ""
    return answer.get("hookSpecificOutput", {}).get("permissionDecisionReason", "")
