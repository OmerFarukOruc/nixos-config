"""The whole path of recovery-kit on two synthetic domains. ci/recovery-kit.nix mounts the two sticks."""

import hashlib
import os
import re
import shutil
import socket
import subprocess
import time
from collections.abc import Callable, Generator
from contextlib import contextmanager
from pathlib import Path

from terminal import Terminal, without_terminal

ROOT = Path("/build/work")
STICK = Path("/build/stick")
SMALL = Path("/build/small")
# The command with the two things that the installed one does not offer. See entry.py.
KIT = [os.environ["KIT_PYTHON"], "-I", "-B", str(Path(__file__).parent / "entry.py")]
SWAPS = ROOT / "swaps"
DISK_SWAPS = ROOT / "disk-swaps"
# What systems leave on a new stick.
SYSTEM_FOLDERS = ("System Volume Information", ".Trash-1000", "lost+found")
BUSYBOX = os.environ["BUSYBOX"]
PASSPHRASES = {"alpha": "alpha horse battery staple one", "beta": "beta copper window marble two"}
SECRET = "synthetic-value-7f3a"


def run(*command: str | Path, env: dict[str, str] | None = None, stdin: str = "") -> str:
    result = subprocess.run(
        command, env={**os.environ, **(env or {})}, input=stdin, capture_output=True, text=True, check=False
    )
    assert result.returncode == 0, f"{command}: {result.stdout}{result.stderr}"
    return result.stdout


def check(name: str, status: int, expected: int, shown: str, *texts: str) -> None:
    assert status == expected, f"{name}: exit {status} instead of {expected}\n{shown}"
    flat = " ".join(shown.split())
    for text in texts:
        assert text in flat, f"{name}: nothing shows {text!r}\n{shown}"
    print(f"ok: {name}", flush=True)


class Domain:
    """A repository with three encrypted files, whose only reader is an administrator."""

    def __init__(self, name: str) -> None:
        self.name = name
        self.repository = ROOT / f"{name}-repository"
        (self.repository / "secrets").mkdir(parents=True)
        self.admin = ROOT / f"{name}-admin.key"
        self.admin.write_text(run("age-keygen"))
        self.readers = [run("age-keygen", "-y", self.admin).strip()]
        for file, content in (
            ("one.yaml", f"token: {SECRET}\n"),
            ("two words.json", f'{{"token": "{SECRET}"}}\n'),
            ("three.env", f"TOKEN={SECRET}\n"),
        ):
            self.add(file, content)
        run("git", "-C", self.repository, "init", "--quiet", "--initial-branch=main")
        self.commit()
        self.description = ROOT / f"{name}.toml"
        self.describe("secrets/*")

    def add(self, file: str, content: str) -> None:
        path = self.repository / "secrets" / file
        path.write_text(content)
        run("sops", "encrypt", "--in-place", "--age", ",".join(self.readers), path)

    def commit(self) -> None:
        identity = ("-c", "user.name=owner", "-c", "user.email=owner@example.invalid")
        run("git", "-C", self.repository, "add", "--all")
        run("git", "-C", self.repository, *identity, "commit", "--quiet", "--message", "secrets")

    def describe(self, glob: str) -> None:
        self.description.write_text(
            f'version = 1\ndomain = "{self.name}"\ntitle = "Synthetic {self.name}"\n\n[[source]]\nname = "main"\n'
            f'path = "{self.repository.name}"\nfiles = ["{glob}"]\n'
            f'repository = "https://github.com/example/{self.name}"\nnote = "Sign in as the example owner."\n'
        )

    def allow(self, recipient: str) -> None:
        """What an administrator does: every file gets the new reader."""
        self.readers.append(recipient)
        for path in (self.repository / "secrets").iterdir():
            run(
                "sops", "rotate", "--in-place", "--add-age", recipient, path, env={"SOPS_AGE_KEY_FILE": str(self.admin)}
            )
        self.commit()


class Traced:
    """A command, and the arguments and environment of every program that it starts."""

    def __init__(self, command: list[str]) -> None:
        self.log = ROOT / "programs"
        self.command = ["strace", "-f", "-v", "-s", "5000", "-e", "trace=execve", "-o", str(self.log), *command]

    def shows(self, text: str) -> bool:
        return text in self.log.read_text()


def kit_command(*arguments: str | Path) -> list[str]:
    return [*KIT, *(str(argument) for argument in arguments)]


def create(
    domain: Domain,
    *options: str,
    first: str | None = None,
    second: str | None = None,
    env: dict[str, str] | None = None,
    trace: Callable[[list[str]], list[str]] = list,
) -> Terminal:
    """Types the passphrase into recovery-kit create. HOME and TMPDIR do not exist, so it can write only to the stick."""
    command = trace(kit_command("create", *options, domain.description, STICK))
    terminal = Terminal(command, {**os.environ, "HOME": "/nowhere", "TMPDIR": "/nowhere", **(env or {})})
    terminal.answer("New passphrase", first or PASSPHRASES[domain.name])
    if second != "":
        terminal.answer("again: ", second or first or PASSPHRASES[domain.name])
    return terminal


def refresh(name: str, domain: Domain) -> None:
    result = without_terminal(kit_command("refresh", domain.description, STICK))
    check(name, result.returncode, 0, result.stdout + result.stderr, "files. Its key and passphrase are the same")


def refused(name: str, command: list[str], *texts: str) -> None:
    result = without_terminal(command)
    check(name, result.returncode, 1, result.stdout + result.stderr, *texts)


