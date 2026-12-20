"""Defect 6: a leave entry that learn.py writes during a remove.py run applies to the next removal."""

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

import remove
from config import SURVEY_FORMAT
from rows import Row

from tests import SCRIPTS, FixtureCase, inside_fixture


class LeaveDuringRun(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        os.makedirs(f"{self.home}/.local/bin")
        self.first = self.make(f"{self.fx}/cache/first")
        self.second = self.make(f"{self.fx}/cache/second")
        group = Row("group:stale-cache", "delete", "stale", how="rm", members={self.first: 8192, self.second: 8192})
        out = f"{self.fx}/out"
        os.makedirs(out)
        survey = {"format": SURVEY_FORMAT, "generated": time.time(), "docker_host": None, "docker_root": None,
                  "podman_root": None, "rows": [dataclasses.asdict(group)]}
        with open(f"{out}/survey.json", "w") as f:
            json.dump(survey, f)
        patcher = mock.patch.object(remove, "OUT_DIR", out)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.addCleanup(shutil.rmtree, f"{os.environ['XDG_STATE_HOME']}/disk-cleanup", True)

    def run_removing(self, *names: str) -> tuple[int, str]:
        """remove.py main() for names, where learn.py marks the second path as a leave path once the first is gone."""
        original = remove.rm_tree

        def remove_then_learn(path: str) -> None:
            self.assertTrue(inside_fixture(path), path)
            original(path)
            if path == self.first:
                subprocess.run([sys.executable, f"{SCRIPTS}/learn.py", "leave", self.second, "Omer keeps it"],
                               check=True, capture_output=True)

        shown = io.StringIO()
        with (mock.patch.dict(remove.MOVERS, {"rm": remove_then_learn}),
              mock.patch.object(sys, "argv", ["remove.py", *names]), contextlib.redirect_stdout(shown)):
            code = remove.main()
        return code, shown.getvalue()

    def test_defect6_leave_entry_applies_to_the_next_named_member(self) -> None:
        code, table = self.run_removing(self.first, self.second)
        self.assertFalse(os.path.lexists(self.first), table)
        self.assertTrue(os.path.lexists(self.second), f"the second member went after learn.py kept it\n{table}")
        self.assertEqual(code, 1)

    def test_defect6_leave_entry_applies_inside_one_group_row(self) -> None:
        code, table = self.run_removing("group:stale-cache")
        self.assertFalse(os.path.lexists(self.first), table)
        self.assertTrue(os.path.lexists(self.second), f"the second member went after learn.py kept it\n{table}")
        self.assertEqual(code, 1)

    def test_defect6_without_a_leave_entry_both_members_go(self) -> None:
        with (mock.patch.object(sys, "argv", ["remove.py", self.first, self.second]),
              contextlib.redirect_stdout(io.StringIO())):
            code = remove.main()
        self.assertEqual((code, os.path.lexists(self.first), os.path.lexists(self.second)), (0, False, False))


class ObjectRow(FixtureCase):
    def test_defect6_real_run_of_an_object_row_ignores_the_leave_reread(self) -> None:
        """A Docker or Podman name is no path: the reread must not resolve it against the working directory."""
        row = Row("Docker volumes", "delete", "anonymous", how="docker-volume", members={"myvolume": 0})
        ran = []
        old = os.getcwd()
        os.chdir("/")
        self.addCleanup(os.chdir, old)

        def exists(_row: Row, name: str, look: object = None) -> bool:
            return look is not None  # present when the checks look, gone after the removal

        with (mock.patch.object(remove, "_run", ran.append), mock.patch.object(remove, "exists", exists),
              mock.patch.object(remove, "inspected", lambda *_: {}), mock.patch.object(remove, "fill_shared_caches"),
              mock.patch.dict(remove.OBJECT_CHECKS, {"docker-volume": lambda *_: None}),
              mock.patch.object(remove, "fs_mounts", lambda _: []), mock.patch.object(remove, "used", lambda _: 0),
              mock.patch.dict(remove.ENGINE_ROOTS, {"docker": self.fx})):
            out = remove.process(row, {}, set(), [], really=True, reread=set)
        self.assertEqual(ran, [["docker", "volume", "rm", "--", "myvolume"]], out.result)
        self.assertFalse(out.kept, out.result)


if __name__ == "__main__":
    unittest.main()
