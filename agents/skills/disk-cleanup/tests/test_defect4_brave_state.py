"""Defect 4: a malformed Brave Local State becomes a look row, not a traceback."""

import json
import os
import unittest
from unittest import mock

import host_rows

from tests import FixtureCase


class BraveState(FixtureCase):
    def state(self, content: object, profile: str = "Brave-Browser") -> None:
        """Write the Local State of one Brave profile."""
        path = f"{self.home}/.config/BraveSoftware/{profile}/Local State"
        os.makedirs(os.path.dirname(path))
        with open(path, "w") as f:
            json.dump(content, f)

    def rows(self) -> list:
        with mock.patch.object(host_rows, "HOME", self.home):
            return self.no_raise(host_rows.side_rows, "Brave", host_rows.brave_rows)

    def assert_one_look_row(self) -> None:
        rows = self.rows()
        self.assertEqual([r.kind for r in rows], ["look"])
        self.assertEqual(rows[0].alloc, 0)

    def test_defect4_null_optimization_guide(self) -> None:
        self.state({"optimization_guide": None})
        self.assert_one_look_row()

    def test_defect4_optimization_guide_is_not_an_object(self) -> None:
        self.state({"optimization_guide": ["not", "an", "object"]})
        self.assert_one_look_row()

    def test_defect4_local_state_is_not_an_object(self) -> None:
        self.state(None)
        self.assert_one_look_row()

    def test_defect4_unset_switch_is_still_reported(self) -> None:
        self.state({"optimization_guide": {}})
        self.assertIn("unset", self.rows()[0].reason)

    def test_defect4_set_switch_gives_no_row(self) -> None:
        self.state({"optimization_guide": {"on_device_foundational_model_user_settings": False}})
        self.assertEqual(self.rows(), [])

    def test_defect4_a_malformed_profile_does_not_hide_the_next_one(self) -> None:
        self.state({"optimization_guide": None}, "Bad")
        self.state({"optimization_guide": {}}, "Good")
        reasons = [r.reason for r in self.rows()]
        self.assertEqual(len(reasons), 2, reasons)
        self.assertTrue(any("unset" in r for r in reasons), reasons)


if __name__ == "__main__":
    unittest.main()
