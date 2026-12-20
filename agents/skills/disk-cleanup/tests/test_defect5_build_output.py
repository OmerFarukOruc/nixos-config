"""Defect 5: node_modules and target keep the unfinished-work checks of the /tmp folder around them."""

import os
import unittest
from unittest import mock

import classify
import remove
from rows import Row

from tests import FixtureCase

BIG = 200 * 2**20


class BuildOutput(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        os.makedirs(f"{self.home}/.local/bin")
        self.area_dir = self.area()
        self.sizes = {}
        for name, build, marker in (("node", "node_modules", "package.json"), ("rust", "target", "Cargo.toml")):
            self.make(f"{self.area_dir}/{name}/{marker}", "{}")
            self.make(f"{self.area_dir}/{name}/{build}/out", "x")
            self.sizes |= {f"{self.area_dir}/{name}": 2 * BIG, f"{self.area_dir}/{name}/{build}": BIG}
        self.sizes[self.area_dir] = 6 * BIG

    def rows(self) -> dict:
        scan, trees = [self.home, self.area_dir], [self.area_dir]
        groups = {*classify.GROUP_DIRS, self.area_dir}
        with (mock.patch.object(classify, "SCAN", scan), mock.patch.object(classify, "BUILD_TREES", trees),
              mock.patch.object(classify, "GROUP_DIRS", groups)):
            return classify.build_rows(dict(self.sizes), {})

    def tasks(self, name: str, mark: str) -> None:
        self.make(f"{self.area_dir}/{name}/TASKS.md", f"- [{mark}] ship it\n")

    def test_defect5_survey_offers_build_output_of_a_finished_folder(self) -> None:
        self.tasks("node", "x")
        self.tasks("rust", "x")
        rows = self.rows()
        for build in ("node/node_modules", "rust/target"):
            self.assertEqual(rows[f"{self.area_dir}/{build}"].kind, "delete", build)

    def test_defect5_survey_keeps_node_modules_of_an_unfinished_folder(self) -> None:
        self.tasks("node", " ")
        rows = self.rows()
        self.assertEqual(rows[f"{self.area_dir}/node"].kind, "look")
        self.assertNotIn(f"{self.area_dir}/node/node_modules", rows, "node_modules is a row of its own")

    def test_defect5_survey_keeps_target_of_an_unfinished_folder(self) -> None:
        self.tasks("rust", " ")
        self.assertNotIn(f"{self.area_dir}/rust/target", self.rows(), "target is a row of its own")

    def test_defect5_removal_keeps_node_modules_of_an_unfinished_folder(self) -> None:
        self.tasks("node", " ")
        row = Row(f"{self.area_dir}/node/node_modules", "delete", "reinstall", how="rm")
        out = remove.process(row, {}, set(), [], really=False)
        self.assertTrue(out.kept, "remove.py would remove node_modules inside a folder with an open TASKS.md")

    def test_defect5_removal_takes_node_modules_of_a_finished_folder(self) -> None:
        self.tasks("node", "x")
        row = Row(f"{self.area_dir}/node/node_modules", "delete", "reinstall", how="rm")
        self.assertFalse(remove.process(row, {}, set(), [], really=False).kept)

    def test_defect5_survey_keeps_build_output_of_a_folder_a_session_names(self) -> None:
        self.tasks("node", "x")
        self.start_session_naming(f"{self.area_dir}/node")
        self.assertNotIn(f"{self.area_dir}/node/node_modules", self.rows(), "node_modules is a row of its own")


if __name__ == "__main__":
    unittest.main()
