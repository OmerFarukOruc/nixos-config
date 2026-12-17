"""Create, refresh and verify: what a kit holds, and the empty place where one copy is tested alone."""

import json
import shutil
import subprocess
import tempfile
from dataclasses import asdict
from datetime import datetime
from pathlib import Path
from string import Template
from typing import Any

import domain as domains
import keys
from common import BUILD, CLEAN_ENV, HERE, TOOLS, KitError, fingerprint
from domain import Domain
from stick import Staged, Stick, intact, read_kit

TOOL_NAMES = ("age", "age-keygen", "sops")


def _runtime() -> dict[str, bytes]:
    """The parts of a kit that open files: the tools and the script that runs them."""
    tools = {f"tools/{name}": (TOOLS / name).read_bytes() for name in TOOL_NAMES}
    return {"restore.sh": (HERE / "restore.sh").read_bytes(), **tools}


def _listing(files: dict[str, bytes]) -> bytes:
    return "".join(f"{name}\n" for name in files).encode()


def _not_encrypted_to(recipient: bytes, files: dict[str, bytes]) -> list[str]:
    """sops lists each recipient of a file in the clear."""
    return [name for name, content in files.items() if recipient.strip() not in content]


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


def create(description: Path, folder: Path, any_disk: bool, replace: bool) -> None:
    domain = domains.load(description)
    stick = Stick(folder, any_disk)
    files = domains.encrypted_files(domain)
    final = stick.folder / domain.name
    if final.exists():
        if not replace:
            raise KitError(
                f'{final} exists already. "recovery-kit refresh" updates its files and keeps its key; '
                "--replace makes a new key and sets the old kit aside"
            )
        read_kit(final)
    stick.check_room(_size(files))
    others = {name: (kit / "identity.age").read_bytes() for name, kit in stick.kits().items()}
    passphrase = keys.new_passphrase(domain.title, others)
    with stick.new_kit(domain.name, keep_old=True) as staged:
        identity = keys.new_identity()
        recipient = keys.recipient_of(identity)
        encrypted = keys.encrypt_identity(identity, passphrase)
        _fill(staged, domain, files, encrypted, recipient, created="")
    if keys.decrypt_identity((final / "identity.age").read_bytes(), passphrase) != identity:
        raise KitError(f"the key in {final} does not open after the write. Do not use this kit")
    print(f"The kit is in {final}. Its fingerprint is {fingerprint(recipient)}.")
    print(f"It cannot open any file yet. Add the public key in {final / 'recipient.txt'} to the files of this domain,")
    print("then run: recovery-kit refresh")


def refresh(description: Path, folder: Path, any_disk: bool, not_ready: bool) -> None:
    domain = domains.load(description)
    stick = Stick(folder, any_disk)
    files = domains.encrypted_files(domain)
    # An earlier run that was cut off may have set the kit aside.
    stick.finish_interrupted(domain.name)
    final = stick.folder / domain.name
    kit = read_kit(final)
    if kit["domain"] != domain.name:
        raise KitError(f"{final} belongs to the domain {kit['domain']}")
    identity, recipient = intact(final, "identity.age"), intact(final, "recipient.txt")
    waiting = _not_encrypted_to(recipient, files)
    if waiting and not not_ready:
        raise KitError(
            "these files are not encrypted to this kit's key, so the kit could not open them:\n  "
            + "\n  ".join(waiting)
            + "\nThe kit was not changed. Add the key to them, or copy them anyway with --not-ready"
        )
    stick.check_room(_size(files))
    with stick.new_kit(domain.name, keep_old=False) as staged:
        _fill(staged, domain, files, identity, recipient, kit["created"])
    print(f"The kit in {final} now holds {len(files)} files. Its key and passphrase are the same.")
    if waiting:
        print(f"NOT READY: it cannot open {len(waiting)} of them yet; NOT-READY.txt lists them.")


def _write_tree(folder: Path, files: dict[str, bytes]) -> Path:
    for name, content in files.items():
        path = folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
    return folder


def _alone(kit: Path, others: dict[str, Path], *arguments: str) -> int:
    """Run the kit's own restore.sh where nothing else exists: no network, no home, no Nix and no other key."""
    binds = [word for name, files in others.items() for word in ("--ro-bind", str(files), f"/other/{name}")]
    command = [
        *(BUILD["bwrap"], "--unshare-all", "--die-with-parent", "--clearenv", "--setenv", "PATH", "/bin"),
        *("--ro-bind", BUILD["busybox"], "/bin", "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp"),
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
            files = domains.encrypted_files(domain)
            parts = {**_runtime(), "files.txt": _listing(files)}
            parts |= {f"files/{name}": content for name, content in files.items()}
            kit = _write_tree(scratch / "page", parts)
            sums = subprocess.run(
                [shutil.which("sha256sum") or "sha256sum", *parts], cwd=kit, stdout=subprocess.PIPE, check=True
            )
            (kit / "SHA256SUMS").write_bytes(sums.stdout)
            name, arguments = domain.name, ("--page", "check")
            print(f'Testing the printed page of "{domain.title}" against the files of {description}.')
        else:
            assert kit is not None
            kit = kit.resolve()
            facts = read_kit(kit)
            name, arguments = facts["domain"], ("check",)
            print(f'Testing the kit "{facts["title"]}", refreshed {facts["refreshed"]}.')
            if not other_paths:
                other_paths = [path.parent for path in sorted(kit.parent.glob("[!.]*/kit.json"))]
        others = {}
        for path in other_paths:
            if path.is_dir():
                other, files_folder = read_kit(path)["domain"], path.resolve() / "files"
            else:
                described = domains.load(path)
                other = described.name
                files_folder = _write_tree(scratch / "other" / other, domains.encrypted_files(described))
            if other != name:
                others[other] = files_folder
        return _alone(kit, others, *arguments)
