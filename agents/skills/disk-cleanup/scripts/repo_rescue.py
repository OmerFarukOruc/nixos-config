#!/usr/bin/env python3
"""List the git work in a folder that no remote holds, and save it before the folder goes.

repo_rescue.py FOLDER [--check-github] [--save DIR]

Finds every git repository under FOLDER (outside node_modules) and prints, for each one that holds
anything, its commits that no remote-tracking branch reaches (from HEAD, branches, and tags), its
tracked changes, its untracked files, and its stashes. --check-github asks `gh api` whether each such
commit is on the repository's GitHub origin, which catches a push made after the folder was copied.
--save DIR writes into DIR/<number>-<repository> mode 0700: `unpushed.bundle` (git bundle, verified),
`unstaged.patch` and `staged.patch` (git diff, binary-safe), `stash-N.patch` (with its untracked files),
and every untracked file under MAX_UNTRACKED. A commit that only a stale remote-tracking branch of a hosted remote reaches is
not listed, because the folder's remote-tracking branches are all it can read; a remote that is a local path is
ignored, so what only it held counts as unpushed; --check-github tests the
commits that are listed, so a copy whose remotes have moved on since deserves a `git fetch` first. A repository git cannot read is listed as unreadable. The exit status is 2 when
FOLDER is missing, a folder or repository is unreadable, a bare repository or a mount lies inside, a save fails
or leaves something out (an untracked file of MAX_UNTRACKED or more, or one that is not a regular file), and then nothing is known to be safe to
delete. Reads FOLDER only (git runs with --no-optional-locks, so it does not rewrite an index).
"""

import argparse
import os
import re
import subprocess
import sys

MAX_UNTRACKED = 2 * 2**20


def git_bytes(repo: str, *args: str) -> bytes | None:
    """Raw output of a git command, or None when it fails."""
    proc = subprocess.run(["git", "--no-optional-locks", "--no-lazy-fetch", "-c", "safe.directory=*", "-C", repo, *args],
                          capture_output=True, check=False)
    return proc.stdout if proc.returncode == 0 else None


def git(repo: str, *args: str) -> str | None:
    """Output of a git command as text, or None when it fails."""
    out = git_bytes(repo, *args)
    return out.decode(errors="replace") if out is not None else None


def repositories(folder: str, unreadable: list[str]) -> tuple[list[str], list[str]]:
    """Every repository and every bare repository under folder; a folder os.walk cannot enter goes in unreadable."""
    found, bare = [], []
    for here, dirs, files in os.walk(folder, onerror=lambda e: unreadable.append(str(e.filename))):
        names = {*dirs, *files}
        if ".git" in names:
            found.append(here)
        elif {"HEAD", "objects", "refs"} <= names:
            bare.append(here)
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
    return sorted(found), sorted(bare)


def mounts_inside(folder: str) -> list[str]:
    """Mount points equal to folder or below it, from /proc/self/mountinfo; a recursive chmod or rm would cross them."""
    root, found = os.path.realpath(folder), []
    with open("/proc/self/mountinfo") as f:
        for line in f:
            point = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), line.split()[4])
            if point == root or point.startswith(root.rstrip("/") + "/"):
                found.append(point)
    return found


def hosted(repo: str) -> list[str]:
    """`--remotes=NAME` for each remote whose URL is a hosted one; a remote that is a local path proves nothing."""
    args = []
    for name in (git(repo, "remote") or "").split():
        if re.match(r"(https?://|ssh://|git://|[\w.-]+@[\w.-]+:)", (git(repo, "remote", "get-url", name) or "").strip()):
            args.append(f"--remotes={name}")
    return args


def on_github(repo: str, sha: str) -> bool:
    match = re.search(r"github\.com[:/](.+?)(?:\.git)?$", (git(repo, "remote", "get-url", "origin") or "").strip())
    if not match:
        return False
    proc = subprocess.run(["gh", "api", f"repos/{match.group(1)}/commits/{sha}", "--jq", ".sha"],
                          capture_output=True, text=True, check=False)
    return proc.returncode == 0 and proc.stdout.strip() == sha


def not_remote(repo: str) -> list[str]:
    """Exclude what hosted remotes hold; with none, nothing is excluded and every commit counts as unpushed."""
    remotes = hosted(repo)
    return ["--not", *remotes] if remotes else []


def tips(repo: str) -> list[str]:
    """The revisions that reach work: HEAD when it exists, every branch, every tag."""
    head = ["HEAD"] if git(repo, "rev-parse", "--verify", "-q", "HEAD") is not None else []
    return [*head, "--branches", "--tags"]


