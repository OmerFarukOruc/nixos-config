"""deny-subagent-prompt.py answers a subagent's permission prompt and leaves the main session's to the person."""
import json
import os
import subprocess
import sys
import unittest

from .hook_run import HOOKS


def run(hook_input):
    result = subprocess.run([sys.executable, "-I", "-B", os.path.join(HOOKS, "deny-subagent-prompt.py")],
                            input=json.dumps(hook_input), capture_output=True, text=True, check=True)
    return result.stdout


PROMPT = {"hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": {"command": "touch x"}}


class SubagentPrompt(unittest.TestCase):
    def test_a_subagent_prompt_is_denied(self):
        output = json.loads(run({**PROMPT, "agent_id": "a1"}))["hookSpecificOutput"]
        self.assertEqual("PermissionRequest", output["hookEventName"])
        self.assertEqual("deny", output["decision"]["behavior"])

    def test_a_main_session_prompt_gets_no_answer(self):
        self.assertEqual("", run(PROMPT))
        self.assertEqual("", run({**PROMPT, "agent_id": None}))


if __name__ == "__main__":
    unittest.main()
