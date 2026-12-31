"""Tests of the whole-tree discard check in git_checks: what it refuses in a shared main checkout and what it leaves."""
import math
import os
import unittest

import git_checks
from bash_call import parse
from checkouts import is_shared_checkout

from . import hook_run

MARK = "throws away uncommitted work across the whole checkout"


def setUpModule():
    global MAIN, WORKTREE
    hook_run.isolate()
    root = hook_run.scratch_root()
    unittest.addModuleCleanup(hook_run.remove, root)
    MAIN, WORKTREE = hook_run.make_repository(root)
    if not is_shared_checkout(MAIN):
        raise AssertionError(f"is_shared_checkout does not count the fixture {MAIN} as a shared main checkout, so every "
                             "refusal test would fail: it must lie outside /tmp and $TMPDIR")


def reason(command, cwd):
    return git_checks._discard_reason(parse(command, {"cwd": cwd}, math.inf))


class Refused(unittest.TestCase):
    def assert_refused(self, command, cwd=None):
        with self.subTest(command=command, cwd=cwd):
            self.assertIn(MARK, reason(command, cwd or MAIN) or "")

    def test_restore(self):
        for command in ("git restore .", "git restore -- .", "git restore :/", "git restore ':(top)'",
                        "git restore -W -S .", "git restore --worktree --staged -- .", "git restore --source HEAD~0 .",
                        "git restore a.txt .", "git restore '*'", "git restore ':!a.txt'", "git restore ./"):
            self.assert_refused(command)

    def test_checkout(self):
        for command in ("git checkout .", "git checkout -- .", "git checkout HEAD -- .", "git checkout HEAD .",
                        "git checkout main -- :/", "git checkout --theirs -- ."):
            self.assert_refused(command)

    def test_reset_hard_any_target(self):
        for command in ("git reset --hard", "git reset --hard HEAD", "git reset --hard origin/main", "git reset -q --hard"):
            self.assert_refused(command)

    def test_after_a_subshell_that_moved(self):
        for command in ("git reset --hard", "git restore .", "git stash"):
            self.assert_refused(f"(cd {WORKTREE} && true); {command}")

    def test_clean(self):
        for command in ("git clean -fd", "git clean -fdx .", "git clean -f -- :/", "git clean --force -d",
                        "git clean -f -e keep.txt"):
            self.assert_refused(command)

    def test_stash(self):
        for command in ("git stash", "git stash push", "git stash save", "git stash save 'a message'", "git stash -u",
                        "git stash push -m msg", "git stash push -- .", "git stash push -k", "git stash -- :/"):
            self.assert_refused(command)

    def test_from_a_subfolder_the_root_still_counts(self):
        sub = os.path.join(MAIN, "sub")
        for command in ("git restore :/", "git restore ..", "git checkout -- ../", "git stash", "git reset --hard",
                        "git clean -fd :/"):
            self.assert_refused(command, sub)

    def test_git_dash_c(self):
        self.assert_refused(f"git -C {MAIN} restore .", "/")
        self.assert_refused(f"git -C {MAIN}/sub restore :/", "/")
        self.assert_refused(f"git -C {MAIN}/sub/deeper restore ../..", "/")

    def test_cancelled_dry_run_or_staged(self):
        for command in ("git clean -fdn --no-dry-run", "git clean -n -f --no-dry-run", "git clean --dry-run -f --no-dry",
                        "git restore --staged --no-staged .", "git restore -S --no-staged .",
                        "git restore -S -W --no-worktree --no-staged ."):
            self.assert_refused(command)

    def test_text_that_names_a_directory_setting(self):
        for command in ("git restore . # pushd", "git stash push -m pushd", "echo pushd && git restore .",
                        "echo GIT_DIR=x && git stash", "git commit -m 'GIT_WORK_TREE=x' -- a.txt && git restore .",
                        "git log --grep=pushd && git clean -fd"):
            self.assert_refused(command)

    def test_directory_settings_after_the_discard(self):
        for command in ("git restore .; popd", "git restore .; pushd /", "git restore .; export GIT_DIR=x",
                        "git restore .; export GIT_COMMON_DIR=x", "git stash && GIT_WORK_TREE=x true"):
            self.assert_refused(command)

    def test_compound_commands(self):
        self.assert_refused(f"cd {MAIN} && git restore .", "/")
        self.assert_refused(f"cd {MAIN}/sub && git restore ..", "/")
        self.assert_refused(f"cd '{MAIN}' && git status --short && git stash", "/")
        self.assert_refused(f"echo start; cd {MAIN} && git clean -fd", "/")
        self.assert_refused(f"bash -c 'cd {MAIN} && git checkout -- .'", "/")


