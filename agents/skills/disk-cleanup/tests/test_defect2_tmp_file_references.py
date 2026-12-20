"""Defect 2: a /tmp file that a live session or a handoff names stays, in the survey and at removal."""

import os
import unittest

import classify
import remove
from rows import Row

from tests import FixtureCase


class NamedFile(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        self.area_dir = self.area()
        self.named = self.make(f"{self.area_dir}/results.txt")
        self.other = self.make(f"{self.area_dir}/scrap.txt")

    def survey(self) -> set[str]:
        """The paths that group:stale-tmp offers for the two files."""
        stale = [(p, 0.0, 8192) for p in (self.named, self.other)]
        groups = classify.junk_rows({}, stale, [], {}, set())
        return {p for g in groups if g.path == "group:stale-tmp" for p in g.members}

    def check(self, path: str) -> remove.Outcome:
        """remove.py's dry run for a one-member group row."""
        row = Row("group:stale-tmp", "delete", "stale", how="rm", members={path: 8192})
        return remove.process(row, {}, set(), [], really=False)

    def test_defect2_survey_keeps_a_file_a_handoff_names(self) -> None:
        self.handoff_naming(self.named)
        offered = self.survey()
        self.assertIn(self.other, offered, "the unnamed file is not offered, so the setup is wrong")
        self.assertNotIn(self.named, offered, "group:stale-tmp offers a file a handoff names")

    def test_defect2_survey_keeps_a_file_a_live_session_names(self) -> None:
        self.start_session_naming(self.named)
        offered = self.survey()
        self.assertIn(self.other, offered, "the unnamed file is not offered, so the setup is wrong")
        self.assertNotIn(self.named, offered, "group:stale-tmp offers a file a live session names")

    def test_defect2_removal_keeps_a_file_a_handoff_names(self) -> None:
        self.handoff_naming(self.named)
        self.assertFalse(self.check(self.other).kept, "the unnamed file is kept, so the setup is wrong")
        self.assertTrue(self.check(self.named).kept, "remove.py would remove a file a handoff names")

    def test_defect2_removal_keeps_a_file_a_live_session_names(self) -> None:
        self.start_session_naming(self.named)
        self.assertFalse(self.check(self.other).kept, "the unnamed file is kept, so the setup is wrong")
        self.assertTrue(self.check(self.named).kept, "remove.py would remove a file a live session names")


class NamedEmptyFolder(FixtureCase):
    """An empty folder in /tmp goes through group:empty-dirs, which takes the same look as a stale file."""

    def setUp(self) -> None:
        super().setUp()
        self.area_dir = self.area()
        self.named = f"{self.area_dir}/results"
        self.other = f"{self.area_dir}/scrap"
        os.makedirs(self.named)
        os.makedirs(self.other)

    def offered(self) -> set[str]:
        groups = classify.junk_rows({}, [], [self.named, self.other], {}, set())
        return {p for g in groups if g.path == "group:empty-dirs" for p in g.members}

    def check(self, path: str) -> remove.Outcome:
        row = Row("group:empty-dirs", "delete", "empty", how="rmdir", members={path: 0})
        return remove.process(row, {}, set(), [], really=False)

    def test_defect2_survey_keeps_an_empty_folder_a_handoff_names(self) -> None:
        self.handoff_naming(self.named)
        offered = self.offered()
        self.assertIn(self.other, offered, "the unnamed folder is not offered, so the setup is wrong")
        self.assertNotIn(self.named, offered, "group:empty-dirs offers an empty folder a handoff names")

    def test_defect2_survey_keeps_an_empty_folder_a_live_session_names(self) -> None:
        self.start_session_naming(self.named)
        offered = self.offered()
        self.assertIn(self.other, offered, "the unnamed folder is not offered, so the setup is wrong")
        self.assertNotIn(self.named, offered, "group:empty-dirs offers an empty folder a live session names")

    def test_defect2_removal_keeps_an_empty_folder_a_handoff_names(self) -> None:
        self.handoff_naming(self.named)
        self.assertFalse(self.check(self.other).kept, "the unnamed folder is kept, so the setup is wrong")
        self.assertTrue(self.check(self.named).kept, "remove.py would remove an empty folder a handoff names")

    def test_defect2_removal_keeps_an_empty_folder_a_live_session_names(self) -> None:
        self.start_session_naming(self.named)
        self.assertFalse(self.check(self.other).kept, "the unnamed folder is kept, so the setup is wrong")
        self.assertTrue(self.check(self.named).kept, "remove.py would remove an empty folder a live session names")


class NamedDuringRun(FixtureCase):
    def test_defect2_removal_reads_the_documents_again_for_each_row(self) -> None:
        """One process takes two rows; a handoff written after the first row protects the file of the second."""
        area = self.area()
        first, second = (self.make(f"{area}/{n}.txt") for n in ("first", "second"))
        rows = [Row(f"group:stale-tmp-{n}", "delete", "stale", how="rm", members={p: 8192})
                for n, p in (("a", first), ("b", second))]
        self.assertFalse(remove.process(rows[0], {}, set(), [], really=False).kept)
        self.handoff_naming(second)
        out = remove.process(rows[1], {}, set(), [], really=False)
        self.assertTrue(out.kept, "the second row would remove a file a handoff named after the first row began")


if __name__ == "__main__":
    unittest.main()
