from __future__ import annotations

import json
import os
import shlex
import signal
import subprocess
import tempfile
import time
from collections.abc import Callable, Iterator
from pathlib import Path

from claude_tools.accounts import API_KEY_VAR, normalize
from claude_tools.composer import composer_holds, opencode_footer_agent
from claude_tools.errors import Failed, HerdrError, NoProcess
from claude_tools.herdr import SETTLED, Herdr, remaining_seconds, until
from claude_tools.settings import Settings
from claude_tools.store import append_event

CLAUDE = ("claude", ".claude-wrapped")
CODEX = ("codex", ".codex-wrapped")
CODEX_NO_DAEMON = "--no-daemon"
CODEX_REMOTE = "--remote"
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
PROBE_FIRST_WAIT_MS = 3000
PROBE_LONGEST_WAIT_MS = 30000
FREED_WAIT_S = 30
PROMPT_WAIT_S = 60
SUBMIT_WAIT_MS = 5000
SUBMIT_UNTIL = until("working", "blocked")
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
    events = settings.state / "limit-switch" / "events.log"

    def log(msg: str) -> None:
        print(append_event(events, msg), flush=True)

    return log


def codex_without_daemon(args: list[str]) -> list[str]:
    kept = [a for a in args if a != CODEX_NO_DAEMON]
    if any(a == CODEX_REMOTE or a.startswith(f"{CODEX_REMOTE}=") for a in kept):
        return kept
    return [CODEX_NO_DAEMON, *kept]

