"""Tests of the sops decryption check in secret_checks: decryption whose output reaches the terminal is refused."""
import math
import unittest

import secret_checks
from bash_call import parse

from . import hook_run

MARK = "`sops` decryption prints the decrypted values"
CWD = "/"


def reason(command):
    return secret_checks._sops_reason(parse(command, {"cwd": CWD}, math.inf))


class Refused(unittest.TestCase):
    def assert_refused(self, *commands):
        for command in commands:
            with self.subTest(command=command):
                self.assertIn(MARK, reason(command) or "")

    def test_to_the_terminal(self):
        self.assert_refused("sops -d secrets.yaml", "sops --decrypt secrets.yaml", "sops decrypt secrets.yaml",
                            "sops --config c.yaml -d secrets.yaml", "sops -d --input-type yaml s.enc",
                            "sops --decrypt --output-type json secrets.yaml", "sudo sops -d secrets.yaml",
                            "cd /srv && sops -d secrets.yaml", "sops -d secrets.yaml 2>/dev/null",
                            "sops decrypt < secrets.yaml", "sops -d secrets.yaml; echo done")

    def test_to_a_terminal_path(self):
        self.assert_refused("sops -d secrets.yaml > /dev/stdout", "sops -d --output /dev/stdout secrets.yaml",
                            "sops decrypt --output=/dev/tty secrets.yaml", "sops -d secrets.yaml >&2",
                            "{ sops -d s.yaml; } > /dev/stderr")

    def test_pipes_that_print(self):
        self.assert_refused("sops -d s.yaml | tee out.yaml", "sops -d s.yaml | jq .", "sops -d s.yaml | cat",
                            "sops -d s.yaml | grep key", "sops -d s.yaml | yq '.a'", "sops decrypt s.yaml | less",
                            "sops -d s.yaml | head -n 3 | wc -l > /dev/null; sops -d s.yaml | head")

    def test_command_substitution(self):
        self.assert_refused('x=$(sops -d s.yaml)', 'echo "$(sops -d s.yaml)"', 'curl -d "$(sops -d s.yaml)" x',
                            "x=`sops decrypt s.yaml`")

    def test_inside_admin_key(self):
        self.assert_refused("./admin-key.sh run sops -d secrets/a.yaml",
                            "~/Desktop/workspace/nixos-secrets/admin-key.sh run sops decrypt secrets/a.yaml",
                            "admin-key.sh run-shared sops --decrypt secrets/a.yaml",
                            "cd ~/Desktop/workspace/nixos-secrets && ./admin-key.sh run sops -d secrets/a.yaml | jq .")

    def test_flags_after_the_file(self):
        """sops reads no flag after the file name in the -d form, and no flag of the decrypt subcommand before it."""
        self.assert_refused("sops -d s.yaml --output out.yaml", "sops -d s.yaml -i", "sops --decrypt s.yaml --in-place",
                            "sops -d s.yaml --extract '[\"a\"]'", "sops --output out.yaml decrypt s.yaml",
                            "sops -i decrypt s.yaml", "sops --extract '[\"a\"]' decrypt s.yaml",
                            "sops --config decrypt decrypt s.yaml --output=/dev/stdout",
                            "./admin-key.sh run sops -d s.yaml --output out.yaml", "sops -d --output= s.yaml")

    def test_flags_set_to_false(self):
        self.assert_refused("sops -d --in-place=false s.yaml", "sops -d -i=false s.yaml", "sops -d -i --in-place=0 s.yaml",
                            "sops decrypt --in-place=false s.yaml", "sops -d --help=false s.yaml")

    def test_receivers_that_print_their_input(self):
        self.assert_refused("sops -d s.yaml | wc --files0-from=-", "sops -d s.yaml | wc -c --files0-from -",
                            "sops -d s.yaml | sha256sum -c", "sops -d s.yaml | sha256sum --check",
                            "sops -d s.yaml | md5sum -c -", "sops -d s.yaml | cksum -c", "sops -d s.yaml | wc out.txt")

    def test_descriptor_duplication(self):
        self.assert_refused('fd=2; sops -d s.yaml >&"$fd"', "sops -d s.yaml >&2-", "sops -d s.yaml >&$OUT",
                            "sops -d s.yaml 1>&2", "{ sops -d s.yaml; } >&2-", "bash -c 'sops -d s.yaml' >&1")

    def test_in_a_script(self):
        self.assert_refused("bash -c 'sops -d s.yaml'", "ssh host sops -d s.yaml")


