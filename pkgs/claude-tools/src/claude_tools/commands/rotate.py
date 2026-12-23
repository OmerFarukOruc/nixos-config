from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time
from collections.abc import Iterator
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

from claude_tools.accounts import ROTATE_ID, Accounts, account_of, env_for, read_accounts
from claude_tools.errors import Failed
from claude_tools.limits import NO_RESET_WAIT, last_model
from claude_tools.picker import CANCELLED, PICKED, Picker
from claude_tools.selection import (
    PICK_WAIT,
    START_MAX_AGE,
    current_holds,
    default_model,
    drop_pick,
    fallback_account,
    free_at,
    hold_limit,
    live_sessions,
    next_account,
    record_pick,
    refuse_fallback,
    start_account,
)
from claude_tools.settings import Settings
from claude_tools.store import append_event, now, read_json
from claude_tools.usage import load_cache, locked_refresh

MIN_WAIT = 60
STOP_WAIT_S = 15
NON_INTERACTIVE = {"-p", "--print", "-v", "--version", "-h", "--help"}
NOT_CARRIED = {"-r", "--resume", "-c", "--continue", "--session-id", "--fork-session", "--from-pr",
               "-w", "--worktree", "--tmux"}
OPTION_LINE = re.compile(r"^  ((?:--?[\w-]+, )*--?[\w-]+)(?: ([<\[])[^>\]]*?(\.\.\.)?[>\]])?")
COMMAND_LINE = re.compile(r"^  ([a-z][\w|-]*)")


class Rotation:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.state = settings.state / "rotate"
        self.accounts = Accounts({}, None)
        self.dirs: dict[str, str] = {}
        self.model: str | None = None
        self.resume_model: str | None = None

    @property
    def names(self) -> list[str]:
        return list(self.dirs)

    def log(self, msg: str) -> None:
        append_event(self.state / "events.log", msg)

    def say(self, msg: str) -> None:
        print(f"claude-tools rotate: {msg}", file=sys.stderr, flush=True)
        self.log(msg)

    def choose(self, recommend: str | None) -> str | None:
        cursor, reserved = recommend, time.time()
        while True:
            live = live_sessions(self.settings, self.dirs)
            if recommend and time.time() - reserved < PICK_WAIT:
                live[recommend] = max(0, live.get(recommend, 0) - 1)
            try:
                picker = Picker(self.accounts.names, self.dirs, load_cache(self.settings), live,
                                current_holds(self.settings), self.model, cursor, self.settings.color,
                                self.accounts.manual)
                outcome, name = picker.run()
            except Exception as e:
                self.say(f"the account picker failed ({e!r})")
                return None
            if outcome == PICKED:
                return name
            if outcome == CANCELLED:
                return ""
            cursor = name or cursor
            print("claude-tools rotate: checking every account's usage…", file=sys.stderr, flush=True)
            try:
                locked_refresh(self.settings, self.names, None)
            except (OSError, ValueError, Failed) as e:
                self.say(f"could not check the accounts' usage ({e})")

    def after_limit(self, current: str, hook: dict) -> str | None:
        held = hold_limit(self.settings, current, hook.get("last_assistant_message") or "")
        session = hook.get("session_id")
        self.resume_model = last_model(self.settings.home / ".claude/projects", session) if session else None
        self.model = self.resume_model or (held.model if held else None) or self.model
        nxt = next_account(self.settings, None, self.model, current)
        what = f"a {held.reason} until {when(held.until)}" if held else "a limit that has already reset"
        self.log(f"{current} hit {what}; next account: {nxt or 'none'}")
        return nxt

    def wake_time(self, session: str) -> float:
        at = time.time()
        try:
            free = free_at(self.settings, self.names, int(at), self.model)
        except Exception as e:
            self.log(f"session {session}: reading when an account is free failed: {e!r}")
            free = None
        until = max(free or at + NO_RESET_WAIT, at + MIN_WAIT)
        self.log(f"session {session}: no account is free; picking again at {when(until)}")
        return until


