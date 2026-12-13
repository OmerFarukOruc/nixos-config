from __future__ import annotations

import json
import os
import shlex
import signal
import subprocess
import tempfile
import time
import uuid
from collections.abc import Callable, Iterator
from pathlib import Path

from claude_tools.accounts import API_KEY_VAR, normalize
from claude_tools.composer import opencode_footer_agent
from claude_tools.core import (
    ADDRESS,
    SETTLED,
    Core,
    codex_launch,
    codex_thread,
    managed_start,
    process_id,
    session_of,
    shell_ready,
    status,
)
from claude_tools.errors import CoreError, Failed, NoProcess
from claude_tools.settings import Settings
from claude_tools.store import append_event, locked

CLAUDE = ("claude", ".claude-wrapped")
CODEX = ("codex", ".codex-wrapped")
OPENCODE = ("opencode", ".opencode2-wrap")
KINDS = {"claude": CLAUDE, "codex": CODEX, "opencode": OPENCODE}
OPENCODE_AGENT_FIELDS = ("mode", "model", "permissions", "system")
OPENCODE_LIST_READS = 3
OPENCODE_FOOTER_WAIT_S = 30
OPENCODE_NEWS = "What's new in"
OPENCODE_CONFIG_VARS = (
    "OPENCODE_CONFIG", "OPENCODE_CONFIG_DIR", "OPENCODE_CONFIG_CONTENT", "OPENCODE_CONFIG_PROJECT_DISABLE",
    "OPENCODE_CLI_CONFIG_CONTENT",
)
SKIP_PERMISSIONS = "--dangerously-skip-permissions"
UNNAMED = "pane-"
READY_WAIT_S = 180
FREED_WAIT_S = 30
TRUST_SCREENS = {
    "claude": (("Yes, I trust this folder",), ("down", "enter")),
    "codex": (("Trust this folder?", "› 1. Trust and continue"), ("enter",)),
}
EXIT_DIALOG = "❯ 1. Exit and stop tasks"


def environ(p: Path) -> dict[str, str]:
    return dict(x.split("=", 1) for x in (p / "environ").read_bytes().decode().split("\0") if "=" in x)


def processes(comms: tuple[str, ...]) -> Iterator[tuple[Path, dict[str, str]]]:
    for p in Path("/proc").iterdir():
        try:
            if not p.name.isdigit() or (p / "comm").read_text().strip() not in comms:
                continue
            env = environ(p)
        except OSError:
            continue
        yield p, env


def sessions(home: Path) -> dict[str, int]:
    count: dict[str, int] = {}
    for p, env in processes(CLAUDE):
        try:
            if not os.readlink(p / "fd/0").startswith("/dev/pts/"):
                continue
        except OSError:
            continue
        if API_KEY_VAR in env:
            continue
        d = normalize(env.get("CLAUDE_CONFIG_DIR", ""), home)
        count[d] = count.get(d, 0) + 1
    return count


def gone(pid: int, seconds: float) -> bool:
    deadline = time.time() + seconds
    while time.time() < deadline:
        if not Path(f"/proc/{pid}").exists():
            return True
        time.sleep(0.5)
    return False


def opencode_config(env: dict[str, str]) -> dict[str, str]:
    return {k: env[k] for k in OPENCODE_CONFIG_VARS if k in env}


def opencode_agent_of(config: dict[str, str]) -> str | None:
    try:
        agent = json.loads(config.get("OPENCODE_CONFIG_CONTENT") or "{}").get("default_agent")
    except (ValueError, AttributeError):
        return None
    return agent if isinstance(agent, str) else None


def opencode_env(agent: str | None, config: dict[str, str] | None = None) -> dict[str, str]:
    env = opencode_config(dict(os.environ) if config is None else config)
    inline = env.get("OPENCODE_CLI_CONFIG_CONTENT") or "{}"
    try:
        cli = json.loads(inline)
    except ValueError:
        cli = None
    if isinstance(cli, dict) and isinstance(prompt := cli.setdefault("prompt", {}), dict) and "paste" not in prompt:
        prompt["paste"] = "full"
        env["OPENCODE_CLI_CONFIG_CONTENT"] = json.dumps(cli)
    if agent:
        env["OPENCODE_CONFIG_CONTENT"] = json.dumps({"default_agent": agent})
    return env


