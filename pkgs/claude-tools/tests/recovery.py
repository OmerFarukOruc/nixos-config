from pathlib import Path
from unittest import TestCase
from types import SimpleNamespace
from unittest.mock import Mock, patch

from claude_tools.commands import limit_switch as module
from claude_tools.commands.limit_switch import Switcher
from claude_tools.core import Core
from claude_tools.errors import Failed

scanner = Switcher.__new__(Switcher)
scanner.core = Mock()
scanner.log = Mock()
scanner.load_tries = Mock(return_value={})
scanner.save_tries = Mock()
scanner.start_recorded = Mock()
child = SimpleNamespace(owner="child", api_key=False, kind="claude", action="active",
                        last_state="working", role="reviewer", parent="parent", parent_id="original",
                        pane="t1", created_ms=3, run_id="r", shell="existing")
parent = SimpleNamespace(owner="original", api_key=True, kind="codex", action="active", last_state="working")
state = SimpleNamespace(agents={"child": child, "parent": parent})
row = dict(address="t1", created_ms=3, pid=1, labels={"claude-tools.owner": "child"})
scanner.core.agents.return_value = [row]
scanner.core.launch.return_value = dict(action="active", run="r")
scanner.core.live.side_effect = Failed("parent left")
with patch("claude_tools.commands.limit_switch.process_id", return_value="existing"):
    assert scanner.restore(state, "server") == []
    scanner.core.live.assert_not_called()
    child.shell = "old"
    assert scanner.restore(state, "server") == ["child"]
    scanner.core.live.side_effect = None
    for labels in ({}, {"claude-tools.owner": "different"},
                   {"claude-tools.owner": "original", "statuslantern.launch": "run"},
                   {"claude-tools.owner": "original", "claude-tools.role": "factory"}):
        scanner.core.live.return_value = dict(labels=labels)
        scanner.core.launch.reset_mock()
        assert scanner.restore(state, "server") == []
        scanner.core.launch.assert_called_once_with(row)
    scanner.start_recorded.assert_not_called()

    child.session = "child-session"
    state.boot = ""
    scanner.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
    conflict = dict(address="t2", pid=2, labels={"claude-tools.owner": "other"})
    scanner.core.agents.side_effect = [[row], [row, conflict]]
    scanner.core.launch.side_effect = lambda item: dict(
        action="active", task="original", run="r", shell="existing", native_conflict=item is conflict)
    with patch("claude_tools.commands.limit_switch.shell_ready", return_value=True):
        try:
            scanner.restore(state, "server")
        except Failed as exc:
            assert "conflict" in str(exc)
        else:
            raise AssertionError("restored after conflict")
    scanner.start_recorded.assert_not_called()
    scanner.core.agents.side_effect = None
    scanner.core.launch.side_effect = None

scanner.load_state = Mock(return_value=state)
scanner.load = Mock(return_value={})
scanner.snapshot = Mock()
scanner.restore = Mock(return_value=[])
scanner.core.launch.return_value = dict(native_conflict=True)
try:
    scanner.scan()
except Failed as exc:
    assert "conflict" in str(exc)
else:
    raise AssertionError("missed native recovery during restore")
scanner.snapshot.assert_not_called()
del scanner.snapshot
scanner.save = Mock()
try:
    scanner.snapshot("server", state, [])
except Failed as exc:
    assert "conflict" in str(exc)
else:
    raise AssertionError("saved a snapshot after a conflict")
scanner.save.assert_not_called()
scanner.core = Core.__new__(Core)
try:
    scanner.check_recovery_owner([dict(row, name=None)])
except Failed as exc:
    assert "Invalid launch name" in str(exc)
else:
    raise AssertionError("accepted missing launch name")

with patch("claude_tools.core.process_id", side_effect=lambda pid: f"boot:{pid}:2"), \
        patch("claude_tools.core.os.getpgid", return_value=12), \
        patch("pathlib.Path.read_text", return_value="1 (bash) S 1 2 3 4 12"):
    core = Core.__new__(Core)
    core.targets = {}
    core.pinned = {}
    core.server_id = Mock(return_value="server")
    labels = {"claude-tools.kind": "opencode", "claude-tools.launch-process": "boot:12:2"}
    shell = dict(pid=10, state="live", address="t3", created_ms=13, foreground={"pid": 12}, labels=labels)
    core.live = Mock(return_value=shell)
    core.pin(shell)
    assert core.bind_agent(shell, 12, initial=True) is None
    labels.update({"claude-tools.process": "boot:12:2", "claude-tools.session": "first"})
    core.checked("t3", 12)
    labels["claude-tools.session"] = "second"
    try:
        core.checked("t3", 12)
    except Failed as exc:
        assert "conversation changed" in str(exc)
    else:
        raise AssertionError("accepted a different conversation")


