"""Tests for the disk-cleanup scripts.

Importing this package creates one temporary folder under /tmp, points HOME and the state folder at it, and
deletes it at exit. Every fixture of a test lives in a folder that the test creates inside it and removes after.
Run from the skill folder: python3 -I -m unittest discover -s tests -t .
"""

import atexit
import datetime
import json
import os
import shutil
import sys
import tempfile
import unittest
import uuid
from unittest import mock

sys.dont_write_bytecode = True
SCRIPTS = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "scripts")
ROOT = os.path.realpath(tempfile.mkdtemp(prefix="disk-cleanup-test-", dir="/tmp"))
atexit.register(shutil.rmtree, ROOT, True)
os.makedirs(f"{ROOT}/tmp")
os.environ.update(HOME=f"{ROOT}/home", XDG_STATE_HOME=f"{ROOT}/state", TMPDIR=f"{ROOT}/tmp")
os.makedirs(os.environ["HOME"])
tempfile.tempdir = f"{ROOT}/tmp"
sys.path.insert(0, SCRIPTS)

import activity
import classify
import remove
from config import Area


def inside_fixture(path: str) -> bool:
    return os.path.realpath(path).startswith(ROOT + os.sep)


def clear_caches() -> None:
    """Forget what the scripts cached, since each test builds its own world."""
    for module in list(sys.modules.values()):
        if getattr(module, "__file__", None) and os.path.dirname(os.path.abspath(module.__file__)) == SCRIPTS:
            for obj in vars(module).values():
                if hasattr(obj, "cache_clear"):
                    obj.cache_clear()


class FixtureCase(unittest.TestCase):
    """A test case with its own folder (self.fx) and a home folder (self.home) in it.

    The scripts read their home, handoffs, workspace and agent folders from module constants, which each test
    points at its folder. remove._run, which every removal goes through, refuses a target outside the fixture.
    """

    def setUp(self) -> None:
        self.fx = tempfile.mkdtemp(dir=ROOT)
        self.addCleanup(shutil.rmtree, self.fx, True)
        self.home = f"{self.fx}/home"
        os.makedirs(self.home)
        clear_caches()
        self.addCleanup(clear_caches)
        for module, name, value in (
            (activity, "HOME", self.home), (activity, "HANDOFFS", f"{self.home}/handoffs"),
            (activity, "AGENT_RUNS", f"{self.home}/agent-runs"), (activity, "AGENTS_TMP", f"{self.fx}/agents-tmp"),
            (activity, "WORKSPACE", f"{self.home}/Desktop/workspace"), (classify, "HOME", self.home),
            (classify, "AREAS", {}),
        ):
            patcher = mock.patch.object(module, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        real_run = remove._run

        def guarded(cmd: list[str]) -> None:
            targets = cmd[cmd.index("--") + 1:] if "--" in cmd else []
            self.assertTrue(targets and all(inside_fixture(t) for t in targets), f"{cmd} reaches outside the fixture")
            real_run(cmd)

        patcher = mock.patch.object(remove, "_run", guarded)
        patcher.start()
        self.addCleanup(patcher.stop)

    def area(self, name: str = "area") -> str:
        """A folder that stands for /tmp: classify.AREAS lists it, with a window of one hour."""
        path = f"{self.fx}/{name}"
        os.makedirs(path)
        classify.AREAS[path] = Area(3600, "tmpfiles would delete it")
        return path

    def make(self, path: str, text: str = "x" * 8192) -> str:
        """A file with parent folders; the path must lie in the fixture."""
        self.assertTrue(inside_fixture(path), path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
        return path

    def handoff_naming(self, path: str) -> None:
        self.make(f"{self.home}/handoffs/next.md", f"Next session: the result is in {path}\n")

    def start_session_naming(self, path: str) -> None:
        """A running Claude Code session, this test process, whose transcript names path."""
        sid = str(uuid.uuid4())
        with open("/proc/self/stat") as f:
            start = f.read().rpartition(")")[2].split()[19]
        self.make(f"{self.home}/.claude-fx/sessions/{os.getpid()}.json",
                  json.dumps({"pid": os.getpid(), "sessionId": sid, "procStart": start, "name": "fx"}))
        line = {"timestamp": datetime.datetime.now(datetime.UTC).isoformat(), "text": f"wrote {path}"}
        self.make(f"{self.home}/.claude-fx/projects/p/{sid}.jsonl", json.dumps(line) + "\n")

    def no_raise(self, func, *args):
        """func(*args), or a failed assertion when it raises: the defects are exceptions of the survey."""
        try:
            return func(*args)
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            self.fail(f"{func.__name__} raised {type(e).__name__}: {e}")