def opencode(folder: Path, agent: str, *args: str) -> str:
    env = {k: v for k, v in os.environ.items() if k not in OPENCODE_CONFIG_VARS} | opencode_env(agent)
    try:
        run = subprocess.run(["opencode", *args, "--standalone"], cwd=folder, env=env, capture_output=True, text=True,
                             timeout=60, check=False)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Failed(f"opencode {' '.join(args)} could not run in {folder}: {e}") from e
    if run.returncode != 0:
        raise Failed(f"opencode {' '.join(args)} exited {run.returncode} in {folder}: {run.stderr[-400:]}")
    return run.stdout


def opencode_agents(folder: Path, agent: str) -> dict[str, dict]:
    out = opencode(folder, agent, "debug", "agents")
    try:
        return {a["id"]: a for a in json.loads(out)}
    except (ValueError, KeyError, TypeError) as e:
        raise Failed(f"opencode debug agents printed no agent list in {folder}: {out[:200]}") from e


def listed_agent(folder: Path, agent: str) -> dict | None:
    for _ in range(OPENCODE_LIST_READS):
        if (found := opencode_agents(folder, agent).get(agent)) is not None:
            return found
    return None


def check_opencode_agent(cwd: Path, agent: str) -> None:
    with tempfile.TemporaryDirectory() as empty:
        defined = listed_agent(Path(empty), agent)
    if defined is None:
        raise Failed(f"opencode has no global agent {agent}; `opencode debug agents` lists the agents")
    effective = listed_agent(cwd, agent)
    if effective is None:
        raise Failed(f"`opencode debug agents` in {cwd} did not list agent {agent} in {OPENCODE_LIST_READS} reads")
    changed = [f for f in OPENCODE_AGENT_FIELDS if effective.get(f) != defined.get(f)]
    if changed:
        raise Failed(f"the opencode config of {cwd} changes the {', '.join(changed)} of agent {agent}, "
                     "so it would not run as its global file defines it")
    model = defined.get("model")
    if not model:
        raise Failed(f"the opencode agent {agent} sets no model, so it would run on whichever model opencode picks")
    name = f"{model.get('providerID')}/{model.get('id')}"
    if name not in opencode(cwd, agent, "models").splitlines():
        raise Failed(f"`opencode models` in {cwd} does not list {name}, the model of agent {agent}, "
                     "and opencode would run the agent on another model")


def codex_efforts(cache: Path) -> dict[str, tuple[str, ...]]:
    try:
        models = json.loads(cache.read_text())["models"]
        efforts = {m["slug"]: tuple(level["effort"] for level in m["supported_reasoning_levels"]) for m in models}
        if not all(isinstance(slug, str) and all(isinstance(e, str) for e in levels) for slug, levels in efforts.items()):
            raise TypeError("a model slug or a reasoning effort is not a string")
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise Failed(f"cannot read the codex model list {cache}: {e}; run codex once to write it") from e
    return efforts


def check_codex_choice(cache: Path, model: str | None, effort: str | None) -> None:
    if effort and not model:
        raise Failed("--effort needs --model with --kind codex, because the efforts a model supports differ and "
                     "Codex would otherwise apply it to its configured model")
    if not model:
        return
    efforts = codex_efforts(cache)
    if model not in efforts:
        raise Failed(f"{cache} lists no codex model {model}; it lists {', '.join(efforts)}")
    if effort and effort not in efforts[model]:
        raise Failed(f"--effort {effort} is not one of {', '.join(efforts[model])}, "
                     f"the reasoning efforts {cache} lists for {model}")


def event_log(settings: Settings) -> Callable[[str], None]:
    events = Core(settings).state / "events.log"

    def log(msg: str) -> None:
        print(append_event(events, msg), flush=True)

    return log


class PromptRefused(Failed):
    pass