def state(repo: str, check: bool) -> dict | None:
    """What the repository holds that no remote does, or None when git could not read it."""
    unpushed = git(repo, "rev-list", *tips(repo), *not_remote(repo))
    status = git(repo, "status", "--porcelain")
    untracked = git(repo, "ls-files", "-z", "--others", "--exclude-standard")
    stashes = git(repo, "stash", "list", "--format=%gd")
    if unpushed is None or status is None or untracked is None or stashes is None:
        return None
    shas = unpushed.split()
    if check:
        shas = [s for s in shas if not on_github(repo, s)]
    return {"unpushed": shas,
            "dirty": [line for line in status.splitlines() if not line.startswith("??")],
            "untracked": [n for n in untracked.split("\0") if n],
            "stashes": stashes.split()}


def write_patch(repo: str, out: str, name: str, *args: str) -> bool:
    data = git_bytes(repo, *args)
    if data is None:
        return False
    with open(os.path.join(out, name), "wb") as f:
        f.write(data)
    return True


def save(repo: str, found: dict, out: str) -> bool:
    """Write what the repository holds into out; True only when every part was written and the bundle verifies."""
    os.makedirs(out, mode=0o700, exist_ok=True)
    ok = True
    if found["unpushed"]:
        bundle = os.path.join(out, "unpushed.bundle")
        ok &= git(repo, "bundle", "create", bundle, *tips(repo), *not_remote(repo)) is not None
        ok &= git(repo, "bundle", "verify", bundle) is not None
    if found["dirty"]:
        ok &= write_patch(repo, out, "unstaged.patch", "diff", "--binary")
        ok &= write_patch(repo, out, "staged.patch", "diff", "--cached", "--binary")
    for ref in found["stashes"]:
        ok &= write_patch(repo, out, f"stash-{re.sub(r'[^0-9]', '', ref)}.patch",
                          "stash", "show", "-p", "--binary", "--include-untracked", ref)
    skipped = []
    for name in found["untracked"]:
        path = os.path.join(repo, name)
        target = os.path.join(out, "untracked", name)
        if os.path.islink(path):
            os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
            os.symlink(os.readlink(path), target)
        elif os.path.isfile(path) and os.path.getsize(path) < MAX_UNTRACKED:
            os.makedirs(os.path.dirname(target), mode=0o700, exist_ok=True)
            with open(path, "rb") as src, open(target, "wb") as dst:
                dst.write(src.read())
        else:
            skipped.append(name)
    if skipped:
        with open(os.path.join(out, "skipped.txt"), "w") as f:
            f.write("\n".join(skipped) + "\n")
        print(f"{len(skipped)} untracked entries of {os.path.basename(out)} were not saved (too large or not a "
              "regular file); see skipped.txt", file=sys.stderr)
    return bool(ok) and not skipped


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("folder")
    parser.add_argument("--check-github", action="store_true")
    parser.add_argument("--save", metavar="DIR")
    args = parser.parse_args()
    if not os.path.isdir(args.folder):
        print(f"{args.folder} is not a folder", file=sys.stderr)
        return 2
    destination = os.path.abspath(args.save) if args.save else None
    unreadable: list[str] = []
    repos, bare = repositories(args.folder, unreadable)
    problems = len(unreadable)
    for mount in mounts_inside(args.folder):
        print(f"{mount} is a mount inside the folder; a recursive chmod or rm would cross it", file=sys.stderr)
        problems += 1
    for path in bare:
        print(f"{path} is a bare repository; bundle it by hand (git bundle create FILE --all)", file=sys.stderr)
        problems += 1
    if destination and os.path.isdir(destination) and os.listdir(destination):
        print(f"{destination} is not empty; save into a new folder", file=sys.stderr)
        return 2
    for path in unreadable:
        print(f"cannot read {path}, so a repository inside it may be missing", file=sys.stderr)
    print("| Repository | Unpushed | Dirty | Untracked | Stashes |\n| --- | --- | --- | --- | --- |")
    for number, repo in enumerate(repos):
        name = os.path.relpath(repo, args.folder)
        found = state(repo, args.check_github)
        if found is None:
            print(f"| {name} | unreadable | unreadable | unreadable | unreadable |")
            problems += 1
            continue
        if not any(found.values()):
            continue
        print(f"| {name} | " + " | ".join(str(len(found[k])) for k in found) + " |")
        target = os.path.join(destination, f"{number:03d}-{name.replace('/', '-')}") if destination else None
        try:
            saved = save(repo, found, target) if target else True
        except OSError as e:
            print(f"saving {name}: {e}", file=sys.stderr)
            saved = False
        if not saved:
            print(f"saving {name} failed", file=sys.stderr)
            problems += 1
    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