def verify(name: str, expected: int, *arguments: str | Path, texts: tuple[str, ...], passphrase: str) -> None:
    terminal = Terminal(kit_command("verify", *arguments))
    terminal.answer("Enter passphrase", passphrase)
    check(name, terminal.finish(), expected, terminal.text(), *texts)
    assert SECRET not in terminal.text(), "verify shows a value"
    assert passphrase not in terminal.text(), "verify shows the passphrase"


def tree(folder: Path) -> dict[str, bytes]:
    return {str(path.relative_to(folder)): path.read_bytes() for path in sorted(folder.rglob("*")) if path.is_file()}


def on_stick() -> list[str]:
    return sorted(path.name for path in STICK.iterdir() if path.name not in SYSTEM_FOLDERS)


@contextmanager
def stick_put_back() -> Generator[None]:
    """Afterwards the stick holds what it held before."""
    saved = ROOT / "saved"
    shutil.copytree(STICK, saved)
    try:
        yield
    finally:
        for path in STICK.iterdir():
            shutil.rmtree(path) if path.is_dir() else path.unlink()
        shutil.copytree(saved, STICK, dirs_exist_ok=True)
        shutil.rmtree(saved)


def without_nix(*binds: str | Path, command: tuple[str, ...], swaps: Path = SWAPS) -> list[str]:
    """A computer with busybox, no Nix, no network and nothing else."""
    words = [str(word) for word in binds]
    base = ["bwrap", "--unshare-all", "--clearenv", "--setenv", "PATH", "/bin", "--ro-bind", BUSYBOX, "/bin"]
    system = ["--proc", "/proc", "--ro-bind", str(swaps), "/proc/swaps", "--dev", "/dev", "--tmpfs", "/tmp"]
    return [*base, *system, *words, *command]


def refusals(alpha: Domain) -> None:
    folder = ROOT / "not-a-mount"
    folder.mkdir()
    refused("an unmounted stick", kit_command("create", alpha.description, folder), "nothing is mounted at")
    refused("the computer's own disk", kit_command("create", alpha.description, "/"), "own disk, not a stick")
    refused("a small stick", kit_command("create", alpha.description, SMALL), "too full")
    installed = ["recovery-kit", "refresh", str(alpha.description), str(STICK)]
    refused("a mount that is no stick", installed, "not on a USB stick")
    for option in ("--any-disk", "--allow-swap", "--not-ready"):
        result = without_terminal([*installed, option])
        check(f"no option {option}", result.returncode, 2, result.stderr, f"unrecognized arguments: {option}")

    on_the_stick = kit_command("create", alpha.description, STICK)
    plain = alpha.repository / "secrets" / "plain.yaml"
    plain.write_text("token: open\n")
    refused("a file without encryption", on_the_stick, "plain.yaml is not encrypted")
    plain.unlink()
    alpha.describe("secrets/*.ini")
    refused("a pattern without files", on_the_stick, "no file matches")
    alpha.describe("secrets/*")
    refused("a passphrase from no terminal", on_the_stick, "in a terminal")
    terminal = create(alpha, first="short", second="")
    check("a short passphrase", terminal.finish(), 1, terminal.text(), "at least 20")
    terminal = create(alpha, second="alpha horse battery staple two")
    check("two different passphrases", terminal.finish(), 1, terminal.text(), "differ")
    assert not on_stick() and not tree(SMALL), "a refusal wrote to a stick"


def make(domain: Domain) -> str:
    traced: list[Traced] = []

    def trace(command: list[str]) -> list[str]:
        traced.append(Traced(command))
        return traced[0].command

    terminal = create(domain, trace=trace)
    check(f"create {domain.name}", terminal.finish(), 0, terminal.text(), "It cannot open any file yet")
    kit = STICK / domain.name
    passphrase = PASSPHRASES[domain.name]
    identity = run(*("age", "-d", "-j", "batchpass", kit / "identity.age"), env={"AGE_PASSPHRASE": passphrase}).strip()
    assert re.fullmatch(r"AGE-SECRET-KEY-PQ-1[A-Z0-9]{58}", identity), "identity.age holds no post-quantum key"
    assert run("age-keygen", "-y", stdin=identity) == (kit / "recipient.txt").read_text()
    assert traced[0].shows("AGE_PASSPHRASE_FD="), "the trace misses the program that gets the passphrase"
    for secret in (identity, passphrase):
        assert not traced[0].shows(secret), "an argument or the environment shows a secret"
        assert secret not in terminal.text(), "the terminal shows a secret"
        assert not any(secret.encode() in content for content in tree(STICK).values()), (
            "the stick holds a readable secret"
        )
    print(f"ok: the key and passphrase of {domain.name} appear nowhere", flush=True)
    return identity


def lifecycle(alpha: Domain, beta: Domain) -> str:
    identity = make(alpha)
    kit = STICK / "alpha"
    assert (kit / "NOT-READY.txt").is_file()
    verify(
        *("a kit before its key is added", 3, kit),
        texts=("NOT YET main/secrets/one.yaml", "RESULT: NOT READY"),
        passphrase=PASSPHRASES["alpha"],
    )
    refused("an existing kit", kit_command("create", alpha.description, STICK), "exists already")
    terminal = create(beta, first=PASSPHRASES["alpha"])
    check("the passphrase of the other kit", terminal.finish(), 1, terminal.text(), "each kit needs its own")
    make(beta)

    before = tree(kit)
    refused(
        *("a refresh with files the kit cannot open", kit_command("refresh", alpha.description, STICK)),
        *("not encrypted to this kit's key", "main/secrets/one.yaml", "two words.json", "three.env"),
    )
    assert tree(kit) == before, "a refused refresh changed the kit"
    for domain in (alpha, beta):
        domain.allow((STICK / domain.name / "recipient.txt").read_text().strip())
        refresh(f"refresh {domain.name} without a terminal", domain)
    after = tree(kit)
    assert after["identity.age"] == before["identity.age"] and "NOT-READY.txt" not in after
    assert after["files/main/secrets/one.yaml"] == (alpha.repository / "secrets/one.yaml").read_bytes()
    assert on_stick() == ["alpha", "beta"], "refresh left something behind"
    verify(
        *("a ready kit", 0, kit),
        texts=("opens main/secrets/two words.json", "stays shut /other/beta main/secrets/one.yaml", "RESULT: GOOD"),
        passphrase=PASSPHRASES["alpha"],
    )
    terminal = Terminal(kit_command("verify", kit))
    terminal.answer("Enter passphrase", PASSPHRASES["beta"])
    check("the wrong passphrase", terminal.finish(), 1, terminal.text(), "did not open this kit")
    return identity