class Allowed(unittest.TestCase):
    def assert_allowed(self, command, cwd=None):
        with self.subTest(command=command, cwd=cwd):
            self.assertIsNone(reason(command, cwd or MAIN))

    def test_named_files_and_subfolders(self):
        for command in ("git restore a.txt", "git restore -- sub", "git restore sub/b.txt sub/deeper",
                        "git restore :/sub", "git checkout -- a.txt", "git checkout a.txt", "git checkout HEAD -- sub",
                        "git clean -fd sub", "git clean -f -- sub/deeper", "git stash push -- a.txt",
                        "git stash push -m msg sub", "git stash -- sub/b.txt", "git restore 'sub/*'"):
            self.assert_allowed(command)

    def test_subfolder_pathspec_from_inside(self):
        sub = os.path.join(MAIN, "sub")
        self.assert_allowed(f"git -C {sub} restore .", "/")
        self.assert_allowed(f"cd {sub} && git restore .", "/")
        self.assert_allowed("git restore .", sub)
        self.assert_allowed("git clean -fd", sub)
        self.assert_allowed("git checkout -- .", sub)

    def test_dry_runs_and_unstaging(self):
        for command in ("git clean -n", "git clean -nd", "git clean -fdn", "git clean --dry-run -fd",
                        "git restore --staged .", "git restore -S :/", "git restore", "git checkout",
                        "git checkout --", "git restore --pathspec-from-file=list.txt"):
            self.assert_allowed(command)

    def test_stash_subcommands_that_keep_the_tree(self):
        for command in ("git stash list", "git stash show -p", "git stash show stash@{0}", "git stash pop",
                        "git stash apply", "git stash drop", "git stash branch topic"):
            self.assert_allowed(command)

    def test_task_worktree(self):
        for command in ("git restore .", "git checkout -- .", "git reset --hard", "git clean -fdx", "git stash",
                        "git stash save msg"):
            self.assert_allowed(command, WORKTREE)
        self.assert_allowed(f"git -C {WORKTREE} restore :/", "/")
        self.assert_allowed(f"cd {WORKTREE} && git stash", MAIN)

    def test_other_commands_and_text(self):
        for command in ("git status", "git diff -- .", "echo git restore .", "git commit -m 'git restore .' -- a.txt",
                        "git log --oneline", "git add -- a.txt", "git checkout -b topic", "git switch main"):
            self.assert_allowed(command)

    def test_unknown_directory(self):
        """A command whose folder the guard cannot follow passes, even run from the shared checkout."""
        git_dir = os.path.join(MAIN, ".git", "worktrees", "worktree")
        for command in (f"GIT_DIR={git_dir} git restore .", f"GIT_WORK_TREE={WORKTREE} git stash",
                        f"env GIT_DIR={git_dir} git stash", f"export GIT_DIR={git_dir}; git restore .",
                        f"git --work-tree={WORKTREE} restore .", f"git --git-dir={git_dir} stash",
                        f"env -C {WORKTREE} git restore .", f"direnv exec {WORKTREE} git restore .",
                        f"pushd {WORKTREE} && git restore .", f"pushd {WORKTREE}; git stash; popd",
                        f"bash -c 'pushd {WORKTREE}; git restore .'"):
            self.assert_allowed(command, MAIN)

    def test_help_and_interactive(self):
        for command in ("git clean -h", "git clean --help", "git clean -i", "git clean -fdi", "git stash -h",
                        "git stash save -h", "git stash save --help",
                        "git restore -h", "git checkout -h", "git reset -h"):
            self.assert_allowed(command)

    def test_narrow_or_empty_pathspecs(self):
        for command in ("git restore -- '?'", "git restore '??'", "git restore -- ''", "git restore ''",
                        "git checkout -- ''", "git clean -f ''"):
            self.assert_allowed(command)

    def test_dry_run_and_staged_in_argument_order(self):
        for command in ("git clean -f --no-dry-run -n", "git clean --no-dry-run --dry-run -fd",
                        "git restore --no-staged --staged .", "git restore -W --no-worktree -S ."):
            self.assert_allowed(command)

    def test_malformed_input_does_not_raise(self):
        for command in ("git restore '", "git -C", "git -C", "git restore --source", "git stash push -m",
                        "git clean -e", ")))", "", "$(", "git restore ':(top'", "git checkout -- :", "git restore :",
                        "git restore $'\\x00'", "git stash push --pathspec-from-file", "cd && git restore .",
                        "git -C ~a\0b restore .", "cd ~a\0b && git restore .",
                        "git -C '' restore .", "git restore ''", "git checkout '' --", "git restore a\0b",
                        "git checkout x\0 -- .", f"git -C {MAIN}\0 restore .", "git -C /nonexistent restore ."):
            with self.subTest(command=command):
                reason(command, MAIN)