class Agents:
    def __init__(self, settings: Settings):
        self.herdr = Herdr(settings)
        self.log = event_log(settings)

    def foreground(self, pane: str) -> list[dict]:
        info = self.herdr("pane", "process-info", "--pane", pane)["result"]["process_info"]
        return info.get("foreground_processes") or []

    def in_pane(self, comms: tuple[str, ...], pane: str) -> Iterator[Path]:
        for proc in self.foreground(pane):
            if proc.get("name") in comms:
                yield Path(f"/proc/{proc['pid']}")

    def process(self, kind: str, pane: str) -> tuple[int, list[str], dict[str, str]]:
        for p in self.in_pane(KINDS[kind], pane):
            try:
                env = environ(p)
                argv = (p / "cmdline").read_bytes().decode().split("\0")[:-1]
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

    def end(self, name: str, pane: str) -> None:
        kind, pid = self.agent_process(pane)
        if kind == "claude":
            self.exit_claude(name, pid)
        else:
            self.exit_by_ctrl_c(name, kind, pid)

    def exit_claude(self, name: str, pid: int) -> None:
        h = self.herdr
        h("agent", "send-keys", name, "esc", check=False)
        time.sleep(1)
        h("agent", "send-keys", name, "ctrl+c", check=False)
        time.sleep(0.5)
        h("agent", "prompt", name, "/exit", check=False)
        deadline = time.time() + 10
        while not gone(pid, 1) and time.time() < deadline:
            if EXIT_DIALOG in h.screen(name):
                self.leave_exit_dialog(name, pid)
                break
        if not gone(pid, 30):
            h("agent", "send-keys", name, "ctrl+c", check=False)
            time.sleep(0.5)
            h("agent", "send-keys", name, "ctrl+c", check=False)
            if not gone(pid, 15):
                raise Failed(f"claude pid {pid} of {name} did not exit")
        self.wait_freed(name)

    def leave_exit_dialog(self, name: str, pid: int) -> None:
        try:
            os.kill(pid, signal.SIGHUP)
        except ProcessLookupError:
            return
        except PermissionError:
            self.herdr("agent", "send-keys", name, "enter", check=False)
            self.log(f"answered the background-work dialog of {name} with Enter on Exit and stop tasks, because "
                     f"claude pid {pid} belongs to another user; its session loops end with it")
            return
        self.log(f"answered the background-work dialog of {name} with SIGHUP, which keeps its scheduled tasks "
                 "for --resume")

    def exit_by_ctrl_c(self, name: str, kind: str, pid: int) -> None:
        for _ in range(3):
            self.herdr("agent", "send-keys", name, "ctrl+c", check=False)
            if gone(pid, 3):
                self.wait_freed(name)
                return
        raise Failed(f"{kind} pid {pid} of {name} did not exit")

    def wait_freed(self, name: str) -> None:
        deadline = time.time() + FREED_WAIT_S
        while time.time() < deadline:
            if self.herdr("agent", "get", name, check=False).get("error", {}).get("code") == "agent_not_found":
                return
            time.sleep(0.5)
        raise Failed(f"herdr still lists {name} {FREED_WAIT_S} s after its process exited")

    def running(self, name: str) -> bool:
        data = self.herdr("agent", "get", name, check=False)
        if "result" not in data:
            return False
        try:
            self.agent_process(data["result"]["agent"]["pane_id"])
        except Failed:
            self.wait_freed(name)
            return False
        return True

    def wait_shell_ready(self, pane: str) -> None:
        seed = int.from_bytes(os.urandom(4), "big")
        answer = f"shell-ready-{seed + 1}"
        probe = f"echo shell-ready-$(({seed}+1))"
        deadline = time.time() + READY_WAIT_S
        wait_ms = PROBE_FIRST_WAIT_MS
        while (left_ms := int((deadline - time.time()) * 1000)) > 0:
            if next(self.in_pane(CLAUDE + CODEX + OPENCODE, pane), None):
                raise Failed(f"an agent already runs in pane {pane}")
            self.herdr("pane", "run", pane, probe)
            try:
                self.herdr("pane", "wait-output", pane, "--match", answer, "--timeout", str(min(wait_ms, left_ms)))
                return
            except HerdrError as e:
                if e.code != "timeout":
                    raise
            wait_ms = min(wait_ms * 2, PROBE_LONGEST_WAIT_MS)
        raise Failed(f"the shell in pane {pane} ran no typed command in {READY_WAIT_S} s")

    def answer_trust(self, kind: str, name: str, screen: str, deadline: float | None = None) -> bool:
        marks, keys = TRUST_SCREENS.get(kind, ((), ()))
        if not marks or not all(m in screen for m in marks):
            return False
        self.herdr("agent", "send-keys", name, *keys, deadline=deadline)
        return True

    def blocked_at_startup(self, name: str, screen: str, code: str) -> Failed:
        return Failed(f"{name} is blocked at startup ({code}) by something other than a folder trust question; "
                      f"its screen ended: {screen[-400:]}")

    def prompt_when_ready(self, name: str, text: str) -> None:
        self.prompt_until_turn(name, text, claude_startup=True)

    def prompt_until_turn(self, name: str, text: str, *, claude_startup: bool = False) -> None:
        deadline = time.monotonic() + PROMPT_WAIT_S
        screen = ""
        try:
            while True:
                wait_ms = min(int(remaining_seconds(deadline) * 1000), SUBMIT_WAIT_MS)
                try:
                    self.herdr("agent", "prompt", name, text, "--wait", *SUBMIT_UNTIL,
                               "--timeout", str(max(1, wait_ms)), deadline=deadline)
                    return
                except HerdrError as e:
                    if e.code in ("agent_prompt_stalled", "timeout"):
                        break
                    if not claude_startup or e.code not in ("agent_not_ready", "agent_blocked"):
                        raise
                    code = e.code
                screen = self.herdr.screen(name, deadline=deadline)
                if not self.answer_trust("claude", name, screen, deadline) and code == "agent_blocked":
                    raise self.blocked_at_startup(name, screen, code)
                time.sleep(min(1, remaining_seconds(deadline)))

            agent = self.herdr("agent", "get", name, deadline=deadline)["result"]["agent"]
            if agent["agent_status"] in ("working", "blocked"):
                return
            if agent["agent_status"] in SETTLED:
                columns = 0
                if agent["agent"] == "codex":
                    pane = agent["pane_id"]
                    layout = self.herdr("pane", "layout", "--pane", pane, check=False, deadline=deadline)
                    panes = layout.get("result", {}).get("layout", {}).get("panes", [])
                    columns = next((p["rect"]["width"] for p in panes if p["pane_id"] == pane), 0)
                screen = self.herdr.screen(name, deadline=deadline)
                if composer_holds(agent["agent"], screen, text, columns):
                    self.herdr("agent", "send-keys", name, "enter", deadline=deadline)
                    self.log(f"pressed Enter once for {name}, whose input box kept the prompt")
            wait_ms = max(1, int(remaining_seconds(deadline) * 1000))
            self.herdr("agent", "wait", name, *SUBMIT_UNTIL, "--timeout", str(wait_ms), deadline=deadline)
        except HerdrError as e:
            if not screen and time.monotonic() < deadline:
                screen = self.herdr.screen(name, deadline=deadline)
            tail = f"; last visible screen: {screen[-400:]}" if screen else ""
            raise Failed(f"{name} did not start a turn on its brief within {PROMPT_WAIT_S} s ({e.code}){tail}") from e

    def start_claude(self, pane: str, name: str, config_dir: str, args: list[str], api_key: bool = False) -> None:
        env = "export CLAUDE_TOOLS_PLAIN=1; " + (
            f"export CLAUDE_CONFIG_DIR={shlex.quote(config_dir)}" if config_dir else "unset CLAUDE_CONFIG_DIR"
        ) + (f"; export {API_KEY_VAR}=1" if api_key else f"; unset {API_KEY_VAR}")
        self.start_in_pane(pane, name, "claude", env, args)

    def start_rotated(self, pane: str, name: str, account: str, args: list[str]) -> None:
        env = f"unset CLAUDE_CONFIG_DIR CLAUDE_TOOLS_PLAIN; export CLAUDE_TOOLS_START_ACCOUNT={shlex.quote(account)}"
        self.start_in_pane(pane, name, "claude", env, args)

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
            screen = self.herdr.screen(name, deadline=deadline)
            if OPENCODE_NEWS in screen:
                if not dismissed:
                    self.herdr("agent", "send-keys", name, "esc", deadline=deadline)
                    dismissed = True
            elif (footer := opencode_footer_agent(screen)) is not None:
                shown = footer
                if shown.casefold() == agent.casefold():
                    return
            time.sleep(min(1, max(0, deadline - time.monotonic())))
        raise Failed(f"the opencode TUI of {name} did not show agent {agent} in its footer within "
                     f"{OPENCODE_FOOTER_WAIT_S} s (last shown: {shown or 'none'}), so it may run another agent; "
                     f"last visible screen: {screen[-400:]}")

    def start_codex(self, pane: str, name: str, codex_home: str, args: list[str]) -> None:
        env = f"export CODEX_HOME={shlex.quote(codex_home)}" if codex_home else "unset CODEX_HOME"
        self.start_in_pane(pane, name, "codex", env, codex_without_daemon(args))

    def start_in_pane(self, pane: str, name: str, kind: str, env: str, args: list[str]) -> None:
        h = self.herdr
        self.wait_shell_ready(pane)
        h("pane", "run", pane, env)
        deadline = time.time() + 60
        while True:
            try:
                h("agent", "start", name, "--kind", kind, "--pane", pane, "--timeout", "120000", "--", *args)
                return
            except HerdrError as e:
                if e.code == "agent_pane_busy" and time.time() < deadline:
                    time.sleep(1)
                    continue
                if e.code != "agent_not_ready":
                    raise
            screen = h.screen(name)
            if not self.answer_trust(kind, name, screen):
                raise self.blocked_at_startup(name, screen, "agent_not_ready")
            h("agent", "wait", name, *until(*SETTLED), "--timeout", "60000")
            return
