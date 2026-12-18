from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from pathlib import Path

from claude_tools.accounts import account_of, accounts, config_dir_of, manual_accounts
from claude_tools.agents import SKIP_PERMISSIONS, UNNAMED, Agents, check_codex_choice, check_opencode_agent
from claude_tools.core import ADDRESS, SETTLED, Core, managed_start, session_of, shell_ready, status
from claude_tools.errors import Failed
from claude_tools.selection import (
    START_MAX_AGE,
    configured_model,
    drop_pick,
    fallback_account,
    record_pick,
    refuse_fallback,
    start_account,
)
from claude_tools.settings import Settings
from claude_tools.store import locked, now
from claude_tools.usage import load_cache
from claude_tools.watch import watch

EFFORTS = ("low", "medium", "high", "xhigh", "max")
Starter = Callable[[Agents, str, str | None], None]
CODEX_FLAGS = ("-s", "workspace-write", "-c", "sandbox_workspace_write.network_access=true", "-a", "never")
GIT_PLACE_VARS = ("GIT_DIR", "GIT_COMMON_DIR", "GIT_WORK_TREE")
TOOL_FOLDERS = (".cache/uv", ".cache/nix", ".config/.wrangler/logs", ".config/.wrangler/registry")
MODE_FOOTERS = {"acceptEdits": "accept edits on", "auto": "auto mode on", "bypassPermissions": "bypass permissions on",
                "manual": "manual mode on", "dontAsk": "", "plan": "plan mode on"}
MODE_WAIT_S = 15
NAME = re.compile(r"[a-z][a-z0-9_-]{0,31}")
TURN_POLL_S = 1
LAST_LINES = 20


def agent_name(text: str) -> str:
    if not NAME.fullmatch(text):
        raise argparse.ArgumentTypeError(f"NAME {text!r} must match {NAME.pattern}")
    if ADDRESS.fullmatch(text):
        raise argparse.ArgumentTypeError("NAME is a reserved Core address")
    if text.startswith(UNNAMED):
        raise argparse.ArgumentTypeError(f"NAME {text!r} starts with {UNNAMED}, which limit-switch keeps for "
                                         "agents without a name")
    return text


def nonempty(text: str) -> str:
    if not text:
        raise argparse.ArgumentTypeError("the value is empty")
    return text


def folder(text: str) -> Path:
    if not Path(text).is_dir():
        raise argparse.ArgumentTypeError(f"{text} is not a folder")
    return Path(text).resolve()


def brief_file(text: str) -> Path:
    if not Path(text).is_file():
        raise argparse.ArgumentTypeError(f"{text} is not a file")
    return Path(text)


def settings_file(text: str) -> Path:
    return brief_file(text).resolve()


def permission_flags(mode: str | None) -> list[str]:
    if mode is None:
        return [SKIP_PERMISSIONS]
    return ["--permission-mode", mode, "--allow-dangerously-skip-permissions"]


def wait_for_mode(ag: Agents, name: str, mode: str) -> None:
    footer = MODE_FOOTERS[mode]
    if not footer:
        return
    deadline = time.time() + MODE_WAIT_S
    while True:
        screen = ag.core.screen(name)
        if footer in screen:
            return
        if time.time() >= deadline:
            raise Failed(f"{name} started, but its footer never showed {footer!r}")
        ag.answer_trust("claude", name, screen)
        time.sleep(1)


def refuse(*flags: tuple[str, str | None, str]) -> None:
    for flag, value, reason in flags:
        if value:
            raise Failed(f"{flag}: {reason}")


def refuse_agent(a: argparse.Namespace) -> None:
    if a.agent:
        raise Failed("--agent names an opencode agent; it needs --kind opencode")


def caller_account(settings: Settings, dirs: dict[str, str]) -> str | None:
    try:
        return account_of(settings.config_dir, dirs, settings.home)
    except Failed:
        return None


