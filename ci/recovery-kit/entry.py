"""recovery-kit as the tests run it: any mounted folder counts as a stick, and the swap areas come from a file.

The installed command offers neither. FAULT lets one thing go wrong at a moment that a test cannot reach from outside.
"""

import os
import subprocess
import sys
from pathlib import Path
from typing import Any

sys.path.insert(0, os.environ["RECOVERY_KIT_LIB"])

import cli
import keys

fault, _, detail = os.environ.get("FAULT", "").partition(":")

if fault == "readable-after-check":
    # The owner opens a file for editing right after sops has looked at it.
    run = subprocess.run

    def run_then_change(command: list[Any], **options: Any) -> subprocess.CompletedProcess[Any]:
        result = run(command, **options)
        if "filestatus" in command:
            Path(detail).write_text(Path(detail + ".readable").read_text())
        return result

    subprocess.run = run_then_change

if fault == "another-key":
    encrypt = keys.encrypt_identity
    keys.encrypt_identity = lambda _, passphrase: encrypt(keys.new_identity(), passphrase)

if fault == "broken-after-rename":
    # The stick returns something else as soon as the new kit has its name.
    rename = Path.rename

    def rename_then_break(path: Path, target: Path) -> Path:
        result = rename(path, target)
        if path.name == "new":
            (target / "README.txt").write_text("something else")
        return result

    Path.rename = rename_then_break

sys.exit(cli.main(sys.argv[1:], lambda _: True, Path(os.environ["SWAPS"])))
