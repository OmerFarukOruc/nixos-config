"""Create, refresh and verify: what a kit holds, and the empty place where one copy is tested alone."""

import hashlib
import json
import os
import subprocess
import tempfile
from collections.abc import Iterator
from dataclasses import asdict
from datetime import datetime
from itertools import count
from pathlib import Path
from string import Template
from typing import Any

import domain as domains
import keys
import sopsfile
from common import BUILD, CLEAN_ENV, HERE, TOOL_NAMES, TOOLS, KitError, checksums, fingerprint
from domain import Domain
from stick import WORK, Staged, Stick, has_kit_name, intact, read_kit

# A folder with one of these is a kit, also when another part of it is lost.
KIT_PARTS = ("kit.json", "SHA256SUMS", "files.txt", "identity.age", "recipient.txt", "restore.sh")


def _runtime() -> dict[str, bytes]:
    """The parts of a kit that open files: the tools and the script that runs them."""
    tools = {f"tools/{name}": (TOOLS / name).read_bytes() for name in TOOL_NAMES}
    return {"restore.sh": (HERE / "restore.sh").read_bytes(), **tools}


def _listing(files: dict[str, bytes]) -> bytes:
    return "".join(f"{name}\n" for name in files).encode()


def _not_encrypted_to(recipient: bytes, files: dict[str, bytes]) -> list[str]:
    key = recipient.decode().strip()
    return [name for name, content in files.items() if key not in sopsfile.recipients(name, content)]


def _size(files: dict[str, bytes]) -> int:
    return sum(len(content) for content in [*files.values(), *_runtime().values()])


def _fill(
    staged: Staged, domain: Domain, files: dict[str, bytes], identity: bytes, recipient: bytes, created: str
) -> None:
    now = datetime.now().astimezone().isoformat(timespec="seconds")
    waiting = _not_encrypted_to(recipient, files)
    sources = []
    for source in domain.sources:
        record = {key: value for key, value in asdict(source).items() if key != "path"}
        sources.append({**record, "revision": domains.revision(source)})
    kit: dict[str, Any] = {
        "version": 1,
        "domain": domain.name,
        "title": domain.title,
        "created": created or now,
        "refreshed": now,
        "fingerprint": fingerprint(recipient),
        "tools": {name: BUILD[f"{name}Version"] for name in ("age", "sops")},
        "sources": sources,
        "notReady": waiting,
    }
    readme = Template((HERE / "kit-readme.txt").read_text()).substitute(
        title=domain.title,
        domain=domain.name,
        fingerprint=kit["fingerprint"],
        refreshed=now,
        sources="\n\n".join(
            f"{source['repository']}, branch {source['branch']}: {' '.join(source['files'])}\n"
            f"copied from commit {source['revision']}" + (f"\n{source['note']}" if source["note"] else "")
            for source in sources
        ),
        **kit["tools"],
    )
    staged.write("README.txt", readme.encode())
    staged.write("recipient.txt", recipient)
    staged.write("identity.age", identity)
    staged.write("files.txt", _listing(files))
    staged.write("kit.json", json.dumps(kit, indent=2).encode() + b"\n")
    if waiting:
        text = "THIS KIT CANNOT OPEN THESE FILES YET.\n\nThey are not encrypted to the key in recipient.txt:\n\n"
        after = "\nAdd the key to the repository, then run: recovery-kit refresh\n"
        staged.write("NOT-READY.txt", (text + "".join(f"  {name}\n" for name in waiting) + after).encode())
    for name, content in files.items():
        staged.write(f"files/{name}", content)
    for name, content in _runtime().items():
        staged.write(name, content)
    staged.finish()


def create(description: Path, stick: Stick, replace: bool) -> None:
    domain = domains.load(description)
    files = domains.encrypted_files(domain)
    stick.kits()
    stick.settle(domain.name)
    kits = stick.kits()
    final = stick.folder / domain.name
    if domain.name in kits and not replace:
        raise KitError(
            f'{final} exists already. "recovery-kit refresh" updates its files and keeps its key; '
            "--replace makes a new key and sets the old kit aside"
        )
    stick.check_room(_size(files))
    others = {name: (kit / "identity.age").read_bytes() for name, kit in kits.items()}
    passphrase = keys.new_passphrase(domain.title, others)
    with stick.new_kit(domain.name) as staged:
        identity = keys.new_identity()
        recipient = keys.recipient_of(identity)
        _fill(staged, domain, files, keys.encrypt_identity(identity, passphrase), recipient, created="")
        # Before the kit gets its name, so that a kit that does not open never takes the place of one that does.
        if keys.decrypt_identity((staged.folder / "identity.age").read_bytes(), passphrase) != identity:
            raise KitError("the key on the stick does not open with its passphrase")
    print(f"The kit is in {final}. Its fingerprint is {fingerprint(recipient)}.")
    print(f"It cannot open any file yet. Add the public key in {final / 'recipient.txt'} to the files of this domain,")
    print("then run: recovery-kit refresh")


