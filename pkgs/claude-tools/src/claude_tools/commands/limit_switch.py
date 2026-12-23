from __future__ import annotations

import argparse
import json
import re
import socket
import subprocess
import time
import uuid
from dataclasses import asdict, dataclass, field, fields, replace
from datetime import datetime
from pathlib import Path

from claude_tools.accounts import API_KEY_VAR, ROTATE_ID, account_of, manual_accounts, read_accounts
from claude_tools.agents import SKIP_PERMISSIONS, UNNAMED, Agents, PromptRefused, opencode_agent_of, opencode_config
from claude_tools.commands.rotate import (
    carried_args,
    claude_help,
    help_text,
    parse_help,
    parsed_flags,
    restarted_message,
    with_model,
)
from claude_tools.core import managed_start, process_id, session_of, shell_ready, status
from claude_tools.errors import Failed
from claude_tools.limits import last_model, recorded_limit
from claude_tools.selection import blocker, current_holds, entries, hold_limit, next_account, record_pick
from claude_tools.settings import Settings
from claude_tools.store import locked, read_json, write_json

COOLDOWN = 300
ENDED_KEEP = 30 * 86400
BOOT_ID = Path("/proc/sys/kernel/random/boot_id")
CODEX_OPTION_LINE = re.compile(r"^\s+((?:-\w, )?--[\w-]+)(?: ([<\[])[^>\]]*?(\.\.\.)?[>\]])?")
CODEX_SELECTORS = {"--last", "--all"}
OPENCODE_SELECTORS = ("--session", "-s", "--prompt")
OPENCODE_CONTINUE = ("--continue", "-c")


ALLOWS_BYPASS = "--allow-dangerously-skip-permissions"


@dataclass(frozen=True)
class Record:
    pane: str
    workspace: str | None
    cwd: str
    session: str
    args: list[str]
    kind: str = "claude"
    named: bool = True
    config_dir: str = ""
    rotate: bool = False
    api_key: bool = False
    model: str | None = None
    opencode_config: dict[str, str] = field(default_factory=dict)
    codex_home: str = ""
    ended_at: float | None = None
    owner: str = ""
    shell: str = ""
    created_ms: int = 0
    role: str = "manual"
    parent: str = ""
    last_state: str = "unknown"
    turn: int = 0
    parent_id: str = ""
    action: str = "manual"
    run_id: str = ""
    lifetime: str = ""
    agent_identity: str = ""

    @classmethod
    def parse(cls, name: str, data: dict) -> Record:
        known = {f.name for f in fields(cls)}
        try:
            return cls(**{k: v for k, v in data.items() if k in known})
        except TypeError as e:
            raise Failed(f"the record of {name} in agents.json is incomplete: {e}") from e

    def json(self) -> dict:
        return {k: v for k, v in asdict(self).items() if not (k == "ended_at" and v is None)}


@dataclass(frozen=True)
class State:
    server: str | None = None
    boot: str = ""
    agents: dict[str, Record] = field(default_factory=dict)
    ended: dict[str, Record] = field(default_factory=dict)

    @classmethod
    def parse(cls, data: dict) -> State:
        return cls(data.get("server"), data.get("boot", ""),
                   {n: Record.parse(n, r) for n, r in data.get("agents", {}).items()},
                   {n: Record.parse(n, r) for n, r in data.get("ended", {}).items()})

    def json(self) -> dict:
        return {"version": 1, "legacy_imported": True, "server": self.server, "boot": self.boot, "agents": {n: r.json() for n, r in self.agents.items()},
                "ended": {n: r.json() for n, r in self.ended.items()}}


@dataclass(frozen=True)
class Try:
    at: float
    started: bool


class RecoveryHalt(Failed):
    """The whole scan must stop without advancing another task."""


class PromptFailed(Failed):
    pass


def drop_flags(argv: list[str], valued: tuple[str, ...], bare: tuple[str, ...]) -> list[str]:
    out, skip = [], False
    for a in argv:
        if skip:
            skip = False
        elif a in valued:
            skip = True
        elif a not in bare and a.split("=", 1)[0] not in valued:
            out.append(a)
    return out


