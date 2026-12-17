"""The whole path of recovery-kit on two synthetic domains. ci/recovery-kit.nix mounts the two sticks."""

import os
import re
import shutil
import socket
import subprocess
import threading
import time
from pathlib import Path
from typing import Self

from terminal import Terminal, without_terminal

ROOT = Path("/build/work")
STICK = Path("/build/stick")
SMALL = Path("/build/small")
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


class Watcher:
    """Everything that any process shows in its arguments and environment while this runs."""

    def __enter__(self) -> Self:
        self.seen: set[bytes] = set()
        self.running = True
        self.thread = threading.Thread(target=self._watch)
        self.thread.start()
        return self

    def _watch(self) -> None:
        while self.running:
            for process in Path("/proc").glob("[0-9]*"):
                if int(process.name) != os.getpid():
                    for name in ("cmdline", "environ"):
                        try:
                            self.seen.add((process / name).read_bytes())
                        except OSError:
                            pass
            time.sleep(0.005)

    def __exit__(self, *_: object) -> None:
        self.running = False
        self.thread.join()

    def shows(self, text: str) -> bool:
        return any(text.encode() in item for item in self.seen)


def kit_command(*arguments: str | Path) -> list[str]:
    return ["recovery-kit", *(str(argument) for argument in arguments)]


def create(domain: Domain, stick: Path, *options: str, first: str | None = None, second: str | None = None) -> Terminal:
    """Types the passphrase into recovery-kit create. HOME and TMPDIR do not exist, so it can write only to the stick."""
    command = kit_command("create", "--allow-swap", "--any-disk", *options, domain.description, stick)
    terminal = Terminal(command, {**os.environ, "HOME": "/nowhere", "TMPDIR": "/nowhere"})
    terminal.answer("New passphrase", first or PASSPHRASES[domain.name])
    if second != "":
        terminal.answer("again: ", second or first or PASSPHRASES[domain.name])
    return terminal


def refused(name: str, command: list[str], *texts: str) -> None:
    result = without_terminal(command)
    check(name, result.returncode, 1, result.stdout + result.stderr, *texts)


def verify(name: str, expected: int, *arguments: str | Path, texts: tuple[str, ...], passphrase: str) -> None:
    terminal = Terminal(kit_command("verify", "--allow-swap", *arguments))
    terminal.answer("Enter passphrase", passphrase)
    check(name, terminal.finish(), expected, terminal.text(), *texts)
    assert SECRET not in terminal.text(), "verify shows a value"
    assert passphrase not in terminal.text(), "verify shows the passphrase"


def tree(folder: Path) -> dict[str, bytes]:
    return {str(path.relative_to(folder)): path.read_bytes() for path in sorted(folder.rglob("*")) if path.is_file()}


def without_nix(*binds: str | Path, command: tuple[str, ...]) -> Terminal:
    """A computer with busybox, no Nix, no network and nothing else."""
    words = [str(word) for word in binds]
    base = ["bwrap", "--unshare-all", "--clearenv", "--setenv", "PATH", "/bin", "--ro-bind", BUSYBOX, "/bin"]
    return Terminal([*base, "--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", *words, *command])


def refusals(alpha: Domain) -> None:
    plain = alpha.repository / "secrets" / "plain.yaml"
    create_alpha = ("create", "--allow-swap")
    folder = ROOT / "not-a-mount"
    folder.mkdir()
    refused("an unmounted stick", kit_command(*create_alpha, alpha.description, folder), "nothing is mounted at")
    refused("a mount that is no stick", kit_command(*create_alpha, alpha.description, STICK), "not on a USB stick")
    refused(
        "the computer's own disk",
        kit_command(*create_alpha, "--any-disk", alpha.description, "/"),
        "own disk, not a stick",
    )
    refused("a small stick", kit_command(*create_alpha, "--any-disk", alpha.description, SMALL), "too full")
    plain.write_text("token: open\n")
    stick = kit_command(*create_alpha, "--any-disk", alpha.description, STICK)
    refused("a file without encryption", stick, "plain.yaml is not encrypted")
    plain.unlink()
    alpha.describe("secrets/*.ini")
    refused("a pattern without files", stick, "no file matches")
    alpha.describe("secrets/*")
    refused("a passphrase from no terminal", stick, "in a terminal")
    terminal = create(alpha, STICK, first="short", second="")
    check("a short passphrase", terminal.finish(), 1, terminal.text(), "at least 20")
    terminal = create(alpha, STICK, second="alpha horse battery staple two")
    check("two different passphrases", terminal.finish(), 1, terminal.text(), "differ")
    assert not tree(STICK) and not tree(SMALL), "a refusal wrote to a stick"