class EndToEnd(unittest.TestCase):
    """bash-guard.py with hook JSON on stdin, as Claude Code runs it."""

    def test_refused(self):
        for command, cwd in (("git restore .", MAIN), (f"cd {MAIN} && git stash", "/"), (f"git -C {MAIN} clean -fd", "/"),
                             (f"(cd {WORKTREE} && true); git reset --hard", MAIN)):
            with self.subTest(command=command):
                code, answer, _ = hook_run.run_guard(command, cwd)
                self.assertEqual(code, 0)
                self.assertEqual(answer["hookSpecificOutput"]["permissionDecision"], "deny")
                self.assertIn(MARK, hook_run.deny_reason(answer))

    def test_allowed(self):
        for command, cwd in (("git restore a.txt", MAIN), ("git clean -n", MAIN), ("git restore .", WORKTREE),
                             ("git stash list", MAIN)):
            with self.subTest(command=command):
                code, answer, stderr = hook_run.run_guard(command, cwd)
                self.assertEqual((code, answer), (0, None), stderr)

    def test_inputs_no_filesystem_call_takes(self):
        """A NUL byte or a lone surrogate, which no path can hold, gets an answer and no failed check."""
        for command, cwd in (("git restore -- \ud800", MAIN), ("git checkout \udc80 -- .", MAIN),
                             ("git -C /bad\u0000dir reset --hard", "/"), ("cd /x\u0000y && git checkout -b x", "/"),
                             ("git restore a\u0000b", MAIN), ("git -C \ud800 stash", "/"),
                             ("git -C ~a\u0000b restore .", "/"), ("cd ~a\u0000b && git restore .", "/"),
                             ("cd ~\ud800 && git stash", "/")):
            with self.subTest(command=command):
                code, answer, stderr = hook_run.run_guard(command, cwd)
                self.assertEqual(code, 0, stderr)
                self.assertNotIn("systemMessage", answer or {}, stderr)

    def test_malformed(self):
        for raw in ('{"tool_input": {"command": "git restore \'"}, "cwd": "/"}', "not json", "{}",
                    '{"tool_input": {"command": 5}}', '{"tool_input": {"command": "git -C"}, "cwd": 3}',
                    '{"tool_input": {"command": "git restore a\\u0000b"}, "cwd": "/"}'):
            with self.subTest(raw=raw):
                code, answer, stderr = hook_run.run_guard(None, None, raw=raw)
                self.assertEqual((code, answer), (0, None), stderr)


if __name__ == "__main__":
    unittest.main()
