"""Publish regular Codex role files without taking ownership of local roles."""

import errno
import fcntl
import hashlib
import json
import os
import sys
import tempfile
import tomllib
from pathlib import Path

STAMP = "user.home-manager.codex-role-sha256"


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


def refresh(path, source):
    data = Path(source).read_bytes()
    tomllib.loads(data.decode())
    if path.is_symlink() or (path.exists() and not managed(path)):
        raise RuntimeError("refusing to replace a local or modified role")
    if not path.exists() or path.read_bytes() != data:
        publish(path, data)


def sync(directory, sources):
    failed = False
    for name in sorted(sources.keys() | {p.name for p in directory.glob("*.toml")}):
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
    roles = Path.home() / ".codex/agents"
    roles.mkdir(parents=True, exist_ok=True)
    with (roles / ".sync.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        sys.exit(sync(roles, json.loads(Path(sys.argv[1]).read_text())))