def picked_account(settings: Settings, a: argparse.Namespace, dirs: dict[str, str]) -> str | None:
    if now() - load_cache(settings).get("updated", 0) > START_MAX_AGE:
        print("claude-tools agent: reading account usage…", file=sys.stderr, flush=True)
    model = a.model or configured_model(settings)
    caller = caller_account(settings, dirs)
    try:
        name = start_account(settings, dirs, model)
    except (OSError, ValueError, KeyError, TypeError, Failed) as e:
        if caller not in manual_accounts(settings.accounts_file):
            print(f"claude-tools agent: could not pick an account ({e}); {a.name} starts on the caller's account",
                  file=sys.stderr)
            return None
        raise Failed(f"could not pick an account ({e}), and the caller's account {caller} starts only by hand; "
                     "name an account with --account") from e
    if name is not None:
        print(f"claude-tools agent: {a.name} starts on {name}", file=sys.stderr)
        return name
    fallback = caller if caller is None else fallback_account(settings, dirs, caller, model)
    if caller is not None and fallback is None:
        raise Failed(f"every account is limited or unreadable, and the caller's account {caller} starts only by hand; "
                     "name an account with --account")
    if fallback is not None:
        refuse_fallback(settings, fallback)
    if fallback == caller:
        print(f"claude-tools agent: every account is limited or unreadable; {a.name} starts on the caller's account",
              file=sys.stderr)
        return None
    record_pick(settings, fallback, dirs)
    print(f"claude-tools agent: every account is limited or unreadable, and the caller's account {caller} starts "
          f"only by hand; {a.name} starts on {fallback}, the account free soonest", file=sys.stderr)
    return fallback



def prepare_claude(settings: Settings, a: argparse.Namespace) -> Starter:
    refuse_agent(a)
    if a.effort and a.effort not in EFFORTS:
        raise Failed(f"--effort {a.effort} is not one of {', '.join(EFFORTS)}")
    if a.api_key_settings:
        refuse(("--account", a.account, "--api-key-settings starts the agent on an API key, not on an account"))
        config_dir, picked = settings.config_dir, None
    elif a.account:
        dirs = accounts(settings.accounts_file)
        config_dir = config_dir_of(a.account, dirs)
        picked = next((n for n, d in dirs.items() if d == config_dir), None)
        if picked:
            record_pick(settings, picked, dirs)
    else:
        dirs = accounts(settings.accounts_file)
        picked = picked_account(settings, a, dirs)
        config_dir = dirs[picked] if picked else settings.config_dir
    flags = [*permission_flags(a.permission_mode), *(["--model", a.model] if a.model else []),
             *(["--effort", a.effort] if a.effort else []),
             *(["--settings", str(a.api_key_settings)] if a.api_key_settings else [])]

    def start_claude(ag: Agents, pane: str, brief: str | None) -> None:
        try:
            ag.start_claude(pane, a.name, config_dir, flags, bool(a.api_key_settings))
        except BaseException:
            if picked:
                drop_pick(settings, picked)
            raise
        if a.permission_mode:
            wait_for_mode(ag, a.name, a.permission_mode)
        if brief:
            ag.prompt_when_ready(a.name, brief)

    return start_claude


def git_folder(cwd: Path, which: str) -> Path | None:
    env = {k: v for k, v in os.environ.items() if k not in GIT_PLACE_VARS}
    try:
        run = subprocess.run(["git", "rev-parse", "--path-format=absolute", which], cwd=cwd, env=env,
                             capture_output=True, text=True, timeout=30, check=False)
    except FileNotFoundError:
        return None
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Failed(f"git rev-parse {which} in {cwd}: {e}") from e
    if run.returncode:
        if "not a git repository" in run.stderr:
            return None
        raise Failed(f"git rev-parse {which} in {cwd} exited {run.returncode}: {run.stderr.strip()}")
    return Path(run.stdout.removesuffix("\n"))


def worktree_git_folders(cwd: Path) -> list[Path]:
    own, shared = git_folder(cwd, "--git-dir"), git_folder(cwd, "--git-common-dir")
    if own is None or shared is None or own == shared:
        return []
    if (shared / "reftable").is_dir():
        return [own, shared / "objects", shared / "reftable"]
    (shared / "logs").mkdir(exist_ok=True)
    return [own, shared / "objects", shared / "refs", shared / "logs"]


def tool_folders(home: Path, xdg_runtime: Path | None) -> list[Path]:
    pnpm_locks = sorted(xdg_runtime.glob("pnpm-*")) if xdg_runtime else []
    return [*(home / folder for folder in TOOL_FOLDERS), *pnpm_locks]


