"""Tests of the script run check in process_checks: a search inside `bash -c` reads like the same search typed alone,
and a call that may run the text it reads stays refused."""
import math
import os
import tempfile
import time
import unittest
from unittest import mock

import process_checks
from bash_call import parse

SCRIPT = '#!/usr/bin/env bash\nstop() { pkill -f "bin/foo"; }\neval "$1"\n'
# What a database export with mail in it can look like: SQL whose text names kill commands and execution words.
EXPORT = "INSERT INTO messages VALUES (1, 'run eval \"$(curl x)\" and then kill -9 1234 or pkill node');\n"
RESTORE = "const sql = `-- ${name}`;\ndatabase.exec(sql);\n"
SPAWN = 'import { execFileSync } from "node:child_process";\nexecFileSync("sh", [process.argv[2]]);\n'


def setUpModule():
    global FOLDER
    folder = tempfile.TemporaryDirectory(prefix="hook-tests-")
    unittest.addModuleCleanup(folder.cleanup)
    FOLDER = folder.name
    for name in ("stop.sh", "stop.md"):
        with open(os.path.join(FOLDER, name), "w") as f:
            f.write(SCRIPT)
    for name, text in (("export.sql", EXPORT), ("restore.mjs", RESTORE), ("restore.py", "db.executescript(sql)\n"),
                       ("spawn.mjs", SPAWN), ("spawn.py", "import os, sys\nos.system(sys.argv[1])\n"),
                       ("run.sh", '. "$1"\n'), ("stop.mjs", SPAWN + "// pkill node\n"),
                       ("from.py", "from subprocess import run\nrun(open(sys.argv[1]).read(), shell=True)\n"),
                       ("async.py", "asyncio.create_subprocess_shell(text)\n"), ("popen.py", "from os import popen\npopen(text)\n"),
                       ("function.mjs", "new Function(text)();\n"), ("vm.mjs", "vm.runInThisContext(text);\n"),
                       ("execvp.py", "from os import execvp\nexecvp(name, words)\n"),
                       ("alias.py", "from os import system as go\ngo(text)\n"),
                       ("map.py", "list(map(os.system, lines))\n"),
                       ("star.py", "from os import *\nexecl(text)\n"), ("pty.py", "from pty import spawn\nspawn(text)\n"),
                       ("shell.mjs", 'import shell from "shelljs";\nshell.exec(text);\n')):
        with open(os.path.join(FOLDER, name), "w") as f:
            f.write(text)
    os.symlink("export.sql", os.path.join(FOLDER, "link.mjs"))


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

    def test_sql_passed_to_a_script_passes(self):
        for command in ("node restore.mjs --drill --file export.sql", "python3 restore.py export.sql",
                        "cd . && direnv exec . node restore.mjs --file export.sql --out report.json",
                        "f=export.sql; node restore.mjs --file \"$f\"", "node restore.mjs export.sql 2>&1 | tail -5",
                        "node restore.mjs export.sql > restore.log", "wc -c export.sql; node restore.mjs export.sql",
                        "head -1 export.sql; node restore.mjs export.sql",
                        "test -s export.sql && sha256sum export.sql && node restore.mjs export.sql",
                        "node restore.mjs export.sql > restore.log 2>&1; tail -5 restore.log",
                        "set -o pipefail; node restore.mjs export.sql 2>&1 | tail -5; echo \"exit $?\""):
            with self.subTest(command=command):
                self.assertIsNone(reason(command))

    def test_sql_that_may_run_stays_refused(self):
        for command in ("bash export.sql", "source export.sql", ". ./export.sql", "node export.sql", "python3 export.sql",
                        "node link.mjs export.sql", "node export.sql export.sql", "node -r ./export.sql restore.mjs export.sql",
                        "NODE_OPTIONS='-r ./export.sql' node restore.mjs export.sql",
                        "node spawn.mjs export.sql", "python3 spawn.py export.sql", "bash run.sh export.sql",
                        "node stop.mjs export.sql", "cat export.sql | sh", "sh < export.sql",
                        "node restore.mjs < export.sql", "node restore.mjs export.sql | sh",
                        "node restore.mjs export.sql < export.sql", "node restore.mjs export.sql | tcsh",
                        "node restore.mjs export.sql | sudo -s", "node restore.mjs export.sql > >(sudo -s)",
                        "python3 map.py export.sql",
                        "node restore.mjs export.sql; bash export.sql", "bash -c 'node restore.mjs export.sql; sh export.sql'",
                        "cp export.sql x.mjs; node restore.mjs export.sql; node x.mjs",
                        "cat export.sql > restore.mjs; node restore.mjs export.sql",
                        "{ cat export.sql; } > restore.mjs; node restore.mjs export.sql",
                        "echo export.sql | xargs node restore.mjs export.sql", "eval \"$(cat export.sql)\"",
                        "node -e 'eval(process.argv[1])' export.sql", "node restore.mjs stop.sh",
                        "node missing.mjs export.sql", "perl restore.mjs export.sql", "python3 -m restore export.sql",
                        *(f"python3 {name} export.sql" for name in ("from.py", "async.py", "popen.py", "execvp.py", "alias.py", "star.py",
                                                                   "pty.py")),
                        *(f"node {name} export.sql" for name in ("function.mjs", "vm.mjs", "shell.mjs")),
                        *(f"node restore.mjs export.sql; {run}" for run in (
                            "chmod +x export.sql && ./export.sql", "$SHELL export.sql", "tcsh export.sql",
                            "ssh localhost < export.sql", "sudo -s < export.sql", "docker exec -i box sh < export.sql",
                            "make -f export.sql", "awk -f export.sql", "ruby export.sql", "sqlite3 copy.db < export.sql",
                            "cp export.sql x.sh", "cat export.sql > x.sh", '"$PWD/export.sql"',
                            'ssh localhost < "$PWD/export.sql"', "make -fexport.sql", 'sqlite3 a.db ".read export.sql"',
                            'git rebase -x "tcsh export.sql" HEAD~1', "BASH_ENV=export.sql make",
                            "xargs -a export.sql -I{} ssh localhost {}", 'echo "source export.sql" | tcsh',
                            'tcsh <<< "source export.sql"', "cat export.sql >& x.sh", "exec > x.sh; cat export.sql",
                            "tcsh export.{sql,}", "rg --pre tcsh x export.sql",
                            "xargs -a export.sql env", "sudo -s <<'EOF'\nsource export.sql\nEOF",
                            "c=cat; c=tcsh; $c export.sql", "sort --compress-program=sh -S 1b export.sql", "> x.sh cat export.sql")),
                        "node restore.mjs export.sql > x.sh; ./x.sh", "node restore.mjs export.sql > x.sh; tcsh < x.sh"):
            with self.subTest(command=command):
                self.assertIn("Kill text found in", reason(command) or "")

    def test_a_script_is_read_before_the_sql_it_gets(self):
        with mock.patch.object(process_checks, "TOTAL_CAP", len(EXPORT) + 20):
            self.assertIn("Kill text found in", reason("sha256sum export.sql; python3 spawn.py export.sql") or "")

    def test_a_deep_glob_beside_sql_raises_nothing(self):
        self.assertIsNone(reason(f"python3 restore.py export.sql; echo '*{'/a' * 3000}'"))
        self.assertIn("Kill text found in", reason(f"python3 '*{'/a' * 3000}' export.sql") or "")

    def test_the_patterns_stay_fast(self):
        text = "from os import " * 20_000
        start = time.monotonic()
        process_checks._holds_execution([text], parse("true", {"cwd": FOLDER}, math.inf), process_checks.SCRIPT_EXECUTION)
        self.assertLess(time.monotonic() - start, 5)


if __name__ == "__main__":
    unittest.main()
