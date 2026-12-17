"""What sops wrote into an encrypted file: whether it is one, and which age keys open it. It decrypts nothing."""

import json
import os
import re
import subprocess
from typing import Any

import yaml
from common import CLEAN_ENV, TOOLS, KitError

# sops picks the format by the end of the name, which can be all of it, as in ".env". Anything else is binary.
FORMATS = {".yaml": "yaml", ".yml": "yaml", ".json": "json", ".env": "dotenv", ".ini": "ini"}
DOTENV_RECIPIENT = re.compile(rb"^sops_age__list_\d+__map_recipient=(\S+)$", re.MULTILINE)


def _format(name: str) -> str:
    return next((kind for end, kind in FORMATS.items() if name.endswith(end)), "binary")


def is_encrypted(name: str, content: bytes) -> bool:
    """Ask sops about exactly these bytes, which reach it through memory."""
    file = os.memfd_create("file")
    try:
        with os.fdopen(os.dup(file), "wb") as copy:
            copy.write(content)
        status = subprocess.run(
            [TOOLS / "sops", "filestatus", "--input-type", _format(name), f"/proc/self/fd/{file}"],
            env=CLEAN_ENV,
            pass_fds=(file,),
            capture_output=True,
            check=False,
        )
    finally:
        os.close(file)
    return not status.returncode and json.loads(status.stdout) == {"encrypted": True}


def recipients(name: str, content: bytes) -> set[str]:
    """The age keys in the file's sops metadata. A comment or a value that looks like one does not count."""
    unreadable = KitError(f"cannot read which keys open {name}")
    kind = _format(name)
    if kind == "ini":
        raise KitError(f"{name} is an .ini file, whose keys recovery-kit cannot read. Keep it as YAML, JSON or .env")
    if kind == "dotenv":
        if re.search(rb"^sops_key_groups__", content, re.MULTILINE):
            raise unreadable
        return {match.decode() for match in DOTENV_RECIPIENT.findall(content)}
    try:
        data: Any = yaml.safe_load(content) if kind == "yaml" else json.loads(content)
        metadata = data["sops"]
        if metadata.get("key_groups"):
            raise KitError(f"{name} uses key groups, so one recovery key may not be enough to open it")
        return {entry["recipient"] for entry in metadata.get("age") or []}
    except (yaml.YAMLError, ValueError, KeyError, TypeError, AttributeError):
        raise unreadable from None
