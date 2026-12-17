"""The secret key and its passphrase: how they are made, and how they stay out of disks, arguments and logs."""

import getpass
import os
import re
import resource
import shutil
import subprocess
import sys
import warnings
from pathlib import Path

from common import CLEAN_ENV, TOOLS, KitError

IDENTITY = re.compile(rb"^AGE-SECRET-KEY-PQ-1[A-Z0-9]{58}$", re.MULTILINE)
# Whoever finds the stick can guess without limit, so a short passphrase is no lock.
MINIMUM_PASSPHRASE = 20
SCOPED = "RECOVERY_KIT_SCOPED"


def _swap_disks() -> list[str]:
    """Swap areas that write to a disk; zram stays in memory."""
    areas = Path("/proc/swaps").read_text().splitlines()[1:]
    return [area.split()[0] for area in areas if not area.startswith("/dev/zram")]


def _never_swapped() -> bool:
    group = Path("/sys/fs/cgroup") / Path("/proc/self/cgroup").read_text().strip().removeprefix("0::/")
    limits = [folder / "memory.swap.max" for folder in (group, *group.parents)]
    return any(limit.is_file() and limit.read_text().strip() == "0" for limit in limits)


def protect_memory(allow_swap: bool) -> None:
    """Keep this process and its children out of core dumps and swap, or refuse to handle a key."""
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    disks = _swap_disks()
    if allow_swap or not disks or _never_swapped():
        return
    if SCOPED not in os.environ:
        scope = ["systemd-run", "--user", "--scope", "--quiet", "--collect", "--property=MemorySwapMax=0", "--"]
        if shutil.which(scope[0]) and not subprocess.run([*scope, "true"], capture_output=True, check=False).returncode:
            os.environ[SCOPED] = "1"
            os.execvp(scope[0], [*scope, *sys.orig_argv])
    raise KitError(
        f"this computer can write memory to {', '.join(disks)}, and so the key too. "
        'Turn swap off with "sudo swapoff -a", or accept the risk with --allow-swap'
    )


def run_age(tool: str, *arguments: str, stdin: bytes = b"", passphrase: str | None = None) -> bytes | None:
    """The output of an age tool, or None when it refuses. The passphrase goes through a pipe of its own."""
    env = dict(CLEAN_ENV)
    fds: tuple[int, ...] = ()
    if passphrase is not None:
        reader, writer = os.pipe()
        os.write(writer, passphrase.encode())
        os.close(writer)
        env["AGE_PASSPHRASE_FD"] = str(reader)
        fds = (reader,)
    try:
        result = subprocess.run(
            [TOOLS / tool, *arguments], input=stdin, env=env, pass_fds=fds, capture_output=True, check=False
        )
    finally:
        for fd in fds:
            os.close(fd)
    return None if result.returncode else result.stdout


def recipient_of(identity: bytes) -> bytes:
    recipient = run_age("age-keygen", "-y", stdin=identity)
    if not recipient or not recipient.startswith(b"age1pq1") or recipient.count(b"\n") != 1:
        raise KitError("age-keygen did not give the public key")
    return recipient


def new_identity() -> bytes:
    match = IDENTITY.search(run_age("age-keygen") or b"")
    if not match:
        raise KitError("age-keygen did not make a post-quantum key")
    return match[0] + b"\n"


def decrypt_identity(encrypted: bytes, passphrase: str) -> bytes | None:
    return run_age("age", "-d", "-j", "batchpass", stdin=encrypted, passphrase=passphrase)


def encrypt_identity(identity: bytes, passphrase: str) -> bytes:
    encrypted = run_age("age", "-e", "-j", "batchpass", stdin=identity, passphrase=passphrase)
    if not encrypted or decrypt_identity(encrypted, passphrase) != identity:
        raise KitError("age did not encrypt the key")
    return encrypted


def _ask(prompt: str) -> str:
    # Without a terminal, getpass warns and then reads with echo.
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        try:
            return getpass.getpass(prompt)
        except (getpass.GetPassWarning, EOFError):
            raise KitError("type the passphrase in a terminal; it cannot come from a file or a pipe") from None


def new_passphrase(title: str, others: dict[str, bytes]) -> str:
    """A passphrase typed twice that opens none of the other kits on the stick."""
    passphrase = _ask(f'New passphrase for "{title}" (nothing shows while you type): ')
    if len(passphrase) < MINIMUM_PASSPHRASE:
        raise KitError(f"the passphrase must have at least {MINIMUM_PASSPHRASE} characters, such as six random words")
    if _ask("The same passphrase again: ") != passphrase:
        raise KitError("the two passphrases differ; nothing was written")
    for name, encrypted in others.items():
        if decrypt_identity(encrypted, passphrase) is not None:
            raise KitError(f'this is the passphrase of the kit "{name}"; each kit needs its own')
    return passphrase


def identity_of_kit(kit: Path) -> bytes:
    """The kit's secret key, after the passphrase is typed."""
    identity = decrypt_identity((kit / "identity.age").read_bytes(), _ask("Enter passphrase (nothing shows): "))
    if identity is None:
        raise KitError("the passphrase did not open this kit")
    if recipient_of(identity) != (kit / "recipient.txt").read_bytes():
        raise KitError("the secret key and recipient.txt of this kit do not belong together")
    return identity
