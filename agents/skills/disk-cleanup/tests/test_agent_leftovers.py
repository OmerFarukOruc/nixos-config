"""What agents leave that a finder of its own takes: session temp folders, package stores, bundles, worktrees."""

import contextlib
import io
import json
import os
import subprocess
import sys
import time
import unittest
import uuid
from unittest import mock

import activity
import agent_rows
import classify
import git_rows
import measure
import remove
from config import JUNK, Area
from measure import walk_tree
from rows import Row, run

from tests import FixtureCase

DAY = 86400
SLUG = "me/repo"


def later(days: float = 2):
    """The clock moved on, since no test can set a ctime back."""
    return mock.patch.object(time, "time", return_value=time.time() + days * DAY)


class Leftovers(FixtureCase):
    def setUp(self) -> None:
        super().setUp()
        self.workspace = f"{self.home}/Desktop/workspace"
        self.worktrees = f"{self.workspace}/worktrees"
        self.tmp = f"{self.fx}/claude-tmp"
        os.makedirs(self.worktrees)
        os.makedirs(self.tmp)
        for module, name, value in (
            (agent_rows, "HOME", self.home), (agent_rows, "WORKTREES", self.worktrees),
            (agent_rows, "WORKSPACE", self.workspace), (agent_rows, "CLAUDE_TMP", self.tmp),
            (agent_rows, "STORE_PARENTS", (self.home, f"{self.worktrees}/*")),
            (agent_rows, "WORK_FOLDERS", (f"{self.home}/handoffs",)),
            (classify, "CLAUDE_TMP", self.tmp), (activity, "CLAUDE_TMP", self.tmp),
            (git_rows, "WORKTREES", self.worktrees), (git_rows, "BUNDLE_ROOTS", (f"{self.home}/handoffs",)),
            (git_rows, "HANDOFFS", f"{self.home}/handoffs"), (git_rows, "AGENT_RUNS", f"{self.home}/agent-runs"),
        ):
            patcher = mock.patch.object(module, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        classify.AREAS[self.tmp] = Area(DAY, "tmpfiles")

    def group(self, name: str) -> dict[str, int]:
        return agent_rows.FINDERS[name]()

    def remove(self, name: str, members: list[str]) -> remove.Outcome:
        kind, window, how, reason = JUNK[name]
        row = Row(name, kind, reason, window=window, how=how, members=dict.fromkeys(members, 0))
        return remove.process(row, {}, set(), [], really=True)

    def live(self, path: str) -> str:
        """A running session whose transcript names path; its ID."""
        self.start_session_naming(path)
        activity.forget()
        return next(s.sid for s in activity.live_sessions())


class SessionTmp(Leftovers):
    name = "group:claude-session-tmp"

    def folder(self, sid: str) -> str:
        return os.path.dirname(self.make(f"{self.tmp}/-home-me/{sid}/out.txt"))

    def test_an_ended_session_goes_beside_a_running_one(self) -> None:
        ended, running = self.folder(str(uuid.uuid4())), self.folder(self.live("/tmp/other"))
        with later():
            self.assertEqual(list(self.group(self.name)), [ended])
            out = self.remove(self.name, [ended, running])
        self.assertFalse(os.path.exists(ended), out.result)
        self.assertTrue(os.path.exists(running), out.result)

    def test_a_document_that_names_the_folder_or_its_project_keeps_it(self) -> None:
        folder = self.folder(str(uuid.uuid4()))
        with later(), mock.patch.object(activity, "PATH_TOKEN", activity.re.compile(r"/[^\s]+")):
            for named, kept in ((folder, True), (os.path.dirname(folder), True), (f"{os.path.dirname(folder)}/x", False)):
                with self.subTest(named):
                    self.handoff_naming(named)
                    activity.forget()
                    self.assertEqual(list(self.group(self.name)), [] if kept else [folder])
                    self.assertEqual(bool(classify.tmp_work(folder, {})), kept)

    def test_open_tasks_keep_it_and_a_link_is_not_followed(self) -> None:
        folder = self.folder(str(uuid.uuid4()))
        self.make(f"{folder}/TASKS.md", "- [ ] more\n")
        with later():
            self.assertEqual(self.group(self.name), {})
            os.remove(f"{folder}/TASKS.md")
            activity.forget()
            self.assertEqual(list(self.group(self.name)), [folder])
            os.symlink(self.tmp, f"{self.fx}/link")
            with mock.patch.object(agent_rows, "CLAUDE_TMP", f"{self.fx}/link"):
                self.assertEqual(self.group(self.name), {})

    def test_only_a_session_folder_is_an_entry_of_its_own(self) -> None:
        sid = str(uuid.uuid4())
        self.assertEqual(classify.tmp_entry(f"{self.tmp}/-p/{sid}/a/b"), f"{self.tmp}/-p/{sid}")
        self.assertEqual(classify.tmp_entry(f"{self.tmp}/-p/notes/a"), f"{self.tmp}/-p")

    def test_a_session_that_resumes_while_the_row_goes_keeps_its_folder(self) -> None:
        first, second = sorted(self.folder(str(uuid.uuid4())) for _ in range(2))
        running: list[activity.Session] = []
        real = remove.rm_tree

        def resume(path: str) -> None:
            running.append(activity.Session("resumed", os.path.basename(second), self.home))
            real(path)

        sessions = activity.functools.cache(lambda: tuple(running))
        with (later(), mock.patch.object(agent_rows, "live_sessions", sessions),
              mock.patch.object(remove, "live_sessions", sessions), mock.patch.object(remove, "WATCH_EVERY", 0),
              mock.patch.dict(remove.MOVERS, rm=resume)):
            out = self.remove(self.name, [first, second])
        self.assertFalse(os.path.exists(first), out.result)
        self.assertTrue(os.path.exists(second), out.result)

    def test_a_session_that_resumes_while_the_row_is_checked_keeps_its_folder(self) -> None:
        folder = self.folder(str(uuid.uuid4()))
        running: list[activity.Session] = []

        def resume(*_: object) -> dict:
            running.append(activity.Session("resumed", os.path.basename(folder), self.home))
            return {}

        sessions = activity.functools.cache(lambda: tuple(running))
        with (later(), mock.patch.object(agent_rows, "live_sessions", sessions),
              mock.patch.object(remove, "live_sessions", sessions), mock.patch.object(remove, "users_now", resume)):
            out = self.remove(self.name, [folder])
        self.assertTrue(os.path.exists(folder), out.result)

    def test_a_folder_changed_today_or_with_another_name_stays(self) -> None:
        self.folder(str(uuid.uuid4()))
        self.assertEqual(self.group(self.name), {})
        self.folder("notes")
        with later():
            self.assertEqual(len(self.group(self.name)), 1)


class EmptyFolders(Leftovers):
    name = "group:agent-empty-dirs"

    def test_the_tasks_folder_of_a_running_session_stays(self) -> None:
        sid = self.live("/tmp/other")
        kept = [f"{self.home}/.claude-fx/tasks/session-{part}" for part in (sid[:8], sid[-8:])]
        gone = f"{self.home}/.claude-fx/tasks/session-00000000"
        for p in (*kept, gone):
            os.makedirs(p)
        self.assertTrue(all(agent_rows.owner_alive(p) for p in kept))
        with later():
            self.assertEqual(list(self.group(self.name)), [gone])

    def test_a_codex_chat_goes_only_when_it_holds_nothing_but_folders(self) -> None:
        chats = f"{self.home}/Documents/Codex/2026-10-12"
        os.makedirs(f"{chats}/empty/outputs")
        os.makedirs(f"{chats}/empty/work")
        self.make(f"{chats}/full/work/result.md")
        os.makedirs(f"{chats}/link")
        os.symlink("/nowhere", f"{chats}/link/x")
        with later():
            self.assertEqual(list(self.group(self.name)), [f"{chats}/empty"])
            out = self.remove(self.name, [f"{chats}/empty"])
        self.assertFalse(os.path.exists(f"{chats}/empty"), out.result)

    def test_a_file_written_since_keeps_the_folder(self) -> None:
        kept = self.make(f"{self.home}/chat/work/new.md")
        with self.assertRaises(OSError):
            remove.rmdir_tree(f"{self.home}/chat")
        self.assertTrue(os.path.exists(kept))


class PackageStores(Leftovers):
    name = "group:pnpm-stores"

    def store(self, *projects: str) -> str:
        store = f"{self.home}/.pnpm-store"
        self.make(f"{store}/v11/files/00/a")
        os.makedirs(f"{store}/v11/projects")
        for i, p in enumerate(projects):
            os.symlink(p, f"{store}/v11/projects/{i}")
        return store

    def test_a_store_goes_once_every_project_is_gone(self) -> None:
        store = self.store(f"{self.fx}/gone-1", f"{self.fx}/gone-2")
        with later():
            self.assertEqual(list(self.group(self.name)), [store])

    def test_one_living_project_keeps_it(self) -> None:
        self.store(f"{self.fx}/gone", self.home)
        with later():
            self.assertEqual(self.group(self.name), {})

    def test_a_project_list_that_cannot_be_read_keeps_it(self) -> None:
        store = self.store(f"{self.fx}/gone")
        os.makedirs(f"{store}/v10/projects", mode=0)
        self.addCleanup(os.chmod, f"{store}/v10/projects", 0o700)
        with later():
            self.assertEqual(self.group(self.name), {})

    def test_only_its_own_group_offers_a_store_in_tmp(self) -> None:
        area = self.area()
        self.make(f"{area}/.pnpm-store/v11/files/a")
        other = os.path.dirname(self.make(f"{area}/other/a"))
        with later(), mock.patch.object(measure, "AREAS", classify.AREAS):
            self.assertEqual([p for p, *_ in measure.area_walk()[0]], [other])

    def test_a_store_in_a_project_folder_stays(self) -> None:
        self.store(f"{self.fx}/gone")
        self.make(f"{self.home}/package.json", "{}")
        with later():
            self.assertEqual(self.group(self.name), {})

    def test_a_project_that_cannot_be_read_keeps_it(self) -> None:
        self.make(f"{self.fx}/locked/project/package.json")
        self.store(f"{self.fx}/gone", f"{self.fx}/locked/project")
        os.chmod(f"{self.fx}/locked", 0)
        self.addCleanup(os.chmod, f"{self.fx}/locked", 0o700)
        with later():
            self.assertEqual(self.group(self.name), {})

    def test_a_store_that_names_no_project_stays(self) -> None:
        self.store()
        with later():
            self.assertEqual(self.group(self.name), {})


class GitCase(Leftovers):
    """A repo in the workspace whose origin is on GitHub; gh() and the pull refs are stand-ins for GitHub."""

    def setUp(self) -> None:
        super().setUp()
        self.repo = f"{self.workspace}/repo"
        os.makedirs(self.repo)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.com")
        self.git("config", "user.name", "t")
        self.git("remote", "add", "origin", f"git@github.com:{SLUG}.git")
        self.make(f"{self.repo}/.gitignore", "node_modules/\n.env\n.wrangler/\n.devenv/\nsecret/\n")
        self.git("add", ".")
        self.git("commit", "-qm", "base")
        self.on_main: set[str] = set()
        self.pulls: dict[str, list[dict]] = {}
        self.refs: dict[str, list[int]] = {}
        self.open: dict[str, list[dict]] = {}
        self.down = False
        for name, fake in (("gh", self.gh), ("pull_refs", lambda repo: None if self.down else self.refs)):
            patcher = mock.patch.object(git_rows, name, fake)
            patcher.start()
            self.addCleanup(patcher.stop)

    def git(self, *args: str, top: str = "") -> str:
        return run(["git", "-C", top or self.repo, *args]).strip()

    def gh(self, path: str) -> object:
        if self.down:
            return None
        if path == f"repos/{SLUG}":
            return {"default_branch": "main"}
        if path.startswith(f"repos/{SLUG}/pulls?state=open&head="):
            return self.open.get(path.partition("head=")[2], [])
        if "/pulls?per_page=" in path:
            return self.pulls.get(path.split("/")[4])
        if "/pulls/" in path:
            return next((p for ps in self.pulls.values() for p in ps if p["number"] == int(path.split("/")[-1])), None)
        sha = path.split("/")[-1].partition("...")[0]
        return {"status": "ahead" if sha in self.on_main else "diverged"}

    def pull(self, sha: str, state: str, merged: bool) -> dict:
        return {"number": 7, "state": state, "merged_at": "2026-12-01" if merged else None, "head": {"sha": sha}}


class Bundles(GitCase):
    name = "group:bundle-copies"

    def setUp(self) -> None:
        super().setUp()
        self.git("commit", "-q", "--allow-empty", "-m", "work")
        self.sha = self.git("rev-parse", "HEAD")
        self.pulls[self.sha] = []
        os.makedirs(f"{self.home}/handoffs/task")
        self.bundle = f"{self.home}/handoffs/task/work.bundle"
        self.git("bundle", "create", "-q", self.bundle, "main")

    def found(self) -> list[str]:
        activity.forget()
        git_rows.forget()
        with later():
            return list(self.group(self.name))

    def test_a_bundle_goes_when_github_holds_its_commit(self) -> None:
        self.assertEqual(self.found(), [])
        self.pulls[self.sha] = [self.pull(self.sha, "closed", merged=True)]
        self.assertEqual(self.found(), [self.bundle])
        self.pulls[self.sha] = []
        self.on_main.add(self.sha)
        self.assertEqual(self.found(), [self.bundle])

    def test_an_unmerged_pull_request_keeps_it(self) -> None:
        self.pulls[self.sha] = [self.pull(self.sha, "closed", merged=False)]
        self.assertEqual(self.found(), [])

    def test_one_missing_commit_keeps_it(self) -> None:
        self.on_main.add(self.sha)
        self.git("switch", "-qc", "other")
        self.git("commit", "-q", "--allow-empty", "-m", "only here")
        self.git("bundle", "create", "-q", self.bundle, "main", "other")
        self.assertEqual(self.found(), [])

    def test_a_failed_lookup_keeps_it(self) -> None:
        self.on_main.add(self.sha)
        self.down = True
        self.assertEqual(self.found(), [])

    def test_a_document_that_names_it_keeps_it(self) -> None:
        self.on_main.add(self.sha)
        self.make(f"{self.home}/handoffs/next.md", "Restore it from branches/work.bundle.\n")
        self.assertEqual(self.found(), [])

    def test_a_name_with_a_space_counts_and_an_unreadable_folder_keeps_every_bundle(self) -> None:
        self.on_main.add(self.sha)
        spaced = f"{self.home}/handoffs/task/my work.bundle"
        os.rename(self.bundle, spaced)
        self.assertEqual(self.found(), [spaced])
        doc = self.make(f"{self.home}/handoffs/next.md", "Restore **my work.bundle**_\n")
        self.assertEqual(self.found(), [])
        os.remove(doc)
        self.make(f"{self.fx}/elsewhere/next.md", "Restore my work.bundle\n")
        os.symlink(f"{self.fx}/elsewhere", f"{self.home}/handoffs/current")
        self.assertEqual(self.found(), [])
        os.remove(f"{self.home}/handoffs/current")
        os.symlink(self.home, f"{self.home}/handoffs/up")
        self.assertEqual(self.found(), [spaced])
        os.makedirs(f"{self.home}/handoffs/locked", mode=0)
        self.addCleanup(os.chmod, f"{self.home}/handoffs/locked", 0o700)
        self.assertEqual(self.found(), [])

    def test_a_running_session_that_names_it_keeps_it(self) -> None:
        self.on_main.add(self.sha)
        self.start_session_naming("~/handoffs/task/work.bundle")
        with later(1.5), mock.patch.object(activity, "RECENT", 3 * DAY):
            out = self.remove(self.name, [self.bundle])
        self.assertTrue(os.path.exists(self.bundle), out.result)
        self.assertIn("named it", out.result)


class Worktrees(GitCase):
    name = "group:finished-worktrees"

    def setUp(self) -> None:
        super().setUp()
        self.path = f"{self.worktrees}/repo/fix-x"
        self.git("worktree", "add", "-q", "-b", "fix/x", self.path)
        self.git("commit", "-q", "--allow-empty", "-m", "fix", top=self.path)
        self.sha = self.git("rev-parse", "HEAD", top=self.path)
        self.pulls[self.sha] = [self.pull(self.sha, "closed", merged=False)]
        self.refs[self.sha] = [7]

    def found(self) -> list[str]:
        activity.forget()
        git_rows.forget()
        with later():
            return list(self.group(self.name))

    def test_a_clean_worktree_of_a_closed_pull_request_goes_and_its_branch_stays(self) -> None:
        self.make(f"{self.path}/node_modules/a/index.js")
        self.make(f"{self.path}/.devenv/state/tasks.db")
        self.assertEqual(self.found(), [self.path])

        def fake_wt(cmd: list[str]) -> None:
            self.assertEqual(cmd[0], "wt")
            self.assertFalse({"--force", "-f", "-D", "--reap", "--force-delete"} & set(cmd))
            self.assertLessEqual({"--foreground", "--no-delete-branch"}, set(cmd))
            subprocess.run(["git", "-C", self.repo, "worktree", "remove", cmd[-1]], check=True)

        with later(), mock.patch.object(remove, "_run", fake_wt):
            out = self.remove(self.name, [self.path])
        self.assertFalse(os.path.exists(self.path), out.result)
        self.assertEqual(self.git("rev-parse", "fix/x"), self.sha)

    def test_an_open_or_unknown_pull_request_keeps_it(self) -> None:
        self.pulls[self.sha][0]["state"] = "open"
        self.assertEqual(self.found(), [])
        self.pulls[self.sha], self.refs = [], {}
        self.assertEqual(self.found(), [])
        self.on_main.add(self.sha)
        self.down = True
        self.assertEqual(self.found(), [])

    def test_an_open_pull_request_of_the_branch_keeps_it(self) -> None:
        self.on_main.add(self.sha)
        self.assertEqual(self.found(), [self.path])
        self.open["me%3Afix%2Fx"] = [self.pull("0" * 40, "open", merged=False)]
        self.assertEqual(self.found(), [])

    def test_a_pull_request_opened_since_the_row_started_keeps_it(self) -> None:
        def opened(path: str) -> None:
            self.pulls[self.sha] = [self.pull(self.sha, "open", merged=False)]
            remove.worktree_finish(path)

        with later(), mock.patch.dict(remove.MOVERS, {"worktree-finish": opened}):
            out = self.remove(self.name, [self.path])
        self.assertTrue(os.path.exists(self.path), out.result)
        self.assertIn("GitHub does not show", out.result)

    def test_a_detached_worktree_or_a_commit_only_its_log_holds_keeps_it(self) -> None:
        self.git("commit", "-q", "--amend", "--allow-empty", "-m", "amended", top=self.path)
        sha = self.git("rev-parse", "HEAD", top=self.path)
        self.pulls[sha], self.refs[sha] = [self.pull(sha, "closed", merged=False)], [7]
        self.assertEqual(self.found(), [self.path])  # the log of the branch keeps the first version
        self.git("switch", "-q", "--detach", top=self.path)
        self.assertEqual(self.found(), [])
        self.git("commit", "-q", "--allow-empty", "-m", "on no branch", top=self.path)
        lost = self.git("rev-parse", "HEAD", top=self.path)
        self.git("switch", "-q", "fix/x", top=self.path)
        self.assertEqual(self.found(), [])
        self.git("branch", "saved", lost)
        self.assertEqual(self.found(), [self.path])
        self.git("switch", "-q", "--detach", top=self.path)
        self.git("merge", "-q", "--no-ff", "-m", "joined", "saved", top=self.path)
        self.git("switch", "-q", "fix/x", top=self.path)
        self.assertEqual(self.found(), [])

    def test_only_the_steps_of_a_rebase_count_as_moves(self) -> None:
        for why, moved in (("rebase (pick): a", True), ("rebase (finish): returning to refs/heads/x", True),
                           ("pull --rebase origin main (pick): a", True), ("checkout: moving from a to b", True),
                           ("reset: moving to HEAD~1", True), ("pull --no-rebase origin x: Merge made by 'ort'", False),
                           ("pull origin rebase-fix: Merge made by 'ort'", False), ("commit (amend): a", False),
                           ("merge x: Merge made by the 'ort' strategy.", False), ("commit: pull (pick): a", False)):
            with self.subTest(why):
                self.assertEqual(bool(git_rows.MOVED.match(why)), moved)

    def test_a_rebase_keeps_nothing(self) -> None:
        self.git("commit", "-q", "--allow-empty", "-m", "on main")
        self.make(f"{self.path}/a.txt")
        self.git("add", "a.txt", top=self.path)
        self.git("commit", "-qm", "a", top=self.path)
        self.git("rebase", "-q", "main", top=self.path)
        sha = self.git("rev-parse", "HEAD", top=self.path)
        self.pulls[sha], self.refs[sha] = [self.pull(sha, "closed", merged=False)], [7]
        self.assertEqual(self.found(), [self.path])

    def test_a_file_written_while_github_answers_keeps_it(self) -> None:
        real = git_rows.finished

        def slow(*args: str) -> bool:
            self.make(f"{self.path}/.devenv/state/report.json")
            return real(*args)

        with mock.patch.object(git_rows, "finished", slow):
            self.assertEqual(self.found(), [])

    def test_a_branch_name_that_is_not_utf_8_is_no_crash(self) -> None:
        self.git("branch", "-m", "fix/x", "fix/\udcff", top=self.path)
        self.assertEqual(self.found(), [self.path])

    def test_a_write_in_devenv_counts_and_the_daily_sweep_does_not(self) -> None:
        git_dir = self.git("rev-parse", "--absolute-git-dir", top=self.path)
        for f in (".devenv/nix-eval-cache.db-shm", ".devenv/state/tasks.db"):
            self.make(f"{self.path}/{f}")
        now = time.time()
        with mock.patch.object(git_rows, "changed_at", lambda st: now if st.st_size == 3 else 0.0):
            for f, hit in ((".devenv/nix-eval-cache.db-shm", False), (".devenv/state/tasks.db", True)):
                with self.subTest(f):
                    made = self.make(f"{self.path}/{f}", "new")
                    os.utime(f"{git_dir}/HEAD", (1, 1))
                    os.utime(f"{git_dir}/logs/HEAD", (1, 1))
                    self.assertEqual(git_rows.worktree_changed(self.path, git_dir) == now, hit)
                    self.make(made)

    def test_a_state_folder_that_cannot_be_read_keeps_it(self) -> None:
        self.make(f"{self.path}/.devenv/state/tasks.db")
        os.chmod(f"{self.path}/.devenv/state", 0)
        self.addCleanup(os.chmod, f"{self.path}/.devenv/state", 0o700)
        self.assertEqual(self.found(), [])

    def test_local_state_keeps_it(self) -> None:
        for rel in ("new.txt", ".env", "secret/a", ".wrangler/state/d1", ".devenv/state/postgres/base",
                    ".devenv/state/report.json"):
            with self.subTest(rel):
                made = self.make(f"{self.path}/{rel}")
                self.assertEqual(self.found(), [])
                self.assertTrue(git_rows.worktree_busy(self.path))
                os.remove(made)
        self.git("update-index", "--assume-unchanged", ".gitignore", top=self.path)
        self.make(f"{self.path}/.gitignore", "hidden change")
        self.assertEqual(self.found(), [])

    def test_a_lock_a_paused_rebase_or_a_change_today_keeps_it(self) -> None:
        self.git("worktree", "lock", self.path)
        self.assertEqual(self.found(), [])
        self.git("worktree", "unlock", self.path)
        git_dir = self.git("rev-parse", "--absolute-git-dir", top=self.path)
        os.makedirs(f"{git_dir}/rebase-merge")
        self.assertEqual(self.found(), [])
        os.rmdir(f"{git_dir}/rebase-merge")
        git_rows.forget()
        self.assertEqual(self.group(self.name), {})

    def test_a_session_that_names_it_keeps_it(self) -> None:
        self.start_session_naming(self.path)
        with later(1.5), mock.patch.object(activity, "RECENT", 3 * DAY):
            out = self.remove(self.name, [self.path])
        self.assertTrue(os.path.exists(self.path), out.result)
        self.assertIn("named it", out.result)


class Names(Leftovers):
    def test_a_home_path_counts_in_each_form_and_only_whole(self) -> None:
        path = f"{self.home}/handoffs/x"
        for text, hit in ((path, True), ("~/handoffs/x/a.md", True), ("home/handoffs/x.", True), ("handoffs/x", True),
                          ("./handoffs/x", True), ("cd x/handoffs/x", True),
                          ("~/handoffs/x-1", False), ("~/handoffs/x.bak", False), ("my-handoffs/x", False)):
            with self.subTest(text):
                self.start_session_naming(text)
                activity.forget()
                self.assertEqual(path in activity.session_mentions([path]), hit)

    def test_only_the_approved_plan_is_left_out(self) -> None:
        area = self.area()
        path = self.make(f"{area}/a.txt")
        plan = self.make(f"{self.home}/.claude-a/plans/approved.md", f"delete {path}\n")
        os.makedirs(f"{self.home}/.claude-b")
        os.symlink(f"{self.home}/.claude-a/plans", f"{self.home}/.claude-b/plans")
        self.addCleanup(activity.APPROVED_PLANS.clear)
        with mock.patch.object(activity, "PATH_TOKEN", activity.re.compile(r"/[^\s]+")):
            self.assertTrue(activity.unfinished(path))
            activity.approve_plan(plan)
            activity.forget()
            self.assertIsNone(activity.unfinished(path))
            self.make(f"{self.home}/.claude-a/plans/other.md", f"keep {path}\n")
            activity.forget()
            self.assertTrue(activity.unfinished(path))
            os.remove(f"{self.home}/.claude-a/plans/other.md")
            activity.forget()
            self.assertIsNone(activity.unfinished(path))
            self.make(plan, f"keep {path} after all\n" + "x" * activity.DOC_MAX)
            activity.forget()
            self.assertTrue(activity.unfinished(path))

    def test_a_path_named_from_the_workspace_counts(self) -> None:
        path = f"{self.worktrees}/repo/fix-x"
        for text, hit in (("cd worktrees/repo/fix-x", True), ("repo/fix-x/a.py", True), ("fix-x", False),
                          ("repo/fix-x-2", False)):
            with self.subTest(text):
                self.start_session_naming(text)
                activity.forget()
                self.assertEqual(path in activity.session_mentions([path]), hit)

    def test_a_file_outside_a_plans_folder_is_refused(self) -> None:
        outside = self.make(f"{self.home}/handoffs/next.md")
        os.makedirs(f"{self.home}/.claude-a/plans")
        os.symlink(outside, f"{self.home}/.claude-a/plans/link.md")
        for path in (outside, f"{self.home}/.claude-a/plans/link.md", f"{self.home}/.claude-a/plans/missing.md"):
            with self.assertRaises(ValueError):
                activity.approve_plan(path)


    def test_a_plan_the_survey_did_not_read_is_refused(self) -> None:
        plan = self.make(f"{self.home}/.claude-a/plans/approved.md", "delete it\n")
        self.addCleanup(activity.APPROVED_PLANS.clear)
        survey = {"format": remove.SURVEY_FORMAT, "docker_root": None, "docker_host": None, "generated": 0, "rows": [],
                  "plan": activity.approve_plan(plan)}
        self.make(f"{self.fx}/out/survey.json", json.dumps(survey))
        with (mock.patch.object(remove, "OUT_DIR", f"{self.fx}/out"), mock.patch.object(remove, "users", lambda _: {}),
              mock.patch.object(sys, "argv", ["remove.py", "--dry-run", "--all", "--plan", plan]),
              contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO())):
            self.assertEqual(remove.main(), 0)
            self.make(plan, "keep it\n")
            self.assertEqual(remove.main(), 2)


