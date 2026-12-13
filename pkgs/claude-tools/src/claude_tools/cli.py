from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

from claude_tools.agents import report_session
from claude_tools.commands import agent, limit_switch, rotate, usage
from claude_tools.core import register_codex
from claude_tools.errors import Failed
from claude_tools.settings import ACCOUNTS_TOOL, Settings


def parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(prog="claude-tools", description="Claude Code accounts, usage and Core agents.")
    sub = ap.add_subparsers(dest="command", required=True, metavar="COMMAND")
    sub.add_parser("accounts", add_help=False,
                   help="account folders and logins; `claude-tools accounts help` lists its commands")
    usage.add_parser(sub)
    rotate.add_parser(sub)
    limit_switch.add_parser(sub)
    agent.add_parser(sub)
    return ap


def subcommands(ap: argparse.ArgumentParser) -> dict[str, argparse.ArgumentParser] | None:
    return next((a.choices for a in ap._actions if isinstance(a, argparse._SubParsersAction)), None)


def complete_words(words: list[str]) -> list[str]:
    ap = parser()
    for w in words:
        sub = subcommands(ap)
        if not sub or w not in sub:
            break
        ap = sub[w]
    sub = subcommands(ap)
    return list(sub) if sub else [o for a in ap._actions for o in a.option_strings if o not in ("-h", "--help")]


def child_path(path: str) -> str:
    interpreter_bin = str(Path(sys.base_prefix) / "bin")
    entries = [p for p in path.split(":") if p != interpreter_bin]
    local_bin = str(Path.home() / ".local/bin")
    if local_bin not in entries:
        entries.insert(0, local_bin)
    return ":".join(entries)


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    os.environ["PATH"] = child_path(os.environ.get("PATH", ""))
    if argv == ["core-codex-launch"]:
        register_codex(os.getppid())
        return 0
    if argv[:1] == ["accounts"]:
        os.execv(ACCOUNTS_TOOL, [str(ACCOUNTS_TOOL), *argv[1:]])
    if argv[:1] == ["--complete-words"]:
        print(" ".join(complete_words(argv[1:])))
        return 0
    settings = Settings.from_env(os.environ)
    if len(argv) == 2 and argv[0] == "core-session" and argv[1] in ("claude", "codex", "opencode"):
        try:
            registered = report_session(settings, argv[1], json.load(sys.stdin))
            return int(argv[1] == "opencode" and not registered)
        except (Failed, OSError, ValueError, KeyError, TypeError):
            print("Unable to verify the Core session", file=sys.stderr)
            return int(argv[1] == "opencode")
    if argv[:1] == ["rotate"]:
        return rotate.run(settings, argv[1:])
    a = parser().parse_args(argv)
    try:
        return a.run(settings, a)
    except Failed as e:
        print(f"claude-tools {a.command}: {e}", file=sys.stderr)
        return 1