def pending_move():
    switcher = Switcher.__new__(Switcher)
    switcher.log = Mock()
    switcher.core = Mock()
    switcher.agents = Mock()
    switcher.settings = Mock()
    switcher.settings.home = Path("/unneeded")
    switcher.load_state = Mock(return_value=state)
    switcher.load = Mock(return_value={})
    switcher.restore = Mock(return_value=[])
    switcher.save = Mock()
    switcher.snapshot = Mock()
    agent = dict(name="child", address="t1", pid=1, status={"state": "idle"},
                 labels={"claude-tools.owner": "child", "claude-tools.kind": "claude"})
    switcher.core.agents.return_value = [agent]
    switcher.core.launch.side_effect = lambda a: dict(action="active", shell="existing", native_conflict=a is conflict)

    def move(*args):
        switcher.core.agents.return_value = [agent, conflict]
        switcher.claim_move(agent, 1, "session")

    switcher.move_limited = Mock(side_effect=move)
    with patch.object(module, "process_id", return_value="existing"), \
            patch.object(module, "session_of", return_value="session"), \
            patch.object(module, "recorded_limit", return_value=("limit", 1)), \
            patch.object(module, "read_accounts"):
        with TestCase().assertRaisesRegex(Failed, "conflict"):
            switcher.scan()
    switcher.move_limited.assert_called_once()
    switcher.save.assert_not_called()
    switcher.snapshot.assert_not_called()
    switcher.agents.prompt_when_ready.assert_not_called()
    switcher.core.agents.return_value = [conflict]
    with TestCase().assertRaisesRegex(Failed, "conflict"):
        switcher.notify_move(agent, "continue")
    switcher.agents.prompt_when_ready.assert_not_called()
    switcher.core.report.assert_called_once_with(agent, "question", notification="refused")


pending_move()


def parent_check():
    switcher = Switcher.__new__(Switcher)
    switcher.core = Mock()
    reviewer = dict(labels={"claude-tools.role": "reviewer", "claude-tools.parent": "coord",
                            "claude-tools.parent-id": "task"})
    for labels in ({"claude-tools.owner": "other"},
                   {"statuslantern.launch": "launch", "claude-tools.owner": "task"},
                   {"claude-tools.role": "factory", "claude-tools.owner": "task"}):
        switcher.core.live.return_value = dict(labels=labels)
        with TestCase().assertRaisesRegex(Failed, "parent no longer active"):
            switcher.require_parent(reviewer)
    switcher.core.launch.assert_not_called()
    switcher.core.live.return_value = dict(address="t2", labels={"claude-tools.owner": "task"})
    switcher.core.launch.return_value = dict(task="task", action="active", native_conflict=True)
    with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
        switcher.require_parent(reviewer)
    switcher.core.launch.return_value["native_conflict"] = False
    with patch.object(module, "session_of", return_value="verified"):
        switcher.require_parent(reviewer)


def interrupted_restore():
    switcher = Switcher.__new__(Switcher)
    switcher.core = Mock()
    switcher.log = Mock()
    switcher.load_tries = Mock(return_value={})
    switcher.save_tries = Mock()
    switcher.agents = Mock()
    switcher.core.agents.return_value = [row]
    switcher.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
    switcher.core.launch.side_effect = lambda a: dict(action="active", task="original", run="r", shell="old",
                                                     native_conflict=a is conflict)

    def after_launch(*args):
        switcher.core.agents.return_value = [conflict]
        switcher.admit_followup(row)

    switcher.start_recorded = Mock(side_effect=after_launch)
    with patch.object(module, "process_id", return_value="new"), patch.object(module, "shell_ready", return_value=True):
        with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
            switcher.restore(state, "server")
    switcher.core.report.assert_called_once_with(row, "question", notification="refused")
    switcher.save_tries.assert_not_called()
    switcher.agents.prompt_until_turn.assert_not_called()


parent_check()
interrupted_restore()
