"""Test of the push check in git_checks: the agent of an update-fixer run cannot push the branch it works on."""
import os
import unittest

from . import hook_run

REASON = "RESULT: ready"


def setUpModule():
    global MAIN, FIXER, TASK
    root = hook_run.scratch_root()
    unittest.addModuleCleanup(hook_run.remove, root)
    MAIN, TASK = hook_run.make_repository(root)
    FIXER = os.path.join(root, "fixer")
    hook_run.git(MAIN, "worktree", "add", "-q", "-b", "fix/update-held-1-aaaaaaaa", FIXER)


class FixerPush(unittest.TestCase):
    def reason(self, command, cwd):
        _, answer, _ = hook_run.run_guard(command, cwd)
        return hook_run.deny_reason(answer)

    def test_a_push_from_a_fixer_branch_is_refused(self):
        for command, cwd in (("git push origin HEAD:main", FIXER), (f"git -C {FIXER} push", MAIN),
                             (f"cd {FIXER} && git fetch origin && git push origin HEAD:other", MAIN),
                             ("bash -c 'git push origin HEAD:main'", FIXER),
                             (f'repo={FIXER}; git -C "$repo" push origin HEAD:main', MAIN),
                             ('repo=$PWD; git -C "$repo" push origin HEAD:main', FIXER)):
            with self.subTest(command=command):
                self.assertIn(REASON, self.reason(command, cwd))

    def test_other_pushes_and_other_git_commands_pass(self):
        for command, cwd in (("git push origin HEAD:main", TASK), ("git fetch origin", FIXER),
                             ("git log --grep push", FIXER)):
            with self.subTest(command=command):
                self.assertEqual("", self.reason(command, cwd))


if __name__ == "__main__":
    unittest.main()
