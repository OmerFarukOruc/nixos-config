"""repl-guard.py refuses a Code Mode script that runs `pgrep -f` or `pkill -f`, before the script starts."""
import json
import os
import subprocess
import sys
import unittest

from .hook_run import HOOKS


def run(stdin):
    return subprocess.run([sys.executable, "-B", os.path.join(HOOKS, "repl-guard.py")], input=stdin,
                          capture_output=True, text=True, timeout=30, check=True)


def decision(code):
    done = run(json.dumps({"hook_event_name": "PreToolUse", "tool_name": "REPL", "tool_input": {"code": code},
                           "cwd": "/"}))
    if done.stderr:
        raise AssertionError(done.stderr)
    out = done.stdout
    return json.loads(out)["hookSpecificOutput"]["permissionDecision"] if out else None


class ReplGuard(unittest.TestCase):
    def test_claude_code_can_start_it(self):
        self.assertTrue(os.access(os.path.join(HOOKS, "repl-guard.py"), os.X_OK))

    def test_a_loop_that_waits_on_a_full_match_is_refused(self):
        for code in (
            ("for (;;) { const n = (await $`pgrep -f \"scripts/x.mjs\" | wc -l`.nothrow()).stdout.trim();"
            " if (n === '0') break; await sleep(5000); }"),
            ("for (let i=0;i<50;i++){ const t=await $`test -s ${P}/a.mp4 && ! pgrep -f run/a.sh`.nothrow();"
            " if(t.exitCode===0) break; await sleep(8000);}"),
            ("while(true){ const t=await $`pgrep -f ${R+'/run.sh'} >/dev/null && echo alive`.nothrow().text();"
            " if(!t) break; await sleep(30000);}"),
        ):
            with self.subTest(code=code):
                self.assertEqual("deny", decision(code))

    def test_every_way_to_pass_shell_text_is_read(self):
        for code in ("await $('pkill -f server', 5000)", "await $(`cd ${w}; pgrep -af server`)",
                     "const r = {a: $`pgrep --full x`}", "$`echo ${await $`pgrep -f x`.text()}`",
                     "s.replace(/['\"]/g, ''); await $`pgrep -f x`",
                     "const half = a / 2; // it's here\nawait $`pgrep -f x`",
                     "const a = [...$`pgrep -f x`]"):
            with self.subTest(code=code):
                self.assertEqual("deny", decision(code))

    def test_allowed_process_checks_pass(self):
        for code in ("while ((await $`ps -p ${pid}`.nothrow()).exitCode === 0) await sleep(5000);",
                     "await $`ps -eo pid,args | grep server`.nothrow()", "await $`pgrep -x node`.nothrow()"):
            with self.subTest(code=code):
                self.assertIsNone(decision(code))

    def test_text_that_is_not_a_command_passes(self):
        for code in ("await write('/tmp/a.md', 'pgrep -f x')", "await write(p, `#!/bin/sh\npgrep -f x\n`)",
                     "await write(p, 'await $`pgrep -f x`')", "// $`pgrep -f x`\nawait $`ls`",
                     "// strip\n/['\"]/.test(x);\nawait write(p, 'run $`pgrep -f x` here')", "x.$`pgrep -f x`",
                     "await $`rg 'pgrep -f' docs`", "await $`git log -S 'pkill -f x'`",
                     "await $`cat > a.md <<'EOF'\npgrep -f x\nEOF`"):
            with self.subTest(code=code):
                self.assertIsNone(decision(code))

    def test_an_error_lets_the_script_through(self):
        for stdin in ("", "[]", "{}", '{"tool_input": {"code": 5}}'):
            with self.subTest(stdin=stdin):
                self.assertEqual("", run(stdin).stdout)


if __name__ == "__main__":
    unittest.main()
