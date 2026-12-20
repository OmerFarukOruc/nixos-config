"""Defect 1: an orphan worktree must not be removed through a symlinked cache folder."""

import os
import unittest
from unittest import mock

import remove
from activity import worktree_use

from tests import FixtureCase, inside_fixture


class LinkedCache(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        self.other = self.make(f"{self.fx}/other-project/.vite/deps/chunk.js")
        self.tree = f"{self.fx}/worktrees/repo/branch"
        os.makedirs(self.tree)
        os.symlink(f"{self.fx}/other-project/.vite", f"{self.tree}/.vite")

    def test_defect1_check_refuses_a_linked_cache_folder(self) -> None:
        self.assertIsNotNone(worktree_use(self.tree), "worktree_use passes a worktree whose .vite is a symlink")

    def test_defect1_check_refuses_a_link_in_any_component(self) -> None:
        os.remove(f"{self.tree}/.vite")
        os.makedirs(f"{self.fx}/other-project/.devenv/state/prek")
        os.symlink(f"{self.fx}/other-project/.devenv", f"{self.tree}/.devenv")
        self.assertIsNotNone(worktree_use(self.tree), "worktree_use passes a worktree whose .devenv is a symlink")

    def test_defect1_removal_keeps_the_other_projects_cache(self) -> None:
        self.assertTrue(inside_fixture(self.tree))
        try:
            remove.worktree_rm(self.tree)
        except OSError:
            pass
        self.assertTrue(os.path.exists(self.other), "worktree_rm removed another project's .vite/deps through the link")

    def test_defect1_removal_checks_again_before_each_cache(self) -> None:
        """The link can appear after the first check, so worktree_rm looks at it again before it removes."""
        self.assertTrue(inside_fixture(self.tree))
        with mock.patch.object(remove, "worktree_use", return_value=None):
            try:
                remove.worktree_rm(self.tree)
            except OSError:
                pass
        self.assertTrue(os.path.exists(self.other), "worktree_rm removed a cache through the link without a second look")

    def test_defect1_plain_caches_still_go(self) -> None:
        plain = f"{self.fx}/worktrees/repo/plain"
        self.make(f"{plain}/.vite/deps/a.js")
        self.make(f"{plain}/.wrangler/cache/b")
        self.assertIsNone(worktree_use(plain))
        self.assertTrue(inside_fixture(plain))
        remove.worktree_rm(plain)
        self.assertFalse(os.path.lexists(plain))


if __name__ == "__main__":
    unittest.main()
