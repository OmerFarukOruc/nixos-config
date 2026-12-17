"""The mounted stick: is it the right place, and does a kit arrive on it whole or not at all."""

import ctypes
import errno
import hashlib
import json
import os
import re
import shutil
import time
from collections.abc import Callable, Generator
from contextlib import contextmanager, suppress
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from common import KitError, checksums

# Room for the file system's own records, above the size of the files.
SPARE_BYTES = 4 * 1024 * 1024
GONE = {errno.EIO, errno.ENODEV, errno.ENOENT, errno.ENXIO, errno.EROFS, errno.ESTALE, errno.ENOTDIR}
# What systems put on a new stick by themselves.
NOT_OURS = re.compile(r"System Volume Information|\.Trash-.*|lost\+found")
# A folder is only ever removed when it holds this file, which no other program writes.
MARKER = "made-by-recovery-kit"
WORK = ".recovery-kit-"
_libc = ctypes.CDLL(None, use_errno=True)


@dataclass(frozen=True)
class Mount:
    id: str
    point: Path
    options: list[str]
    source: str


def _mounts() -> list[Mount]:
    def path(field: str) -> str:
        return re.sub(r"\\([0-7]{3})", lambda match: chr(int(match[1], 8)), field)

    mounts = []
    for line in Path("/proc/self/mountinfo").read_text().splitlines():
        fields, _, rest = line.partition(" - ")
        mount_id, _, _, _, point, options, *_ = fields.split(" ")
        _, source, super_options = rest.split(" ", 2)
        mounts.append(
            Mount(mount_id, Path(path(point)), [*options.split(","), *super_options.split(",")], path(source))
        )
    return mounts


def _mounted_at(folder: Path) -> Mount | None:
    """The mount on exactly this folder. The last one hides the others."""
    return next((mount for mount in reversed(_mounts()) if mount.point == folder), None)


def _on_usb_or_removable(device: Path) -> bool:
    """Whether a block device in sysfs is a stick, also below an encrypted volume."""
    if any(part.startswith("usb") for part in device.parts):
        return True
    for folder in (device, device.parent):
        flag = folder / "removable"
        if flag.is_file() and flag.read_text().strip() == "1":
            return True
    slaves = device / "slaves"
    below = [slave.resolve() for slave in slaves.iterdir()] if slaves.is_dir() else []
    return any(_on_usb_or_removable(slave) for slave in below)


def is_stick(source: str) -> bool:
    if not source.startswith("/dev/"):
        return False
    number = os.stat(source).st_rdev
    device = Path(f"/sys/dev/block/{os.major(number)}:{os.minor(number)}")
    return device.exists() and _on_usb_or_removable(device.resolve())


def _syncfs(folder: Path) -> None:
    """Write everything to the device now, and hear about it when that fails."""
    fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
    try:
        if _libc.syncfs(fd):
            number = ctypes.get_errno()
            raise OSError(number, os.strerror(number), str(folder))
    finally:
        os.close(fd)


