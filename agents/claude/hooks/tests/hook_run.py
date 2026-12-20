"""Helpers for the hook tests: throwaway git repositories, and bash-guard.py run as Claude Code runs it. The tests run
from the hooks folder, which puts its modules on sys.path: `python3 -m unittest discover -s tests -t .`.

A repository counts as a shared main checkout only outside /tmp and $TMPDIR (checkouts.is_shared_checkout), so the
repositories live under $XDG_RUNTIME_DIR, or under ~/.cache when that folder does not qualify.

A git hook exports GIT_DIR, GIT_INDEX_FILE and their kin, and with them every git command would act on the repository
that runs the hook. So no fixture git command and no hook run inherits a GIT_* variable: clean_environment() leaves
them all out, and isolate() puts that environment in place of os.environ for a test module.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HOOKS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

GIT_ENV = {
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_AUTHOR_NAME": "test",
    "GIT_AUTHOR_EMAIL": "test@example.invalid",
    "GIT_COMMITTER_NAME": "test",
    "GIT_COMMITTER_EMAIL": "test@example.invalid",
}


def clean_environment():
    """os.environ without any GIT_* variable, plus GIT_ENV."""
    return {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")}, **GIT_ENV}


def isolate():
    """Run the rest of the calling test module with clean_environment() as os.environ, so the checks the tests call
    in-process run git on the fixtures too. Call it from setUpModule."""
    patcher = mock.patch.dict(os.environ, clean_environment(), clear=True)
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)


def git(directory, *args):
    subprocess.run(["git", "-C", directory, *args], check=True, capture_output=True, env=clean_environment())


def _scratch_prefixes():
    """The folders whose repositories is_shared_checkout never counts as shared, with a trailing separator."""
    home = os.path.realpath(os.path.expanduser("~")) + os.sep
    tmpdir = os.path.realpath(os.environ.get("TMPDIR") or "/tmp") + os.sep
    return [os.path.realpath("/tmp") + os.sep] + ([] if home.startswith(tmpdir) else [tmpdir])


def scratch_root():
    """A new folder for the test repositories that is_shared_checkout can count as shared; the caller removes it."""
    prefixes = _scratch_prefixes()
    for base in (os.environ.get("XDG_RUNTIME_DIR"), os.path.join(os.path.expanduser("~"), ".cache")):
        if not base or not os.path.isabs(base):
            continue
        if any((os.path.realpath(base) + os.sep).startswith(prefix) for prefix in prefixes):
            continue
        os.makedirs(base, exist_ok=True)
        return tempfile.mkdtemp(prefix="hook-tests-", dir=base)
    raise RuntimeError("no folder outside /tmp and $TMPDIR for the test repositories: set XDG_RUNTIME_DIR to one")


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
    shutil.rmtree(root)


def run_guard(command, cwd, raw=None):
    """bash-guard.py's exit code and its answer (the parsed JSON, or None when it printed nothing) for a Bash call of
    command run in cwd. raw replaces the whole hook input."""
    data = raw if raw is not None else json.dumps(
        {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": command}, "cwd": cwd})
    p = subprocess.run([sys.executable, os.path.join(HOOKS, "bash-guard.py")], input=data, capture_output=True,
                       text=True, timeout=30, check=False,
                       env={**clean_environment(), "PYTHONDONTWRITEBYTECODE": "1"})
    out = p.stdout.strip()
    return p.returncode, json.loads(out) if out else None, p.stderr


def deny_reason(answer):
    if not answer:
        return ""
    return answer.get("hookSpecificOutput", {}).get("permissionDecisionReason", "")