def reseal(kit: Path) -> None:
    """New checksums over what the kit holds now."""
    sums = kit / "SHA256SUMS"
    sums.unlink(missing_ok=True)
    names = sorted(str(path.relative_to(kit)) for path in kit.rglob("*") if path.is_file())
    sums.write_text(subprocess.run(["sha256sum", *names], cwd=kit, capture_output=True, text=True, check=True).stdout)


def bad_copies(alpha: Domain, beta: Domain) -> None:
    kit = ROOT / "copy" / "alpha"
    shutil.copytree(STICK / "alpha", kit)
    passphrase = PASSPHRASES["alpha"]
    verify("a copy without another domain", 3, kit, texts=("NOT TESTED",), passphrase=passphrase)
    mixed = Domain("mixed")
    mixed.allow((kit / "recipient.txt").read_text().strip())
    verify(
        *("a file of another domain that opens", 1, "--other", mixed.description, kit),
        texts=("belongs to another domain, but this kit opens it", "RESULT: FAILED"),
        passphrase=passphrase,
    )
    # A damaged file with a matching checksum: only opening it can show the damage.
    file = kit / "files/main/secrets/one.yaml"
    good = file.read_text()
    file.write_text(re.sub(r"(token: ENC\[AES256_GCM,data:)(.)", lambda m: m[1] + ("B" if m[2] == "A" else "A"), good))
    reseal(kit)
    verify(
        *("a damaged file", 1, "--other", beta.description, kit),
        texts=("FAILED main/secrets/one.yaml", "opens main/secrets/three.env"),
        passphrase=passphrase,
    )
    file.write_text(good)
    refused("a file that does not match its checksum", kit_command("verify", kit), "is damaged")
    (kit / "SHA256SUMS").unlink()
    refused("a kit without its last file", kit_command("verify", kit), "not complete")
    shutil.rmtree(kit)


def mislabelled_kit(alpha: Domain) -> None:
    """A kit that calls itself the tested domain would stay out of the test, although the tested key opens its file."""
    with stick_put_back():
        kit, leaking, third = STICK / "alpha", STICK / "beta", STICK / "gamma"
        shutil.copytree(leaking, third)
        good = (leaking / "kit.json").read_text()
        (third / "kit.json").write_text(good.replace('"domain": "beta"', '"domain": "gamma"'))
        reseal(third)
        shutil.copy(alpha.repository / "secrets/one.yaml", leaking / "files/main/secrets/shared.yaml")
        with (leaking / "files.txt").open("a") as listing:
            listing.write("main/secrets/shared.yaml\n")
        reseal(leaking)
        verify(
            *("the leak of a second kit", 1, kit),
            texts=("FAILED /other/beta main/secrets/shared.yaml", "stays shut /other/gamma"),
            passphrase=PASSPHRASES["alpha"],
        )
        (leaking / "kit.json").write_text(good.replace('"domain": "beta"', '"domain": "alpha"'))
        for name, text in (
            ("a kit whose domain is damaged", "FAILED: kit.json of /build/stick/beta does not match its checksum"),
            ("a kit under the name of another domain", "FAILED: /build/stick/beta says that it is the domain alpha"),
        ):
            terminal = Terminal(kit_command("verify", kit))
            try:
                terminal.answer("Enter passphrase", PASSPHRASES["alpha"])
            except AssertionError:
                pass
            check(name, terminal.finish(), 1, terminal.text(), text)
            assert "GOOD" not in terminal.text()
            reseal(leaking)


def lost_files(alpha: Domain, beta: Domain) -> None:
    """A copy whose list, files and checksums disagree is never GOOD, whether it is the tested one or the other."""
    pair = ROOT / "pair"
    shutil.copytree(STICK, pair)
    kit, other = pair / "alpha", pair / "beta"
    passphrase = PASSPHRASES["alpha"]
    disagree = "do not name the same files"
    lost = other / "files/main/secrets/one.yaml"
    lost.rename(ROOT / "kept")
    verify("another kit that lost a file", 1, kit, texts=(f"of /other/beta {disagree}", "FAILED"), passphrase=passphrase)
    (ROOT / "kept").rename(lost)
    description = other / "kit.json"
    description.rename(ROOT / "kept")
    refused("another kit that lost its description", kit_command("verify", kit), "its kit.json is damaged")
    (ROOT / "kept").rename(description)

    listing = kit / "files.txt"
    names = listing.read_text()
    for name, content in (
        ("a file that the list leaves out", names.replace("main/secrets/one.yaml\n", "")),
        ("an empty list", ""),
        ("a list that names a file twice", names + "main/secrets/one.yaml\n"),
    ):
        listing.write_text(content)
        reseal(kit)
        refused(name, kit_command("verify", kit), disagree, "RESULT: FAILED")
    for path in (kit / "files").rglob("*.*"):
        path.unlink()
    listing.write_text("")
    reseal(kit)
    refused("a kit without files", kit_command("verify", kit), disagree, "RESULT: FAILED")
    shutil.rmtree(pair)


