from __future__ import annotations

import subprocess
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

from claude_tools.errors import Failed
from claude_tools.settings import ACCOUNTS_TOOL
from claude_tools.store import read_json

LOGIN_KEYS = ("email", "org")


def listed_accounts(data: dict) -> dict[str, dict] | None:
    listed = data.get("accounts")
    return {n: x if isinstance(x, dict) else {} for n, x in listed.items()} if isinstance(listed, dict) else None


def registry(accounts_file: Path) -> list[str] | None:
    listed = listed_accounts(read_json(accounts_file))
    return None if listed is None else list(listed)


def manual_of(listed: dict[str, dict] | None) -> frozenset[str]:
    return frozenset(n for n, x in (listed or {}).items() if x.get("manual") is True)


def manual_accounts(accounts_file: Path) -> frozenset[str]:
    return manual_of(listed_accounts(read_json(accounts_file)))


def login_keys(entry: dict) -> dict[str, str]:
    return {k: str(entry[k]).casefold() for k in LOGIN_KEYS if entry.get(k)}


def holds_login(found: dict, want: dict) -> bool:
    keys, have = login_keys(want), login_keys(found)
    return bool(keys) and all(have.get(k) == v for k, v in keys.items())


def other_login(name: str, found: dict, listed: dict[str, dict]) -> str | None:
    want = listed.get(name) or {}
    if not found.get("email") or not login_keys(want) or holds_login(found, want):
        return None
    owners = sorted((n for n, x in listed.items() if holds_login(found, x)), key=lambda n: -len(login_keys(listed[n])))
    return f"logged in as {owners[0]}" if owners else f"logged in as {found['email']} ({found.get('org') or '?'})"


@dataclass(frozen=True)
class Accounts:
    local: dict[str, str]
    listed: list[str] | None
    manual: frozenset[str] = frozenset()

    @property
    def usable(self) -> dict[str, str]:
        return self.local if self.listed is None else {n: self.local[n] for n in self.listed if n in self.local}

    @property
    def names(self) -> list[str]:
        return list(self.local) if self.listed is None else self.listed


def read_accounts(accounts_file: Path) -> Accounts:
    try:
        out = subprocess.run([str(ACCOUNTS_TOOL), "dirs"], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        raise Failed(f"could not list the accounts: {e}") from e
    listed = listed_accounts(read_json(accounts_file))
    return Accounts(dict(line.split("\t", 1) for line in out.splitlines() if line),
                    None if listed is None else list(listed), manual_of(listed))


def accounts(accounts_file: Path) -> dict[str, str]:
    return read_accounts(accounts_file).usable


ROTATE_ID = "CLAUDE_TOOLS_ROTATE_ID"
API_KEY_VAR = "CLAUDE_TOOLS_API_KEY"
SESSION_VARS = (ROTATE_ID, API_KEY_VAR, "CLAUDE_TOOLS_START_ACCOUNT", "CLAUDE_TOOLS_PICK", "CLAUDE_TOOLS_PLAIN",
                "CLAUDE_CONFIG_DIR")


def outside_session(env: Mapping[str, str]) -> dict[str, str]:
    return {k: v for k, v in env.items() if k not in SESSION_VARS}


def env_for(base: dict, config_dir: str) -> dict:
    env = dict(base)
    env.pop("CLAUDE_CONFIG_DIR", None)
    if config_dir:
        env["CLAUDE_CONFIG_DIR"] = config_dir
    return env


def folder(config_dir: str, home: Path) -> Path:
    return Path(config_dir) if config_dir else home / ".claude"


def normalize(config_dir: str, home: Path) -> str:
    d = config_dir.rstrip("/")
    return "" if d == str(home / ".claude") else d


def account_of(config_dir: str, dirs: dict[str, str], home: Path) -> str:
    d = normalize(config_dir, home)
    for n, x in dirs.items():
        if x == d:
            return n
    raise Failed(f"CLAUDE_CONFIG_DIR={config_dir!r} is no claude-tools account")


def config_dir_of(account: str, dirs: dict[str, str]) -> str:
    if account in dirs:
        return dirs[account]
    d = account.rstrip("/")
    if d in dirs.values():
        return d
    raise Failed(f"{account!r} is no account in accounts.json with a folder here; accounts: {', '.join(dirs)}")
