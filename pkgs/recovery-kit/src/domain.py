"""The private description of one domain, and the encrypted files it names."""

import json
import re
import subprocess
import tomllib
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from common import BUILD, CLEAN_ENV, TOOLS, KitError

NAME = re.compile(r"[a-z0-9][a-z0-9-]*")


@dataclass(frozen=True)
class Source:
    name: str
    path: Path
    files: list[str]
    repository: str
    branch: str
    note: str


@dataclass(frozen=True)
class Domain:
    name: str
    title: str
    sources: list[Source]


def _text(table: dict[str, Any], key: str, where: Path, default: str | None = None) -> str:
    value = table.get(key, default)
    if not isinstance(value, str) or (not value and default is None):
        raise KitError(f'{where}: "{key}" must be a text')
    if not value.isascii() or not value.isprintable():
        raise KitError(f'{where}: "{key}" must be one line of plain ASCII, so that the page can show it')
    return value


def load(description: Path) -> Domain:
    try:
        data = tomllib.loads(description.read_text())
    except (OSError, ValueError) as error:
        raise KitError(f"cannot read the domain description: {error}") from None
    if data.get("version") != 1:
        raise KitError(f"{description}: version must be 1")
    sources = []
    for table in data.get("source", []):
        files = table.get("files")
        if not isinstance(files, list) or not files or not all(isinstance(glob, str) for glob in files):
            raise KitError(f'{description}: "files" must list at least one pattern')
        sources.append(
            Source(
                name=_text(table, "name", description),
                path=description.parent / Path(_text(table, "path", description)).expanduser(),
                files=files,
                repository=_text(table, "repository", description).rstrip("/"),
                branch=_text(table, "branch", description, "main"),
                note=_text(table, "note", description, ""),
            )
        )
    domain = Domain(_text(data, "domain", description), _text(data, "title", description), sources)
    names = [source.name for source in sources]
    if not sources or len(set(names)) != len(names):
        raise KitError(f"{description}: give at least one [[source]], each with its own name")
    for name in [domain.name, *names]:
        if not NAME.fullmatch(name):
            raise KitError(f'{description}: the name "{name}" may hold only a-z, 0-9 and -')
    return domain


def encrypted_files(domain: Domain) -> dict[str, bytes]:
    """The domain's files by their name in the kit. One file that sops did not encrypt stops everything."""
    found: dict[str, bytes] = {}
    for source in domain.sources:
        for glob in source.files:
            matches = sorted(path for path in source.path.glob(glob) if path.is_file())
            if not matches:
                raise KitError(f'no file matches "{glob}" in {source.path}')
            for path in matches:
                status = subprocess.run(
                    [TOOLS / "sops", "filestatus", path], env=CLEAN_ENV, capture_output=True, check=False
                )
                if status.returncode or json.loads(status.stdout) != {"encrypted": True}:
                    raise KitError(f"{path} is not encrypted with sops, so it must not go on a stick")
                name = f"{source.name}/{path.relative_to(source.path)}"
                if not name.isprintable():
                    raise KitError(f"{path} has a name that files.txt cannot hold")
                found[name] = path.read_bytes()
    return found


def revision(source: Source) -> str:
    """The Git commit the files came from, or that there is none."""

    def git(*arguments: str) -> str | None:
        result = subprocess.run(
            [BUILD["git"], "-C", source.path, *arguments], capture_output=True, text=True, check=False
        )
        return None if result.returncode else result.stdout.strip()

    commit = git("rev-parse", "HEAD")
    if commit is None:
        return "not a Git repository"
    changed = git("status", "--porcelain", "--", *(f":(glob){glob}" for glob in source.files))
    return f"{commit}, with changes that are not committed" if changed else commit