class Agents:
    def __init__(self, settings: Settings):
        self.core = Core(settings)
        self.log = event_log(settings)
        self.prompt_attempted = False

    def foreground(self, pane: str) -> list[dict]:
        row = self.core.live(pane)
        leader = row.get("foreground")
        if not leader:
            return []
        group = leader["pid"]
        out = [leader]
        for proc in Path("/proc").iterdir():
            if not proc.name.isdecimal() or int(proc.name) == group:
                continue
            try:
                if os.getpgid(int(proc.name)) == group:
                    out.append({"pid": int(proc.name), "name": (proc / "comm").read_text().strip()})
            except OSError:
                continue
        return out

    def in_pane(self, comms: tuple[str, ...], pane: str) -> Iterator[Path]:
        for proc in self.foreground(pane):
            if proc.get("name") in comms:
                yield Path(f"/proc/{proc['pid']}")

    def process(self, kind: str, pane: str) -> tuple[int, list[str], dict[str, str]]:
        for p in self.in_pane(KINDS[kind], pane):
            try:
                env = codex_launch(int(p.name)) if kind == "codex" else environ(p)
                argv = (p / "cmdline").read_bytes().decode().split("\0")[:-1]
            except CoreError:
                try:
                    state = (p / "stat").read_bytes().rpartition(b")")[2].split()[:1]
                except (FileNotFoundError, ProcessLookupError):
                    continue
                if not state or state[0] in (b"Z", b"X", b"x"):
                    continue
                raise
            except OSError:
                continue
            return int(p.name), argv, env
        raise NoProcess(f"no {kind} process in pane {pane}")

    def claude_process(self, pane: str) -> tuple[int, list[str], str]:
        pid, argv, env = self.process("claude", pane)
        return pid, argv, env.get("CLAUDE_CONFIG_DIR", "")

    def agent_process(self, pane: str) -> tuple[str, int]:
        procs = self.foreground(pane)
        for kind, comms in KINDS.items():
            for proc in procs:
                if proc.get("name") in comms:
                    return kind, int(proc["pid"])
        raise NoProcess(f"no {', '.join(KINDS)} process in pane {pane}")

    def end(self, name: str, pane: str, kind: str, pid: int) -> None:
        row = self.core.checked(pane, pid)
        if row["name"] != name or kind != row["labels"].get("claude-tools.kind"):
            raise Failed("Refusing to stop a different program")
        if kind == "claude":
            self.exit_claude(name, pid)
        else:
            self.interrupt(pane, pid)

    def interrupt(self, pane: str, pid: int) -> None:
        for _ in range(3):
            if gone(pid, 0.1):
                break
            self.core.keys(pane, pid, "ctrl+c")
            if gone(pid, 3):
                break
        self.wait_shell(pane)

    def exit_claude(self, name: str, pid: int) -> None:
        address = self.core.live(name)["address"]
        self.core.keys(address, pid, "esc")
        self.core.keys(address, pid, "ctrl+c")
        if not gone(pid, 0.5):
            self.core.send(address, "/exit", pid)
        deadline = time.monotonic() + 10
        while not gone(pid, 1) and time.monotonic() < deadline:
            if EXIT_DIALOG in self.core.screen(address):
                self.core.checked(address, pid)
                try:
                    fd = os.pidfd_open(pid)
                    try:
                        self.core.checked(address, pid)
                        signal.pidfd_send_signal(fd, signal.SIGHUP)
                    finally:
                        os.close(fd)
                    self.log(f"answered the background-work dialog of {name}")
                except ProcessLookupError:
                    break
                except PermissionError:
                    self.core.keys(address, pid, "enter")
                break
        if not gone(pid, 30):
            self.interrupt(address, pid)
        self.wait_shell(address)

    def wait_shell(self, address: str) -> None:
        deadline = time.monotonic() + FREED_WAIT_S
        while time.monotonic() < deadline:
            if shell_ready(self.core.checked(address)):
                return
            time.sleep(0.25)
        raise Failed(f"Shell in {address} did not return to the foreground")

    def running(self, name: str) -> bool:
        row = self.core.get(name)
        return bool(row and row["state"] == "live" and not shell_ready(row))

    def wait_shell_ready(self, pane: str) -> None:
        seed = int.from_bytes(os.urandom(4), "big")
        answer = f"shell-ready-{seed + 1}"
        self.core.send(pane, f"echo shell-ready-$(({seed}+1))", shell_wait=FREED_WAIT_S)
        deadline = time.monotonic() + READY_WAIT_S
        while time.monotonic() < deadline:
            if answer in self.core.screen(pane) and shell_ready(self.core.checked(pane)):
                return
            time.sleep(0.25)
        raise Failed(f"No shell response in {pane}")

    def answer_trust(self, kind: str, name: str, screen: str) -> bool:
        marks, keys = TRUST_SCREENS.get(kind, ((), ()))
        if not marks or not all(m in screen for m in marks):
            return False
        row = self.core.live(name)
        address = row["address"]
        pid, _, _ = self.process(kind, address)
        if not all(m in self.core.screen(address) for m in marks):
            return False
        self.core.keys(address, pid, *keys)
        return True

    def prompt_when_ready(self, name: str, text: str) -> None:
        self.prompt_until_turn(name, text)

    @managed_start()
    def prompt_until_turn(self, name: str, text: str) -> None:
        row = self.core.live(name)
        address = row["address"]
        kind, pid = self.agent_process(address)
        if status(row) not in SETTLED:
            raise PromptRefused(f"{address} is not ready for a prompt")
        baseline = row["turn"]
        self.core.bind_agent(row, pid, initial=kind == "opencode")
        self.prompt_attempted = True
        try:
            result = self.core.send(address, text, pid, settled=True)
        except CoreError as exc:
            if exc.code in ("status_mismatch", "blocked"):
                raise PromptRefused(f"{address} is not ready for a prompt") from exc
            raise Failed(f"Delivery to {address} is uncertain, inspect it before sending again") from exc
        current = self.core.checked(address, pid)
        if status(current) in ("blocked", "error"):
            raise Failed(f"{address} is {status(current)} after the send")
        # A later turn alone cannot identify the submitted text.
        if result.get("turn") != baseline or result.get("started") is not True:
            raise Failed(f"Delivery to {address} is uncertain, inspect it before sending again")

    def start_claude(self, pane: str, name: str, config_dir: str, args: list[str], api_key: bool = False) -> None:
        env = "export CLAUDE_TOOLS_PLAIN=1; " + (
            f"export CLAUDE_CONFIG_DIR={shlex.quote(config_dir)}" if config_dir else "unset CLAUDE_CONFIG_DIR"
        ) + (f"; export {API_KEY_VAR}=1" if api_key else f"; unset {API_KEY_VAR}")
        self.start_in_pane(pane, name, "claude", env, args)

    def start_rotated(self, pane: str, name: str, account: str, args: list[str]) -> None:
        env = f"unset CLAUDE_CONFIG_DIR CLAUDE_TOOLS_PLAIN; export CLAUDE_TOOLS_START_ACCOUNT={shlex.quote(account)}"
        self.start_in_pane(pane, name, "claude", env, args, rotate=True)

    def start_opencode(self, pane: str, name: str, agent: str | None, args: list[str],
                       config: dict[str, str] | None = None) -> None:
        exports = [f"{k}={shlex.quote(v)}" for k, v in opencode_env(agent, config).items()]
        env = " ".join(["unset", *OPENCODE_CONFIG_VARS, *(["; export", *exports] if exports else [])])
        standalone = ["--standalone"] if agent and "--standalone" not in args else []
        self.start_in_pane(pane, name, "opencode", env, [*standalone, *args])
        if agent:
            self.wait_opencode_footer(name, agent)

    def wait_opencode_footer(self, name: str, agent: str) -> None:
        deadline = time.monotonic() + OPENCODE_FOOTER_WAIT_S
        screen, shown, dismissed = "", None, False
        while time.monotonic() < deadline:
            screen = self.core.screen(name)
            if OPENCODE_NEWS in screen:
                if not dismissed:
                    self.core.keys(self.core.live(name)["address"], self.agent_process(name)[1], "esc")
                    dismissed = True
            elif (footer := opencode_footer_agent(screen)) is not None:
                shown = footer
                if shown.casefold() == agent.casefold():
                    return
            time.sleep(min(1, max(0, deadline - time.monotonic())))
        raise Failed(f"the opencode TUI of {name} did not show agent {agent} in its footer within "
                     f"{OPENCODE_FOOTER_WAIT_S} s (last shown: {shown or 'none'})")

    def start_codex(self, pane: str, name: str, codex_home: str, args: list[str], expected: str | None = None) -> None:
        env = f"export CODEX_HOME={shlex.quote(codex_home)}" if codex_home else "unset CODEX_HOME"
        self.start_in_pane(pane, name, "codex", env, args, expected=expected)

    def codex_ready(self, pane: str, args: list[str], expected: str | None) -> bool:
        with locked(label_lock(self.core, pane)):
            pid, argv, _ = self.process("codex", pane)
            return self.confirm_codex(pane, pid, argv, args, expected)

    def confirm_codex(self, pane: str, pid: int, argv: list[str], args: list[str], expected: str | None) -> bool:
        identity = process_id(pid)
        sid = codex_thread(pid)
        if not sid:
            return False
        if argv[1:] != ["--no-daemon", *(arg for arg in args if arg != "--no-daemon")]:
            raise Failed("Unexpected Codex launch arguments")
        if (expected is None and "resume" in args) or (expected is not None and expected != sid):
            raise Failed("Codex opened another conversation")
        row = self.core.checked(pane, pid)
        labels = row["labels"]
        existing = session_of(row)
        claimed = identity in (labels.get("claude-tools.process"), labels.get("claude-tools.session-hook"))
        if (row["foreground"]["pid"] != pid or process_id(pid) != identity
                or labels.get("claude-tools.session-hook") == f"unverified:{identity}"
                or (claimed and existing != sid)
                or labels.get("claude-tools.kind") != "codex" or existing not in (None, sid)):
            raise Failed("Codex changed during startup")
        if status(row) not in SETTLED:
            return False
        if existing is None:
            self.core.execute("label", pane, f"claude-tools.process={identity}", f"claude-tools.session={sid}", "--json")
        current = self.core.checked(pane, pid)
        if current["labels"].get("claude-tools.process") != identity or session_of(current) != sid:
            raise Failed("Codex changed before launch confirmation")
        self.core.bind_agent(current, pid)
        return status(current) in SETTLED

    @managed_start()
    def start_in_pane(self, pane: str, name: str, kind: str, env: str, args: list[str],
                      rotate: bool = False, expected: str | None = None) -> None:
        self.wait_shell_ready(pane)
        self.core.targets.pop(pane, None)
        executable = ["claude-tools", "rotate"] if rotate else [kind]
        owned = self.core.checked(pane)["labels"].get("claude-tools.owner")
        prefix = ["env", "-u", "OSC7577_TOKEN"] if owned else []
        command = shlex.join([*prefix, *executable, *args])
        with tempfile.NamedTemporaryFile(mode="w", dir=self.core.socket.parent) as script:
            script.write(f"{env}\nexec {command}\n")
            script.flush()
            invocation = f"(. {shlex.quote(script.name)})"
            if owned:
                guard = uuid.uuid4().hex
                marker = self.core.state / "lifetimes" / guard
                marker.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                marker.write_text("running")
                self.core.execute("label", pane, f"claude-tools.lifetime={guard}", "--json")
                invocation += f"; printf exited > {shlex.quote(str(marker))}"
            self.core.send(pane, invocation)
            self.wait_agent(pane, kind, args, expected)
            if owned:
                pid, _, _ = self.process(kind, pane)
                row = self.core.checked(pane, pid)
                if kind == "codex" and (not session_of(row) or row["labels"]["claude-tools.process"] != process_id(pid)):
                    raise Failed("Codex changed before launch confirmation")
                self.core.execute("label", pane, f"claude-tools.launch-process={process_id(pid)}", "--json")

    def wait_agent(self, pane: str, kind: str, args: list[str], expected: str | None) -> None:
        deadline = time.monotonic() + READY_WAIT_S
        answered = False
        while time.monotonic() < deadline:
            row = self.core.checked(pane)
            if row.get("foreground") and row["foreground"]["pid"] != row["pid"]:
                if status(row) in SETTLED and next(self.in_pane(KINDS[kind], pane), None):
                    if kind == "codex":
                        if self.codex_ready(pane, args, expected):
                            return
                    elif kind == "opencode" or session_of(row):
                        return
                if not answered:
                    answered = self.answer_trust(kind, pane, self.core.screen(pane))
            time.sleep(0.25)
        raise Failed(f"{kind} did not report readiness in {pane}")

