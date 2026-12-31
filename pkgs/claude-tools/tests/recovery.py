from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import DEFAULT, Mock, patch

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
    with TestCase().assertRaisesRegex(Failed, "conversation changed"):
        core.bind_agent(shell, 12)
    with TestCase().assertRaisesRegex(Failed, "conversation changed"):
        core.bind_agent(shell, 12, initial=True)
    try:
        core.checked("t3", 12)
    except Failed as exc:
        assert "conversation changed" in str(exc)
    else:
        raise AssertionError("accepted a different conversation")


def persisted(switcher, directory, agent, shell):
    records = Core.__new__(Core)
    records.state = directory
    module.write_json(records.launch_path("child"), dict(address="t1", created_ms=3, task="child",
                                                        action="active", shell=shell, run="r"))

    def launch(item):
        if item.get("address") == agent["address"]:
            return records.launch(item)
        if item.get("address") == conflict["address"]:
            return dict(native_conflict=True)
        assert item["labels"]["claude-tools.owner"] == "original"
        return dict(action="active", task="original")

    switcher.core.launch.side_effect = launch
    switcher.core.report = Mock(wraps=records.report)
    return records


def fail_refusal(records):
    def record(item, action, **fields):
        if fields.get("notification") == "refused":
            raise Failed("cannot persist refusal")
        return records.report(item, action, **fields)
    return record


def pending_move(reason):
    switcher = Switcher.__new__(Switcher)
    switcher.log = Mock()
    switcher.core = Mock()
    switcher.agents = Mock()
    switcher.resume_message = Mock(return_value="continue")
    switcher.agents.prompt_when_ready.side_effect = AssertionError("sent an unverified move")
    if reason in ("refused", "unwritable"):
        switcher.agents.prompt_when_ready.side_effect = module.PromptRefused("not sent")
    switcher.settings = Mock()
    switcher.settings.home = Path("/unneeded")
    switcher.load_state = Mock(return_value=state)
    switcher.load = Mock(side_effect=lambda *_: {})
    switcher.restore = Mock(return_value=[])
    switcher.save = Mock()
    switcher.snapshot = Mock()
    agent = dict(name="child", address="t1", created_ms=3, pid=1, turn=4, status={"state": "idle"},
                 labels={"claude-tools.owner": "child", "claude-tools.kind": "claude"})
    switcher.core.agents.return_value = [agent]
    coordinator = dict(labels={"claude-tools.owner": "original"})
    if reason == "parent":
        agent["labels"].update({"claude-tools.role": "reviewer", "claude-tools.parent": "coord",
                                "claude-tools.parent-id": "original"})
    switcher.core.live.side_effect = lambda name: coordinator if name == "coord" else agent
    switcher.core.checked.return_value = agent
    switcher.core.bind_agent.return_value = "session"
    switcher.agents.process.return_value = (3, [], {})
    switcher.agents.claude_process.return_value = (3, ["claude"], "/current")
    switcher.resume_args = Mock(return_value=[])

    def conflict_appears(*args):
        if reason == "parent":
            coordinator["labels"].clear()
        elif reason not in ("refused", "unwritable"):
            switcher.core.agents.return_value = [agent, conflict]
        return "other"

    switcher.verify_session = Mock(side_effect=conflict_appears)
    accounts = SimpleNamespace(usable={"other": "/other"}, local={})
    with (
        TemporaryDirectory() as folder,
        patch.object(module, "process_id", return_value="existing"),
        patch.object(module, "session_of", return_value="session"),
        patch.object(module, "recorded_limit", return_value=("limit", 1)),
        patch.object(module, "read_accounts", return_value=accounts),
        patch.object(module, "account_of", return_value="current"),
        patch.object(module, "hold_limit", return_value=None),
        patch.object(module, "last_model", return_value=None),
        patch.object(module, "next_account", return_value="other", side_effect=conflict_appears if reason == "early" else None),
    ):
        records = persisted(switcher, Path(folder), agent, "existing")
        if reason == "unwritable":
            switcher.core.report.side_effect = fail_refusal(records)
            with TestCase().assertRaisesRegex(module.RecoveryHalt, "cannot persist refusal"):
                switcher.scan()
            switcher.agents.prompt_when_ready.assert_called_once()
            switcher.save.assert_not_called()
            switcher.snapshot.assert_not_called()
        elif reason in ("early", "late"):
            with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
                switcher.scan()
            switcher.save.assert_not_called()
            switcher.snapshot.assert_not_called()
        else:
            assert switcher.scan() == 1
            switcher.snapshot.assert_called_once()
        if reason == "early":
            switcher.agents.exit_claude.assert_not_called()
            switcher.core.report.assert_not_called()
            switcher.agents.prompt_when_ready.assert_not_called()
            return
        saved = records.launch(agent)
        if reason == "unwritable":
            assert saved["action"] == "move-pending" and saved["session"] == "session" and saved["turn"] == 4
        else:
            assert saved["action"] == "question" and saved["notification"] == "refused"
        switcher.core.agents.return_value = [agent]
        coordinator["labels"]["claude-tools.owner"] = "original"
        assert switcher.scan() == (1 if reason == "unwritable" else 0)
        assert records.launch(agent) == saved
        switcher.verify_session.assert_called_once_with("t1", "session")
        switcher.agents.start_claude.assert_called_once()
        if reason in ("refused", "unwritable"):
            switcher.agents.prompt_when_ready.assert_called_once()
        else:
            switcher.agents.prompt_when_ready.assert_not_called()