def make(domain: Domain) -> str:
    with Watcher() as watcher:
        terminal = create(domain, STICK)
        status = terminal.finish()
    check(f"create {domain.name}", status, 0, terminal.text(), "It cannot open any file yet")
    kit = STICK / domain.name
    passphrase = PASSPHRASES[domain.name]
    identity = run(*("age", "-d", "-j", "batchpass", kit / "identity.age"), env={"AGE_PASSPHRASE": passphrase}).strip()
    assert re.fullmatch(r"AGE-SECRET-KEY-PQ-1[A-Z0-9]{58}", identity), "identity.age holds no post-quantum key"
    assert run("age-keygen", "-y", stdin=identity) == (kit / "recipient.txt").read_text()
    assert watcher.shows("AGE_PASSPHRASE_FD="), "the watcher missed the process that gets the passphrase"
    for secret in (identity, passphrase):
        assert not watcher.shows(secret), "an argument or the environment shows a secret"
        assert secret not in terminal.text(), "the terminal shows a secret"
        assert not any(secret.encode() in content for content in tree(STICK).values()), (
            "the stick holds a readable secret"
        )
    print(f"ok: the key and passphrase of {domain.name} appear nowhere", flush=True)
    return identity


def lifecycle(alpha: Domain, beta: Domain) -> tuple[str, str]:
    identity = make(alpha)
    kit = STICK / "alpha"
    assert (kit / "NOT-READY.txt").is_file()
    verify(
        *("a kit before its key is added", 3, kit),
        texts=("NOT YET main/secrets/one.yaml", "RESULT: NOT READY"),
        passphrase=PASSPHRASES["alpha"],
    )
    result = without_terminal(kit_command("create", "--allow-swap", "--any-disk", alpha.description, STICK))
    check("an existing kit", result.returncode, 1, result.stderr, "exists already")
    terminal = create(beta, STICK, first=PASSPHRASES["alpha"])
    check("the passphrase of the other kit", terminal.finish(), 1, terminal.text(), "each kit needs its own")
    beta_identity = make(beta)

    refresh = kit_command("refresh", "--any-disk", alpha.description, STICK)
    before = tree(kit)
    refused(
        "a refresh with files the kit cannot open", refresh, "not encrypted to this kit's key", "main/secrets/one.yaml"
    )
    assert tree(kit) == before, "a refused refresh changed the kit"
    for domain in (alpha, beta):
        domain.allow((STICK / domain.name / "recipient.txt").read_text().strip())
        result = without_terminal(kit_command("refresh", "--any-disk", domain.description, STICK))
        check(
            f"refresh {domain.name} without a terminal", result.returncode, 0, result.stdout + result.stderr, "3 files"
        )
    after = tree(kit)
    assert after["identity.age"] == before["identity.age"] and "NOT-READY.txt" not in after
    assert after["files/main/secrets/one.yaml"] == (alpha.repository / "secrets/one.yaml").read_bytes()
    assert sorted(path.name for path in STICK.iterdir()) == ["alpha", "beta"], "refresh left something behind"
    verify(
        *("a ready kit", 0, kit),
        texts=("opens main/secrets/two words.json", "stays shut /other/beta/main/secrets/one.yaml", "RESULT: GOOD"),
        passphrase=PASSPHRASES["alpha"],
    )
    terminal = Terminal(kit_command("verify", "--allow-swap", kit))
    terminal.answer("Enter passphrase", PASSPHRASES["beta"])
    check("the wrong passphrase", terminal.finish(), 1, terminal.text(), "did not open this kit")
    return identity, beta_identity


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
    sums = [line for line in (kit / "SHA256SUMS").read_text().splitlines() if not line.endswith("one.yaml")]
    digest = subprocess.run(
        ["sha256sum", "files/main/secrets/one.yaml"], cwd=kit, capture_output=True, text=True, check=True
    ).stdout
    (kit / "SHA256SUMS").write_text("\n".join(sums) + "\n" + digest)
    verify(
        *("a damaged file", 1, "--other", beta.description, kit),
        texts=("FAILED main/secrets/one.yaml", "opens main/secrets/three.env"),
        passphrase=passphrase,
    )
    file.write_text(good)
    refused("a file that does not match its checksum", kit_command("verify", "--allow-swap", kit), "is damaged")
    (kit / "SHA256SUMS").unlink()
    refused("a kit without its last file", kit_command("verify", "--allow-swap", kit), "not complete")


