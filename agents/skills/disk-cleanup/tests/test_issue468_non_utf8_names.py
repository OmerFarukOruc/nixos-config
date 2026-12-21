"""Issue #468: a file name that is not UTF-8 crashed the survey, and the path must still reach remove.py."""

import contextlib
import dataclasses
import io
import json
import os
import shutil
import sys
import time
import unittest
from unittest import mock

import classify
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

    def test_du_size_of_a_folder_that_holds_the_name(self) -> None:
        self.assertGreaterEqual(self.no_raise(measure.du_size, self.folder), 8192)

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