@dataclass
class Stop:
    session: str
    transcript: Path | None
    seen: int
    cwd: str | None

    @classmethod
    def at_limit(cls, hook: dict) -> Stop:
        transcript = Path(hook["transcript_path"]) if hook.get("transcript_path") else None
        try:
            seen = transcript.stat().st_size if transcript else 0
        except OSError:
            seen = 0
        cwd = hook.get("cwd")
        return cls(hook["session_id"], transcript, seen, cwd if cwd and Path(cwd).is_dir() else None)

    def continued(self) -> bool:
        if not self.transcript:
            return False
        try:
            with self.transcript.open("rb") as f:
                f.seek(self.seen)
                lines = f.read().splitlines()
        except OSError:
            return False
        for line in lines:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if typed_prompt(entry):
                return True
        return False


BASH_MODE = ("<bash-input>", "<bash-stdout>", "<bash-stderr>")


def typed_prompt(entry: object) -> bool:
    if not isinstance(entry, dict) or entry.get("type") != "user" or entry.get("isMeta"):
        return False
    content = (entry.get("message") or {}).get("content")
    return not (isinstance(content, str) and content.startswith(BASH_MODE))


def when(t: float) -> str:
    return datetime.fromtimestamp(t).astimezone().isoformat(timespec="seconds")


def help_text(cache: Path, cmd: list[str], section: str) -> str:
    real = Path(shutil.which(cmd[0]) or cmd[0]).resolve()
    key = re.sub(r"[^\w.-]", "_", f"{' '.join(cmd[1:])}-{real}-{int(real.stat().st_mtime)}")
    f = cache / f"help-{cmd[0]}-{key}.txt"
    if not f.exists():
        cache.mkdir(parents=True, exist_ok=True)
        tmp = f.with_suffix(f".{os.getpid()}")
        with tmp.open("w") as out:
            subprocess.run(cmd, stdout=out, stderr=subprocess.DEVNULL, check=False)
        if section not in tmp.read_text():
            tmp.unlink(missing_ok=True)
            raise OSError(f"{' '.join(cmd)} printed no {section!r} section")
        for old in cache.glob(f"help-{cmd[0]}-*.txt"):
            old.unlink(missing_ok=True)
        tmp.replace(f)
    return f.read_text()


def claude_help(cache: Path) -> str:
    return help_text(cache, ["claude", "--help"], "Commands:")


def parse_help(text: str, option_line: re.Pattern = OPTION_LINE) -> tuple[dict[str, str], set[str]]:
    opts, cmds, section = {}, set(), None
    for line in text.splitlines():
        if re.match(r"^\S", line):
            section = line.strip().rstrip(":").lower()
            continue
        if section == "options" and (m := option_line.match(line)):
            kind = "" if not m[2] else "variadic" if m[3] else "required" if m[2] == "<" else "optional"
            for o in m[1].split(", "):
                opts[o] = kind
        elif section == "commands" and (m := COMMAND_LINE.match(line)):
            cmds.update(m[1].split("|"))
    return opts, cmds


def interactive(args: list[str], cmds: set[str]) -> bool:
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        return False
    if any(a in NON_INTERACTIVE for a in args):
        return False
    return not (args and args[0] in cmds)


def option_values(args: list[str], i: int, kind: str) -> list[str]:
    if kind == "required":
        return args[i:i + 1]
    taken = []
    if kind in ("optional", "variadic"):
        while i + len(taken) < len(args) and not args[i + len(taken)].startswith("-"):
            taken.append(args[i + len(taken)])
            if kind == "optional":
                break
    return taken


def parsed_flags(args: list[str], opts: dict[str, str]) -> Iterator[tuple[str, list[str]]]:
    i = 0
    while i < len(args):
        a = args[i]
        i += 1
        if a == "--":
            break
        if not a.startswith("-"):
            continue
        attached = not a.startswith("--") and len(a) > 2 and bool(opts.get(a[:2]))
        name = a[:2] if attached else a.split("=", 1)[0]
        taken = option_values(args, i, "" if attached or "=" in a else opts.get(name, ""))
        i += len(taken)
        yield name, [a, *taken]


def model_arg(args: list[str], opts: dict[str, str]) -> str | None:
    given = [tokens[1] if len(tokens) > 1 else tokens[0].split("=", 1)[-1]
             for name, tokens in parsed_flags(args, opts) if name == "--model"]
    return given[-1] if given else None