def codex_sandbox_flags(home: Path, xdg_runtime: Path | None, cwd: Path) -> list[str]:
    folders = [*worktree_git_folders(cwd), *tool_folders(home, xdg_runtime)]
    return [*CODEX_FLAGS, *(arg for f in folders if f.is_dir() for arg in ("--add-dir", str(f)))]


def prepare_codex(settings: Settings, a: argparse.Namespace) -> Starter:
    refuse_agent(a)
    refuse(("--account", a.account, "it picks a Claude account; Codex uses the login in its CODEX_HOME"),
           ("--api-key-settings", a.api_key_settings, "Claude only; Codex uses the login in its CODEX_HOME"),
           ("--permission-mode", a.permission_mode,
            "it is a Claude mode; Codex starts in the workspace-write sandbox with no approval prompts"))
    check_codex_choice(settings.codex_models, a.model, a.effort)
    flags = [*(["-m", a.model] if a.model else []),
             *(["-c", f"model_reasoning_effort={a.effort}"] if a.effort else []),
             *codex_sandbox_flags(settings.home, settings.xdg_runtime, a.cwd)]

    def start_codex(ag: Agents, pane: str, brief: str | None) -> None:
        ag.start_codex(pane, a.name, settings.codex_home, flags)
        if brief:
            ag.prompt_until_turn(a.name, brief)

    return start_codex


def prepare_opencode(settings: Settings, a: argparse.Namespace) -> Starter:
    if not a.agent:
        raise Failed("--kind opencode needs --agent, the opencode agent that sets the model and the permissions")
    own = f"the opencode agent {a.agent} sets its own model and permissions"
    refuse(("--account", a.account, f"Claude only; {own}"), ("--model", a.model, f"Claude only; {own}"),
           ("--effort", a.effort, f"Claude only; {own}"),
           ("--api-key-settings", a.api_key_settings, f"Claude only; {own}"),
           ("--permission-mode", a.permission_mode, f"Claude only; {own}"))
    check_opencode_agent(a.cwd, a.agent)

    def start_opencode(ag: Agents, pane: str, brief: str | None) -> None:
        ag.start_opencode(pane, a.name, a.agent, [])
        if brief:
            ag.prompt_until_turn(a.name, brief)

    return start_opencode


PREPARE = {"claude": prepare_claude, "codex": prepare_codex, "opencode": prepare_opencode}


def write_receipt(path: Path, row: dict) -> None:
    try:
        with tempfile.NamedTemporaryFile(mode="w", dir=path.parent) as receipt:
            json.dump({"task": row["labels"]["claude-tools.owner"], "address": row["address"],
                       "created": row["created_ms"]}, receipt)
            receipt.flush()
            os.fsync(receipt.fileno())
            os.link(receipt.name, path)
        fd = os.open(path.parent, os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)
    except OSError as exc:
        raise Failed(f"Cannot publish launch receipt: {exc}") from exc


@managed_start()
def launch(settings: Settings, a: argparse.Namespace) -> tuple[Agents, dict, bool]:
    ag = Agents(settings)
    if ag.running(a.name):
        raise Failed(f"{a.name} is already running; `claude-tools agent stop {a.name}` ends it once it is idle")
    begin = PREPARE[a.kind](settings, a)
    brief = f"Your brief is in {a.brief.resolve()}. Read it and carry it out." if a.brief else None
    background = (a.background or a.role in ("maintenance", "reviewer")
                  or not (sys.stdin.isatty() and sys.stdout.isatty()))
    with locked(ag.core.state / "lock"):
        row = ag.core.create(a.name, a.cwd, a.kind, a.space, a.role, a.parent or "", background)
    try:
        if a.receipt:
            write_receipt(a.receipt, row)
        begin(ag, row["address"], brief)
        with locked(ag.core.state / "lock"):
            live = ag.core.checked(row["address"])
            if ag.core.launch(live)["action"] == "starting":
                ag.core.report(live, "active", verified=status(live), session=session_of(live))
    except BaseException:
        try:
            current = ag.core.checked(row["address"])
            if not ag.prompt_attempted and not shell_ready(current) and status(current) in SETTLED:
                kind, pid = ag.agent_process(row["address"])
                ag.core.bind_agent(current, pid, initial=True)
                ag.end(a.name, row["address"], kind, pid)
            ag.core.close(row)
        except (Failed, OSError, ValueError, KeyError) as e:
            print(f"Inspect {row['address']} before another start: {e}", file=sys.stderr)
        raise
    return ag, row, background


