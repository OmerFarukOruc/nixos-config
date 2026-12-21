"""Publish regular Codex and Grok role files without taking ownership of local roles."""

import errno
import fcntl
import hashlib
import json
import os
import sys
import tempfile
import tomllib
from pathlib import Path

# Copies installed before the Grok roles carry this name, so it stays to keep them managed.
STAMP = "user.home-manager.codex-role-sha256"
SUFFIXES = (".toml", ".md")


def managed(path):
    if path.is_symlink() or not path.is_file():
        return False
    try:
        stamp = os.getxattr(path, STAMP)
    except OSError as error:
        if error.errno == errno.ENODATA:
            return False
        raise
    return stamp == hashlib.sha256(path.read_bytes()).digest()


def publish(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete_on_close=False) as tmp:
        tmp.write(data)
        tmp.close()
        os.setxattr(tmp.name, STAMP, hashlib.sha256(data).digest())
        os.replace(tmp.name, path)


def check(name, data):
    """Refuse a role its CLI cannot read: TOML for Codex, Markdown with YAML frontmatter for Grok."""
    text = data.decode()
    if name.endswith(".toml"):
        tomllib.loads(text)
    elif not (text.startswith("---\n") and "\n---\n" in text[4:]):
        raise ValueError("no frontmatter between --- lines")


def refresh(path, source):
    data = Path(source).read_bytes()
    check(path.name, data)
    if path.is_symlink() or (path.exists() and not managed(path)):
        raise RuntimeError("refusing to replace a local or modified role")
    if not path.exists() or path.read_bytes() != data:
        publish(path, data)


def sync(directory, sources):
    failed = False
    present = {p.name for p in directory.iterdir() if p.name.endswith(SUFFIXES)}
    for name in sorted(sources.keys() | present):
        path = directory / name
        try:
            if name in sources:
                refresh(path, sources[name])
            elif managed(path):
                path.unlink()
        except (OSError, ValueError, RuntimeError) as error:
            print(f"{path}: {error}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    failed = 0
    for folder, sources in json.loads(Path(sys.argv[1]).read_text()).items():
        roles = Path.home() / folder
        try:
            roles.mkdir(parents=True, exist_ok=True)
            with (roles / ".sync.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                failed |= sync(roles, sources)
        except OSError as error:
            print(f"{roles}: {error}", file=sys.stderr)
            failed = 1
    sys.exit(failed)