def label_lock(core: Core, terminal: str) -> Path:
    if not ADDRESS.fullmatch(terminal):
        raise CoreError("Expected a local terminal address")
    return core.socket.with_suffix(f".{terminal}.labels.lock")


def report_session(settings: Settings, kind: str, event: dict) -> bool:
    sid = event.get("session_id")
    if not settings.terminal or not sid or event.get("agent_id") or event.get("parent_session_id"):
        return False
    if not isinstance(sid, str) or not all(c.isalnum() or c in "-_" for c in sid):
        return False
    core = Core(settings)
    if os.getenv("HC_TERMINAL_SOCKET") != str(core.socket):
        return False
    pid = os.getppid()
    while pid > 1:
        proc = Path(f"/proc/{pid}")
        if proc.stat().st_uid != os.getuid():
            return False
        comm = (proc / "comm").read_text().strip()
        if any(comm in names for names in KINDS.values()):
            break
        pid = int((proc / "stat").read_text().rsplit(")", 1)[1].split()[1])
    if pid <= 1 or comm not in KINDS[kind]:
        return False
    argv = (proc / "cmdline").read_bytes().split(b"\0")
    if any(arg in (b"-p", b"--print", b"exec", b"app-server") for arg in argv[1:]):
        return False
    identity = process_id(pid)
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        with locked(label_lock(core, settings.terminal)):
            result = publish_session(core, settings.terminal, kind, pid, identity, sid)
        if result is not None:
            return result
        time.sleep(0.2)
    return False


