"""Tests of the public post check in git_checks: a gh post to a public repository is refused when public-text-check
finds a private value or a token in the call's text, in a body file, or in a file the call feeds the post from.

Stand-ins first on PATH play gh, which answers only the visibility lookup and logs it, and public-text-check, which
reports each line that holds LEAK in the real command's output format, or fails when FAKE_CHECK says so."""
import os
import shutil
import tempfile
import unittest
from unittest import mock

from . import hook_run

LEAK = "PRIVATE-VALUE"
FAKE_GH = """#!/bin/sh
echo "$*" >>"$FAKE_LOG"
[ "$1 $2" = "repo view" ] || exit 97
case $3 in
  o/public | https://github.com/o/public) echo PUBLIC ;;
  o/private | https://github.com/o/private) echo PRIVATE ;;
  o/slow) exec sleep 20 ;;
  --json) cat visibility 2>/dev/null || exit 1 ;;
  *) exit 1 ;;
esac
"""
FAKE_CHECK = """#!/bin/sh
case $FAKE_CHECK in
  fail) cat >/dev/null; echo "public-text-check: gitleaks failed on stdin" >&2; exit 2 ;;
  slow) exec sleep 20 ;;
  size) [ "$(wc -c)" -lt 2000000 ]; exit $? ;;
esac
awk '/PRIVATE-VALUE/ { print "public-text-check: private value in stdin, line " NR; hit = 1 } END { exit hit }'
"""


def setUpModule():
    global ROOT, BIN
    ROOT = tempfile.mkdtemp(prefix="public-post-")
    unittest.addModuleCleanup(shutil.rmtree, ROOT)
    BIN = os.path.join(ROOT, "bin")
    for folder, visibility in (("bin", None), ("public", "PUBLIC"), ("private", "PRIVATE"), ("elsewhere", None)):
        os.mkdir(os.path.join(ROOT, folder))
        write(f"{folder}/leak.md", f"one\ntwo {LEAK}\n")
        write(f"{folder}/clean.md", "nothing here\n")
        write(f"{folder}/leak.json", f'{{"body": "{LEAK}"}}\n')
        write(f"{folder}/post.graphql", f'mutation {{ addComment(input: {{body: "{LEAK}"}}) {{ clientMutationId }} }}\n')
        if visibility:
            write(f"{folder}/visibility", visibility + "\n")
    os.mkdir(os.path.join(ROOT, "twin"))
    os.mkdir(os.path.join(ROOT, "home"))
    write("home/home.md", LEAK + "\n")
    os.makedirs(os.path.join(ROOT, "public", "sub", "deeper"))
    write("public/sub/deeper/deep.md", LEAK + "\n")
    write("public/sub/inner.md", LEAK + "\n")
    write("public/nul.log", f"one\0\n{LEAK}\n")
    write("public/late.bin", "\0" * 1_000_000 + f"\n{LEAK}\n")
    for n in range(9):
        write(f"public/asset{n}.bin", "\0" * 1_100_000)
        write(f"public/big{n}.txt", "a line of text\n" * 75_000)
    write("twin/leak.md", "clean, but named like a file elsewhere that is not\n")
    for name, text in (("gh", FAKE_GH), ("public-text-check", FAKE_CHECK)):
        write(f"bin/{name}", text)
        os.chmod(os.path.join(BIN, name), 0o755)
    patcher = mock.patch.dict(os.environ, {"PATH": BIN + os.pathsep + os.environ["PATH"], "FAKE_CHECK": "",
                                           "FAKE_LOG": os.path.join(ROOT, "log"),
                                           "POST_DIR": os.path.join(ROOT, "public"), "HOME": os.path.join(ROOT, "home")})
    patcher.start()
    unittest.addModuleCleanup(patcher.stop)
    os.environ.pop("GH_REPO", None)


def write(name, text):
    with open(os.path.join(ROOT, name), "w") as f:
        f.write(text)


