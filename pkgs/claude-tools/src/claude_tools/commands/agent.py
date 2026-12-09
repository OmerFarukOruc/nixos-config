from __future__ import annotations

import argparse
import os
import re
import shlex
import subprocess
import sys
import time
from collections.abc import Callable
from pathlib import Path

from claude_tools.accounts import account_of, accounts, config_dir_of
from claude_tools.agents import SKIP_PERMISSIONS, UNNAMED, Agents, check_codex_choice, check_opencode_agent
from claude_tools.errors import Failed, HerdrError, NoProcess
from claude_tools.herdr import SETTLED, Herdr, session_of
from claude_tools.selection import (
    START_MAX_AGE,
    configured_model,
    drop_pick,
    record_pick,
    refuse_fallback,
    start_account,
)
from claude_tools.settings import Settings
from claude_tools.store import now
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
        screen = ag.herdr.screen(name)
        if footer in screen:
            return
        if time.time() >= deadline:
            raise Failed(f"{name} started, but its footer never showed {footer!r}")
        ag.answer_trust("claude", name, screen)
        time.sleep(1)


def caller_workspace(settings: Settings, ag: Agents) -> list[str]:
    if not settings.herdr_pane or settings.herdr_session:
        return []
    data = ag.herdr("pane", "get", settings.herdr_pane, check=False)
    workspace = data.get("result", {}).get("pane", {}).get("workspace_id")
    if not workspace:
        code = (data.get("error") or {}).get("code", "no answer")
        raise Failed(f"herdr pane get {settings.herdr_pane}: {code}, so the tab cannot open in the caller's "
                     "workspace and would open in the one someone has focused")
    return ["--workspace", workspace]


def clean_up(ag: Agents, name: str, pane: str, tab: str) -> None:
    try:
        if "result" in ag.herdr("agent", "get", name, check=False):
            ag.end(name, pane)
    except Failed as e:
        print(f"claude-tools agent start: could not stop {name} after the failed start: {e}", file=sys.stderr)
    try:
        ag.herdr("tab", "close", tab, check=False)
    except Failed as e:
        print(f"claude-tools agent start: could not close tab {tab} after the failed start: {e}", file=sys.stderr)


def refuse(*flags: tuple[str, str | None, str]) -> None:
    for flag, value, reason in flags:
        if value:
            raise Failed(f"{flag}: {reason}")


def refuse_agent(a: argparse.Namespace) -> None:
    if a.agent:
        raise Failed("--agent names an opencode agent; it needs --kind opencode")


def refuse_caller(settings: Settings, dirs: dict[str, str]) -> None:
    try:
        caller = account_of(settings.config_dir, dirs, settings.home)
    except Failed:
        return
    refuse_fallback(settings, caller)


def picked_account(settings: Settings, a: argparse.Namespace, dirs: dict[str, str]) -> str | None:
    if now() - load_cache(settings).get("updated", 0) > START_MAX_AGE:
        print("claude-tools agent: reading account usage…", file=sys.stderr, flush=True)
    try:
        name = start_account(settings, dirs, a.model or configured_model(settings))
    except (OSError, ValueError, KeyError, TypeError, Failed) as e:
        print(f"claude-tools agent: could not pick an account ({e}); {a.name} starts on the caller's account",
              file=sys.stderr)
        return None
    if name is None:
        refuse_caller(settings, dirs)
        print(f"claude-tools agent: every account is limited or unreadable; {a.name} starts on the caller's account",
              file=sys.stderr)
    else:
        print(f"claude-tools agent: {a.name} starts on {name}", file=sys.stderr)
    return name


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


def start(settings: Settings, a: argparse.Namespace) -> None:
    ag = Agents(settings)
    if ag.running(a.name):
        raise Failed(f"{a.name} is already running; `claude-tools agent stop {a.name}` ends it once it is idle")
    begin = PREPARE[a.kind](settings, a)
    brief = f"Your brief is in {a.brief.resolve()}. Read it and carry it out." if a.brief else None
    created = ag.herdr("tab", "create", "--label", a.name, "--cwd", str(a.cwd), "--no-focus",
                       *caller_workspace(settings, ag))["result"]
    tab, pane = created["tab"]["tab_id"], created["root_pane"]["pane_id"]
    try:
        begin(ag, pane, brief)
    except BaseException:
        clean_up(ag, a.name, pane, tab)
        raise


def is_own_tab(name: str, tab: dict) -> bool:
    return tab.get("label") == name and tab.get("pane_count") == 1


def close_unlisted(ag: Agents, name: str, data: dict) -> None:
    code = (data.get("error") or {}).get("code", "no answer")
    tabs = ag.herdr("tab", "list", check=False).get("result", {}).get("tabs", []) if code == "agent_not_found" else []
    own = [t["tab_id"] for t in tabs if is_own_tab(name, t)]
    if not own:
        raise Failed(f"herdr agent get: {code}")
    for tab_id in own:
        ag.herdr("tab", "close", tab_id)
    print(f"claude-tools agent stop: herdr no longer lists {name}; closed its tab {', '.join(own)}")


def same_agent(first: dict, seen: dict) -> bool:
    sessions = (session_of(first), session_of(seen))
    return first["pane_id"] == seen["pane_id"] and (None in sessions or sessions[0] == sessions[1])


