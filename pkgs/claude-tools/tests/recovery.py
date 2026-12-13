from types import SimpleNamespace
from unittest.mock import Mock, patch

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
    for labels in ({}, {"statuslantern.launch": "run"}, {"claude-tools.owner": "different"}):
        scanner.core.live.return_value = dict(labels=labels)
        scanner.core.launch.reset_mock()
        scanner.restore(state, "server")
        scanner.core.launch.assert_called_once_with(row)
    scanner.start_recorded.assert_not_called()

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
try:
    Core.__new__(Core).launch_path(None)
except Failed:
    pass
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