def replaced_kits(alpha: Domain, beta: Domain) -> None:
    """After a replacement both kits of the other domain count, and the one in use cannot hide behind the older one."""
    passphrase = PASSPHRASES["alpha"]
    kit = STICK / "alpha"
    with stick_put_back():
        terminal = create(beta, "--replace", first="beta second garden window stone")
        check("replace a kit", terminal.finish(), 0, terminal.text())
        (aside,) = STICK.glob("beta.replaced-*")
        new = (STICK / "beta" / "recipient.txt").read_text().strip()
        assert (aside / "recipient.txt").read_text().strip() != new
        beta.allow(new)
        # Only the kit in use has the file that the first domain's key opens as well.
        readers = list(beta.readers)
        beta.readers.append((kit / "recipient.txt").read_text().strip())
        beta.add("shared.yaml", f"token: {SECRET}\n")
        refresh("refresh the new kit", beta)
        verify(
            *("a leak in the kit that is in use", 1, kit),
            texts=(
                "FAILED /other/beta main/secrets/shared.yaml belongs to another domain, but this kit opens it",
                f"stays shut /other/{aside.name} main/secrets/one.yaml",
            ),
            passphrase=passphrase,
        )
        beta.readers = readers
        (beta.repository / "secrets" / "shared.yaml").unlink()
        refresh("refresh without the leak", beta)
        verify(
            *("both kits of another domain", 0, kit),
            texts=(
                "stays shut /other/beta main/secrets/one.yaml",
                f"stays shut /other/{aside.name} main/secrets/one.yaml",
            ),
            passphrase=passphrase,
        )
        verify(
            *("a kit next to its older one", 0, STICK / "beta"),
            texts=(f"{aside.name} is another kit of the same domain", "stays shut /other/alpha"),
            passphrase="beta second garden window stone",
        )
    twice = kit_command("verify", "--other", beta.description, "--other", STICK / "beta", kit)
    refused("one domain given twice", twice, "names the domain beta twice")
    itself = kit_command("verify", "--other", alpha.description, kit)
    refused("the tested domain as another one", itself, "is the domain alpha itself")


def unrelated_contents(alpha: Domain) -> None:
    """Nothing that recovery-kit did not write is ever removed, whatever its name is."""
    gamma = Domain("gamma")
    command = kit_command("create", gamma.description, STICK)
    again = kit_command("refresh", alpha.description, STICK)
    with stick_put_back():
        photo = STICK / "holiday.jpg"
        photo.write_text("photo")
        refused("a stick with other files", command, "holds something that is no recovery kit: holiday.jpg")
        photo.unlink()
        (STICK / "backup").mkdir()
        shutil.copy(STICK / "alpha" / "kit.json", STICK / "backup")
        refused("a kit under another name", command, "no recovery kit: backup")
        shutil.rmtree(STICK / "backup")
        for name in (".alpha.partial", ".alpha.old", ".recovery-kit-gamma", ".recovery-kit-alpha"):
            photo = STICK / name / "new" / "holiday.jpg"
            photo.parent.mkdir(parents=True)
            photo.write_text("photo")
            before = tree(STICK)
            refused(f"a folder {name} of someone else", command, f"no recovery kit: {name}")
            refused(f"a refresh next to a folder {name}", again, f"no recovery kit: {name}")
            assert tree(STICK) == before, f"{name} was changed"
            shutil.rmtree(STICK / name)
        assert on_stick() == ["alpha", "beta"]
        refresh("a refresh after all that", alpha)
    print("ok: what others wrote stays", flush=True)


def strangers_at(alpha: Domain, *names: str) -> None:
    """A refresh removes the earlier copy of the kit, so it refuses a file that it did not write."""
    with stick_put_back():
        for name in names:
            photo = STICK / name
            photo.parent.mkdir(exist_ok=True)
            photo.write_text("photo")
            before = tree(STICK)
            command = kit_command("refresh", alpha.description, STICK)
            refused(f"a refresh that finds {name}", command, name, "Move it away" if "/" in name else "move that away")
            assert tree(STICK) == before, f"a refused refresh changed the stick that holds {name}"
            photo.unlink()


def recipient_elsewhere(alpha: Domain) -> None:
    """A file that only mentions the kit's key is not encrypted to it."""
    before = tree(STICK / "alpha")
    recipient = (STICK / "alpha" / "recipient.txt").read_text().strip()
    readers, alpha.readers = alpha.readers, alpha.readers[:1]
    for name, content in (
        ("note.yaml", f"note_unencrypted: {recipient}\n"),
        ("note.json", f'{{"note_unencrypted": "{recipient}"}}\n'),
        ("note.env", f"note_unencrypted={recipient}\n"),
    ):
        alpha.add(name, content)
        assert recipient in (alpha.repository / "secrets" / name).read_text()
        refused(
            *(f"a key that {name} only mentions", kit_command("refresh", alpha.description, STICK)),
            *("not encrypted to this kit's key", name),
        )
        (alpha.repository / "secrets" / name).unlink()
    alpha.readers = readers
    assert tree(STICK / "alpha") == before, "a refused refresh changed the kit"