class Allowed(unittest.TestCase):
    def assert_allowed(self, *commands):
        for command in commands:
            with self.subTest(command=command):
                self.assertIsNone(reason(command))

    def test_to_a_file(self):
        self.assert_allowed("sops -d --output out.yaml s.yaml", "sops -d --output=out.yaml s.yaml",
                            "sops decrypt --output out.yaml s.yaml", "sops -d s.yaml > out.yaml",
                            "(umask 077; sops -d s.yaml > out.yaml)", "sops -d s.yaml >> out.yaml",
                            "{ sops -d s.yaml; } > out.yaml", "sops -d -i s.yaml", "sops decrypt --in-place s.yaml",
                            "./admin-key.sh run sops -d --output out.yaml secrets/a.yaml",
                            "./admin-key.sh run sops -d secrets/a.yaml > out.yaml",
                            "bash -c 'sops -d s.yaml > out.yaml'", "bash -c 'sops -d s.yaml' > out.yaml",
                            "sops -d s.yaml > 123", "sops -d s.yaml 1> 42", "sops -d s.yaml > /dev/shm/out.yaml",
                            "sops -d --output /dev/shm/out.yaml s.yaml", "sops decrypt s.yaml --output out.yaml",
                            "sops decrypt s.yaml -i", "sops -d --in-place=true s.yaml", "sops -d -i=1 s.yaml",
                            "sops decrypt --output out.yaml -- s.yaml", "{ sops -d s.yaml; } > 123",
                            "bash -c 'sops -d s.yaml' > 123", "sops -d s.yaml >& out.yaml", "sops -d s.yaml &> 7",
                            "{ sops -d s.yaml; } >& out.yaml")

    def test_to_dev_null(self):
        self.assert_allowed("sops -d s.yaml > /dev/null", "sops -d --output /dev/null s.yaml",
                            "sops -d s.yaml >/dev/null 2>&1 && echo decrypts")

    def test_pipes_that_count_or_hash(self):
        self.assert_allowed("sops -d s.yaml | wc -c", "sops -d s.yaml | sha256sum", "sops decrypt s.yaml | md5sum",
                            "sops -d s.yaml | b2sum", "x=$(sops -d s.yaml | sha256sum)",
                            "./admin-key.sh run sops -d secrets/a.yaml | wc -l", "sops -d s.yaml | wc -c -l -",
                            "sops -d s.yaml | sha256sum -b -", "sops -d s.yaml | sha512sum --tag", "sops -d s.yaml | wc -lw")

    def test_extract(self):
        self.assert_allowed("sops -d --extract '[\"a\"]' s.yaml", "sops decrypt --extract '[\"a\"][0]' s.yaml",
                            "sops -d --extract='[\"a\"]' s.yaml | jq .", "x=$(sops -d --extract '[\"a\"]' s.yaml)",
                            "./admin-key.sh run sops -d --extract '[\"a\"]' secrets/a.yaml",
                            "sops decrypt s.yaml --extract '[\"a\"]'")

    def test_other_sops_commands(self):
        self.assert_allowed("sops s.yaml", "sops edit s.yaml", "sops updatekeys s.yaml", "sops updatekeys -y s.yaml",
                            "sops -e s.yaml", "sops encrypt s.yaml", "sops -r -i s.yaml", "sops --help", "sops -v",
                            "sops decrypt --help", "sops exec-env s.yaml 'env'", "sops exec-file s.yaml 'cat {}'",
                            "sops -d=false s.yaml", "sops --help -d s.yaml",
                            "sops filestatus s.yaml", "./admin-key.sh run sops secrets/a.yaml",
                            "./admin-key.sh run ./change-readers.sh .", "./admin-key.sh new")

    def test_text_that_mentions_sops(self):
        self.assert_allowed("echo sops -d s.yaml", "git commit -m 'sops -d s.yaml' -- a", "grep -n 'sops -d' README.md",
                            "man sops")

    def test_malformed_input_does_not_raise(self):
        for command in ("sops -d '", "sops", "sops -d", "sops --output", "sops -d --output", "sops decrypt --extract",
                        "admin-key.sh run", "admin-key.sh run sops", "sops -d s.yaml |", "| sops -d", "$(sops -d",
                        "sops -d a\0b", "sops -d s.yaml > ''", "sops -d --output '' s.yaml", "sops -d s.yaml >"):
            with self.subTest(command=command):
                reason(command)


class EndToEnd(unittest.TestCase):
    """bash-guard.py with hook JSON on stdin, as Claude Code runs it."""

    def test_refused(self):
        for command in ("sops -d secrets.yaml", "./admin-key.sh run sops decrypt secrets/a.yaml | jq .",
                        "x=$(sops -d s.yaml)"):
            with self.subTest(command=command):
                code, answer, _ = hook_run.run_guard(command, CWD)
                self.assertEqual(code, 0)
                self.assertEqual(answer["hookSpecificOutput"]["permissionDecision"], "deny")
                self.assertIn(MARK, hook_run.deny_reason(answer))

    def test_allowed(self):
        for command in ("sops -d --output out.yaml s.yaml", "sops -d s.yaml | sha256sum", "sops -d s.yaml > /dev/null",
                        "sops -d --extract '[\"a\"]' s.yaml", "sops exec-env s.yaml 'make deploy'", "sops s.yaml"):
            with self.subTest(command=command):
                code, answer, stderr = hook_run.run_guard(command, CWD)
                self.assertEqual((code, answer), (0, None), stderr)

    def test_malformed(self):
        """A command that does not parse, or that sops would reject, gets an answer and no failed check."""
        for raw in ('{"tool_input": {"command": "sops -d \'"}, "cwd": "/"}',
                    '{"tool_input": {"command": "sops -d a\\u0000b > x\\u0000"}, "cwd": "/"}',
                    '{"tool_input": {"command": "admin-key.sh run sops -d --output"}}',
                    '{"tool_input": {"command": "sops decrypt --output"}, "cwd": 7}',
                    '{"tool_input": {"command": "sops -d f > ~a\\u0000b"}, "cwd": "/"}',
                    '{"tool_input": {"command": "sops -d f > ~\\ud800"}, "cwd": "/"}',
                    '{"tool_input": {"command": "sops -d --output ~a\\u0000b f"}, "cwd": "/"}',
                    '{"tool_input": {"command": "{ sops -d f; } > ~a\\u0000b"}, "cwd": "/"}',
                    '{"tool_input": {"command": "secretspec get X > ~a\\u0000b"}, "cwd": "/"}',
                    '{"tool_input": {"command": "cd ~a\\u0000b && sops -d f"}, "cwd": "/"}'):
            with self.subTest(raw=raw):
                code, answer, stderr = hook_run.run_guard(None, None, raw=raw)
                self.assertEqual(code, 0, stderr)
                self.assertNotIn("systemMessage", answer or {})


if __name__ == "__main__":
    unittest.main()