def start(settings: Settings, a: argparse.Namespace) -> None:
    ag, row, background = launch(settings, a)
    if not background:
        ag.core.attach(row)


def wait_seconds(text: str) -> int:
    seconds = int(text)
    if seconds < 0:
        raise argparse.ArgumentTypeError("the wait is 0 or more seconds")
    return seconds


def stop(settings: Settings, a: argparse.Namespace) -> None:
    ag = Agents(settings)
    row = ag.core.get(a.name)
    if not row or not row["labels"].get("claude-tools.owner"):
        raise Failed(f"No owned terminal named {a.name}")
    address = row["address"]
    launch = ag.core.launch(row)
    if a.task and launch["task"] != a.task:
        raise Failed("Stop receipt belongs to another task")
    if row["state"] == "live":
        ag.core.pin(row)
        if not shell_ready(row):
            kind, pid = ag.agent_process(address)
            ag.core.bind_agent(row, pid, initial=a.force or kind == "opencode")
            deadline = time.monotonic() + a.wait
            while not a.force and status(row) == "working" and time.monotonic() < deadline:
                time.sleep(min(TURN_POLL_S, max(0, deadline - time.monotonic())))
                row = ag.core.checked(address, pid)
                if row["name"] != a.name:
                    raise Failed("The agent changed during the stop wait")
            if not a.force and status(row) not in SETTLED:
                raise Failed(f"{a.name} is {status(row)}. Inspect with hc read {address} or hc wait {address}.")
            print(f"claude-tools agent stop: the last lines of {a.name} before it ends:")
            print(ag.core.screen(address, LAST_LINES), flush=True)
            with locked(ag.core.state / "lock"):
                current = ag.core.checked(address, pid)
                if current["name"] != a.name or (not a.force and status(current) not in SETTLED):
                    raise Failed("The agent changed before stop")
                ag.core.report(current, "stopped")
                ag.core.execute("label", address, "claude-tools.intent=stopped", "--json")
            ag.end(a.name, address, kind, pid)
    ag.core.close(row)


def report_task(settings: Settings, a: argparse.Namespace) -> None:
    core = Core(settings)
    with locked(core.state / "lock"):
        row = core.live(a.name)
        launch = core.launch(row)
        if a.task != launch["task"]:
            raise Failed("Task changed, inspect the launch before reporting")
        if core.caller and core.caller != row["address"]:
            parent = core.launch(core.live(core.caller))
            if parent["task"] != launch["parent"] or parent["role"] != "coordinator":
                raise Failed("This terminal is not the task coordinator")
        if a.state == "retry" and (not session_of(row) or status(row) not in SETTLED):
            raise Failed("Retry requires a verified settled conversation")
        core.report(row, a.state, verified=status(row), session=session_of(row), turn=row["turn"],
                    notification="none", episode=None)


def follow(settings: Settings, a: argparse.Namespace) -> None:
    watch(Core(settings), a.names, a.host, settings.codex_dir)


def run(settings: Settings, a: argparse.Namespace) -> int:
    try:
        a.action(settings, a)
    except Failed as e:
        print(f"claude-tools agent {a.cmd}: {e}", file=sys.stderr)
        return 1
    return 0