def resume_args(argv: list[str], session: str, opts: dict[str, str], model: str | None = None) -> list[str]:
    out = carried_args(argv, opts) if opts else drop_flags(argv, ("--resume", "-r"), ("--continue", "-c"))
    out = with_model(out, model, opts) if opts else out
    return [*out, "--resume", session]


def codex_args(argv: list[str], session: str, opts: dict[str, str]) -> list[str]:
    kept = [t for name, tokens in parsed_flags(argv, opts) if name not in CODEX_SELECTORS for t in tokens]
    return ["resume", session, *kept]


def opencode_args(argv: list[str], session: str) -> list[str]:
    return [*drop_flags(argv, OPENCODE_SELECTORS, OPENCODE_CONTINUE), "--session", session]


def recovery_options(kind: str, argv: list[str]) -> list[str]:
    switches = {
        "claude": {SKIP_PERMISSIONS, ALLOWS_BYPASS},
        "codex": {"--no-daemon", "--full-auto"},
        "opencode": {"--standalone"},
    }
    values = {
        "claude": {"--model", "--effort", "--permission-mode", "--settings", "--add-dir"},
        "codex": {"-m", "--model", "-s", "--sandbox", "-a", "--ask-for-approval", "--add-dir", "-c", "--config"},
        "opencode": {"--model", "-m", "--agent"},
    }
    kept = []
    it = iter(argv)
    for token in it:
        if token == "--":
            break
        if token in switches[kind]:
            kept.append(token)
            continue
        key, sep, value = token.partition("=")
        if key not in values[kind]:
            continue
        if not sep:
            value = next(it, "")
        if key in ("--settings", "--add-dir"):
            if not Path(value).is_absolute():
                continue
        elif key in ("-c", "--config"):
            if not re.fullmatch(r"model_reasoning_effort=[a-z]+|sandbox_workspace_write.network_access=(true|false)", value):
                continue
        elif not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9./:_-]*", value):
            continue
        kept.extend([key, value])
    return kept


def factory(labels: dict) -> bool:
    return bool(labels.get("statuslantern.launch")) or labels.get("claude-tools.role") == "factory"


def key_of(agent: dict) -> str | None:
    pane = agent.get("address")
    return agent.get("name") or (UNNAMED + pane.replace(":", "-").lower() if pane else None)


def boot_id() -> str:
    try:
        return BOOT_ID.read_text().strip()
    except OSError:
        return ""


def restart_reason(state: State) -> str:
    booted = state.boot and state.boot != boot_id()
    return f"{socket.gethostname()} rebooted" if booted else "Core restored the terminal"


def resume_message(r: Record, why: str, moved: bool) -> str:
    claude = r.kind == "claude"
    lost = "background shell tasks, Monitors, subagents and self-paced loops" if claude else \
        "background shell commands"
    where = "in a new workspace, because its pane was gone or held another agent" if moved else "in the same pane"
    how = "on the same account with the same flags and model" if claude else "with the same flags"
    loops = "A fixed-interval /loop comes back, so run CronList before you start one again. " if claude else ""
    return (f"{why}, so the background work of this session has ended: {lost}. This session was resumed {where} "
            f"{how}. {loops}Before you run a command again that was running when the session stopped, check what "
            "it already did, such as whether a `git worktree add` already made its folder. If your last turn had "
            "finished and you were waiting for Omer, stay idle. Otherwise continue where you stopped, and start "
            "again the background work you still need.")


def next_state(state: State, agents: dict[str, Record], server: str, failed: list[str], now: float) -> State:
    for n in failed:
        agents.setdefault(n, state.agents[n])
    ended = {n: r if r.ended_at else replace(r, ended_at=now) for n, r in state.ended.items()
             if n not in agents and (r.ended_at or now) > now - ENDED_KEEP}
    ended.update({n: replace(r, ended_at=now) for n, r in state.agents.items() if n not in agents})
    pending = bool(failed)
    return State(state.server if pending else server, state.boot if pending else boot_id(), agents, ended)