class Staged:
    """A kit in the work folder. It is whole once SHA256SUMS is there and everything has been read back."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.sums: dict[str, str] = {}
        self.whole = False

    def write(self, name: str, content: bytes) -> None:
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        _write(path, content)
        self.sums[name] = hashlib.sha256(content).hexdigest()

    def finish(self) -> None:
        self.write("SHA256SUMS", checksums(self.sums))
        _syncfs(self.folder)
        for name, expected in self.sums.items():
            if _read_again(self.folder / name) != expected:
                raise KitError(f"{name} reads back different from the stick: the stick is failing, use another one")
        self.whole = True


def _write(path: Path, content: bytes) -> None:
    with path.open("xb") as file:
        file.write(content)
        file.flush()
        os.fsync(file.fileno())


def _read_again(path: Path) -> str:
    """The SHA-256 of a file as the device has it now, as far as that can be asked for.

    This is best effort: the kernel may keep some of its own copy, and a stick may answer from a cache of its own.
    """
    with path.open("rb") as file:
        os.posix_fadvise(file.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def read_kit(folder: Path) -> dict[str, Any]:
    """The description in a kit's own kit.json."""
    try:
        kit = json.loads((folder / "kit.json").read_bytes())
        version, domain = kit["version"], kit["domain"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise KitError(f"{folder} is not a recovery kit, or its kit.json is damaged: {error}") from None
    if version != 1 or not isinstance(domain, str):
        raise KitError(f"{folder} was made by another version of recovery-kit")
    return kit


def _work_folder(stick: Path, domain: str) -> Path:
    return stick / f"{WORK}{domain}"


def _marker(work: Path) -> bytes:
    return f"{work.name}: recovery-kit works here and removes this folder\n".encode()


def _made_by_us(work: Path) -> bool:
    """Whether recovery-kit made this work folder. A run that was cut off at once leaves it empty or its marker short."""
    if work.is_symlink() or not work.is_dir():
        return False
    names = {path.name for path in work.iterdir()}
    marker = work / MARKER
    content = marker.read_bytes() if marker.is_file() and not marker.is_symlink() else b""
    return content == _marker(work) or (names <= {MARKER} and _marker(work).startswith(content))


class Stick:
    def __init__(self, folder: Path, stick_test: Callable[[str], bool]) -> None:
        self.folder = folder.resolve()
        mount = _mounted_at(self.folder)
        if mount is None:
            raise KitError(
                f"nothing is mounted at {self.folder}. Plug the stick in, open it once, and give its top folder"
            )
        root = _mounted_at(Path("/"))
        if self.folder == Path("/") or (root and mount.source == root.source and mount.source.startswith("/dev/")):
            raise KitError(f"{self.folder} is this computer's own disk, not a stick")
        if "ro" in mount.options:
            raise KitError(f"the stick at {self.folder} is mounted read-only")
        if not stick_test(mount.source):
            raise KitError(f"{self.folder} is not on a USB stick or another removable disk")
        self.mount = mount

    def check_present(self) -> None:
        if _mounted_at(self.folder) != self.mount:
            raise OSError(errno.ENODEV, "the stick is no longer mounted", str(self.folder))

    def check_room(self, size: int) -> None:
        room = os.statvfs(self.folder)
        free = room.f_bavail * room.f_frsize
        if free < size + SPARE_BYTES:
            raise KitError(
                f"the stick is too full: the kit needs {(size + SPARE_BYTES) >> 20} MiB and {free >> 20} are free"
            )

    def kits(self) -> dict[str, Path]:
        """The folder of each kit by its name. Anything else on the stick means that it may be the wrong stick."""
        kits, unknown = {}, []
        for path in sorted(self.folder.iterdir()):
            if NOT_OURS.fullmatch(path.name) or (path.name.startswith(WORK) and _made_by_us(path)):
                continue
            if _is_kit(path):
                kits[path.name] = path
            else:
                unknown.append(path.name)
        if unknown:
            raise KitError(
                f"{self.folder} also holds something that is no recovery kit: {', '.join(unknown)}. "
                "Use an empty stick, or move that away first. Nothing was changed"
            )
        return kits

    def settle(self, name: str) -> None:
        """End a run for the kit NAME, also one that was cut off.

        The earlier kit gets its name back unless a whole new kit has it. Then the earlier one is set aside when it has
        another key, and removed when it has the same.
        """
        work, final = _work_folder(self.folder, name), self.folder / name
        if not os.path.lexists(work):
            return
        if not _made_by_us(work):
            raise KitError(f"{work} was not made by recovery-kit. Move it away first. Nothing was changed")
        new, old = work / "new", work / "old"
        if old.is_dir():
            if final.exists() and not new.exists() and not _is_whole(final):
                final.rename(new)
            if not final.exists():
                old.rename(final)
            elif _key_of(old) != _key_of(final):
                old.rename(self.folder / f"{name}.replaced-{time.strftime('%Y%m%d-%H%M%S')}")
            _syncfs(self.folder)
        for part in (new, old):
            if part.exists():
                shutil.rmtree(part)
        (work / MARKER).unlink(missing_ok=True)
        work.rmdir()
        _syncfs(self.folder)

    @contextmanager
    def new_kit(self, name: str) -> Generator[Staged]:
        """A folder to fill. It becomes the kit NAME when the caller is done with it, and only when it is whole."""
        final, work = self.folder / name, _work_folder(self.folder, name)
        staged = Staged(work / "new")
        ours = named = False
        try:
            self.check_present()
            self.settle(name)
            work.mkdir()
            ours = True
            _write(work / MARKER, _marker(work))
            staged.folder.mkdir()
            yield staged
            if not staged.whole:
                raise KitError("the new kit is not whole")
            self.check_present()
            if final.exists():
                final.rename(work / "old")
            staged.folder.rename(final)
            named = True
            _syncfs(self.folder)
            self.check_present()
            named = ours = False
            self.settle(name)
        except OSError as error:
            if error.errno == errno.ENOSPC:
                raise KitError("the stick is full; the kit was not written") from None
            if error.errno in GONE:
                raise KitError(
                    f"the stick was removed or is failing ({error.strerror}). The kit was not written. "
                    "Plug the stick in and run the same command again"
                ) from None
            raise KitError(f"cannot write the kit: {error}") from None
        finally:
            # On a stick that is gone this fails, and the next run does it.
            with suppress(OSError):
                if named:
                    final.rename(staged.folder)
                if ours:
                    self.settle(name)


def _is_kit(path: Path) -> bool:
    """Whether this is a kit under its own name: its domain, or where a new kit set it aside."""
    try:
        domain = read_kit(path)["domain"]
    except KitError:
        return False
    return not path.is_symlink() and bool(
        re.fullmatch(re.escape(domain) + r"(\.replaced-\d{8}-\d{6})?", path.name)
    )


def _is_whole(kit: Path) -> bool:
    try:
        lines = (kit / "SHA256SUMS").read_text().splitlines()
        return bool(lines) and all(_read_again(kit / name) == digest for digest, _, name in (line.partition("  ") for line in lines))
    except (OSError, ValueError):
        return False


def _key_of(kit: Path) -> bytes | None:
    try:
        return (kit / "recipient.txt").read_bytes()
    except OSError:
        return None


def intact(folder: Path, name: str) -> bytes:
    """One file of a kit, after a comparison with the kit's SHA256SUMS."""
    content = (folder / name).read_bytes()
    if f"{hashlib.sha256(content).hexdigest()}  {name}" not in (folder / "SHA256SUMS").read_text().splitlines():
        raise KitError(f"{folder / name} is damaged. Use the printed page, then make a new kit")
    return content