def reporting_group(pid: int, identity: str) -> int | None:
    try:
        fields = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        if fields[0] in ("Z", "X", "x") or process_id(pid) != identity:
            return None
        return int(fields[5]) if fields[2] == fields[5] else 0
    except (CoreError, OSError, ValueError, IndexError):
        return None


def publish_session(core: Core, terminal: str, kind: str, pid: int, identity: str, sid: str) -> bool | None:
    proc = Path(f"/proc/{pid}")
    row = next((r for r in core.records() if r["address"] == terminal), None)
    if not row or row["labels"].get("claude-tools.kind", kind) != kind:
        return False
    group = (row.get("foreground") or {}).get("pid")
    owner = reporting_group(pid, identity)
    if owner is None:
        return False
    if group and owner == group:
        if pid != group:
            parent = int((proc / "stat").read_text().rsplit(")", 1)[1].split()[1])
            if parent != group or b"rotate" not in Path(f"/proc/{group}/cmdline").read_bytes().split(b"\0"):
                return False
        labels = row["labels"]
        if kind == "codex":
            try:
                writer = codex_thread(pid)
            except CoreError:
                writer = None
            recheck = reporting_group(pid, identity)
            if recheck is None:
                return False
            if recheck != group:
                return None
            if writer != sid:
                if (writer and labels.get("claude-tools.process") == identity
                        and labels.get("claude-tools.session-hook") == identity
                        and labels.get("claude-tools.session") == writer):
                    return False
                if (labels.get("claude-tools.process") != "unverified"
                        or labels.get("claude-tools.session-hook") != f"unverified:{identity}"):
                    core.execute("label", row["address"], "claude-tools.process=unverified",
                                 f"claude-tools.session-hook=unverified:{identity}", "--json")
                return None
        core.execute("label", row["address"], f"claude-tools.process={identity}",
                     f"claude-tools.session={sid}", f"claude-tools.kind={kind}",
                     f"claude-tools.session-hook={identity}", "--json")
        live = core.live(row["address"])
        return session_of(live) == sid and live["labels"].get("claude-tools.process") == identity
    return None