def changed_source() -> None:
    """A file that turns readable between the look at it and the copy."""
    delta = Domain("delta")
    source = delta.repository / "secrets" / "one.yaml"
    encrypted = source.read_bytes()
    source.with_name("one.yaml.readable").write_text(f"token: {SECRET}\n")
    delta.describe("secrets/*.yaml")
    with stick_put_back():
        fault = {"FAULT": f"readable-after-check:{source}"}
        terminal = create(delta, first="delta paper window candle four", env=fault)
        check("a source that changes after the check", terminal.finish(), 0, terminal.text())
        assert SECRET in source.read_text(), "the source did not change"
        assert (STICK / "delta/files/main/secrets/one.yaml").read_bytes() == encrypted, "other bytes were copied"
        assert not any(SECRET.encode() in content for content in tree(STICK).values()), "the stick holds a value"


def failed_replacement(alpha: Domain) -> None:
    """A new kit whose key does not open never takes the name of the one that does."""
    before = tree(STICK)
    terminal = create(alpha, "--replace", first="alpha second garden window stone", env={"FAULT": "another-key"})
    check("a new kit that does not open", terminal.finish(), 1, terminal.text(), "does not open")
    assert tree(STICK) == before, "the earlier kit is not back in place"


def broken_after_rename(alpha: Domain) -> None:
    """The stick fails once the new kit has its name: the command says so, and the earlier kit is back."""
    before = tree(STICK)
    fault = {"FAULT": "broken-after-rename:README.txt"}
    command = kit_command("refresh", alpha.description, STICK)
    result = subprocess.run(command, env={**os.environ, **fault}, capture_output=True, text=True, check=False)
    back = ("README.txt reads back different", "The earlier kit is back in place")
    check("a refresh that breaks at the end", result.returncode, 1, result.stdout + result.stderr, *back)
    assert tree(STICK) == before, "the earlier kit is not back in place"
    terminal = create(alpha, "--replace", first="alpha second garden window stone", env=fault)
    check("a replacement that breaks at the end", terminal.finish(), 1, terminal.text(), *back)
    assert tree(STICK) == before, "the earlier kit is not back in place"
    terminal = create(Domain("zeta"), first="zeta second garden window stone", env=fault)
    check("a first kit that breaks at the end", terminal.finish(), 1, terminal.text(), back[0], "was not written")
    assert tree(STICK) == before, "a broken kit stayed"

    # Without its list the new kit cannot be told from other files. It stays, and the earlier kit has its name.
    fault = {"FAULT": "broken-after-rename:files.txt"}
    work = STICK / ".recovery-kit-alpha"
    stays = ("files.txt reads back different", "The earlier kit is back in place", f"Move {work} off the stick")
    kit = tree(STICK / "alpha")
    for name in ("refresh", "replacement"):
        if name == "refresh":
            result = subprocess.run(command, env={**os.environ, **fault}, capture_output=True, text=True, check=False)
            status, shown = result.returncode, result.stdout + result.stderr
        else:
            terminal = create(alpha, "--replace", first="alpha second garden window stone", env=fault)
            status, shown = terminal.finish(), terminal.text()
        check(f"a {name} that loses its list at the end", status, 1, shown, *stays)
        assert tree(STICK / "alpha") == kit, "the earlier kit does not have its name"
        left = tree(STICK)
        assert (work / "new/files/main/secrets/one.yaml").is_file() and not (work / "old").exists()
        refused(f"a refresh next to what the {name} left", command, stays[2])
        assert tree(STICK) == left, "a refused refresh changed the stick"
        shutil.rmtree(work)
    assert tree(STICK) == before
    refresh("a refresh after the leftover is gone", alpha)


def rows_of(identity: str) -> list[tuple[str, str]]:
    """The rows and check numbers as the page has them."""
    letters = identity.removeprefix("AGE-SECRET-KEY-PQ-1")
    rows = [letters[start : start + 16] for start in range(0, len(letters), 16)]
    return [(row, re.sub("[^0-9]", "", hashlib.sha256(row.encode()).hexdigest())[:4]) for row in rows]


def plain_dot_env() -> None:
    """A file whose whole name is .env, with the kit and with the page."""
    eta = Domain("eta")
    eta.add(".env", f"TOKEN={SECRET}\n")
    passphrase = "eta paper window candle four"
    with stick_put_back():
        check("create with .env", (terminal := create(eta, first=passphrase)).finish(), 0, terminal.text())
        kit = STICK / "eta"
        eta.allow((kit / "recipient.txt").read_text().strip())
        refresh("refresh with .env", eta)
        opens = ("opens main/secrets/.env", "RESULT: GOOD")
        verify("a kit with .env", 0, kit, texts=opens, passphrase=passphrase)
        identity = run("age", "-d", "-j", "batchpass", kit / "identity.age", env={"AGE_PASSPHRASE": passphrase})
        terminal = Terminal(kit_command("verify", "--page", eta.description, "--other", STICK / "beta"))
        for index, (row, number) in enumerate(rows_of(identity.strip()), 1):
            terminal.answer(f"Row {index}: ", f"{row} {number}")
        check("the page with .env", terminal.finish(), 0, terminal.text(), *opens)


