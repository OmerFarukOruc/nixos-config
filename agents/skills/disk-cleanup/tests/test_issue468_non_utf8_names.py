"""Issue #468: a file name that is not UTF-8 crashed the survey, and the path must still reach remove.py."""

import contextlib
import dataclasses
import io
import json
import os
import shutil
import subprocess
import sys
import time
import unittest
from unittest import mock

import activity
import classify
import holders
import measure
import remove
from config import SURVEY_FORMAT
from rows import Row

from tests import FixtureCase

BAD = b"name-\xff"  # 0xff never occurs in UTF-8


class NonUtf8Names(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        self.folder = f"{self.fx}/scan"
        os.makedirs(self.folder)
        self.bad = os.fsdecode(os.path.join(os.fsencode(self.folder), BAD))
        with open(self.bad, "wb") as f:
            f.write(b"x" * 8192)

    def test_scan_keeps_the_bytes_of_the_name(self) -> None:
        with mock.patch.object(measure, "SCAN", [self.folder]), mock.patch.object(measure, "FLOOR", 1):
            sizes, unreadable = self.no_raise(measure.scan)
        self.assertIn(self.bad, sizes)
        self.assertEqual(os.fsencode(self.bad), os.path.join(os.fsencode(self.folder), BAD))
        self.assertEqual(unreadable, [])

    def test_du_size_of_the_name(self) -> None:
        bad_dir = os.fsdecode(os.fsencode(self.folder) + b"-" + BAD)
        os.makedirs(bad_dir)
        with open(f"{bad_dir}/data", "wb") as f:
            f.write(b"x" * 8192)
        self.assertGreaterEqual(self.no_raise(measure.du_size, bad_dir), 8192)

    def test_trash_move_of_the_name(self) -> None:
        """A stale /tmp folder goes to the Trash; its .trashinfo holds the name's bytes percent-encoded."""
        area = self.area()
        bad_dir = os.fsdecode(os.path.join(os.fsencode(area), BAD))
        self.make(f"{bad_dir}/data")
        trash = f"{self.home}/.local/share/Trash"
        row = Row("group:stale-tmp-dirs", "delete", "stale", how="tmp-trash", members={bad_dir: 8192})
        self.addCleanup(shutil.rmtree, f"{os.environ['XDG_STATE_HOME']}/disk-cleanup", True)
        with mock.patch.object(remove, "TRASH_DIR", trash):
            out = self.no_raise(remove.process, row, {}, set(), [], True)
        self.assertFalse(os.path.lexists(bad_dir), out.result)
        self.assertEqual(os.listdir(f"{trash}/files"), [os.fsdecode(BAD)])
        with open(f"{trash}/info/{os.fsdecode(BAD)}.trashinfo") as f:
            self.assertIn("Path=" + area.replace(" ", "%20") + "/name-%FF\n", f.read())

    def test_in_use_check_of_the_name(self) -> None:
        """A process that names the path in its command line uses it."""
        proc = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)", self.bad])
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        for _ in range(50):
            with open(f"/proc/{proc.pid}/cmdline", "rb") as f:
                if BAD in f.read():
                    break
            time.sleep(0.05)
        hits = self.no_raise(holders.users, [self.bad])
        self.assertIn(str(proc.pid), [h.pid for h in hits.get(self.bad, [])], hits)

    def test_worktree_list_of_the_name(self) -> None:
        repo = f"{self.home}/Desktop/workspace/repo"
        os.makedirs(repo)
        bad_tree = os.path.join(os.fsencode(self.home), b"Desktop/workspace/worktrees", BAD)
        for args in (["init", "-q"], ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q",
                                     "--allow-empty", "-m", "x"], ["worktree", "add", "-q", "--detach", bad_tree]):
            subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True)
        trees = self.no_raise(activity.registered_worktrees)
        self.assertIn(os.fsdecode(bad_tree), trees)

    def test_tmp_row_dates_the_name(self) -> None:
        row = Row(self.bad, "delete", "", members=None)
        self.no_raise(classify.date_tmp, [row], {self.bad: []})
        self.assertTrue(row.reason.startswith("created "), row.reason)
        self.assertNotIn("unknown date", row.reason)

    def test_survey_json_brings_the_name_back_to_remove(self) -> None:
        out = f"{self.fx}/out"
        os.makedirs(out)
        row = Row(self.bad, "delete", "stale", how="rm", alloc=8192, frees=8192)
        survey = {"format": SURVEY_FORMAT, "generated": time.time(), "docker_host": None, "docker_root": None,
                  "podman_root": None, "rows": [dataclasses.asdict(row)]}
        with open(f"{out}/survey.json", "w") as f:
            json.dump(survey, f)
        self.addCleanup(shutil.rmtree, f"{os.environ['XDG_STATE_HOME']}/disk-cleanup", True)
        shown = io.StringIO()
        with (mock.patch.object(remove, "OUT_DIR", out), mock.patch.object(sys, "argv", ["remove.py", self.bad]),
              contextlib.redirect_stdout(shown)):
            remove.main()
        self.assertFalse(os.path.lexists(self.bad), shown.getvalue())


if __name__ == "__main__":
    unittest.main()