for trigger in ("early", "late", "parent", "refused", "unwritable"):
    pending_move(trigger)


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


def interrupted_restore(reason):
    scenario = deepcopy(state)
    child = scenario.agents["child"]
    switcher = Switcher.__new__(Switcher)
    switcher.core = Mock()
    switcher.log = Mock()
    switcher.agents = Mock()
    switcher.resume_message = Mock(return_value="continue")
    switcher.agents.prompt_until_turn.side_effect = AssertionError("sent an unverified resume")
    switcher.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
    if reason in ("refused", "unwritable"):
        switcher.agents.prompt_until_turn.side_effect = module.PromptRefused("not sent")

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
        ready.return_value = False
        session.side_effect = lambda a: child.session if a is agent else "parent-session"
        if reason == "conflict":
            switcher.core.agents.return_value = [agent, conflict]
        elif reason == "parent":
            switcher.core.live.return_value = dict(labels={})

    switcher.verify_session = Mock(side_effect=after_launch)
    with (
        TemporaryDirectory() as folder,
        patch.object(module, "process_id", return_value="new"),
        patch.object(module, "shell_ready", return_value=True) as ready,
        patch.object(module, "session_of", side_effect=lambda a: None if a is agent else "parent-session") as session,
    ):
        switcher.state = Path(folder)
        (switcher.state / "lifetimes").mkdir()
        (switcher.state / "lifetimes" / child.lifetime).write_text("running")
        records = persisted(switcher, switcher.state, agent, "old")
        if reason == "unwritable":
            switcher.core.report.side_effect = fail_refusal(records)
            with TestCase().assertRaisesRegex(module.RecoveryHalt, "cannot persist refusal"):
                switcher.restore(scenario, "server")
            switcher.agents.prompt_until_turn.assert_called_once()
        elif reason == "conflict":
            with TestCase().assertRaisesRegex(module.RecoveryHalt, "conflict"):
                switcher.restore(scenario, "server")
        else:
            assert switcher.restore(scenario, "server") == ["child"]
        saved = records.launch(agent)
        if reason == "unwritable":
            assert saved["action"] == "active" and saved["notification"] == "pending" and saved["turn"] == 4
        else:
            assert saved["action"] == "question" and saved["notification"] == "refused"
        assert saved["shell"] == "new" and saved["run"] != "r"
        assert switcher.load_tries()["child"].started
        switcher.core.agents.return_value = [agent]
        switcher.core.live.return_value = dict(labels={"claude-tools.owner": "original"})
        switcher.check_recovery_owner([agent])
        assert switcher.restore(scenario, "server") == (["child"] if reason == "unwritable" else [])
        assert records.launch(agent) == saved
    switcher.start_kind.assert_called_once_with("t1", "child", child)
    switcher.verify_session.assert_called_once_with("t1", child.session)
    if reason in ("refused", "unwritable"):
        switcher.agents.prompt_until_turn.assert_called_once()
    else:
        switcher.agents.prompt_until_turn.assert_not_called()