def interrupted(alpha: Domain) -> None:
    """What cuts at different moments leave in the work folder, and a stick that fills up."""
    kit = STICK / "alpha"
    before = tree(kit)
    work = STICK / ".recovery-kit-alpha"
    marker = b".recovery-kit-alpha: recovery-kit works here and removes this folder\n"

    def left_behind(content: bytes | None) -> None:
        work.mkdir()
        if content is not None:
            (work / "made-by-recovery-kit").write_bytes(content)

    def mended(name: str, *more: str) -> None:
        refresh(name, alpha)
        assert tree(kit)["identity.age"] == before["identity.age"]
        assert on_stick() == ["alpha", *more, "beta"], on_stick()

    for name, content in (("nothing", None), ("half a marker", marker[:9])):
        left_behind(content)
        mended(f"a cut that left {name}")
    left_behind(marker)
    kit.rename(work / "old")
    (work / "new").mkdir()
    (work / "new" / "README.txt").write_text("half\n")
    mended("a cut before the new kit has its name")
    left_behind(marker)
    shutil.copytree(kit, work / "old")
    mended("a cut before the earlier kit is gone")
    left_behind(marker)
    shutil.copytree(kit, work / "old")
    (kit / "identity.age").write_bytes(b"half")
    mended("a cut that left a half kit with the name")
    left_behind(marker)
    shutil.copytree(STICK / "beta", work / "old")
    refresh("a cut before a replaced kit is aside", alpha)
    (aside,) = STICK.glob("alpha.replaced-*")
    assert tree(aside) == tree(STICK / "beta")
    shutil.rmtree(aside)

    # The stick fills up between the look at its free space and the write.
    terminal = Terminal(kit_command("create", Domain("epsilon").description, STICK))
    terminal.expect("New passphrase")
    filler = STICK / "holiday.mov"
    room = os.statvfs(STICK)
    with filler.open("wb") as file:
        os.posix_fallocate(file.fileno(), 0, room.f_bavail * room.f_frsize - (10 << 20))
    terminal.type("epsilon silver carpet planet three\n")
    terminal.answer("again: ", "epsilon silver carpet planet three")
    check("a stick that fills up", terminal.finish(), 1, terminal.text(), "the stick is full")
    filler.unlink()
    assert on_stick() == ["alpha", "beta"], "a half kit stayed"


def swap_on_a_disk(alpha: Domain) -> None:
    """No key is read while memory can go to a disk, by the command or by the kit on another computer."""
    for command in (("create", "--replace", alpha.description, STICK), ("verify", STICK / "alpha")):
        result = subprocess.run(
            kit_command(*command),
            env={**os.environ, "SWAPS": str(DISK_SWAPS)},
            stdin=subprocess.DEVNULL,
            start_new_session=True,
            capture_output=True,
            text=True,
            check=False,
        )
        name = f"{command[0]} with swap on a disk"
        check(name, result.returncode, 1, result.stderr, "can write memory to /dev/vda2", "sudo swapoff -a")
    for arguments in ("check", "--page check", "all /tmp/open", "sops --version"):
        shell = ("sh", "-c", f"sh /stick/restore.sh {arguments}")
        command = without_nix("--ro-bind", STICK / "alpha", "/stick", command=shell, swaps=DISK_SWAPS)
        result = without_terminal(command)
        shown = result.stdout + result.stderr
        check(f"restore.sh {arguments} with swap on a disk", result.returncode, 1, shown, "/dev/vda2", "sudo swapoff -a")
        assert "Row 1" not in shown and "passphrase" not in shown, shown


def recovery_without_nix(alpha: Domain) -> None:
    """The kit on a blank computer: open everything, then give a new computer access."""
    passphrase = PASSPHRASES["alpha"]
    blank = ROOT / "blank"
    blank.mkdir()
    binds = ("--ro-bind", STICK / "alpha", "/stick", "--bind", blank, "/home")
    shell = ("sh", "-c", "[ ! -e /nix ] && sh /stick/restore.sh all /home/open")
    terminal = Terminal(without_nix(*binds, command=shell))
    terminal.answer("Enter passphrase", passphrase)
    check("restore without Nix", terminal.finish(), 0, terminal.text(), "opened /home/open/main/secrets/one.yaml")
    assert (blank / "open/main/secrets/one.yaml").read_text() == f"token: {SECRET}\n"
    assert (blank / "open/main/secrets/three.env").read_text() == f"TOKEN={SECRET}\n"

    clone = blank / "clone"
    shutil.copytree(alpha.repository, clone)
    readme = (STICK / "alpha" / "README.txt").read_text()
    commands = re.search(r"stays on that computer:\n\n(.+?)\n\n", readme, re.DOTALL)[1]
    home = ("--setenv", "HOME", "/home", "--chdir", "/stick")
    terminal = Terminal(without_nix(*binds, *home, command=("sh", "-e", "-c", commands)))
    assert terminal.finish() == 0, terminal.text()
    new_key = blank / ".config/sops/age/keys.txt"
    new = run("age-keygen", "-y", new_key).strip()
    (clone / ".sops.yaml").write_text(f"creation_rules:\n  - age: {','.join([*alpha.readers, new])}\n")
    command = "cd /home/clone && sh /stick/restore.sh sops updatekeys --yes secrets/one.yaml"
    terminal = Terminal(without_nix(*binds, command=("sh", "-c", command)))
    terminal.answer("Enter passphrase", passphrase)
    check("access for a new computer", terminal.finish(), 0, terminal.text())
    opened = run("sops", "decrypt", clone / "secrets/one.yaml", env={"SOPS_AGE_KEY_FILE": str(new_key)})
    assert opened == f"token: {SECRET}\n"


def start_bus() -> None:
    """CUPS's test printer does not start without a system bus, where it looks for Avahi."""
    rules = "".join(f'<allow {rule}="*"/>' for rule in ("user", "own", "send_destination", "receive_sender"))
    policy = f'<policy context="default">{rules}</policy>'
    config = Path("/run/bus.conf")
    config.write_text(f"<busconfig><listen>unix:path=/run/bus</listen><auth>EXTERNAL</auth>{policy}</busconfig>")
    os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = "unix:path=/run/bus"
    run("dbus-daemon", f"--config-file={config}", "--fork", "--nopidfile")


