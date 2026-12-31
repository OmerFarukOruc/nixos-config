"""Tests of the index checks in git_checks: a commit without paths and a `git add` of everything are refused where
sessions share the index, and pass in a session's own checkout."""
import math
import os
import shutil
import tempfile
import unittest

import git_checks
from bash_call import parse
from checkouts import is_shared_checkout

from . import hook_run

MARK = git_checks.SHARED_INDEX


def setUpModule():
    global MAIN, WORKTREE, SCRATCH, SCRATCH_TREE, NOT_YET
    hook_run.isolate()
    root = hook_run.scratch_root()
    unittest.addModuleCleanup(hook_run.remove, root)
    MAIN, WORKTREE = hook_run.make_repository(root)
    if not is_shared_checkout(MAIN):
        raise AssertionError(f"the fixture {MAIN} must count as a shared main checkout")
    scratch = tempfile.mkdtemp(prefix="hook-tests-", dir="/tmp")
    unittest.addModuleCleanup(shutil.rmtree, scratch)
    SCRATCH, SCRATCH_TREE = hook_run.make_repository(scratch)
    NOT_YET = os.path.join(scratch, "new")


def reason(command, cwd):
    return git_checks._index_call_reason(parse(command, {"cwd": cwd}, math.inf))


class Index(unittest.TestCase):
    def assert_refused(self, command, cwd):
        with self.subTest(command=command, cwd=cwd):
            self.assertIsNotNone(reason(command, cwd))

    def assert_allowed(self, command, cwd):
        with self.subTest(command=command, cwd=cwd):
            self.assertIsNone(reason(command, cwd))

    def test_shared_checkout(self):
        for command in ("git commit -m msg", "git commit -m msg --", "git add -A", "git add .", "git commit -am msg",
                        "git add a.txt && git commit -m msg", f"cd {MAIN} && git commit -m msg",
                        f"git -C {MAIN} add -A"):
            self.assert_refused(command, MAIN)
        self.assertIn(MARK, reason("git commit -m msg", MAIN))
        self.assert_refused(f"cd {MAIN} && git commit -m msg", WORKTREE)
        self.assert_refused(f"git -C {MAIN} commit -m msg", SCRATCH)
        self.assert_refused(f"git -C {MAIN} add -A", SCRATCH)
        self.assert_refused(f"git --git-dir={MAIN}/.git commit -m msg", WORKTREE)

    def test_linked_worktree(self):
        for command in ("git commit -m msg", "git commit -q -F msg.txt", "git add a.txt && git commit -m msg",
                        "git add -- a.txt && git commit -m one && git commit --allow-empty -m two",
                        "direnv exec . git commit -m msg"):
            self.assert_allowed(command, WORKTREE)
        self.assert_allowed(f"cd {WORKTREE} && git commit -m msg", MAIN)
        self.assert_allowed(f"git -C {WORKTREE} commit -m msg", MAIN)
        for command in ("git add -A", "git add .", "git add --all", "git commit -am msg", "git commit -m msg -- ."):
            self.assert_refused(command, WORKTREE)

    def test_scratch_repository(self):
        for cwd in (SCRATCH, os.path.join(SCRATCH, "sub"), SCRATCH_TREE):
            for command in ("git commit -m msg", "git add -A", "git add . && git commit -qm base"):
                self.assert_allowed(command, cwd)
        self.assert_allowed(f"mkdir -p {NOT_YET} && cd {NOT_YET} && git init -q && git add -A && git commit -qm base", "/")
        self.assert_allowed(f"cd {SCRATCH} && git -c user.name=x commit -qm base", MAIN)

    def test_scratch_path_that_leads_to_another_checkout(self):
        link = os.path.join(os.path.dirname(SCRATCH), "link")
        os.symlink(MAIN, link)
        self.assert_refused("git add -A", link)
        self.assert_refused("git commit -m msg", link)
        outside = os.path.join(os.path.dirname(SCRATCH), "outside")
        hook_run.git(MAIN, "worktree", "add", "-q", "--detach", outside)
        self.assert_refused("git add -A", outside)
        self.assert_allowed("git commit -m msg", outside)
        self.assert_refused(f"git --work-tree={MAIN} add -A", SCRATCH)

    def test_unknown_directory(self):
        for command in (f"GIT_DIR={MAIN}/.git git commit -m msg", f"env -C {MAIN} git add -A",
                        f"direnv exec {MAIN} git commit -m msg", f"pushd {MAIN} && git commit -m msg",
                        "cd $SOMEWHERE_UNSET && git add -A", "cd $SOMEWHERE_UNSET && git commit -m msg"):
            self.assert_refused(command, WORKTREE)
            self.assert_refused(command, SCRATCH)

    def test_directory_after_a_subshell(self):
        """A `cd` inside `( ... )` ends with it, so the command after it works in the folder before it."""
        for command in ("git add -u", "git commit --amend --no-edit"):
            for before in (f"(cd {WORKTREE} && true); ", f"( cd {WORKTREE}; ls ) && ", f"(cd {WORKTREE})\n",
                           f"if (cd {WORKTREE}); then true; fi; ", f"(cd {WORKTREE} && (cd / && ls); ls) | cat; ",
                           f"(cd {WORKTREE} # a note)\nls); ", f"T={MAIN}; (T={WORKTREE}); cd $T; "):
                self.assert_refused(before + command, MAIN)
            self.assert_allowed(f"(cd {MAIN} && true); {command}", WORKTREE)
            self.assert_allowed(f"(cd / && ls); cd {WORKTREE} && {command}", MAIN)
            self.assert_allowed(f"(cd {WORKTREE} && {command})", MAIN)
            self.assert_allowed(f"{{ cd {WORKTREE}; ls; }}; {command}", MAIN)

    def test_parenthesis_that_closes_no_subshell(self):
        """The `)` of a `case` pattern, and one in a comment, a here-doc or a quoted word, leave the `cd` in force."""
        for command in ("git add -u", "git commit --amend --no-edit"):
            for closing in ("case x in x) true;; esac; ", "case x in (x) true;; y) (ls);; esac; ", ";# )\n", " # )\n",
                            "; cat <<'E'\n)\nE\n", "; gh pr comment 1 -F - <<'E'\n1) one\nE\n", "; >'a)'; ", "; echo ')'; "):
                closing = closing if closing[0] in "; " else "; " + closing
                self.assert_refused(f"(cd {MAIN}{closing}{command})", WORKTREE)
                self.assert_allowed(f"(cd {WORKTREE}{closing}{command})", MAIN)
            self.assert_refused(f"(cd {MAIN}; case x in x) {command};; esac)", WORKTREE)
            for opening in ("cat <<E\n(\nE\n", "gh pr comment 1 -F - <<E\nsee (\nE\n", "true;# (\n"):
                self.assert_refused(f"(cd {WORKTREE}; {opening}); {command}", MAIN)
                self.assert_refused(f"{opening}(cd {WORKTREE}); {command}", MAIN)
                self.assert_allowed(f"cd {WORKTREE}; {opening}(cd {MAIN} && ls); {command}", MAIN)

    def test_directory_that_may_not_hold_at_the_commit(self):
        for command in (f"(cd {SCRATCH} && ls); git add -A && git commit -m msg",
                        f"(cd {WORKTREE} && git log -1); git commit -m msg",
                        f"cd {WORKTREE} && git log -1; cd -; git commit -m msg",
                        f"bash -c 'cd {NOT_YET}; git add -A; git commit -m msg'",
                        f"cd {NOT_YET}; bash -c 'git add -A && git commit -m msg'",
                        f"cd {NOT_YET}; git add -A", f"false && cd {SCRATCH}; git add -A",
                        f"if false; then cd {SCRATCH}; fi; git add -A", f"cd {WORKTREE} | cat; git commit -m msg",
                        f"cd {WORKTREE} & git commit -m msg", f"cd {WORKTREE} && ls & git commit -m msg",
                        f"cd {WORKTREE} || git commit -m msg", f"f() {{ cd {WORKTREE}; }}; git commit -m msg",
                        f"f() {{ cd {WORKTREE}; }} && git commit -m msg", f"{{ cd {WORKTREE}; }} | cat && git commit -m msg",
                        f"d={MAIN}; if false; then d={SCRATCH}; fi; git -C \"$d\" add -A",
                        f"d={SCRATCH}; read -r d <<< \"$PWD\"; git -C \"$d\" add -A",
                        f"d={SCRATCH}; for d in {MAIN}; do git -C \"$d\" commit -m msg; done",
                        f"cd {SCRATCH} && echo {MAIN} | xargs -I{{}} git -C {{}} add -A",
                        f"cd {SCRATCH} && find {MAIN} -maxdepth 0 -exec git -C {{}} add -A \\;",
                        f"cd {WORKTREE} && find {MAIN} -name a.txt -execdir git commit -m msg \\;",
                        f"cd {WORKTREE} && . ./move.sh && git commit -m msg",
                        f"cd {WORKTREE} && sudo -D {MAIN} git commit -m msg", f"(c\\d {WORKTREE}); git commit -m msg",
                        f"cd {WORKTREE} && eval \"$MOVE\" && git commit -m msg"):
            self.assert_refused(command, MAIN)
        self.assert_refused(f"command cd {MAIN} && git commit -m msg", WORKTREE)
        self.assert_refused(f"builtin cd {MAIN}; git commit -m msg", WORKTREE)
        self.assert_refused(f"cd {WORKTREE} && cd {MAIN} && git commit -m msg", SCRATCH)

    def test_directory_that_holds_at_the_commit(self):
        for command in (f"cd {WORKTREE}; git commit -m msg", f"cd {WORKTREE}\ngit commit -m msg",
                        f"cd {WORKTREE} && git commit -m 'docs: explain cd and the source file'",
                        f"cd {WORKTREE} && git status | head -3; git commit -m msg",
                        f"cd {WORKTREE} && (git add a.txt && git commit -m msg)",
                        f"ls && cd {WORKTREE} && git add a.txt && git commit -m msg",
                        f"cd {SCRATCH} && git add -A && git commit -qm msg 2>&1 | tail -1",
                        f"cd {os.path.dirname(WORKTREE)} && git -C {os.path.basename(WORKTREE)} commit -m msg"):
            self.assert_allowed(command, MAIN)


if __name__ == "__main__":
    unittest.main()