def start_model(args: list[str], opts: dict[str, str], settings: Settings) -> str | None:
    return model_arg(args, opts) or default_model(settings)


def with_model(argv: list[str], model: str | None, opts: dict[str, str]) -> list[str]:
    given = model_arg(argv, opts)
    if not model or (given and given.split("[", 1)[0] in model):
        return argv
    kept = [t for name, tokens in parsed_flags(argv, opts) if name != "--model" for t in tokens]
    return [*kept, "--model", model]


def carried_args(args: list[str], opts: dict[str, str]) -> list[str]:
    return [t for name, tokens in parsed_flags(args, opts) if name not in NOT_CARRIED for t in tokens]


def exit_code(code: int) -> int:
    return code if code >= 0 else 128 - code


class Runner:
    def __init__(self) -> None:
        self.child: subprocess.Popen | None = None
        self.quit = False
        for s in (signal.SIGINT, signal.SIGQUIT):
            signal.signal(s, signal.SIG_IGN)
        for s in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(s, self.forward)

    def forward(self, sig: int, _frame: object) -> None:
        self.quit = True
        if self.child and self.child.poll() is None:
            self.child.send_signal(sig)

    def start(self, argv: list[str], env: dict, cwd: str | None = None) -> None:
        def restore() -> None:
            signal.signal(signal.SIGINT, signal.SIG_DFL)
            signal.signal(signal.SIGQUIT, signal.SIG_DFL)

        self.child = subprocess.Popen(argv, env=env, cwd=cwd, preexec_fn=restore)

    def limit_hit(self, flag: Path) -> dict | None:
        if self.quit or not flag.exists():
            return None
        data = read_json(flag)
        flag.unlink(missing_ok=True)
        return data if data.get("session_id") else None

    def wait(self, flag: Path, until: float | None = None) -> int | dict | None:
        pid = self.child.pid
        while True:
            try:
                got, status = os.waitpid(pid, os.WNOHANG | os.WUNTRACED)
            except ChildProcessError:
                return exit_code(self.child.returncode or 0)
            if got == pid:
                if os.WIFSTOPPED(status):
                    os.kill(os.getpid(), signal.SIGSTOP)
                    continue
                self.child.returncode = os.waitstatus_to_exitcode(status)
                return exit_code(self.child.returncode)
            if hit := self.limit_hit(flag):
                return hit
            if until is not None and time.time() >= until:
                return None
            time.sleep(0.5)

    def stop(self) -> None:
        self.child.send_signal(signal.SIGTERM)
        try:
            self.child.wait(STOP_WAIT_S)
        except subprocess.TimeoutExpired:
            self.child.kill()
            self.child.wait()
        subprocess.run(["stty", "sane"], check=False, stderr=subprocess.DEVNULL)


def plain(args: list[str]) -> None:
    os.execvp("claude", ["claude", *args])


def caller_account(r: Rotation) -> str | None:
    try:
        return account_of(r.settings.config_dir, r.dirs, r.settings.home)
    except Failed:
        return None


def first_account(r: Rotation, args: list[str]) -> str | None:
    start = r.settings.start_account
    try:
        r.accounts = read_accounts(r.settings.accounts_file)
        r.dirs = r.accounts.usable
        if start in r.dirs:
            record_pick(r.settings, start, r.dirs)
            return start
        if start:
            r.say(f"the start account {start} is not usable; starting on the account with the most room")
        if now() - load_cache(r.settings).get("updated", 0) > START_MAX_AGE:
            print("claude-tools rotate: reading account usage…", file=sys.stderr, flush=True)
        current = start_account(r.settings, r.dirs, r.model)
    except (OSError, ValueError, KeyError, TypeError, Failed) as e:
        if caller_account(r) not in r.accounts.manual:
            r.say(f"could not pick an account ({e}); running plain claude")
            plain(args)
        r.say(f"could not pick an account ({e})")
        current = None
    if r.settings.pick and not start:
        chosen = r.choose(current)
        if current and chosen is not None and chosen != current:
            drop_pick(r.settings, current)
        if chosen == "":
            raise SystemExit(0)
        if chosen and chosen != current:
            record_pick(r.settings, chosen, r.dirs)
        current = chosen or current
    if current is None:
        caller = caller_account(r)
        try:
            current = fallback_account(r.settings, r.dirs, caller, r.model)
        except (OSError, ValueError, KeyError, TypeError, Failed) as e:
            r.say(f"could not order the accounts ({e})")
            current = caller if caller not in r.accounts.manual else None
        current = current or next((n for n in r.names if n not in r.accounts.manual), None)
        if current is None and r.names:
            r.say("every account is limited, unreadable or started only by hand; "
                  "pick one in the list or set CLAUDE_TOOLS_START_ACCOUNT")
            raise SystemExit(1)
        current = current or ""
        try:
            refuse_fallback(r.settings, current)
        except Failed as e:
            r.say(str(e))
            raise SystemExit(1) from None
        r.say(f"every account is limited or unreadable; starting on {current}")
        time.sleep(1)
    return current