class Printer:
    """CUPS's own IPP printer, which keeps what it prints."""

    def __init__(self, port: int, formats: str) -> None:
        self.folder = ROOT / f"printer-{port}"
        self.paper = self.folder / "paper"
        self.paper.mkdir(parents=True)
        keys = self.folder / "keys"
        keys.mkdir()
        self.log = (self.folder / "log").open("w+")
        self.process = subprocess.Popen(
            ["ippeveprinter", "-r", "off", "-n", "localhost", "-p", str(port), "-f", formats, "-K", keys, "-k"]
            + ["-d", self.paper, "-vv", "Synthetic"],
            stdout=self.log,
            stderr=self.log,
        )
        self.uri = f"ipps://localhost:{port}/ipp/print"
        deadline = time.monotonic() + 30
        while True:
            try:
                socket.create_connection(("localhost", port), timeout=1).close()
                return
            except OSError:
                assert time.monotonic() < deadline and self.process.poll() is None, Path(self.log.name).read_text()
                time.sleep(0.1)


def pages(alpha: Domain, beta: Domain, identity: str) -> None:
    kit = STICK / "alpha"
    passphrase = PASSPHRASES["alpha"]
    command = ("page", kit)
    refused("a printer without encryption", kit_command(*command, "--printer", "ipp://192.0.2.1/ipp/print"), "ipps://")
    start_bus()
    photo = Printer(8632, "image/jpeg")
    refused("a printer without PDF", kit_command(*command, "--printer", photo.uri), "does not print PDF")
    assert not list(photo.paper.iterdir())
    photo.process.terminate()

    printer = Printer(8631, "application/pdf")

    def files() -> set[Path]:
        places = [*Path("/build").rglob("*"), *Path("/tmp").rglob("*"), *Path("/dev/shm").rglob("*")]
        return {path for path in places if printer.folder not in path.parents}

    before = files()
    traced = Traced(kit_command(*command, "--printer", printer.uri))
    terminal = Terminal(traced.command)
    terminal.answer("Enter passphrase", passphrase)
    check("print the page", terminal.finish(), 0, terminal.text(), "The printer has the page")
    assert traced.shows("AGE_PASSPHRASE_FD="), "the trace misses the program that gets the passphrase"
    for secret in (identity[-16:], passphrase):
        assert not traced.shows(secret) and secret not in terminal.text(), "printing shows a secret"
    left = files() - before - {traced.log}
    assert not left, f"the page left files: {left}"
    printer.process.terminate()
    (pdf,) = printer.paper.glob("*.pdf")
    text = run("pdftotext", "-layout", pdf, "-")
    assert text.count("\f") == 1, "the page takes more than one sheet"
    run("pdftoppm", "-r", "200", "-png", pdf, ROOT / "page")
    (picture,) = ROOT.glob("page*.png")
    assert run("zbarimg", "--quiet", "--raw", picture).strip() == identity, "the QR code holds another text"
    rows = re.findall(r"^ *[1-4] +([A-Z0-9 ]+?) +check (\d{4})", text, re.MULTILINE)
    assert "AGE-SECRET-KEY-PQ-1" + "".join(row for row, _ in rows).replace(" ", "") == identity
    print("ok: the paper holds the key as text and as QR code", flush=True)

    terminal = Terminal(kit_command("verify", "--page", alpha.description, "--other", beta.description))
    row, number = rows[0]
    terminal.answer("Row 1: ", ("Q" if row[0] != "Q" else "P") + row[1:] + number)
    terminal.expect("does not match its check number")
    for index, (row, number) in enumerate(rows, 1):
        terminal.answer(f"Row {index}: ", f"{row.lower().replace(' ', '-')} {number}")
    check("verify the page", terminal.finish(), 0, terminal.text(), "opens main/secrets/one.yaml", "stays shut", "GOOD")
    exported_names(rows)
    page_guards(text)
    page_commands(alpha, text, rows)

    blank = ROOT / "blank.pdf"
    terminal = Terminal(kit_command(*command, "--by-hand", blank))
    terminal.answer("Enter passphrase", passphrase)
    terminal.answer("then press Enter", "")
    check("a page by hand", terminal.finish(), 0, terminal.text(), "\x1b[?1049h", *(row for row, _ in rows))
    assert terminal.text().rstrip().endswith("\x1b[?1049l"), "the key stays on the screen"
    written = run("pdftotext", "-layout", blank, "-")
    assert not any(row in written for row, _ in rows) and "check ____" in written


def exported_names(rows: list[tuple[str, str]]) -> None:
    """The caller's environment has the names that restore.sh keeps the key in, and exports every variable."""
    names = [word for name in ("key", "line", "check", "row") for word in ("--setenv", name, "theirs")]
    shell = ("sh", "-a", "/stick/restore.sh", "--page", "check")
    traced = Traced(without_nix("--ro-bind", STICK / "alpha", "/stick", *names, command=shell))
    terminal = Terminal(traced.command)
    for index, (row, number) in enumerate(rows, 1):
        terminal.answer(f"Row {index}: ", f"{row} {number}")
    check("the page with the stick", terminal.finish(), 3, terminal.text(), "opens main/secrets/one.yaml")
    assert traced.shows("SOPS_AGE_KEY_FILE="), "the trace misses sops"
    for row, _ in rows:
        assert not traced.shows(row.replace(" ", "")), "a program gets the key in its environment or arguments"
        assert row not in terminal.text(), "the terminal shows the key"


def computer(*binds: str | Path, sudo: str) -> Terminal:
    """A shell of a computer with busybox, whose sudo runs the given command."""
    terminal = Terminal(without_nix(*binds, command=("sh",)))
    # What is typed shows as well, so it must not look like the prompt.
    terminal.type(f"PS1='rea''dy> '; sudo() {{ {sudo}; }}\n")
    return terminal


