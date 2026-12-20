"""Defect 3: ordinary host conditions must not abort the survey."""

import os
import unittest
from unittest import mock

import classify
import measure
from rows import Row

from tests import FixtureCase


class AbsentFolders(FixtureCase):
    def test_defect3_bin_links_without_local_bin(self) -> None:
        self.assertFalse(os.path.exists(f"{self.home}/.local"))
        self.assertEqual(self.no_raise(classify.bin_links), [])

    def test_defect3_bin_links_still_resolve_links(self) -> None:
        target = self.make(f"{self.fx}/tool/versions/1.0/bin")
        os.makedirs(f"{self.home}/.local/bin")
        os.symlink(target, f"{self.home}/.local/bin/tool")
        self.assertEqual(self.no_raise(classify.bin_links), [target])

    def test_defect3_trash_device_without_local_share(self) -> None:
        trash = f"{self.home}/.local/share/Trash"
        self.assertFalse(os.path.exists(f"{self.home}/.local"))
        with mock.patch.object(classify, "TRASH_DIR", trash):
            device = self.no_raise(classify.trash_dev)
        self.assertEqual(device, os.stat(self.home).st_dev)

    def test_defect3_not_yours_for_a_tmp_folder_without_local_share(self) -> None:
        folder = self.make(f"{self.area()}/task/file")
        with mock.patch.object(classify, "TRASH_DIR", f"{self.home}/.local/share/Trash"):
            self.assertIsNone(self.no_raise(classify.not_yours, os.path.dirname(folder), "tmp-trash"))


class Newlines(FixtureCase):
    def test_defect3_scan_reads_a_file_name_with_a_newline(self) -> None:
        top = f"{self.fx}/scan"
        odd = self.make(f"{top}/two\nlines")
        plain = self.make(f"{top}/plain")
        with mock.patch.object(measure, "SCAN", [top]), mock.patch.object(measure, "FLOOR", 1):
            sizes, _ = self.no_raise(measure.scan)
        self.assertIn(odd, sizes)
        self.assertIn(plain, sizes)
        self.assertGreaterEqual(sizes[odd], 8192)

    def test_defect3_date_tmp_reads_a_name_with_a_newline(self) -> None:
        area = self.area()
        odd = self.make(f"{area}/two\nlines")
        plain = self.make(f"{area}/plain")
        rows = [Row(odd, "look", "unlisted"), Row(plain, "look", "unlisted")]
        self.no_raise(classify.date_tmp, rows, {odd: [], plain: []})
        for row in rows:
            self.assertTrue(row.reason.startswith("created "), row.reason)
            self.assertNotIn("unknown date", row.reason)


if __name__ == "__main__":
    unittest.main()