def recorded(state: State, name: str) -> Record:
    found = state.agents.get(name) or state.ended.get(name)
    if found is None:
        known = sorted({*state.agents, *state.ended})
        raise Failed(f"no record of {name}; recorded: {', '.join(known) or 'none'}")
    return found


def at(t: float | None) -> str:
    return datetime.fromtimestamp(t).astimezone().strftime("%a %H:%M") if t else "unknown"


class Switcher:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.agents = Agents(settings)
        self.core = self.agents.core
        self.state = self.core.state
        self.log = self.agents.log

    def load(self, name: str) -> dict:
        return read_json(self.state / name)

    def save(self, name: str, data: dict) -> None:
        if data != self.load(name):
            write_json(self.state / name, data)

    def load_state(self) -> State:
        path = self.state / "hc-agents.json"
        if path.exists():
            data = json.loads(path.read_text())
            if data.get("version") != 1 or data.get("legacy_imported") is not True:
                raise Failed("Unknown Core history format")
            return State.parse(data)
        legacy = self.state.parent / "agents.json"
        prior = State()
        if self.core.session == "default" and legacy.exists():
            prior = State.parse(json.loads(legacy.read_text()))
        ended = dict(prior.ended)
        for key, record in prior.agents.items():
            ended[key] = replace(record, ended_at=time.time(), owner="", shell="")
        state = State(ended=ended)
        self.save("hc-agents.json", state.json())
        return state

    def load_tries(self) -> dict[str, Try]:
        return {n: Try(**t) for n, t in self.load("restore-failed.json").items() if isinstance(t, dict)}

    def save_tries(self, tries: dict[str, Try]) -> None:
        self.save("restore-failed.json", {n: asdict(t) for n, t in tries.items()})

    def resume_message(self, name: str, default: str) -> str:
        msg_file = self.settings.config / "resume" / name
        return msg_file.read_text().strip() if msg_file.is_file() else default

    def resume_args(self, argv: list[str], session: str, model: str | None = None) -> list[str]:
        try:
            opts, _ = parse_help(claude_help(self.settings.cache / "rotate"))
        except OSError:
            opts = {}
        return resume_args(argv, session, opts, model)

    def codex_args(self, argv: list[str], session: str) -> list[str]:
        try:
            text = help_text(self.settings.cache / "rotate", ["codex", "resume", "--help"], "Options:")
        except OSError as e:
            raise Failed(f"could not read codex resume --help, so the recorded codex options cannot be parsed: {e}") \
                from e
        return codex_args(argv, session, parse_help(text, CODEX_OPTION_LINE)[0])

    def wait_for_account(self, row: dict, dirs: dict, model: str | None) -> None:
        launch = self.recovery_launch(row)
        readings, holds = entries(self.settings), current_holds(self.settings)
        manual = manual_accounts(self.settings.accounts_file)
        reasons = [blocker(readings.get(n) or {}, [h for h in holds if h.account == n], int(time.time()), model)
                   for n in dirs if n not in manual]
        confirmed = bool(reasons) and all(reason and reason[1] is not None for reason in reasons)
        action = "limited" if confirmed else "availability-unknown"
        if launch["action"] != action:
            self.core.report(row, action, episode=launch.get("episode") or uuid.uuid4().hex,
                             model=model, session=session_of(row), turn=row["turn"])
            self.log(f"{row['name']}: {action}, checking again on scan")

    def require_parent(self, row: dict) -> None:
        labels = row["labels"]
        if labels.get("claude-tools.role") != "reviewer":
            return
        parent = self.core.live(labels["claude-tools.parent"])
        if (factory(parent["labels"]) or not labels.get("claude-tools.parent-id")
                or parent["labels"].get("claude-tools.owner") != labels["claude-tools.parent-id"]):
            raise Failed("Review parent no longer active")
        launch = self.recovery_launch(parent)
        if (launch["task"] != labels.get("claude-tools.parent-id") or launch["action"] != "active"
                or parent["labels"].get("claude-tools.intent") == "stopped" or not session_of(parent)):
            raise Failed("Review parent no longer active")

    def claim_move(self, row: dict, pid: int, session: str) -> None:
        self.check_recovery_owner(self.core.agents())
        self.require_parent(row)
        live = self.core.checked(row["address"], pid)
        if (session_of(live) != session or live["turn"] != row["turn"] or status(live) != status(row)
                or live["labels"].get("claude-tools.intent") == "stopped"):
            raise Failed("Session changed during account selection")
        if row["labels"].get("claude-tools.owner"):
            launch = self.recovery_launch(live)
            if launch["action"] not in ("active", "limited", "availability-unknown"):
                raise Failed("Agent has another outstanding action")
            self.core.report(live, "move-pending", session=session, turn=row["turn"])

    def refuse_followup(self, row: dict) -> None:
        if row["labels"].get("claude-tools.owner"):
            try:
                self.core.report(row, "question", notification="refused")
            except Failed as exc:
                raise RecoveryHalt(str(exc)) from exc

    def admit_followup(self, row: dict) -> None:
        try:
            self.check_recovery_owner(self.core.agents())
            self.require_parent(row)
        except Failed:
            self.refuse_followup(row)
            raise

    def notify_move(self, row: dict, message: str) -> None:
        self.admit_followup(row)
        try:
            target = row.get("name") or row["address"]
            self.agents.prompt_when_ready(row["address"], self.resume_message(target, message))
        except PromptRefused:
            self.refuse_followup(row)
            raise

    def move_done(self, row: dict) -> None:
        if row["labels"].get("claude-tools.owner"):
            self.core.report(self.core.checked(row["address"]), "active", episode=None)

    @managed_start()
    def switch(self, name: str, to: str | None, after_limit: bool = False, model: str | None = None) -> bool:
        agent = self.core.live(name)
        if status(agent) not in ("idle", "done", "error"):
            raise Failed(f"{name} is not an idle Claude agent")
        if factory(agent["labels"]):
            raise Failed("Factory-owned agent")
        session = session_of(agent)
        if not session:
            raise Failed(f"No verified Claude session for {name}")
        pane = agent["address"]
        self.core.pin(agent)
        pid, argv, config_dir = self.agents.claude_process(pane)
        if self.core.bind_agent(agent, pid) != session:
            raise Failed("Claude identity changed")
        if API_KEY_VAR in self.agents.process("claude", pane)[2]:
            raise Failed("API-key sessions cannot rotate")
        found = read_accounts(self.settings.accounts_file)
        dirs = found.usable
        current = account_of(config_dir, found.local, self.settings.home)
        running = last_model(self.settings.home / ".claude/projects", session)
        if to is None:
            try:
                to = next_account(self.settings, None if after_limit else current, running or model, current)
            except (OSError, subprocess.SubprocessError, ValueError) as e:
                raise Failed(f"could not pick the next account: {e!r}") from e
            if to is None:
                if after_limit:
                    self.wait_for_account(agent, dirs, running or model)
                else:
                    self.log(f"{name}: no other verified account is available")
                return False
            if to == current:
                if status(agent) == "error":
                    self.log(f"{name}: waiting for the agent to clear its error before continuing")
                    return False
                self.claim_move(agent, pid, session)
                self.notify_move(agent, f"The usage limit of your Claude account {current} has reset. "
                                 "Continue where you stopped.")
                self.move_done(agent)
                self.log(f"{name}: the limit of {current} has reset; told it to continue, session {session}")
                return True
        elif to not in dirs:
            raise Failed(f"unknown account {to}")
        else:
            record_pick(self.settings, to, dirs)
        current_row = self.core.checked(pane, pid)
        if session_of(current_row) != session or status(current_row) != status(agent):
            raise Failed("Claude changed while choosing an account")
        args = self.resume_args(argv[1:], session, running)
        self.claim_move(agent, pid, session)
        self.agents.exit_claude(name, pid)
        self.agents.start_claude(pane, name, dirs[to], args)
        self.verify_session(pane, session)
        why = f"Your Claude account {current} hit its usage limit" if after_limit else \
            "`claude-tools limit-switch switch` was run for this session"
        self.notify_move(agent, restarted_message(
            f"{why}, so Claude Code was restarted and this session now runs on the {to} account."))
        self.move_done(agent)
        self.log(f"{name}: moved from {current} to {to}, session {session}")
        return True

    def start_kind(self, pane: str, name: str, r: Record) -> None:
        if r.kind == "codex":
            self.agents.start_codex(pane, name, r.codex_home, self.codex_args(r.args, r.session), r.session)
        elif r.kind == "opencode":
            self.agents.start_opencode(pane, name, opencode_agent_of(r.opencode_config),
                                       opencode_args(r.args, r.session), r.opencode_config)
        elif r.rotate:
            found = read_accounts(self.settings.accounts_file)
            account = account_of(r.config_dir, found.local, self.settings.home)
            self.agents.start_rotated(pane, name, account, self.resume_args(r.args, r.session, r.model))
        else:
            self.agents.start_claude(pane, name, r.config_dir, self.resume_args(r.args, r.session, r.model),
                                     r.api_key)

    def verify_session(self, pane: str, session: str) -> None:
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            current = session_of(self.core.checked(pane))
            if current == session:
                return
            if current:
                raise Failed("Another conversation started")
            time.sleep(0.25)
        raise Failed("Session hook did not confirm the original conversation")

    @managed_start()
    def start_recorded(self, name: str, r: Record, why: str, live: list[dict], manual: bool = False) -> str:
        if any(session_of(row) == r.session for row in live):
            raise Failed("Conversation already has a foreground process")
        row = next((x for x in live if x["address"] == r.pane and x["created_ms"] == r.created_ms
                    and (r.owner or manual) and x["labels"].get("claude-tools.owner", "") == r.owner
                    and (x.get("name") == name if r.named else x.get("name") is None)), None)
        if row is None:
            if not manual:
                raise Failed("Original managed terminal unavailable")
            if not r.named:
                raise Failed("Select a new name before recovering an absent unnamed terminal")
            row = self.core.create(name, Path(r.cwd), r.kind, role=r.role, parent=r.parent)
            self.agents.wait_shell(row["address"])
        else:
            self.core.pin(row)
        pane = row["address"]
        if not shell_ready(self.core.checked(pane)):
            raise Failed("Terminal has another foreground process")
        waiting = r.action in ("limited", "availability-unknown")
        if not manual:
            self.require_parent(row)
            labels = self.core.checked(pane)["labels"]
            if (process_id(row["pid"]) == r.shell or not r.agent_identity
                    or labels.get("claude-tools.process") != r.agent_identity
                    or labels.get("claude-tools.session") != r.session or factory(labels)
                    or not re.fullmatch("[0-9a-f]{32}", r.lifetime)
                    or labels.get("claude-tools.lifetime") != r.lifetime
                    or labels.get("claude-tools.intent") == "stopped"):
                raise Failed("Cannot confirm the interrupted conversation")
            try:
                if (self.state / "lifetimes" / r.lifetime).read_text() != "running":
                    raise Failed("Agent returned before loss, use manual resume")
            except OSError as e:
                raise Failed("No durable interruption evidence") from e
            if waiting:
                account = next_account(self.settings, None, r.model, None)
                if not account:
                    raise Failed("Waiting for verified account availability")
                r = replace(r, config_dir=read_accounts(self.settings.accounts_file).usable[account])
        if any(session_of(x) == r.session for x in self.core.agents()):
            raise Failed("Another terminal already has this conversation")
        if not manual:
            tries = self.load_tries()
            tries[r.owner] = Try(time.time(), True)
            self.save_tries(tries)
        self.start_kind(pane, name, r)
        self.verify_session(pane, r.session)
        if row.get("name") and row["labels"].get("claude-tools.owner"):
            self.core.report(row, "question" if r.action == "question" else "active", run=uuid.uuid4().hex,
                             session=r.session, shell=process_id(row["pid"]), notification="none")
        if not manual and (waiting or r.action == "retry" or (r.last_state == "working" and r.action == "active")):
            self.admit_followup(row)
            current = self.core.checked(pane)
            self.core.report(current, "active", notification="pending", turn=current["turn"])
            try:
                self.agents.prompt_until_turn(pane, self.resume_message(name, resume_message(r, why, pane != r.pane)))
            except PromptRefused:
                self.refuse_followup(row)
                raise
            self.core.report(row, "active", notification="acknowledged")
        return pane

    def recovery_launch(self, row: dict) -> dict:
        try:
            launch = self.core.launch(row)
        except Failed as exc:
            raise RecoveryHalt(str(exc)) from exc
        if launch.get("native_conflict"):
            raise RecoveryHalt(f"{row['address']}: recovery held pending review of conflicting resume ownership")
        return launch

    def check_recovery_owner(self, live: list[dict]) -> None:
        for row in live:
            labels = row["labels"]
            if not labels.get("claude-tools.owner") or factory(labels):
                continue
            launch = self.recovery_launch(row)
            if launch["action"] in ("stopped", "finished"):
                continue
            try:
                if not row["pid"] or process_id(row["pid"]) == launch["shell"] or shell_ready(row):
                    continue
                if session_of(row) or status(row) in ("working", "blocked", "idle", "done"):
                    self.core.report(row, launch["action"], native_conflict=True)
                    raise Failed(f"{row['address']}: unexpected agent after shell replacement, hold scanner and inspect")
                raise Failed(f"{row['address']}: cannot verify replacement shell, no recovery input sent")
            except Failed as exc:
                raise RecoveryHalt(str(exc)) from exc

    def restore(self, state: State, server: str, wait: bool = True) -> list[str]:
        failed, tries, live = [], self.load_tries(), self.core.agents()
        for name, r in state.agents.items():
            waiting = r.kind == "claude" and r.action in ("limited", "availability-unknown")
            if (not r.owner or r.api_key or r.kind == "opencode" or
                    not (waiting or r.action in ("retry", "question") or (r.action == "active" and r.last_state == "working"))):
                continue
            if r.role == "reviewer":
                parent = state.agents.get(r.parent)
                if (not parent or parent.owner != r.parent_id or parent.action != "active"
                        or parent.last_state != "working"):
                    continue
            row = next((x for x in live if x["address"] == r.pane and x["created_ms"] == r.created_ms), None)
            if not row or row["labels"].get("claude-tools.intent") == "stopped":
                continue
            if not row["pid"] or row["labels"].get("claude-tools.owner") != r.owner:
                failed.append(name)
                continue
            launch = self.recovery_launch(row)
            if launch.get("notification") == "pending":
                failed.append(name)
                continue
            if launch["action"] != r.action or launch["run"] != r.run_id:
                continue
            if process_id(row["pid"]) == r.shell:
                continue
            if r.parent_id:
                try:
                    parent_row = self.core.live(r.parent)
                except Failed:
                    failed.append(name)
                    continue
                labels = parent_row["labels"]
                if factory(labels) or labels.get("claude-tools.owner") != r.parent_id:
                    continue
                parent_launch = self.recovery_launch(parent_row)
                if parent_launch["action"] != "active" or parent_launch["task"] != r.parent_id:
                    continue
            if not shell_ready(row) or any(session_of(x) == r.session for x in live):
                failed.append(name)
                continue
            last = tries.get(r.owner)
            if last and (last.started or (wait and last.at > time.time() - COOLDOWN)):
                failed.append(name)
                continue
            fresh = self.core.agents()
            self.check_recovery_owner(fresh)
            try:
                pane = self.start_recorded(name, r, restart_reason(state), fresh)
                self.log(f"{name}: restored in {pane}")
                tries.pop(r.owner, None)
                self.save_tries(tries)
            except RecoveryHalt:
                raise
            except Failed as e:
                tries = self.load_tries()
                failed.append(name)
                self.log(f"{name}: recovery pending, inspect before retrying: {e}")
        self.save_tries(tries)
        return failed

    def resume(self, state: State, name: str) -> None:
        r = recorded(state, name)
        live = self.core.agents()
        matches = [x for x in live if session_of(x) == r.session]
        if len(matches) == 1:
            self.log(f"{name} is running already in pane {matches[0]['address']}")
            return
        pane = self.start_recorded(name, r, "Manual resume", live, manual=True)
        self.log(f"{name}: resumed in {pane} by hand")

    def recorded_agent(self, a: dict) -> Record | None:
        labels = a["labels"]
        sid = session_of(a)
        if not sid or not a.get("pid") or factory(labels):
            return None
        kind, _ = self.agents.agent_process(a["address"])
        _, argv, env = self.agents.process(kind, a["address"])
        if env.get("HC_TERMINAL_ID") != a["address"] or env.get("HC_TERMINAL_SOCKET") != str(self.core.socket):
            raise Failed("Process belongs to a different Core terminal")
        if labels.get("claude-tools.owner") and "OSC7577_TOKEN" in env:
            raise Failed("Managed process still has native recovery enabled")
        r = Record(kind=kind, named=a.get("name") is not None, pane=a["address"],
                   workspace=labels.get("herdr.space"), cwd=a["cwd"], session=sid, args=recovery_options(kind, argv[1:]),
                   lifetime=labels.get("claude-tools.lifetime", ""), agent_identity=labels.get("claude-tools.process", ""),
                   shell=process_id(a["pid"]), owner=labels.get("claude-tools.owner", ""),
                   created_ms=a["created_ms"], role=labels.get("claude-tools.role", "manual"),
                   parent=labels.get("claude-tools.parent", ""), last_state=status(a), turn=a["turn"])
        if r.owner and r.named:
            launch = self.core.launch(a)
            r = replace(r, parent_id=launch["parent"], action=launch["action"], run_id=launch["run"])
        if kind == "claude":
            return replace(r, config_dir=env.get("CLAUDE_CONFIG_DIR", ""), rotate=ROTATE_ID in env,
                           api_key=API_KEY_VAR in env,
                           model=last_model(self.settings.home / ".claude/projects", sid))
        if kind == "opencode":
            config = {k: v for k, v in opencode_config(env).items() if not k.endswith("_CONTENT")}
            if agent := opencode_agent_of(env):
                config["OPENCODE_CONFIG_CONTENT"] = json.dumps({"default_agent": agent})
            return replace(r, opencode_config=config)
        return replace(r, codex_home=env.get("CODEX_HOME", ""))

    def snapshot(self, server: str, state: State, failed: list[str]) -> None:
        agents: dict[str, Record] = {}
        live = self.core.agents()
        self.check_recovery_owner(live)
        for a in live:
            key = key_of(a)
            if not key:
                continue
            if (a.get("name") or "").startswith(UNNAMED):
                self.log(f"{key}: not recorded, because names that start with {UNNAMED} are kept for agents "
                         "without a name")
                continue
            old = state.agents.get(key)
            try:
                if factory(a["labels"]) or a["labels"].get("claude-tools.intent") == "stopped":
                    continue
                r = self.recorded_agent(a)
                if not r and old and a["created_ms"] == old.created_ms and (
                        not a["pid"] or old.shell != process_id(a["pid"]) or not shell_ready(a)):
                    agents[key] = old
            except Failed as e:
                if old and old.session == session_of(a):
                    agents[key] = old
                    self.log(f"{key}: kept its last record, because its process could not be read: {e}")
                continue
            if r and old and old.session == r.session and r.model is None:
                r = replace(r, model=old.model)
            if r:
                agents[key] = r
        self.save("hc-agents.json", next_state(state, agents, server, failed, time.time()).json())

    def move_limited(self, a: dict, hit: tuple[str, int], local: dict[str, str]) -> None:
        name, (text, said) = a["name"], hit
        _, _, env = self.agents.process("claude", a["address"])
        if API_KEY_VAR in env:
            self.log(f"{name}: runs on an API key, so its limit {text!r} holds no account and it stays")
            return
        current = account_of(env.get("CLAUDE_CONFIG_DIR", ""), local, self.settings.home)
        try:
            held = hold_limit(self.settings, current, text, said)
        except (OSError, subprocess.SubprocessError, ValueError) as e:
            raise Failed(f"could not hold {current}: {e!r}") from e
        what = f"held until {at(held.until)} after a {held.reason}" if held else "not held, its limit has reset"
        self.log(f"{name}: {current} recorded {text!r} at {at(said)}; {what}")
        self.switch(name, None, after_limit=True, model=held.model if held else None)

    def scan(self) -> int:
        server = self.core.ensure_server(self.log)
        state = self.load_state()
        lost = self.restore(state, server)
        switched = self.load("switched.json")
        local, failed = None, len(lost)
        live = self.core.agents()
        self.check_recovery_owner(live)
        for a in live:
            name = a.get("name")
            if (not name or not a["labels"].get("claude-tools.owner")
                    or a["labels"].get("claude-tools.kind") != "claude"
                    or factory(a["labels"])
                    or status(a) not in ("idle", "done", "error")):
                continue
            launch = self.recovery_launch(a)
            if launch.get("notification") == "pending" or launch["action"] == "move-pending":
                if (session_of(a) and launch.get("session") == session_of(a)
                        and a["turn"] == launch.get("turn", -2) + 1 and status(a) in ("idle", "done")):
                    self.core.report(a, "active", notification="acknowledged", episode=None)
                else:
                    self.log(f"{name}: delivery uncertain, inspect the session before continuing")
                    failed += 1
                continue
            if launch["action"] not in ("active", "limited", "availability-unknown"):
                continue
            if launch.get("episode") and (launch.get("session") != session_of(a) or launch.get("turn") != a["turn"]):
                self.core.report(a, "active", episode=None)
                continue
            if switched.get(name, 0) > time.time() - COOLDOWN:
                continue
            session = session_of(a)
            hit = recorded_limit(self.settings.home / ".claude/projects", session) if session else None
            if not hit:
                continue
            self.check_recovery_owner(self.core.agents())
            try:
                local = local or read_accounts(self.settings.accounts_file).local
                self.move_limited(a, hit, local)
            except RecoveryHalt:
                raise
            except Failed as e:
                failed += 1
                self.log(f"{name}: switch failed: {e}")
            switched[name] = time.time()
            self.save("switched.json", switched)
        self.snapshot(server, state, lost)
        return 1 if failed else 0

    def restore_or_resume(self, name: str | None) -> int:
        server = self.core.ensure_server(self.log)
        state = self.load_state()
        lost = self.restore(state, server, wait=False) if name is None else []
        try:
            if name is not None and name not in lost:
                self.resume(state, name)
        finally:
            self.snapshot(server, state, lost)
        return 1 if lost else 0

    def switch_now(self, name: str, to: str | None) -> int:
        ok = self.switch(name, to)
        if ok:
            switched = self.load("switched.json")
            switched[name] = time.time()
            self.save("switched.json", switched)
        return 0 if ok else 1


def run(settings: Settings, a: argparse.Namespace) -> int:
    s = Switcher(settings)
    with locked(s.state / "lock"):
        try:
            s.check_recovery_owner(s.core.agents())
            if a.cmd == "scan":
                return s.scan()
            if a.cmd == "restore":
                return s.restore_or_resume(None)
            if a.cmd == "resume":
                return s.restore_or_resume(a.name)
            return s.switch_now(a.name, a.to)
        except Failed as e:
            s.log(f"{a.cmd} failed: {e}")
            return 1


def add_parser(sub: argparse._SubParsersAction) -> None:
    ap = sub.add_parser("limit-switch", help="move Claude accounts and recover verified Core sessions")
    cmds = ap.add_subparsers(dest="cmd", required=True)
    cmds.add_parser("scan", help="restore, then switch each named idle Claude agent whose transcript ends in a usage limit error")
    cmds.add_parser("restore", help="only the restore step of scan")
    sw = cmds.add_parser("switch", help="switch one agent now")
    sw.add_argument("name")
    sw.add_argument("--to", metavar="ACCOUNT")
    cmds.add_parser("resume", help="start a recorded agent that is not running").add_argument("name")
    ap.set_defaults(run=run)
