import math
import os
import subprocess
import time


def git(directory, *args, deadline=math.inf):
    """The output of git run in directory, or None when it fails or when the time.monotonic() value deadline leaves no
    time; a run is cut at 3 s or at the deadline."""
    timeout = min(3, deadline - time.monotonic())
    if timeout <= 0:
        return None
    try:
        p = subprocess.run(["git", "-C", directory, *args], capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None  # ValueError: a NUL byte or a lone surrogate, which no path holds
    return p.stdout.strip() if p.returncode == 0 else None


def _in_scratch(path):
    home = os.path.realpath(os.path.expanduser("~")) + os.sep
    tmpdir = os.path.realpath(os.environ.get("TMPDIR") or "/tmp") + os.sep
    tmpdir_holds_home = home.startswith(tmpdir)
    scratch = [os.path.realpath("/tmp") + os.sep] + ([] if tmpdir_holds_home else [tmpdir])
    return any(os.path.realpath(path).startswith(d) for d in scratch)


def _git_dirs(directory, deadline):
    """The git dir and the common git dir of the checkout at directory, or None when git cannot read them."""
    dirs = git(directory, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", deadline=deadline)
    lines = (dirs or "").splitlines()
    return lines if len(lines) == 2 else None


def is_shared_checkout(directory, deadline=math.inf):
    dirs = _git_dirs(directory, deadline)
    if dirs is None or git(directory, "rev-parse", "--is-bare-repository", deadline=deadline) != "false":
        return False
    return dirs[0] == dirs[1] and not _in_scratch(dirs[0])


def private_checkout(directory, deadline=math.inf):
    """"scratch" for a repository under /tmp or $TMPDIR, also one the call has yet to create there, "linked" for a
    linked worktree of any other repository, and None for every other directory."""
    try:
        dirs = _git_dirs(directory, deadline)
        if dirs is None:
            return "scratch" if not _holds_checkout(directory) and _in_scratch(directory) else None
        if _in_scratch(dirs[1]):
            return "scratch"
    except ValueError:  # a NUL byte or a lone surrogate, which no path holds
        return None
    return "linked" if dirs[0] != dirs[1] else None


def _holds_checkout(directory):
    """Whether directory or a folder above it holds a `.git` file or repository, so a checkout exists that git did not
    read."""
    path = os.path.realpath(directory)
    while path != os.path.dirname(path):
        dot_git = os.path.join(path, ".git")
        if os.path.isfile(dot_git) or os.path.lexists(os.path.join(dot_git, "HEAD")):
            return True
        path = os.path.dirname(path)
    return False