parent_check()
for trigger in ("conflict", "parent", "refused", "unwritable"):
    interrupted_restore(trigger)


def claim_changed():
    owner = Switcher.__new__(Switcher)
    owner.core = Mock()
    agent = dict(row, turn=2)
    owner.core.agents.return_value = [agent]
    owner.core.checked.return_value = agent
    for changed in (dict(action="active", native_conflict=True), Failed("missing")):
        owner.core.launch.side_effect = [dict(action="active", shell="current"), changed]
        with patch.object(module, "process_id", return_value="current"), patch.object(module, "session_of", return_value="s"):
            with TestCase().assertRaises(module.RecoveryHalt):
                owner.claim_move(agent, 1, "s")
        owner.core.report.assert_not_called()


claim_changed()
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


def assert_label_lock(state):
    import fcntl

    with (state / "trial.t1.labels.lock").open() as lock, TestCase().assertRaises(BlockingIOError):
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)


def codex_start(state):
    import fcntl
    import json
    import os
    import subprocess
    import sys

    from claude_tools.agents import Agents
    from claude_tools.core import codex_launch, codex_thread, process_id, session_of, validated_launch

    agents = Agents.__new__(Agents)
    agents.core = Mock(socket=state / "trial.sock")
    sid = str(module.uuid.uuid4())
    pid = os.getpid()
    args = ["resume", sid, "-s", "read-only"]
    agents.process = Mock(return_value=(pid, ["codex", "--no-daemon", *args], {}))
    labels = {"claude-tools.kind": "codex"}
    row = dict(foreground=dict(pid=pid), labels=labels, status=dict(state="idle"))
    agents.core.checked.return_value = row
    with TestCase().assertRaisesRegex(Failed, "verify process"):
        codex_thread(-1)
    program = """
import os, sys
from claude_tools.core import register_codex
import fcntl
fd = register_codex()
assert fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDONLY
os.execv(sys.executable, [sys.executable, "-c", "import sys; print('ready', flush=True); sys.stdin.readline()"])
"""
    with patch.dict(os.environ, XDG_RUNTIME_DIR=str(state), HC_TERMINAL_ID="t1", HC_TERMINAL_SOCKET="/socket",
                    CODEX_HOME=str(state), OSC7577_TOKEN="test-only", UNRELATED="private"):
        with subprocess.Popen([sys.executable, "-c", program], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
            try:
                assert child.stdout.readline() == b"ready\n"
                target = child.pid
                expected = {"HC_TERMINAL_ID": "t1", "HC_TERMINAL_SOCKET": "/socket",
                            "CODEX_HOME": str(state), "OSC7577_TOKEN": "present"}
                assert codex_launch(target) == expected
                receipt = state / "claude-tools/codex" / f"{process_id(target)}.json"
                assert receipt.stat().st_mode & 0o777 == 0o400
                original = receipt.read_bytes()
                receipt.chmod(0o600)
                for bad in [[], {}, dict(expected, OSC7577_TOKEN=None), dict(expected, unrelated="x"),
                            *(dict(expected, CODEX_HOME=v) for v in ("", "relative", None, [], "/home/\0"))]:
                    with TestCase().assertRaisesRegex(Failed, "Invalid Codex launch"):
                        validated_launch(bad)
                for invalid in ("", "relative", None, [], "/another/home"):
                    receipt.write_text(json.dumps(dict(expected, CODEX_HOME=invalid)))
                    with TestCase().assertRaisesRegex(Failed, "Unverified Codex launch"):
                        codex_launch(target)
                receipt.write_bytes(original)
                assert codex_launch(target) == expected
                receipt.unlink()
                receipt.write_bytes(original)
                with TestCase().assertRaisesRegex(Failed, "Unverified Codex launch"):
                    codex_launch(target)
            finally:
                child.stdin.close()
    identity = process_id(pid)
    confirmed = dict(foreground=dict(pid=os.getpgid(pid)), labels={
        "claude-tools.process": identity, "claude-tools.kind": "codex",
        "claude-tools.session": sid, "claude-tools.session-hook": identity})
    with patch("claude_tools.core.codex_thread", side_effect=[sid, "other", None]):
        assert session_of(confirmed) == sid
        assert session_of(confirmed) is None
        assert session_of(confirmed) is None
    with TemporaryDirectory() as folder:
        locks = Path(folder) / "thread-writer-locks"
        locks.mkdir()
        with (locks / f"{sid}.lock").open("w") as first, (locks / f"{module.uuid.uuid4()}.lock").open("w") as other:
            assert codex_thread(pid, Path(folder)) is None
            fcntl.flock(first, fcntl.LOCK_SH)
            assert codex_thread(pid, Path(folder)) is None
            fcntl.flock(first, fcntl.LOCK_EX)
            assert codex_thread(pid, Path(folder)) == sid
            inode = os.fstat(first.fileno()).st_ino
            with patch("claude_tools.core.flock_writers", side_effect=[{inode: [str(pid)]}, {}]):
                with TestCase().assertRaisesRegex(Failed, "writer changed"):
                    codex_thread(pid, Path(folder))

            # A hardened writer exposes its lock but denies reads of fdinfo and environ.
            protected = str(module.uuid.uuid4())
            program = """
import ctypes, fcntl, sys
with open(sys.argv[1], "w") as out:
    fcntl.flock(out, fcntl.LOCK_EX)
    assert ctypes.CDLL(None).prctl(4, 0, 0, 0, 0) == 0
    print("ready", flush=True)
    sys.stdin.readline()
"""
            with subprocess.Popen([sys.executable, "-c", program, locks / f"{protected}.lock"],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
                try:
                    assert child.stdout.readline() == b"ready\n"
                    assert codex_thread(child.pid, Path(folder)) == protected
                finally:
                    child.stdin.close()
            alias = Path(folder) / "alias"
            alias.mkdir()
            (alias / "thread-writer-locks").symlink_to(locks)
            assert codex_thread(pid, alias) == sid
            assert codex_thread(pid, locks) is None
            fcntl.flock(other, fcntl.LOCK_EX)
            with TestCase().assertRaisesRegex(Failed, "multiple"):
                codex_thread(pid, Path(folder))
            fcntl.flock(other, fcntl.LOCK_UN)
            first_path = Path(first.name)
            first_path.unlink()
            first_path.touch()
            assert codex_thread(pid, Path(folder)) is None

    with patch("claude_tools.agents.codex_thread", return_value=sid) as thread:
        with TestCase().assertRaisesRegex(Failed, "another conversation"):
            agents.codex_ready("t1", args, "other")
        with TestCase().assertRaisesRegex(Failed, "arguments"):
            agents.codex_ready("t1", args[:-2], sid)
        labels["claude-tools.kind"] = "claude"
        with TestCase().assertRaisesRegex(Failed, "changed"):
            agents.codex_ready("t1", args, sid)
        labels["claude-tools.kind"] = "codex"
        row["foreground"]["pid"] = pid + 1
        with TestCase().assertRaisesRegex(Failed, "changed"):
            agents.codex_ready("t1", args, sid)
        row["foreground"]["pid"] = pid
        row["status"]["state"] = "working"
        assert not agents.codex_ready("t1", args, sid)
        row["status"]["state"] = "idle"
        thread.return_value = None
        assert not agents.codex_ready("t1", args, sid)
        agents.core.execute.assert_not_called()
        thread.return_value = sid
        with TestCase().assertRaisesRegex(Failed, "another conversation"):
            agents.codex_ready("t1", args, None)


def codex_binding(state):
    from claude_tools.agents import Agents, label_lock, publish_session
    from claude_tools.core import session_of
    from claude_tools.errors import CoreError
    from claude_tools.store import locked

    pid = 145
    tag = "boot:145:9"
    labels = {"claude-tools.kind": "codex"}
    row = dict(address="t1", created_ms=1, pid=100, state="live", foreground=dict(pid=pid),
               labels=labels, status=dict(state="idle"))
    core = Core.__new__(Core)
    core.socket = state / "trial.sock"
    core.targets = {}
    core.pinned = {}
    core.server_id = Mock(return_value="server")
    core.live = Mock(return_value=row)
    core.records = Mock(return_value=[row])
    agents = Agents.__new__(Agents)
    agents.core = core
    args = ["--no-daemon", "-s", "read-only"]
    agents.process = Mock(return_value=(pid, ["codex", *args], {}))

    def check_lookup(kind, pane):
        assert_label_lock(state)
        return DEFAULT

    agents.process.side_effect = check_lookup
    with TestCase().assertRaises(CoreError):
        label_lock(core, "../t1")
    assert label_lock(core, "t1") != label_lock(core, "t2")

    def apply(op, address, *flags):
        assert_label_lock(state)
        assert (op, address) == ("label", "t1")
        labels.update(arg.split("=", 1) for arg in flags[:-1])
        row["status"]["state"] = "working"

    def report(sid):
        with locked(state / "trial.t1.labels.lock"):
            return publish_session(core, "t1", "codex", pid, tag, sid)

    core.execute = Mock(side_effect=apply)
    with (
        patch("claude_tools.agents.process_id", return_value=tag),
        patch("claude_tools.core.process_id", side_effect=lambda p: tag if p == pid else "boot:100:8"),
        patch("claude_tools.core.os.getpgid", return_value=pid),
        patch("pathlib.Path.read_text", return_value="145 (codex) S 100 145 72 1 145"),
        patch("claude_tools.agents.codex_thread", return_value="first") as writer,
        patch("claude_tools.core.codex_thread", side_effect=lambda p: writer(p)),
    ):
        core.pin(row)
        for state_code, foreground, expected in (("Z", pid, False), ("S", 300, None)):
            sample = f"145 (codex) {state_code} 100 145 72 1 {foreground}"
            with patch("pathlib.Path.read_text", return_value=sample):
                assert report("second") is expected
            with patch("pathlib.Path.read_text", side_effect=["145 (codex) S 100 145 72 1 145", sample]):
                assert report("first") is expected
        with patch("claude_tools.agents.process_id", return_value="boot:145:10"):
            assert report("first") is False
        core.execute.assert_not_called()
        assert report("second") is None
        labels["claude-tools.process"] = tag
        assert report("second") is None
        assert labels["claude-tools.process"] == "unverified"
        with TestCase().assertRaisesRegex(Failed, "changed"):
            agents.codex_ready("t1", args, None)
        assert not core.targets and session_of(row) is None
        assert report("first")
        writer.return_value = "second"
        row["status"]["state"] = "idle"
        core.execute.reset_mock()
        with TestCase().assertRaisesRegex(Failed, "changed"):
            agents.codex_ready("t1", args, None)
        core.execute.assert_not_called()
        assert not core.targets and labels["claude-tools.session"] == "first"
        labels.update({"claude-tools.process": "boot:145:8", "claude-tools.session-hook": "boot:145:8"})
        args.extend(["resume", "second"])
        agents.process.return_value = (pid, ["codex", *args], {})
        assert not agents.codex_ready("t1", args, "second")
        assert core.targets == {"t1": (tag, "second", "codex")}
        row["status"]["state"] = "idle"
        assert agents.codex_ready("t1", args, "second")
        core.execute.assert_called_once_with("label", "t1", f"claude-tools.process={tag}",
                                             "claude-tools.session=second", "--json")
        assert labels["claude-tools.session-hook"] == "boot:145:8"
        assert report("first") is None
        assert session_of(row) is None
        assert report("second")
        writer.return_value = "third"
        args[:] = ["--no-daemon", "-s", "read-only"]
        agents.process.return_value = (pid, ["codex", *args], {})
        with TestCase().assertRaisesRegex(CoreError, "conversation changed"):
            agents.codex_ready("t1", args, None)

        core.targets.clear()
        labels.update({"claude-tools.process": "unverified", "claude-tools.session-hook": "unverified:boot:145:8"})
        core.execute.reset_mock()
        row["status"]["state"] = "idle"
        with patch("claude_tools.agents.process_id", side_effect=[tag, CoreError("gone")]):
            writer.side_effect = CoreError("gone")
            assert report("second") is False
        core.execute.assert_not_called()
        writer.side_effect = None

        def settle(op, address, *flags):
            apply(op, address, *flags)
            row["status"]["state"] = "idle"

        core.execute.side_effect = settle
        assert agents.codex_ready("t1", args, None)
        assert core.targets == {"t1": (tag, "third", "codex")}
        core.targets.clear()
        labels.clear()
        labels["claude-tools.kind"] = "codex"
        with patch("claude_tools.core.codex_thread", return_value="other"):
            with TestCase().assertRaisesRegex(Failed, "launch confirmation"):
                agents.codex_ready("t1", args, None)
        assert not core.targets


with TemporaryDirectory() as folder:
    codex_start(Path(folder))
    codex_binding(Path(folder))

def core_endpoint(state):
    from claude_tools.settings import Settings

    own = str(state / "herdr-core/trial.sock")
    base = {"XDG_RUNTIME_DIR": str(state), "HC_SESSION": "trial", "HC_TERMINAL_SOCKET": own}
    with patch.dict("os.environ", XDG_CONFIG_HOME=str(state)):
        # A Core that a client with HC_SOCKET started passes the variable on to its terminals.
        for env in (base, base | {"HC_SOCKET": ""}, base | {"HC_SOCKET": own}):
            with patch.dict("os.environ", env):
                core = Core(Settings.from_env(env))
            assert str(core.socket) == own
            assert "HC_SOCKET" not in core.env
        for other in ({"HC_SOCKET": str(state / "other.sock")}, {"HC_TERMINAL_SOCKET": str(state / "other.sock")}):
            env = base | other
            with patch.dict("os.environ", env), TestCase().assertRaisesRegex(Failed, "Ambiguous Core endpoint"):
                Core(Settings.from_env(env))


with TemporaryDirectory() as folder:
    core_endpoint(Path(folder))

def codex_hook_conflict(state):
    from claude_tools.agents import report_session

    pid = 145
    tag = "boot:145:9"
    core = Mock(socket=state / "trial.sock")
    labels = {"claude-tools.process": tag, "claude-tools.session": "first", "claude-tools.kind": "codex"}
    row = dict(address="t1", labels=labels, foreground=dict(pid=pid))
    settings = SimpleNamespace(terminal="t1")
    with (
        patch("claude_tools.agents.Core", return_value=core),
        patch("claude_tools.agents.os.getenv", return_value=str(core.socket)),
        patch("claude_tools.agents.os.getppid", return_value=pid),
        patch("claude_tools.agents.os.getuid", return_value=123),
        patch("pathlib.Path.stat", return_value=SimpleNamespace(st_uid=123, st_mode=0o40700)),
        patch("pathlib.Path.read_text", autospec=True, side_effect=lambda path: (
            "codex" if path.name == "comm" else "145 (codex) S 100 145 72 1 145")),
        patch("pathlib.Path.read_bytes", return_value=b"codex\x00--no-daemon"),
        patch("claude_tools.agents.process_id", return_value=tag),
        patch("claude_tools.agents.codex_thread", return_value="first") as thread,
    ):
        from claude_tools.errors import CoreError

        def apply(op, address, *args):
            assert_label_lock(state)
            assert (op, address) == ("label", "t1")
            labels.update(arg.split("=", 1) for arg in args[:-1])

        def records():
            assert_label_lock(state)
            return [row]

        core.records.side_effect = records
        core.execute.side_effect = apply
        core.live.return_value = row
        def check_unlocked(delay):
            import fcntl

            with (state / "trial.t1.labels.lock").open() as lock:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

        with patch("claude_tools.agents.time.monotonic", side_effect=[0, 1, 5]), patch(
                "claude_tools.agents.time.sleep", side_effect=check_unlocked) as polling:
            assert not report_session(settings, "codex", {"session_id": "second"})
        polling.assert_called_once_with(0.2)
        core.execute.assert_called_once_with(
            "label", "t1", "claude-tools.process=unverified", f"claude-tools.session-hook=unverified:{tag}", "--json")
        assert labels["claude-tools.process"] != tag
        core.execute.reset_mock()
        thread.side_effect = ["second", CoreError("multiple"), None, "second"]
        with (
            patch("claude_tools.agents.session_of", return_value="second"),
            patch("claude_tools.agents.reporting_group", side_effect=[pid, 0, pid, pid, pid, pid, pid, pid]),
            patch("claude_tools.agents.time.sleep", side_effect=check_unlocked) as polling,
        ):
            assert report_session(settings, "codex", {"session_id": "second"})
        assert polling.call_count == 3
        core.execute.assert_called_once_with("label", "t1", f"claude-tools.process={tag}", "claude-tools.session=second",
                                            "claude-tools.kind=codex", f"claude-tools.session-hook={tag}", "--json")
        core.execute.reset_mock()
        thread.side_effect = ["second"]
        assert not report_session(settings, "codex", {"session_id": "first"})
        core.execute.assert_not_called()
        assert labels["claude-tools.session"] == "second" and labels["claude-tools.process"] == tag


        for evidence in (None, CoreError("multiple"), "third"):
            labels.update({"claude-tools.process": tag, "claude-tools.session-hook": tag})
            thread.side_effect = [evidence]
            core.execute.reset_mock()
            with patch("claude_tools.agents.time.monotonic", side_effect=[0, 1, 5]), patch("claude_tools.agents.time.sleep"):
                assert not report_session(settings, "codex", {"session_id": "first"})
            assert labels["claude-tools.process"] == "unverified"
            assert labels["claude-tools.session-hook"] == f"unverified:{tag}"
            assert labels["claude-tools.session"] == "second"
            assert core.execute.call_count == 1


with TemporaryDirectory() as folder:
    codex_hook_conflict(Path(folder))


def manual_shell_startup():
    owner = Switcher.__new__(Switcher)
    owner.core = Mock()
    owner.agents = module.Agents.__new__(module.Agents)
    owner.agents.core = owner.core
    owner.start_kind = Mock()
    owner.verify_session = Mock()
    record = module.Record("t1", None, "/tmp", "saved", [], owner="mine", created_ms=1)
    fresh = dict(address="t2", name="task", pid=7, labels={"claude-tools.owner": "new"})
    owner.core.create.return_value = fresh
    owner.core.agents.return_value = []
    owner.core.checked.side_effect = [dict(fresh, ready=False), dict(fresh, ready=True), dict(fresh, ready=True)]
    with patch("claude_tools.agents.time.sleep"), patch("claude_tools.agents.shell_ready", lambda r: r["ready"]), \
            patch.object(module, "shell_ready", lambda r: r["ready"]), patch.object(module, "process_id", return_value="new"):
        assert owner.start_recorded("task", record, "manual", [], manual=True) == "t2"
        owner.start_kind.assert_called_once_with("t2", "task", record)
        owner.start_kind.reset_mock()
        busy = dict(address="t1", name="task", created_ms=1, labels={"claude-tools.owner": "mine"}, ready=False)
        owner.core.checked.side_effect = [busy]
        with TestCase().assertRaisesRegex(Failed, "another foreground"):
            owner.start_recorded("task", record, "manual", [busy], manual=True)
        owner.start_kind.assert_not_called()


manual_shell_startup()
