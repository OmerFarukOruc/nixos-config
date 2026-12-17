"""The mounted stick: is it the right place, and does a kit arrive on it whole or not at all."""

import ctypes
import errno
import hashlib
import json
import os
import re
import shutil
import time
from collections.abc import Generator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from common import KitError

# Room for the file system's own records, above the size of the files.
SPARE_BYTES = 4 * 1024 * 1024
GONE = {errno.EIO, errno.ENODEV, errno.ENOENT, errno.ENXIO, errno.EROFS, errno.ESTALE, errno.ENOTDIR}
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


def _is_stick(source: str) -> bool:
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
    """A kit folder under its temporary name. Nothing counts until SHA256SUMS is there and the folder has its name."""

    def __init__(self, folder: Path) -> None:
        self.folder = folder
        self.sums: dict[str, str] = {}

    def write(self, name: str, content: bytes) -> None:
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("xb") as file:
            file.write(content)
            file.flush()
            os.fsync(file.fileno())
        self.sums[name] = hashlib.sha256(content).hexdigest()

    def read_back(self) -> None:
        """Compare every file with what was meant, from the device and not from memory."""
        for name, expected in self.sums.items():
            with (self.folder / name).open("rb") as file:
                os.posix_fadvise(file.fileno(), 0, 0, os.POSIX_FADV_DONTNEED)
                if hashlib.file_digest(file, "sha256").hexdigest() != expected:
                    raise KitError(f"{name} reads back different from the stick: the stick is failing, use another one")


class Stick:
    def __init__(self, folder: Path, any_disk: bool) -> None:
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
        if not any_disk and not _is_stick(mount.source):
            raise KitError(
                f"{self.folder} is not on a USB stick or another removable disk; --any-disk accepts it anyway"
            )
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
        """The folder of each kit on the stick, by the folder's name."""
        return {kit.parent.name: kit.parent for kit in sorted(self.folder.glob("[!.]*/kit.json"))}

    def finish_interrupted(self, name: str) -> None:
        """Undo what an earlier run left when it was cut off. A kit that had its name before has it again."""
        final, staged, old = self.folder / name, self.folder / f".{name}.partial", self.folder / f".{name}.old"
        if old.exists() and not final.exists():
            old.rename(final)
        for leftover in (staged, old):
            if leftover.exists():
                shutil.rmtree(leftover)

    @contextmanager
    def new_kit(self, name: str, keep_old: bool) -> Generator[Staged]:
        """A folder to fill. It becomes the kit NAME only when all of it is on the device."""
        final, old = self.folder / name, self.folder / f".{name}.old"
        staged = Staged(self.folder / f".{name}.partial")
        try:
            self.check_present()
            self.finish_interrupted(name)
            staged.folder.mkdir()
            yield staged
            sums = "".join(f"{digest}  {file}\n" for file, digest in sorted(staged.sums.items()))
            staged.write("SHA256SUMS", sums.encode())
            _syncfs(self.folder)
            staged.read_back()
            self.check_present()
            if final.exists():
                if keep_old:
                    old = self.folder / f"{name}.replaced-{time.strftime('%Y%m%d-%H%M%S')}"
                final.rename(old)
            staged.folder.rename(final)
            _syncfs(self.folder)
            self.check_present()
            if not keep_old and old.exists():
                shutil.rmtree(old)
                _syncfs(self.folder)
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
            if self.folder.is_dir():
                shutil.rmtree(staged.folder, ignore_errors=True)


def read_kit(folder: Path) -> dict[str, Any]:
    """The description in a kit's own kit.json."""
    try:
        kit = json.loads((folder / "kit.json").read_bytes())
    except (OSError, ValueError) as error:
        raise KitError(f"{folder} is not a recovery kit: {error}") from None
    if kit.get("version") != 1:
        raise KitError(f"{folder} was made by another version of recovery-kit")
    return kit


def intact(folder: Path, name: str) -> bytes:
    """One file of a kit, after a comparison with the kit's SHA256SUMS."""
    content = (folder / name).read_bytes()
    if f"{hashlib.sha256(content).hexdigest()}  {name}" not in (folder / "SHA256SUMS").read_text().splitlines():
        raise KitError(f"{folder / name} is damaged. Use the printed page, then make a new kit")
    return content
