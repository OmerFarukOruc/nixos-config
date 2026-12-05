from __future__ import annotations

import os
import shutil
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

ACCOUNTS_TOOL = Path("@libexec@") / "claude-accounts"


@dataclass(frozen=True)
class Settings:
    home: Path
    data: Path
    cache: Path
    state: Path
    config: Path
    runtime: Path
    xdg_runtime: Path | None
    herdr: str
    herdr_session: str
    herdr_socket: str
    herdr_pane: str
    config_dir: str
    codex_home: str
    pick: bool
    start_account: str
    env_model: str
    color: bool

    @classmethod
    def from_env(cls, env: Mapping[str, str]) -> Settings:
        home = Path.home()
        state = Path(env.get("CLAUDE_TOOLS_STATE") or home / ".local/state/claude-tools")
        config = home / ".config/claude-tools"
        return cls(
            home=home,
            data=Path(env.get("CLAUDE_TOOLS_DATA") or config),
            cache=Path(env.get("CLAUDE_TOOLS_CACHE") or home / ".cache/claude-tools"),
            state=state,
            config=config,
            runtime=Path(env.get("XDG_RUNTIME_DIR") or f"/tmp/claude-tools-{os.getuid()}") / "claude-tools",
            xdg_runtime=Path(xdg) if (xdg := env.get("XDG_RUNTIME_DIR")) else None,
            herdr=shutil.which("herdr") or "/usr/local/bin/herdr",
            herdr_session=env.get("CLAUDE_TOOLS_HERDR_SESSION", ""),
            herdr_socket=env.get("HERDR_SOCKET_PATH", ""),
            herdr_pane=env.get("HERDR_PANE_ID", ""),
            config_dir=env.get("CLAUDE_CONFIG_DIR", ""),
            codex_home=env.get("CODEX_HOME", ""),
            pick=env.get("CLAUDE_TOOLS_PICK") != "0",
            start_account=env.get("CLAUDE_TOOLS_START_ACCOUNT", ""),
            env_model=env.get("ANTHROPIC_MODEL", ""),
            color=not env.get("NO_COLOR"),
        )

    @property
    def accounts_file(self) -> Path:
        return self.data / "accounts.json"

    @property
    def holds_file(self) -> Path:
        return self.state / "limits.json"

    @property
    def picks_file(self) -> Path:
        return self.state / "picks.json"

    @property
    def usage_cache(self) -> Path:
        return self.cache / "usage.json"

    @property
    def codex_dir(self) -> Path:
        return Path(self.codex_home or self.home / ".codex")

    @property
    def codex_models(self) -> Path:
        return self.codex_dir / "models_cache.json"

    @property
    def read_key(self) -> Path:
        return self.home / ".ssh/id_ed25519_claude_usage"