def commands_of(text: str) -> list[str]:
    """The commands on the paper for a computer without the stick. A line that ends with && goes on in the next one."""
    lines = iter(line.strip() for line in text.splitlines())
    commands = []
    for line in lines:
        if line.startswith("$ "):
            while line.endswith("&&"):
                line += "\n" + next(lines)
            commands.append(line.removeprefix("$ "))
    assert commands[0].startswith("sh restore.sh"), commands
    return commands[1:]


def page_guards(text: str) -> None:
    """The page reads no key while swap stays on, or into a folder that it did not make."""
    commands = commands_of(text)
    (first,) = (number for number, command in enumerate(commands) if "swapoff" in command)
    (last,) = (number for number, command in enumerate(commands) if "tr a-z" in command)
    for name, sudo, setup in (
        ("swap stays on", "return 1", "true"),
        ("swap stays on and the folder exists", "return 1", "mkdir /dev/shm/key"),
        ("the folder exists", "true", "mkdir /dev/shm/key"),
    ):
        terminal = computer(sudo=sudo)
        for command in (setup, *commands[first : last + 1], "cat /dev/shm/key/rows"):
            terminal.expect("ready> ", seconds=20)
            terminal.type(command + "\n")
        terminal.expect("rows': No such file", seconds=20)
        terminal.answer("ready> ", "exit 0")
        check(f"the page reads no key when {name}", terminal.finish(), 0, terminal.text())


def page_commands(alpha: Domain, text: str, rows: list[tuple[str, str]]) -> None:
    """Types the commands that the paper shows, on a computer that has only the downloads the paper names."""
    commands = commands_of(text)
    (read_key,) = (command for command in commands if "tr a-z" in command)
    downloads = ROOT / "downloads"
    (downloads / "age").mkdir(parents=True)
    tools = STICK / "alpha" / "tools"
    urls = re.findall(r"^ *(github\.com/\S+)", text, re.MULTILINE)
    age, sops, archive = (url.rsplit("/", 1)[1] for url in urls)
    for name in ("age", "age-keygen"):
        shutil.copy(tools / name, downloads / "age" / name)
        (downloads / "age" / name).chmod(0o755)
    subprocess.run(["tar", "czf", age, "age"], cwd=downloads, check=True)
    shutil.rmtree(downloads / "age")
    shutil.copy(tools / "sops", downloads / sops)
    zipped = ("archive", "--format=zip", "--prefix=alpha-main/", "-o", downloads / archive, "HEAD")
    run("git", "-C", alpha.repository, *zipped)

    terminal = computer("--bind", downloads, "/downloads", "--chdir", "/downloads", sudo="[ \"$*\" = 'swapoff -a' ]")

    def typing_shows_again() -> None:
        terminal.answer("ready> ", "stty -a | grep -qw -- -echo || echo typing shows")
        terminal.expect("\r\ntyping shows")

    for command in commands:
        terminal.expect("ready> ")
        if command.endswith("decrypt FILE"):
            command = command.removesuffix("FILE") + "alpha-main/secrets/one.yaml"
        terminal.type(command + "\n")
        if command == read_key:
            terminal.wait_until_hidden(seconds=20)
            terminal.type(f"{rows[0][0].lower()}\n\x03")
            typing_shows_again()
            assert "rm -r /dev/shm/key" in text, "the page does not say how to start over"
            terminal.answer("ready> ", "rm -r /dev/shm/key")
            terminal.answer("ready> ", read_key)
            terminal.wait_until_hidden()
            terminal.type("".join(f"{row.lower()}\n" for row, _ in rows) + "\x04")
            typing_shows_again()
        if command.startswith("while read"):
            for _, number in rows:
                terminal.expect(number)
        if command.startswith("age/age-keygen"):
            terminal.expect(re.search(r"Fingerprint of the key: (\w+)", text)[1])
    terminal.expect(f"token: {SECRET}")
    terminal.answer("ready> ", "exit")
    check("the commands on the paper", terminal.finish(), 0, terminal.text())
    shown = terminal.text().lower()
    for row, _ in rows:
        assert row.lower() not in shown and row.lower().replace(" ", "") not in shown, "the terminal shows the key"


def main() -> None:
    ROOT.mkdir()
    header = "Filename\tType\tSize\tUsed\tPriority\n"
    SWAPS.write_text(header + "/dev/zram0 partition\t8388604\t0\t100\n")
    DISK_SWAPS.write_text(header + "/dev/zram0 partition\t8388604\t0\t100\n/dev/vda2 partition\t8388604\t0\t-2\n")
    os.environ |= {"HOME": str(ROOT), "SWAPS": str(SWAPS)}
    for name in SYSTEM_FOLDERS:
        (STICK / name).mkdir()
    alpha, beta = Domain("alpha"), Domain("beta")
    refusals(alpha)
    identity = lifecycle(alpha, beta)
    bad_copies(alpha, beta)
    lost_files(alpha, beta)
    mislabelled_kit(alpha)
    replaced_kits(alpha, beta)
    unrelated_contents(alpha)
    strangers_at(alpha, "holiday.jpg")
    strangers_at(alpha, "alpha/holiday.jpg", "alpha/files/main/holiday.jpg", "alpha/photos/holiday.jpg")
    recipient_elsewhere(alpha)
    changed_source()
    failed_replacement(alpha)
    broken_after_rename(alpha)
    plain_dot_env()
    interrupted(alpha)
    swap_on_a_disk(alpha)
    recovery_without_nix(alpha)
    pages(alpha, beta, identity)


if __name__ == "__main__":
    main()