class PublicPost(unittest.TestCase):
    def setUp(self):
        write("log", "")

    def reason(self, command, folder="public"):
        code, answer, stderr = hook_run.run_guard(command, os.path.join(ROOT, folder))
        self.assertEqual((0, ""), (code, stderr))
        return hook_run.deny_reason(answer)

    def lookups(self):
        with open(os.path.join(ROOT, "log")) as f:
            return f.read().splitlines()

    def test_a_leak_in_a_public_post_is_refused_without_its_value(self):
        for command, place in (
                (f"gh issue comment 5 --body '{LEAK}'", "the command, line 1"),
                (f"gh issue create -t '{LEAK}' -b b", "the command, line 1"),
                (f"gh issue close 5 -c '{LEAK}'", "the command, line 1"),
                (f"gh pr create -t t -b '{LEAK}'", "the command, line 1"),
                (f"gh issue new -t t -b '{LEAK}'", "the command, line 1"),
                (f"gh pr revert 5 -b '{LEAK}'", "the command, line 1"),
                (f"gh issue create -t t --body '- Rotate {LEAK}'", "the command, line 1"),
                (f"gh pr review 5 --approve -b '{LEAK}'", "the command, line 1"),
                (f"bash -c \"gh issue comment 5 -b ok; gh issue comment 6 -b '{LEAK}'\"", "the command, line 1"),
                (f"gh pr merge 5 --squash -b '{LEAK}'", "the command, line 1"),
                (f"gh release create v1 -n '{LEAK}'", "the command, line 1"),
                (f"gh discussion comment 5 -b '{LEAK}'", "the command, line 1"),
                (f"gh issue comment 5 -F - <<'EOF'\nfine\n{LEAK}\nEOF", "the command, line 3"),
                (f"gh issue comment 5 -b \"$(cat <<'EOF'\n{LEAK}\nEOF\n)\"", "the command, line 2"),
                (f"bash -c \"gh issue comment 5 -b '{LEAK}'\"", "the command, line 1"),
                ("gh issue comment 5 --body-file leak.md", "leak.md, line 2"),
                ("gh issue edit 5 -F leak.md", "leak.md, line 2"),
                ("gh pr edit 5 --body-file=leak.md", "leak.md, line 2"),
                ("gh issue comment 5 -Ro/web -F leak.md", "leak.md, line 2"),
                (f"gh issue comment 5 -b \"{'long ' * 40}$(cat leak.md)\"", "leak.md, line 2"),
                (f"gh issue comment 5 -F {'./' * 80}leak.md", "leak.md, line 2"),
                ("gh gist edit abc --add=leak.md", "leak.md, line 2"),
                ("gh gist edit abc -aleak.md", "leak.md, line 2"),
                ("bash -c 'cd \"$POST_DIR/sub\" && gh issue comment 5 -F inner.md'", "sub/inner.md, line 1"),
                ("gh pr review 5 --comment --body-file leak.md", "leak.md, line 2"),
                ("gh pr review 5 --comment -F - < leak.md", "leak.md, line 2"),
                ("bash -c 'gh issue comment 5 -F clean.md; gh issue comment 6 -F leak.md'", "leak.md, line 2"),
                ("url=$(gh pr create -t t -F leak.md)", "leak.md, line 2"),
                ("pushd sub && gh issue comment 5 -F inner.md", "sub/inner.md, line 1"),
                ("d=sub; pushd \"$d\" && gh issue comment 5 -F \"$PWD/inner.md\"", "sub/inner.md, line 1"),
                ("pushd sub && pushd deeper && gh issue comment 5 -F deep.md", "sub/deeper/deep.md, line 1"),
                ("cd && gh issue comment 5 -F home.md", "home.md, line 1"),
                ("cd su* && gh issue comment 5 -F inner.md", "sub/inner.md, line 1"),
                ("cd su* && gh issue comment 5 -F \"$PWD/inner.md\"", "sub/inner.md, line 1"),
                ("cd su* && cd \"$PWD/deeper\" && gh issue comment 5 -F deep.md", "sub/deeper/deep.md, line 1"),
                ("gh gist create asset0.bin late.bin", "late.bin, line 2"),
                ("gh release create v1 asset0.bin -F - < late.bin", "late.bin, line 2"),
                ("cat nul.log | gh release create v1 asset*.bin -F -", "nul.log, line 2"),
                ("gh issue comment 5 -F nul.log", "nul.log, line 2"),
                ("gh issue comment 5 -F - < nul.log", "nul.log, line 2"),
                ("gh gist create nul.log", "nul.log, line 2"),
                ("gh pr create -t t --template leak.md", "leak.md, line 2"),
                ("gh pr merge 5 -sF leak.md", "leak.md, line 2"),
                ("gh release edit v1 --notes-file leak.md", "leak.md, line 2"),
                ("gh discussion create -t t -c General -F leak.md", "leak.md, line 2"),
                ("body=leak.md; gh issue comment 5 -F \"$body\"", "leak.md, line 2"),
                ("gh issue comment 5 -F \"$PWD/leak.md\"", "leak.md, line 2"),
                ("gh issue comment 5 -F \"${POST_DIR}/leak.md\"", "leak.md, line 2"),
                ("body=$POST_DIR/leak.md; gh issue comment 5 -F $body", "leak.md, line 2"),
                ("gh issue comment 5 -b \"$(cat \"$POST_DIR/leak.md\")\"", "leak.md, line 2"),
                ("cd \"$PWD/sub\" && gh issue comment 5 -F inner.md", "sub/inner.md, line 1"),
                ("cd \"$PWD/sub\" && cat inner.md | gh issue comment 5 -F -", "sub/inner.md, line 1"),
                ("gh issue create --title '- t' -F leak.md", "leak.md, line 2"),
                ("BODY=\"$(cat leak.md)\" jq -n '{body: env.BODY}' | gh api repos/o/public/issues/5/comments --input -",
                 "leak.md, line 2"),
                ("gh release create v1 asset*.bin -F - < leak.md", "leak.md, line 2"),
                ("gh gist new leak.md", "leak.md, line 2"),
                ("gh issue comment 5 -F - < leak.md", "leak.md, line 2"),
                ("cat leak.md | gh issue comment 5 -F -", "leak.md, line 2"),
                ("gh issue comment 5 -b \"$(cat leak.md)\"", "leak.md, line 2"),
                ("text=$(cat leak.md); gh issue comment 5 -b \"$text\"", "leak.md, line 2"),
                ("gh issue comment 5 -F <(sed s/a/a/ leak.md)", "leak.md, line 2"),
                ("gh issue comment 5 -F clean.md && gh issue comment 6 -F leak.md", "leak.md, line 2"),
                (f"gh api repos/o/public/issues/5/comments -f body='{LEAK}'", "the command, line 1"),
                ("gh api repos/o/public/issues/5/comments -F body=@leak.md", "leak.md, line 2"),
                ("gh api -X PATCH repos/{owner}/{repo}/issues/5 --input leak.json", "leak.json, line 1"),
                ("cat leak.json | gh api repos/o/public/issues/5/comments --input -", "leak.json, line 1"),
                ("jq . leak.json | gh api graphql --input - # mutation", "leak.json, line 1"),
                ("gh api graphql -F query=@post.graphql", "post.graphql, line 1"),
                ("(cd ../twin); gh issue comment 5 -F leak.md", "leak.md, line 2"),
                ("gh gist create leak.md", "leak.md, line 2"),
                ("gh gist create - < leak.md", "leak.md, line 2"),
                ("gh gist edit abc --add leak.md", "leak.md, line 2")):
            with self.subTest(command=command):
                reason = self.reason(command)
                self.assertIn(place, reason)
                self.assertIn("private value", reason)
                self.assertNotIn(LEAK, reason)

    def test_the_post_s_own_repository_decides(self):
        body = f"-b '{LEAK}'"
        for command, folder, refused in (
                (f"gh issue comment 5 {body}", "private", False),
                (f"gh issue comment 5 {body} -R o/private", "public", False),
                (f"gh -R o/private issue comment 5 {body}", "public", False),
                (f"GH_REPO=o/private gh issue comment 5 {body}", "public", False),
                (f"cd ../private && gh issue comment 5 {body}", "public", False),
                (f"gh issue comment https://github.com/o/private/issues/5 {body}", "public", False),
                (f"gh api repos/o/private/issues/5/comments -f body='{LEAK}'", "public", False),
                (f"gh api /repos/{{owner}}/{{repo}}/issues/5/comments -f body='{LEAK}'", "private", False),
                (f"for n in 1 2; do gh api repos/o/private/issues/$n/comments -f body='{LEAK}'; done", "public", False),
                (f"for n in 1 2; do gh issue comment https://github.com/o/public/issues/$n {body}; done", "private", True),
                (f"r=o/public; gh api repos/$r/issues/5/comments -f body='{LEAK}'", "private", True),
                (f"gh issue comment 5 {body} --repo=o/public", "private", True),
                (f"GH_REPO=o/public gh issue comment 5 {body}", "private", True),
                (f"cd ../public && gh issue comment 5 {body}", "private", True),
                (f"gh issue comment https://github.com/o/public/issues/5#issuecomment-1 {body}", "private", True),
                (f"gh issue comment 5 {body} && gh issue comment 5 {body} -R o/public", "private", True),
                (f"gh api repos/o/public/issues/5/comments -f body='{LEAK}'", "private", True),
                (f"gh issue create -t '{LEAK}' -b https://github.com/o/private/issues/1", "public", True),
                (f"gh issue create -t 'https://github.com/o/public/issues/1' {body}", "private", False),
                (f"gh issue create -t t --body '- Rotate {LEAK}'", "private", False),
                (f"GH_REPO=o/private gh issue list; gh issue comment 5 {body}", "public", True),
                (f"GH_REPO=o/public gh issue list; GH_REPO=o/private gh issue comment 5 {body}", "public", False),
                (f"for n in 1 2; do gh issue comment $n {body} -R o/private; done", "public", False),
                (f"gh pr review --approve https://github.com/o/private/pull/5 {body}", "public", False),
                (f"gh pr comment --edit-last http://github.com/o/public/pull/5 {body}", "private", True),
                (f"GH_REPO=o/private gh issue edit 5 --parent https://github.com/o/public/issues/1 {body}", "public", True),
                (f"gh issue edit 5 --add-label \"$label\" {body}", "private", False),
                (f"url=x; gh issue comment $n {body} -R o/private", "public", False),
                (f"gh issue edit 5 --add-label source {body}", "private", False),
                (f"gh release create \"v$V\" -n '{LEAK}'", "private", False),
                (f"gh release create \"v$V\" -n '{LEAK}'", "public", True),
                (f"export GH_REPO=o/private; gh issue list; unset GH_REPO; gh issue comment 5 {body}", "public", True),
                (f"url=$(gh pr create -t t {body})", "private", False),
                (f"gh pr review 5 --comment -R o/public {body}", "private", True),
                (f"gh pr review --comment https://github.com/o/public/pull/5 {body}", "private", True),
                (f"gh issue create -t t {body} --parent https://github.com/o/private/issues/1", "public", True),
                (f"gh issue edit 5 {body} --add-sub-issue https://github.com/o/private/issues/1", "public", True),
                (f"gh gist create -d '{LEAK}' clean.md", "private", True)):
            with self.subTest(command=command, folder=folder):
                reason = self.reason(command, folder)
                if refused:
                    self.assertIn("is public", reason)
                else:
                    self.assertEqual("", reason)

    def test_an_unknown_visibility_is_refused(self):
        body = f"-b '{LEAK}'"
        for command, folder in ((f"gh issue comment 5 {body}", "elsewhere"),
                                (f"gh issue comment 5 {body} -R o/unknown", "private"),
                                (f"gh issue comment 5 {body} -R o/slow", "private"),
                                (f"gh issue comment 5 {body} -R \"$repo\"", "private"),
                (f"GH_REPO=o/private gh issue list; GH_REPO=$(cat x) gh issue comment 5 {body}", "private"),
                (f"repo=o/private; gh issue list; repo=$(cat x); gh issue comment 5 {body} -R \"$repo\"", "private"),
                (f"repo=o/private; repo=$(cat x); gh api repos/$repo/issues/5/comments -f body='{LEAK}'", "private"),
                (f"gh issue comment \"https://github.com/$repo/issues/5\" {body}", "private"),
                (f"for u in https://github.com/o/public/issues/5; do gh issue comment \"$u\" {body}; done", "private"),
                (f"url=$(cat x); gh issue comment \"$url\" {body}", "private"),
                (f"gh issue comment \"$(cat x)\" {body}", "private"),
                (f"gh issue comment {body} -- \"$url\"", "private"),
                (f"r=o/private; ls $r; r=$(cat x); u=https://github.com/$r/issues/5; gh issue comment $u {body}", "private"),
                (f"cat x | while read -r u; do gh pr review --approve \"$u\" {body}; done", "private"),
                                (f"GH_REPO=$(cat x) gh issue comment 5 {body}", "private"),
                                (f"cd \"$somewhere\" && gh issue comment 5 {body}", "private"),
                                (f"ssh box \"gh issue comment 5 {body}\"", "private"),
                                (f"gh api graphql -f query='mutation {{ x(b: \"{LEAK}\") }}'", "private")):
            with self.subTest(command=command):
                self.assertIn("could not tell", self.reason(command, folder))
        # Each `cd` here leaves the post in the public folder it started in.
        for command in ("(cd ../private && gh pr view 1) && ", "(cd ../private; gh pr list); ", "cd ../private | true; ",
                        "cd ../private & ", "false && cd ../private; ", "if [ -d x ]; then cd ../private; fi; "):
            with self.subTest(command=command):
                self.assertIn("could not tell", self.reason(f"{command}gh issue comment 5 {body}"))

    def test_an_inherited_gh_repo_does_not_hide_an_unset(self):
        with mock.patch.dict(os.environ, {"GH_REPO": "o/private"}):
            self.assertEqual("", self.reason(f"gh issue comment 5 -b '{LEAK}'"))
            self.assertIn("is public", self.reason(
                f"export GH_REPO=o/private; gh issue list; unset GH_REPO; gh issue comment 5 -b '{LEAK}'"))

    def test_clean_posts_and_other_calls_pass_without_a_lookup(self):
        for command in ("gh issue comment 5 -b fine", "gh issue comment 5 -F clean.md", "gh pr create -t t -b b",
                        "gh issue comment 5 -F clean.md && rm leak.md",
                        "cd ../twin && gh issue comment 5 -F leak.md",
                        "gh gist create clean.md",
                        f"gh issue list --search '{LEAK}'", f"gh pr view 5 | grep '{LEAK}'",
                        f"gh api repos/o/public/issues --jq '.[] | select(.title == \"{LEAK}\")'",
                        f"gh api -X GET search/issues -f q='{LEAK}'",
                        f"gh api graphql -f q='{LEAK}' -f query='query($q:String!){{search(query:$q){{issueCount}}}}'",
                        f"gh api /graphql -f q='{LEAK}' -f query='query{{search(query:$q){{issueCount}}}}'",
                        "gh api markdown -F text=@leak.md -f mode=gfm",
                        "GH_TOKEN=$(cat leak.md) gh issue comment 5 -b \"$(cat clean.md)\"",
                        "export GH_TOKEN=$(cat leak.md); gh issue comment 5 -b \"$(cat clean.md)\"",
                        f"git commit -m 'gh issue comment {LEAK}' -- a.txt", f"echo '{LEAK}'"):
            with self.subTest(command=command):
                self.assertEqual("", self.reason(command))
        self.assertEqual([], self.lookups())

    def test_a_check_that_cannot_run_refuses_only_a_public_post(self):
        for mode in ("fail", "slow"):
            with self.subTest(mode=mode), mock.patch.dict(os.environ, {"FAKE_CHECK": mode}):
                self.assertIn("could not check", self.reason("gh issue comment 5 -b fine"))
                self.assertEqual("", self.reason("gh issue list"))
        with mock.patch.dict(os.environ, {"FAKE_CHECK": "fail"}):
            self.assertEqual("", self.reason("gh issue comment 5 -b fine", "private"))

    def test_more_text_than_the_check_takes_is_refused(self):
        self.assertIn("too much text", self.reason("gh release create v1 big*.txt -F - < clean.md"))
        self.assertEqual("", self.reason("gh release create v1 big*.txt -F clean.md"))

    def test_only_a_part_of_the_release_assets_is_checked(self):
        with mock.patch.dict(os.environ, {"FAKE_CHECK": "size"}):
            self.assertEqual("", self.reason("gh release create \"$tag\" asset*.bin -F clean.md"))

    def test_a_host_without_the_command_passes_the_post(self):
        path = os.pathsep.join(p for p in os.environ["PATH"].split(os.pathsep)
                               if not os.path.exists(os.path.join(p, "public-text-check")))
        with mock.patch.dict(os.environ, {"PATH": path}):
            self.assertEqual("", self.reason(f"gh issue comment 5 -b '{LEAK}'"))


if __name__ == "__main__":
    unittest.main()