def add_parser(sub: argparse._SubParsersAction) -> None:
    ap = sub.add_parser("agent", help="start, stop or watch named Claude, Codex or opencode agents in Core")
    cmds = ap.add_subparsers(dest="cmd", required=True)
    report = cmds.add_parser("report", help="record an outstanding action or final task completion")
    report.add_argument("name", type=agent_name)
    report.add_argument("task", help="the claude-tools.owner label")
    report.add_argument("state", choices=("active", "question", "permission", "human", "retry", "failed", "finished"))
    report.set_defaults(action=report_task)
    st = cmds.add_parser("start", help="start a named Claude, Codex or opencode agent in its own Core tab",
                         description="Start a named agent in its own Core tab, in the project's space, "
                                     "attach in an interactive terminal unless --background is set, and send the brief "
                                     "file. Claude runs with --dangerously-skip-permissions. Codex runs with "
                                     "-s workspace-write, network access and -a never, on --model and --effort "
                                     "when given, else on its configured defaults; in a linked git worktree its "
                                     "sandbox can also write the worktree's own git folder and the repository's "
                                     "objects, refs and logs, so it can commit, and everywhere it can write "
                                     "~/.cache/uv, ~/.cache/nix, the logs and registry folders of "
                                     "~/.config/.wrangler and the pnpm-* folders of XDG_RUNTIME_DIR, where they "
                                     "exist. opencode runs its TUI "
                                     "with --standalone and starts in the agent that --agent names, which sets its "
                                     "model and permissions. If launch or delivery is uncertain, inspect the tab "
                                     "and the launch receipt before taking further action.")
    st.add_argument("name", type=agent_name)
    st.add_argument("--space", type=nonempty)
    st.add_argument("--background", action="store_true", help="leave the invoking terminal in place")
    st.add_argument("--role", choices=("worker", "reviewer", "coordinator", "maintenance"), default="worker")
    st.add_argument("--parent", type=agent_name)
    st.add_argument("--cwd", required=True, type=folder)
    st.add_argument("--kind", choices=tuple(PREPARE), default="claude")
    st.add_argument("--agent", type=nonempty, help="with --kind opencode: the opencode agent the session starts in, such as "
                                    "opencode-review; it must exist, set a model that `opencode models` lists in the "
                                    "folder, and the folder's project config must leave it as its global file defines "
                                    "it")
    st.add_argument("--account", type=nonempty,
                    help="an account name or a CLAUDE_CONFIG_DIR folder; default: the account rotate would start a "
                         "session on")
    st.add_argument("--api-key-settings", type=settings_file,
                    help="a Claude settings file whose apiKeyHelper prints an Anthropic API key: the agent runs on "
                         "that key in the caller's CLAUDE_CONFIG_DIR, and no account is picked")
    st.add_argument("--model", type=nonempty, help="Claude: a model name or alias; Codex: a model that its models_cache.json lists")
    st.add_argument("--effort", type=nonempty, help="Claude: one of " + ", ".join(EFFORTS) + "; Codex: one of the reasoning efforts "
                                     "that models_cache.json lists for --model, which it needs")
    st.add_argument("--permission-mode", choices=tuple(MODE_FOOTERS),
                    help="start in this mode, keep bypass reachable with shift+tab, and send the brief once the "
                         "footer shows the mode")
    st.add_argument("--brief", type=brief_file, help="a file the agent reads as its brief")
    st.add_argument("--receipt", type=Path, help="create the terminal ownership receipt before starting")
    st.set_defaults(action=start)
    sp = cmds.add_parser("stop", help="end an agent and close its tab",
                         description="Wait up to --wait seconds for a working agent to finish its turn, then refuse unless Core "
                                     "shows it idle or done, such as while it still works or waits at a question or "
                                     "approval. --force skips the wait and the refusal. Print the last lines of its pane. "
                                     "Type /exit in a claude agent's pane, or press ctrl+c in a codex or opencode "
                                     "agent's pane until it quits, wait until Core frees the name, and close the "
                                     "tab when it is named NAME and has one pane.")
    sp.add_argument("name")
    sp.add_argument("--force", action="store_true",
                    help="stop the agent at once, whatever state Core shows for it")
    sp.add_argument("--wait", type=wait_seconds, default=60, metavar="SECONDS",
                    help="give a working agent this long to finish its turn before refusing (default 60; 0 refuses at once)")
    sp.add_argument("--task", help="require this launch owner before stopping")
    sp.set_defaults(action=stop)
    wt = cmds.add_parser("watch", help="print one line when a named agent finishes a turn, blocks or leaves",
                         description="Follow Core's agent events and print one line when an agent whose name "
                                     "NAME-REGEX matches finishes a turn, waits at a question or approval, turns "
                                     "unknown, appears, is replaced by an agent with another session, or leaves, so "
                                     "a Monitor on it wakes the orchestrator. It prints each matching agent's state "
                                     "at start.")
    wt.add_argument("names", metavar="NAME-REGEX",
                    help="must match a whole agent name, so agents outside it, such as reviewer subagents, do not "
                         "wake the orchestrator")
    wt.add_argument("--host", action="store_true",
                    help="also print when load, swap use or /tmp inode use crosses its limit and when it recovers")
    wt.set_defaults(action=follow)
    ap.set_defaults(run=run)