def restarted_message(why: str) -> str:
    return (f"{why} The restart ended the background work that Claude Code ran for this session: background shell "
            "tasks, Monitors, subagents and self-paced loops. A program that runs on its own, such as a service or a job "
            "on another machine, may still run, and a fixed-interval /loop may come back, so check for them, and run "
            "CronList, before you start one again. Before you run a command again that was running at the stop, check "
            "what it already did. Then continue where you stopped, and start again the background work you still need.")


def supervise(r: Rotation, runner: Runner, current: str, flag: Path) -> tuple[Stop, str] | int:
    stop: Stop | None = None
    wake: float | None = None
    while True:
        got = runner.wait(flag, wake)
        if isinstance(got, int):
            return got
        if got is not None:
            stop = Stop.at_limit(got)
        try:
            nxt = r.after_limit(current, got) if got else next_account(r.settings, None, r.model, current)
        except Exception as e:
            r.log(f"session {stop.session}: no move, picking the next account failed: {e!r}")
            nxt = None
        if runner.child.poll() is not None:
            continue
        if stop.continued():
            r.log(f"session {stop.session}: a prompt went in after the limit; no move")
            stop = wake = None
            continue
        if nxt and not runner.quit:
            return stop, nxt
        wake = r.wake_time(stop.session)


def run(settings: Settings, args: list[str]) -> int:
    r = Rotation(settings)
    try:
        opts, cmds = parse_help(claude_help(settings.cache / "rotate"))
    except (OSError, subprocess.SubprocessError) as e:
        r.say(f"could not read claude --help ({e}); running plain claude, without account moves")
        plain(args)
    if not interactive(args, cmds):
        plain(args)
    r.model = start_model(args, opts, settings)
    current = first_account(r, args)
    rotate_id = str(os.getpid())
    base = {**os.environ, ROTATE_ID: rotate_id}
    settings.runtime.joinpath("rotate").mkdir(parents=True, exist_ok=True)
    runner = Runner()
    argv, cwd = ["claude", *args], None
    while True:
        runner.start(argv, env_for(base, r.dirs.get(current, "")), cwd)
        moved = supervise(r, runner, current, settings.runtime / "rotate" / f"{rotate_id}-{runner.child.pid}.json")
        if isinstance(moved, int):
            return moved
        stop, nxt = moved
        session = stop.session
        if nxt == current:
            r.say(f"the usage limit of {current} has reset; resuming session {session} on it")
            message = restarted_message(f"The usage limit of your Claude account {current} has reset, so "
                                        "claude-tools rotate resumed this session on it.")
        else:
            r.say(f"{current} hit its usage limit; resuming session {session} on {nxt}")
            message = restarted_message(f"Your Claude account {current} hit its usage limit, so claude-tools rotate "
                                        f"resumed this session on the {nxt} account.")
        runner.stop()
        args = with_model(carried_args(args, opts), r.resume_model, opts)
        argv, cwd = ["claude", *args, "--resume", session, message], stop.cwd
        current = nxt


def add_parser(sub: argparse._SubParsersAction) -> None:
    sub.add_parser("rotate", add_help=False,
                   help="run claude with the account picker; move a session to another account at a usage limit")