class Measured(Leftovers):
    def test_a_link_removed_elsewhere_is_no_change(self) -> None:
        first = self.make(f"{self.fx}/a/file")
        os.makedirs(f"{self.fx}/b")
        for name in ("file", "more"):
            os.link(first, f"{self.fx}/b/{name}" if name == "file" else f"{self.fx}/{name}")
        os.utime(first, (1, 1))
        before = os.lstat(f"{self.fx}/b").st_ctime
        time.sleep(0.05)
        os.remove(first)
        self.assertEqual(walk_tree(f"{self.fx}/b").changed, before)
        self.assertGreater(walk_tree(f"{self.fx}/b/file").changed, before)  # a path that is itself such a file

    def test_a_small_work_folder_shows_with_its_open_tasks(self) -> None:
        self.make(f"{self.home}/handoffs/big/data.bin", "x" * (11 * 2**20))
        self.make(f"{self.home}/handoffs/big/TASKS.md", "- [ ] finish\n")
        self.make(f"{self.home}/handoffs/tiny/note.md", "x")
        row = agent_rows.small_work_folders({})
        self.assertEqual((row.kind, list(row.members)), ("look", [f"{self.home}/handoffs/big"]))
        self.assertIn("1 open item", row.reason)
        self.assertIsNone(agent_rows.small_work_folders({f"{self.home}/handoffs/big": row}))

    def test_a_member_leaves_the_row_that_held_it(self) -> None:
        store = f"{self.home}/w/.pnpm-store"
        rows = {f"{self.home}/w": Row(f"{self.home}/w", "look", "unlisted", alloc=100),
                f"{store}/node_modules": Row(f"{store}/node_modules", "delete", "x", alloc=10)}
        agent_rows.claim(rows, {store: 40})
        self.assertEqual({p: r.alloc for p, r in rows.items()}, {f"{self.home}/w": 70})


if __name__ == "__main__":
    unittest.main()
