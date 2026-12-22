"""Tests of the script run check in process_checks: a search inside `bash -c` reads like the same search typed alone,
and a call that may run the text it reads stays refused."""
import math
import os
import tempfile
import unittest

import process_checks
from bash_call import parse

SCRIPT = '#!/usr/bin/env bash\nstop() { pkill -f "bin/foo"; }\neval "$1"\n'


def setUpModule():
    global FOLDER
    folder = tempfile.TemporaryDirectory(prefix="hook-tests-")
    unittest.addModuleCleanup(folder.cleanup)
    FOLDER = folder.name
    for name in ("stop.sh", "stop.md"):
        with open(os.path.join(FOLDER, name), "w") as f:
            f.write(SCRIPT)


def reason(command):
    return process_checks._probe_run_reason(parse(command, {"cwd": FOLDER}, math.inf))


class Probe(unittest.TestCase):
    def test_searches_pass(self):
        for command in ("grep -n start stop.sh", "bash -c 'grep -n start stop.sh'",
                        "bash -c 'grep -n start stop.sh | head -5'",
                        "bash -c 'grep -n \"start\\|stop()\" stop.sh | head -5'", "bash -c 'grep -rn start *.sh 2>/dev/null'",
                        "sh -c 'rg start stop.sh; ls stop.sh'", "bash -c 'grep start stop.sh 2>&1'",
                        "bash -c 'grep start stop.sh' 2>&1 | head -5", "bash -lc 'sed -n 1,5p stop.sh'",
                        "bash -c 'cd . && grep -c start stop.sh' | tail -1"):
            with self.subTest(command=command):
                self.assertIsNone(reason(command))

    def test_runs_stay_refused(self):
        for command in ("bash stop.sh", "bash -c 'bash stop.sh'", "bash -c '. ./stop.sh'",
                        "bash -c 'grep -n . stop.sh' | sh", "bash -c 'grep -n . stop.sh | sh'",
                        "bash -c 'grep . stop.sh > x.sh'; bash x.sh", "bash -c 'grep . stop.sh' > x.sh; bash x.sh",
                        "bash -c 'grep . stop.sh | tee x.sh'; sh x.sh", "bash -c 'grep . stop.sh | xargs -n1 sh -c'",
                        "bash -c 'exec > x.sh; grep . stop.sh'; bash x.sh",
                        "bash -c 'exec 1>x.sh; grep . stop.sh'; sh x.sh",
                        "bash -c 'f() { grep . stop.sh; }; f | sh'", "f() { bash -c 'grep . stop.sh'; }; f | sh",
                        "f() ( bash -c 'grep . stop.sh' ); f | sh", "f()\n{ bash -c 'grep . stop.sh'; }; f | sh",
                        "f() if true; then bash -c 'grep . stop.sh'; fi; f | sh",
                        "function f { bash -c 'grep . stop.sh'; }; f | sh",
                        "{ bash -c 'grep . stop.sh'; } | sh", "( bash -c 'grep . stop.sh' ) | sh",
                        "bash -c 'grep . stop.sh > >(sh)'", "sh <(bash -c 'grep . stop.sh')",
                        "eval \"$(bash -c 'grep . stop.sh')\"", "bash -c 'grep . stop.sh'; eval \"$(grep . stop.sh)\"",
                        "bash -c 'eval \"$(grep . stop.sh)\"'", "bash -c 'eval `grep . stop.sh`'",
                        "bash -c 'cp stop.md x.sh; sh x.sh'", "bash -c 'sh stop.md'", "bash -c 'cat stop.md | sh'",
                        "bash -c 'cat stop.md' | sh",
                        "bash -c 'grep . stop.sh'; bash -ec 'grep . stop.sh | bash'",
                        "bash -c 'grep . stop.sh'; sh -c 'grep . stop.sh | bash' x",
                        "bash -c 'grep . stop.sh >& x.sh'; bash x.sh", "bash -c 'grep . stop.sh' >& x.sh; bash x.sh",
                        "bash -c 'grep . stop.sh 1<> x.sh'; bash x.sh", "bash -c 'grep . stop.sh >&3' 3>x.sh; bash x.sh",
                        "bash -c 'grep . stop.sh >&2' 2>x.sh; bash x.sh", "f() bash -c 'grep . stop.sh'; f | bash",
                        "bash -c 'grep . stop.sh'; su -c 'grep . stop.sh | sh'"):
            with self.subTest(command=command):
                self.assertIn("Kill text found in", reason(command) or "")


if __name__ == "__main__":
    unittest.main()
