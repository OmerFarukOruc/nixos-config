"""Tests of the quoted URL check in shell_checks: a URL that still holds shell quotes after the shell read it is refused."""
import math
import unittest

import shell_checks
from bash_call import parse


def reason(command):
    return shell_checks._quoted_url_reason(parse(command, {"cwd": "/"}, math.inf))


class QuotedUrl(unittest.TestCase):
    def test_refused(self):
        for command in ("gh api \"repos/o/r/pulls/'450'/reviews?per_page=100\"",
                        "gh api \"/repos/o/r/commits/'f879ce01'\" --jq .sha",
                        "curl -fsS \"https://api.example.com/items/'a-b_1.2'?x=1\"",
                        "curl -f \"https://api.example.com/items/'abc'\"",
                        "curl -s \"https://api.example.com/commits?per_page='5'\"",
                        "bash -c \"gh api \\\"repos/o/r/pulls/'450'/files\\\"\""):
            with self.subTest(command=command):
                self.assertIn("quotes", reason(command) or "")

    def test_allowed(self):
        for command in ("gh api repos/o/r/commits/'f879ce01'/check-runs", "gh api \"repos/o/r/pulls/450/reviews\"",
                        "gh api 'repos/o/r/pulls/450'", "gh pr comment 4 --body \"see repos/o/r and 'x'\"",
                        "git commit -m \"fix: quote https://example.com/'a'/b in the docs\" -- a.txt",
                        "curl \"https://example.com/search?q='a b'\"", "echo \"it's https://example.com/a\"",
                        "gh pr create -t t -b \"repos/o/r/'x'\"", "curl https://example.com/items/%27abc%27"):
            with self.subTest(command=command):
                self.assertIsNone(reason(command))


if __name__ == "__main__":
    unittest.main()