def refresh(description: Path, stick: Stick) -> None:
    domain = domains.load(description)
    files = domains.encrypted_files(domain)
    stick.kits()
    stick.refuse_strangers(domain.name)
    # An earlier run that was cut off may have set the kit aside.
    stick.settle(domain.name)
    final = stick.folder / domain.name
    kit = read_kit(final)
    identity, recipient = intact(final, "identity.age"), intact(final, "recipient.txt")
    if waiting := _not_encrypted_to(recipient, files):
        raise KitError(
            "these files are not encrypted to this kit's key, so the kit could not open them:\n  "
            + "\n  ".join(waiting)
            + "\nThe kit was not changed. Add the key to these files, then run this again"
        )
    stick.check_room(_size(files))
    with stick.new_kit(domain.name) as staged:
        _fill(staged, domain, files, identity, recipient, kit["created"])
    print(f"The kit in {final} now holds {len(files)} files. Its key and passphrase are the same.")


def _write_files(folder: Path, files: dict[str, bytes], runtime: dict[str, bytes]) -> Path:
    """The encrypted files of a description in the form of a kit, so that the same inventory check covers them."""
    parts = {**{f"files/{name}": content for name, content in files.items()}, "files.txt": _listing(files), **runtime}
    parts["SHA256SUMS"] = checksums({name: hashlib.sha256(content).hexdigest() for name, content in parts.items()})
    for name, content in parts.items():
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
    return folder


def _neighbours(kit: Path, domain: str) -> dict[str, Path]:
    """Every kit of another domain next to this one, by its folder name. One that cannot be tested stops the test."""
    found = {}
    for path in sorted(kit.parent.iterdir()):
        if path.name.startswith(WORK) and path.name != f"{WORK}{domain}":
            raise KitError(f"a run was cut off and left {path}. Run recovery-kit refresh for that domain first")
        if path == kit or path.name.startswith(WORK) or not any(os.path.lexists(path / part) for part in KIT_PARTS):
            continue
        other = _proven_domain(path)
        if not has_kit_name(path, other):
            raise KitError(f"FAILED: {path} says that it is the domain {other}, so nothing here proves its files")
        if other == domain:
            print(f"{path.name} is another kit of the same domain, so it is not part of this test.")
        else:
            found[path.name] = path
    return found


def _proven_domain(kit: Path) -> str:
    """The domain in a kit's own description. A damaged one could hide the kit from the test."""
    domain = read_kit(kit)["domain"]
    try:
        intact(kit, "kit.json")
    except (OSError, ValueError, KitError):
        raise KitError(f"FAILED: kit.json of {kit} does not match its checksum, so its domain is unknown") from None
    return domain


def _named_others(paths: list[Path], domain: str, known: dict[str, Path], scratch: Path) -> dict[str, Path]:
    """The kits and descriptions given with --other, next to the kits that are known already."""
    others, seen = dict(known), set()
    for path in paths:
        described = None if path.is_dir() else domains.load(path)
        name = described.name if described else _proven_domain(path)
        if name == domain:
            raise KitError(f"--other {path} is the domain {domain} itself")
        if name in seen:
            raise KitError(f"--other names the domain {name} twice. Give the copy that is in use")
        seen.add(name)
        if not described and path.resolve() in others.values():
            continue
        folder = next(entry for entry in _numbered(name) if entry not in others)
        others[folder] = (
            _write_files(scratch / folder, domains.encrypted_files(described), {}) if described else path.resolve()
        )
    return others


def _numbered(name: str) -> Iterator[str]:
    yield name
    yield from (f"{name}-{number}" for number in count(2))


def _alone(kit: Path, others: dict[str, Path], scratch: Path, *arguments: str) -> int:
    """Run the kit's own restore.sh where nothing else exists: no network, no home, no Nix and no other key."""
    # restore.sh refuses swap on a disk. protect_memory has already kept this process and its children out of it.
    swaps = scratch / "swaps"
    swaps.write_text("Filename\tType\tSize\tUsed\tPriority\n")
    # A part that is lost stays away, and restore.sh reports it. identity.age never comes in.
    binds = [
        word
        for name, folder in others.items()
        for part in ("files", "files.txt", "SHA256SUMS")
        for word in ("--ro-bind-try", str(folder / part), f"/other/{name}/{part}")
    ]
    command = [
        *(BUILD["bwrap"], "--unshare-all", "--die-with-parent", "--clearenv", "--setenv", "PATH", "/bin"),
        *("--ro-bind", BUILD["busybox"], "/bin", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"),
        *("--ro-bind", str(swaps), "/proc/swaps"),
        *("--ro-bind", str(kit), "/kit", *binds, "--remount-ro", "/", "--chdir", "/"),
        *("/bin/sh", "/kit/restore.sh", *arguments, *(f"/other/{name}" for name in others)),
    ]
    return subprocess.run(command, env=CLEAN_ENV, check=False).returncode


def verify(kit: Path | None, description: Path | None, other_paths: list[Path]) -> int:
    """Test one copy: a kit folder, or the printed page of a described domain."""
    with tempfile.TemporaryDirectory() as temporary:
        scratch = Path(temporary)
        if description:
            domain = domains.load(description)
            kit = _write_files(scratch / "page", domains.encrypted_files(domain), _runtime())
            print(f'Testing the printed page of "{domain.title}" against the files of {description}.')
            others = _named_others(other_paths, domain.name, {}, scratch / "other")
            return _alone(kit, others, scratch, "--page", "check")
        assert kit is not None
        kit = kit.resolve()
        facts = read_kit(kit)
        print(f'Testing the kit "{facts["title"]}", refreshed {facts["refreshed"]}.')
        others = _named_others(other_paths, facts["domain"], _neighbours(kit, facts["domain"]), scratch / "other")
        return _alone(kit, others, scratch, "check")
