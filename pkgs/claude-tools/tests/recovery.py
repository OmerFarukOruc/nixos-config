from pathlib import Path
from tempfile import TemporaryDirectory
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
except module.RecoveryHalt as exc:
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


def pending_move(after_start):
    switcher = Switcher.__new__(Switcher)
    switcher.log = Mock()
    switcher.core = Mock()
    switcher.agents = Mock()
    switcher.resume_message = Mock(return_value="continue")
    switcher.agents.prompt_when_ready.side_effect = AssertionError("sent an unverified move")
    switcher.agents.prompt_until_turn.side_effect = AssertionError("sent an unverified resume")
    switcher.settings = Mock()
    switcher.settings.home = Path("/unneeded")
    switcher.load_state = Mock(return_value=state)
    switcher.load = Mock(return_value={})
    switcher.restore = Mock(return_value=[])
    switcher.save = Mock()
    switcher.snapshot = Mock()
    agent = dict(name="child", address="t1", pid=1, turn=4, status={"state": "idle"},
                 labels={"claude-tools.owner": "child", "claude-tools.kind": "claude"})
    switcher.core.agents.return_value = [agent]
    switcher.core.launch.side_effect = lambda a: dict(action="active", shell="existing", native_conflict=a is conflict)

    switcher.core.live.return_value = switcher.core.checked.return_value = agent
    switcher.core.bind_agent.return_value = "session"
    switcher.agents.process.return_value = (3, [], {})
    switcher.agents.claude_process.return_value = (3, ["claude"], "/current")
    switcher.resume_args = Mock(return_value=[])

    def conflict_appears(*args):
        switcher.core.agents.return_value = [agent, conflict]
        return "other"

    switcher.verify_session = Mock(side_effect=conflict_appears)
    accounts = SimpleNamespace(usable={"other": "/other"}, local={})
    with (
        patch.object(module, "process_id", return_value="existing"),
        patch.object(module, "session_of", return_value="session"),
        patch.object(module, "recorded_limit", return_value=("limit", 1)),
        patch.object(module, "read_accounts", return_value=accounts),
        patch.object(module, "account_of", return_value="current"),
        patch.object(module, "hold_limit", return_value=None),
        patch.object(module, "last_model", return_value=None),
        patch.object(module, "next_account", return_value="other", side_effect=None if after_start else conflict_appears),
    ):
        with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
            switcher.scan()
    switcher.save.assert_not_called()
    switcher.snapshot.assert_not_called()
    switcher.agents.prompt_when_ready.assert_not_called()
    if after_start:
        switcher.verify_session.assert_called_once_with("t1", "session")
        switcher.agents.start_claude.assert_called_once()
        switcher.core.report.assert_called_with(agent, "question", notification="refused")
    else:
        switcher.agents.exit_claude.assert_not_called()
        switcher.core.report.assert_not_called()


pending_move(False)
pending_move(True)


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


def interrupted_restore(conflicting):
    switcher = Switcher.__new__(Switcher)
    switcher.core = Mock()
    switcher.log = Mock()
    switcher.agents = Mock()
    switcher.resume_message = Mock(return_value="continue")
    switcher.agents.prompt_when_ready.side_effect = AssertionError("sent an unverified move")
    switcher.agents.prompt_until_turn.side_effect = AssertionError("sent an unverified resume")
    switcher.core.agents.return_value = [row]
    switcher.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
    switcher.core.launch.side_effect = lambda a: dict(action="active", task="original", run="r", shell="old",
                                                     native_conflict=a is conflict)

    child.named, child.agent_identity, child.lifetime = True, "proc", "a" * 32
    agent = dict(row, name="child", turn=4)
    agent["labels"] = {"claude-tools.owner": child.owner, "claude-tools.role": "reviewer",
                       "claude-tools.process": child.agent_identity, "claude-tools.session": child.session,
                       "claude-tools.lifetime": child.lifetime, "claude-tools.parent": "parent",
                       "claude-tools.parent-id": child.parent_id}
    switcher.core.agents.return_value = [agent]
    switcher.core.checked.return_value = agent
    switcher.start_kind = Mock()

    def after_launch(*args):
        if conflicting:
            switcher.core.agents.return_value = [conflict]
        else:
            switcher.core.live.return_value = dict(labels={})

    switcher.verify_session = Mock(side_effect=after_launch)
    with (
        TemporaryDirectory() as folder,
        patch.object(module, "process_id", return_value="new"),
        patch.object(module, "shell_ready", return_value=True),
        patch.object(module, "session_of", side_effect=lambda a: None if a is agent else "parent-session"),
    ):
        switcher.state = Path(folder)
        (switcher.state / "lifetimes").mkdir()
        (switcher.state / "lifetimes" / child.lifetime).write_text("running")
        records = Core.__new__(Core)
        records.state = switcher.state
        module.write_json(records.launch_path("child"), dict(address="t1", created_ms=3, task="child",
                                                            action="active", shell="old", run="r"))
        switcher.core.report = Mock(wraps=records.report)
        if conflicting:
            with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
                switcher.restore(state, "server")
        else:
            assert switcher.restore(state, "server") == ["child"]
        saved = records.launch(agent)
        assert saved["action"] == "question" and saved["notification"] == "refused"
        assert switcher.load_tries()["child"].started
        switcher.core.agents.return_value = [agent]
        switcher.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
        assert switcher.restore(state, "server") == ["child"]
    switcher.start_kind.assert_called_once_with("t1", "child", child)
    switcher.verify_session.assert_called_once_with("t1", child.session)
    switcher.core.report.assert_called_with(agent, "question", notification="refused")
    switcher.agents.prompt_until_turn.assert_not_called()


parent_check()
interrupted_restore(True)
interrupted_restore(False)

probe = Switcher.__new__(Switcher)
probe.core = Mock()
probe.core.launch.return_value = dict(action="active", shell="old")
with patch.object(module, "process_id", return_value="new"), patch.object(module, "shell_ready", return_value=False):
    with TestCase().assertRaisesRegex(module.RecoveryHalt, "cannot verify"):
        probe.check_recovery_owner([row])
    probe.core.report.assert_not_called()
    unexpected = dict(row, status={"state": "working"})
    with TestCase().assertRaisesRegex(module.RecoveryHalt, "unexpected agent"):
        probe.check_recovery_owner([unexpected])
    probe.core.report.assert_called_once_with(unexpected, "active", native_conflict=True)

probe.core.launch.return_value = dict(native_conflict=True, action="active")
probe.settings = Mock()
probe.log = Mock()
with patch.object(module, "entries", return_value={}), patch.object(module, "current_holds", return_value=[]):
    with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
        probe.wait_for_account(dict(row, turn=1, name="child"), {}, None)
probe.core.agents.return_value = [row]
probe.core.report.side_effect = Failed("unconfirmed report")
with TestCase().assertRaisesRegex(module.RecoveryHalt, "unconfirmed report"):
    probe.admit_followup(row)
