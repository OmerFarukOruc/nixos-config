"""What every part of recovery-kit shares: its error, and the paths of the tools that Nix built."""

import hashlib
import json
from pathlib import Path

HERE = Path(__file__).parent
BUILD = json.loads((HERE / "build.json").read_text())
TOOLS = Path(BUILD["tools"])
# All that a child process gets. age finds its passphrase plugin on PATH.
CLEAN_ENV = {"PATH": str(TOOLS), "HOME": "/homeless", "LC_ALL": "C.UTF-8"}


# Every file that recovery-kit writes into a kit, apart from the encrypted ones below files/.
TOOL_NAMES = ("age", "age-keygen", "sops")
KIT_FILES = frozenset(
    ("README.txt", "recipient.txt", "identity.age", "files.txt", "kit.json", "NOT-READY.txt", "SHA256SUMS", "restore.sh")
    + tuple(f"tools/{name}" for name in TOOL_NAMES)
)


class KitError(Exception):
    """A refusal whose text tells the owner what to do."""


def fingerprint(recipient: bytes) -> str:
    """The first digits of the SHA-256 of recipient.txt, as restore.sh and the printed page show them."""
    return hashlib.sha256(recipient).hexdigest()[:16]


def checksums(digests: dict[str, str]) -> bytes:
    """SHA256SUMS for files by name, in the format of sha256sum."""
    return "".join(f"{digest}  {name}\n" for name, digest in sorted(digests.items())).encode()