def after_turn(ag: Agents, name: str, agent: dict, seconds: int) -> dict | None:
    deadline = time.monotonic() + seconds
    while agent.get("agent_status") == "working" and (left := deadline - time.monotonic()) > 0:
        time.sleep(min(TURN_POLL_S, left))
        try:
            data = ag.herdr("agent", "get", name, check=False, deadline=deadline)
        except HerdrError as e:
            if e.code == "timeout":
                break
            raise Failed(f"{e}; {name} was not stopped") from e
        if "result" not in data:
            close_unlisted(ag, name, data)
            return None
        seen = data["result"]["agent"]
        if not same_agent(agent, seen):
            raise Failed(f"another agent took the name {name} during the wait; it was not stopped")
        agent = seen
    return agent


def wait_seconds(text: str) -> int:
    seconds = int(text)
    if seconds < 0:
        raise argparse.ArgumentTypeError("the wait is 0 or more seconds")
    return seconds


def stop(settings: Settings, a: argparse.Namespace) -> None:
    ag = Agents(settings)
    data = ag.herdr("agent", "get", a.name, check=False)
    if "result" not in data:
        close_unlisted(ag, a.name, data)
        return
    agent = data["result"]["agent"]
    if not a.force:
        waited = f" after {a.wait} s" if agent.get("agent_status") == "working" and a.wait else ""
        agent = after_turn(ag, a.name, agent, a.wait)
        if agent is None:
            return
        status = agent.get("agent_status") or "unknown"
        if status not in SETTLED:
            herdr = shlex.join(ag.herdr.cmd)
            raise Failed(f"{a.name} is {status}{waited if status == 'working' else ''}. "
                         f"Read its pane with `{herdr} agent read {a.name} --source visible`, "
                         f"then wait with `{herdr} agent wait {a.name} --until idle --until done` or answer its question. "
                         "Pass --force only to cut it off on purpose.")
    last_lines = ag.herdr.screen(a.name, "recent-unwrapped", LAST_LINES).rstrip()
    print(f"claude-tools agent stop: the last lines of {a.name} before it ends:\n{last_lines or '(the pane could not be read)'}",
          flush=True)
    try:
        ag.end(a.name, agent["pane_id"])
    except NoProcess as e:
        raise Failed(f"{e}, but herdr still lists {a.name}; the tab stays") from e
    tab = ag.herdr("tab", "get", agent["tab_id"], check=False).get("result", {}).get("tab", {})
    if is_own_tab(a.name, tab):
        ag.herdr("tab", "close", agent["tab_id"])


def follow(settings: Settings, a: argparse.Namespace) -> None:
    watch(Herdr(settings), a.names, a.host, settings.codex_dir)


def run(settings: Settings, a: argparse.Namespace) -> int:
    try:
        a.action(settings, a)
    except Failed as e:
        print(f"claude-tools agent {a.cmd}: {e}", file=sys.stderr)
        return 1
    return 0


def add_parser(sub: argparse._SubParsersAction) -> None:
    ap = sub.add_parser("agent", help="start, stop or watch named Claude, Codex or opencode agents in herdr")
    cmds = ap.add_subparsers(dest="cmd", required=True)
    st = cmds.add_parser("start", help="start a named Claude, Codex or opencode agent in its own herdr tab",
                         description="Start a named agent in its own herdr tab, in the caller's workspace, "
                                     "without moving anyone's focus, and send it one prompt that names the brief "
                                     "file. Claude runs with --dangerously-skip-permissions. Codex runs with "
                                     "-s workspace-write, network access and -a never, on --model and --effort "
                                     "when given, else on its configured defaults; in a linked git worktree its "
                                     "sandbox can also write the worktree's own git folder and the repository's "
                                     "objects, refs and logs, so it can commit, and everywhere it can write "
                                     "~/.cache/uv, ~/.cache/nix, the logs and registry folders of "
                                     "~/.config/.wrangler and the pnpm-* folders of XDG_RUNTIME_DIR, where they "
                                     "exist. opencode runs its TUI "
                                     "with --standalone and starts in the agent that --agent names, which sets its "
                                     "model and permissions. On a failure after the tab exists, the agent stops and "
                                     "the tab closes, so the command can run again.")
    st.add_argument("name", type=agent_name)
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
    st.set_defaults(action=start)
    sp = cmds.add_parser("stop", help="end an agent and close its tab",
                         description="Wait up to --wait seconds for a working agent to finish its turn, then refuse unless herdr "
                                     "shows it idle or done, such as while it still works or waits at a question or "
                                     "approval. --force skips the wait and the refusal. Print the last lines of its pane. "
                                     "Type /exit in a claude agent's pane, or press ctrl+c in a codex or opencode "
                                     "agent's pane until it quits, wait until herdr frees the name, and close the "
                                     "tab when it is named NAME and has one pane.")
    sp.add_argument("name")
    sp.add_argument("--force", action="store_true",
                    help="stop the agent at once, whatever state herdr shows for it")
    sp.add_argument("--wait", type=wait_seconds, default=60, metavar="SECONDS",
                    help="give a working agent this long to finish its turn before refusing (default 60; 0 refuses at once)")
    sp.set_defaults(action=stop)
    wt = cmds.add_parser("watch", help="print one line when a named agent finishes a turn, blocks or leaves",
                         description="Follow herdr's agent events and print one line when an agent whose name "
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
