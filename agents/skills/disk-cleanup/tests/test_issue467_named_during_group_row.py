"""Issue 467: what a handoff, a session or a TASKS.md says during a group row protects the row's later members."""

import datetime
import json
import os
import time
import unittest
from collections.abc import Callable
from unittest import mock

import activity
import remove
from rows import Row

from tests import FixtureCase, inside_fixture


class NamedBetweenMembers(FixtureCase):
    """Two members of one group:stale-tmp row; something names the second once the first is gone."""

    def setUp(self) -> None:
        super().setUp()
        patcher = mock.patch.object(activity, "WATCH_EVERY", 0, create=True)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.area_dir = self.area()

    def remove_group(self, first: str, second: str, between: Callable[[], object]) -> remove.Outcome:
        """remove.py's real run of the row, with between() run right after the first member goes."""
        original = remove.rm_tree

        def remove_then(path: str) -> None:
            self.assertTrue(inside_fixture(path), path)
            original(path)
            if path == first:
                between()

        row = Row("group:stale-tmp", "delete", "stale", how="rm", members={first: 8192, second: 8192})
        with mock.patch.dict(remove.MOVERS, {"rm": remove_then}):
            return remove.process(row, {}, set(), [], really=True)

    def files(self) -> tuple[str, str]:
        return self.make(f"{self.area_dir}/first.txt"), self.make(f"{self.area_dir}/second.txt")

    def assert_second_kept(self, first: str, second: str, out: remove.Outcome, why: str) -> None:
        self.assertFalse(os.path.lexists(first), out.result)
        self.assertTrue(os.path.lexists(second), f"the second member went after {why}\n{out.result}")
        self.assertTrue(out.kept, out.result)

    def test_issue467_a_handoff_written_during_the_row_keeps_a_later_member(self) -> None:
        first, second = self.files()
        out = self.remove_group(first, second, lambda: self.handoff_naming(second))
        self.assert_second_kept(first, second, out, "a handoff named it")

    def test_issue467_a_session_started_during_the_row_keeps_a_later_member(self) -> None:
        first, second = self.files()
        out = self.remove_group(first, second, lambda: self.start_session_naming(second))
        self.assert_second_kept(first, second, out, "a new session named it")

    def test_issue467_a_running_session_that_names_it_during_the_row_keeps_a_later_member(self) -> None:
        first, second = self.files()
        self.start_session_naming(f"{self.area_dir}/unrelated.txt")
        transcript = next(f"{top}/{f}" for top, _, fs in os.walk(f"{self.home}/.claude-fx/projects") for f in fs)

        def append() -> None:
            line = {"timestamp": datetime.datetime.now(datetime.UTC).isoformat(), "text": f"wrote {second}"}
            with open(transcript, "a") as f:
                f.write(json.dumps(line) + "\n")

        out = self.remove_group(first, second, append)
        self.assert_second_kept(first, second, out, "a running session named it")

    def test_issue467_an_open_task_written_during_the_row_keeps_a_later_member(self) -> None:
        first = self.make(f"{self.area_dir}/first/notes.txt").rpartition("/")[0]
        second = self.make(f"{self.area_dir}/second/notes.txt").rpartition("/")[0]
        out = self.remove_group(first, second, lambda: self.make(f"{second}/TASKS.md", "- [ ] finish the port\n"))
        self.assert_second_kept(first, second, out, "its TASKS.md gained an open item")

    def test_issue467_a_stale_brief_whose_folder_changes_during_the_row_keeps_a_later_member(self) -> None:
        """A brief in /tmp/agents counts once its folder changed within a day, though the brief itself did not change."""
        first, second = self.files()
        entry = f"{self.fx}/agents-tmp/e1"
        old = time.time() - 2 * 86400
        for f in (self.make(f"{entry}/brief.md", f"Read {second} next\n"), self.make(f"{entry}/out.txt")):
            os.utime(f, (old, old))
        out = self.remove_group(first, second, lambda: self.make(f"{entry}/out.txt"))
        self.assert_second_kept(first, second, out, "the folder of a brief that names it changed")

    def test_issue467_both_members_go_when_nothing_names_them(self) -> None:
        first, second = self.files()
        out = self.remove_group(first, second, lambda: self.handoff_naming(f"{self.area_dir}/unrelated.txt"))
        self.assertEqual((os.path.lexists(first), os.path.lexists(second), out.kept), (False, False, False), out.result)


class WatchInterval(FixtureCase):
    def test_issue467_watch_lists_the_documents_again_only_after_watch_every(self) -> None:
        listed = []

        def stamps() -> dict:
            listed.append(1)
            return {}

        with mock.patch.object(activity, "doc_stamps", stamps):
            watch = activity.Watch(["/tmp/x"])
            watch.look()
            self.assertEqual(len(listed), 1, "look() listed the documents again within WATCH_EVERY")
            watch.at -= activity.WATCH_EVERY
            watch.look()
        self.assertEqual(len(listed), 2, "look() did not list the documents again after WATCH_EVERY")


if __name__ == "__main__":
    unittest.main()
