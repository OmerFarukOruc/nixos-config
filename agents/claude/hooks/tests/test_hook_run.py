"""Tests of the test helpers: they never touch the repository whose git hook runs them."""
import os
import subprocess
import unittest
from unittest import mock

from checkouts import is_shared_checkout

from . import hook_run


def setUpModule():
    hook_run.isolate()


def refs(directory):
    return subprocess.run(["git", "-C", directory, "for-each-ref", "--format=%(refname) %(objectname)"], check=True,
                          capture_output=True, text=True, env=hook_run.clean_environment()).stdout


class Isolation(unittest.TestCase):
    def setUp(self):
        self.root = hook_run.scratch_root()
        self.addCleanup(hook_run.remove, self.root)

    def test_fixtures_leave_the_hooks_repository_alone(self):
        decoy = os.path.join(self.root, "decoy")
        os.makedirs(decoy)
        hook_run.git(decoy, "init", "-q", "-b", "main")
        hook_run.git(decoy, "-c", "core.hooksPath=/dev/null", "commit", "-q", "--allow-empty", "-m", "decoy")
        before = refs(decoy)
        hook_vars = {"GIT_DIR": os.path.join(decoy, ".git"), "GIT_WORK_TREE": decoy,
                     "GIT_INDEX_FILE": os.path.join(decoy, ".git", "index")}
        with mock.patch.dict(os.environ, hook_vars):
            main, _ = hook_run.make_repository(os.path.join(self.root, "fixture"))
        self.assertEqual(refs(decoy), before)
        self.assertIn("refs/heads/task", refs(main))

    def test_guard_runs_without_the_hooks_git_dir(self):
        main, _ = hook_run.make_repository(self.root)
        with mock.patch.dict(os.environ, {"GIT_DIR": os.path.join(self.root, "missing")}):
            _, answer, stderr = hook_run.run_guard("git checkout -b topic", main)
        self.assertIn("moves its HEAD", hook_run.deny_reason(answer), stderr)

    def test_fixture_root_counts_as_shared(self):
        main, worktree = hook_run.make_repository(self.root)
        self.assertTrue(is_shared_checkout(main), f"{main} must not lie under /tmp or $TMPDIR")
        self.assertFalse(is_shared_checkout(worktree))


if __name__ == "__main__":
    unittest.main()