def interrupted(alpha: Domain) -> None:
    """What a cut between the two renames of a refresh leaves: the old kit aside and the new one without its name."""
    kit = STICK / "alpha"
    before = tree(kit)
    kit.rename(STICK / ".alpha.old")
    (STICK / ".alpha.partial").mkdir()
    (STICK / ".alpha.partial" / "README.txt").write_text("half\n")
    result = without_terminal(kit_command("refresh", "--any-disk", alpha.description, STICK))
    check("a refresh after a cut", result.returncode, 0, result.stdout + result.stderr, "3 files")
    assert tree(kit)["identity.age"] == before["identity.age"]
    assert sorted(path.name for path in STICK.iterdir()) == ["alpha", "beta"]
    # The stick fills up between the look at its free space and the write.
    other = Domain("gamma")
    command = kit_command("create", "--allow-swap", "--any-disk", other.description, STICK)
    terminal = Terminal(command)
    terminal.expect("New passphrase")
    filler = STICK / "holiday.mov"
    room = os.statvfs(STICK)
    filler.write_bytes(b"\0" * (room.f_bavail * room.f_frsize - (10 << 20)))
    terminal.type("gamma silver carpet planet three\n")
    terminal.answer("again: ", "gamma silver carpet planet three")
    check("a stick that fills up", terminal.finish(), 1, terminal.text(), "the stick is full")
    filler.unlink()
    assert sorted(path.name for path in STICK.iterdir()) == ["alpha", "beta"], "a half kit stayed"


def recovery_without_nix(alpha: Domain) -> None:
    """The kit on a blank computer: open everything, then give a new computer access."""
    passphrase = PASSPHRASES["alpha"]
    blank = ROOT / "blank"
    blank.mkdir()
    binds = ("--ro-bind", STICK / "alpha", "/stick", "--bind", blank, "/home")
    terminal = without_nix(*binds, command=("sh", "-c", "[ ! -e /nix ] && sh /stick/restore.sh all /home/open"))
    terminal.answer("Enter passphrase", passphrase)
    check("restore without Nix", terminal.finish(), 0, terminal.text(), "opened /home/open/main/secrets/one.yaml")
    assert (blank / "open/main/secrets/one.yaml").read_text() == f"token: {SECRET}\n"
    assert (blank / "open/main/secrets/three.env").read_text() == f"TOKEN={SECRET}\n"

    clone = blank / "clone"
    shutil.copytree(alpha.repository, clone)
    readme = (STICK / "alpha" / "README.txt").read_text()
    commands = re.search(r"stays on that computer:\n\n(.+?)\n\n", readme, re.DOTALL)[1]
    home = ("--setenv", "HOME", "/home", "--chdir", "/stick")
    terminal = without_nix(*binds, *home, command=("sh", "-e", "-c", commands))
    assert terminal.finish() == 0, terminal.text()
    new_key = blank / ".config/sops/age/keys.txt"
    new = run("age-keygen", "-y", new_key).strip()
    (clone / ".sops.yaml").write_text(f"creation_rules:\n  - age: {','.join([*alpha.readers, new])}\n")
    command = "cd /home/clone && sh /stick/restore.sh sops updatekeys --yes secrets/one.yaml"
    terminal = without_nix(*binds, command=("sh", "-c", command))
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
    command = ("page", "--allow-swap", kit)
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
    with Watcher() as watcher:
        terminal = Terminal(kit_command(*command, "--printer", printer.uri))
        terminal.answer("Enter passphrase", passphrase)
        status = terminal.finish()
    check("print the page", status, 0, terminal.text(), "The printer has the page")
    for secret in (identity[-16:], passphrase):
        assert not watcher.shows(secret) and secret not in terminal.text(), "printing shows a secret"
    left = files() - before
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

    terminal = Terminal(kit_command("verify", "--allow-swap", "--page", alpha.description, "--other", beta.description))
    row, number = rows[0]
    terminal.answer("Row 1: ", ("Q" if row[0] != "Q" else "P") + row[1:] + number)
    terminal.expect("does not match its check number")
    for index, (row, number) in enumerate(rows, 1):
        terminal.answer(f"Row {index}: ", f"{row.lower()} {number}")
    check("verify the page", terminal.finish(), 0, terminal.text(), "opens main/secrets/one.yaml", "stays shut", "GOOD")
    page_commands(alpha, text, rows)

    blank = ROOT / "blank.pdf"
    terminal = Terminal(kit_command(*command, "--by-hand", blank))
    terminal.answer("Enter passphrase", passphrase)
    terminal.answer("then press Enter", "")
    check("a page by hand", terminal.finish(), 0, terminal.text(), "\x1b[?1049h", *(row for row, _ in rows))
    assert terminal.text().rstrip().endswith("\x1b[?1049l"), "the key stays on the screen"
    written = run("pdftotext", "-layout", blank, "-")
    assert not any(row in written for row, _ in rows) and "check ____" in written


def page_commands(alpha: Domain, text: str, rows: list[tuple[str, str]]) -> None:
    """Types the commands that the paper shows, on a computer that has only the downloads the paper names."""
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
    run(
        "git",
        "-C",
        alpha.repository,
        "archive",
        "--format=zip",
        "--prefix=alpha-main/",
        "-o",
        downloads / archive,
        "HEAD",
    )

    terminal = without_nix("--bind", downloads, "/downloads", "--chdir", "/downloads", command=("sh",))
    terminal.type("PS1='ready> '; sudo() { :; }\n")
    terminal.expect("ready> ")
    commands = [line.strip().removeprefix("$ ") for line in text.splitlines() if line.strip().startswith("$ ")]
    assert commands[0].startswith("sh restore.sh") and len(commands) == 9, commands
    for command in commands[1:]:
        terminal.expect("ready> ")
        if command.endswith("decrypt FILE"):
            command = command.removesuffix("FILE") + "alpha-main/secrets/one.yaml"
        terminal.type(command + "\n")
        if command.startswith("tr -d ' '"):
            time.sleep(0.5)
            terminal.type("AGE-SECRET-KEY-PQ-1\n" + "".join(f"{row.lower()}\n" for row, _ in rows) + "\x04")
        if command.startswith("while read"):
            for _, number in rows:
                terminal.expect(number)
        if command.startswith("age/age-keygen"):
            terminal.expect(re.search(r"Fingerprint of the key: (\w+)", text)[1])
    terminal.expect(f"token: {SECRET}")
    terminal.answer("ready> ", "exit")
    check("the commands on the paper", terminal.finish(), 0, terminal.text())


def replaced(alpha: Domain) -> None:
    old = (STICK / "alpha" / "recipient.txt").read_bytes()
    terminal = create(alpha, STICK, "--replace", first="alpha second garden window stone")
    check("replace a kit", terminal.finish(), 0, terminal.text())
    (aside,) = STICK.glob("alpha.replaced-*")
    assert (aside / "recipient.txt").read_bytes() == old != (STICK / "alpha" / "recipient.txt").read_bytes()


def main() -> None:
    ROOT.mkdir()
    os.environ["HOME"] = str(ROOT)
    alpha, beta = Domain("alpha"), Domain("beta")
    refusals(alpha)
    identity, _ = lifecycle(alpha, beta)
    bad_copies(alpha, beta)
    interrupted(alpha)
    recovery_without_nix(alpha)
    pages(alpha, beta, identity)
    replaced(alpha)


main()
