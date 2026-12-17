"""The printed page: the bare key as text and QR code, and how to open the files with nothing else at hand."""

import hashlib
import ipaddress
import os
import subprocess
import textwrap
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import keys
import segno
from common import BUILD, CLEAN_ENV, HERE, KitError
from stick import read_kit

PREFIX = "AGE-SECRET-KEY-PQ-1"
WIDTH, HEIGHT, MARGIN = 595, 842, 45
FONTS = {"text": "Helvetica", "bold": "Helvetica-Bold", "code": "Courier", "key": "Courier-Bold"}


def row_check(row: str) -> str:
    """The check number that restore.sh and the commands on the page compute with sha256sum."""
    return "".join(letter for letter in hashlib.sha256(row.encode()).hexdigest() if letter.isdigit())[:4]


def key_rows(identity: bytes) -> list[tuple[str, str]]:
    """The key after its fixed start, 16 characters a row, each row with its check number."""
    letters = identity.decode().strip().removeprefix(PREFIX)
    rows = [letters[start : start + 16] for start in range(0, len(letters), 16)]
    return [(" ".join(textwrap.wrap(row, 4)), row_check(row)) for row in rows]


class Sheet:
    """One A4 sheet of a PDF, written from the top down with fonts that every PDF reader has."""

    def __init__(self) -> None:
        self.y = HEIGHT - MARGIN
        self.marks: list[str] = []

    def line(self, text: str, font: str = "text", size: float = 9.5, indent: float = 0) -> None:
        self.y -= size * 1.32
        if self.y < MARGIN:
            raise KitError("the domain description is too long for one page; shorten its notes or patterns")
        escaped = text.replace("\\", r"\\").replace("(", r"\(").replace(")", r"\)")
        place = f"1 0 0 1 {MARGIN + indent} {self.y:.2f} Tm"
        self.marks.append(f"BT /{font} {size} Tf {place} ({escaped}) Tj ET")

    def text(self, text: str, indent: float = 0) -> None:
        for line in textwrap.wrap(text, 108 - int(indent / 5)):
            self.line(line, indent=indent)

    def heading(self, text: str) -> None:
        self.y -= 7
        self.line(text, "bold", 11.5)
        self.y -= 2

    def code(self, *lines: str) -> None:
        self.y -= 2
        for line in lines:
            if len(line) > 98:
                raise KitError(f"a command is too long for the page: {line}")
            self.line(line if line.startswith(" ") else f"$ {line}", "code", 8.2, 12)
        self.y -= 3

    def qr(self, content: str, size: float, top: float) -> None:
        matrix = list(segno.make(content, error="m", micro=False).matrix)
        unit = size / len(matrix)
        for row, modules in enumerate(matrix):
            for column, dark in enumerate(modules):
                if dark:
                    x, y = WIDTH - MARGIN - size + column * unit, top - (row + 1) * unit
                    self.marks.append(f"{x:.3f} {y:.3f} {unit + 0.02:.3f} {unit + 0.02:.3f} re f")

    def pdf(self) -> bytes:
        stream = "\n".join(self.marks).encode("ascii")
        # The default encoding prints ' as a curly quote, which a shell does not take.
        fonts = " ".join(
            f"/{name} << /Type /Font /Subtype /Type1 /BaseFont /{base} /Encoding /WinAnsiEncoding >>"
            for name, base in FONTS.items()
        )
        objects = [
            b"<< /Type /Catalog /Pages 2 0 R >>",
            b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {WIDTH} {HEIGHT}] /Contents 4 0 R "
            f"/Resources << /Font << {fonts} >> >> >>".encode(),
            b"<< /Length %d >>\nstream\n%s\nendstream" % (len(stream), stream),
        ]
        output, offsets = b"%PDF-1.4\n", []
        for number, content in enumerate(objects, 1):
            offsets.append(len(output))
            output += b"%d 0 obj\n%s\nendobj\n" % (number, content)
        table = b"".join(b"%010d 00000 n \n" % offset for offset in offsets)
        size = len(objects) + 1
        trailer = b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (size, len(output))
        return output + b"xref\n0 %d\n0000000000 65535 f \n%s%s" % (size, table, trailer)


def make_pdf(kit: dict[str, Any], rows: list[tuple[str, str]] | None, identity: bytes | None) -> bytes:
    """The page. Without rows it has blanks for a key that is copied by hand."""
    sheet = Sheet()
    sheet.line(f"Recovery key: {kit['title']}", "bold", 16)
    sheet.y -= 3
    sheet.line(
        "KEEP THIS PAGE SEALED. Whoever reads it can open every file of this domain. No passphrase protects it.", "bold"
    )
    sheet.line(
        "Keep it away from the recovery stick. If the seal is broken, replace the key and every secret it opens."
    )
    sheet.heading("The key")
    top = sheet.y
    sheet.line(PREFIX, "key", 13)
    for number, (row, check) in enumerate(
        rows or [("____ ____ ____ ____", "____")] * 3 + [("____ ____ __", "____")], 1
    ):
        sheet.y -= 3
        sheet.line(f"{number}  {row:<19}   check {check}", "key", 13)
    if identity:
        sheet.qr(identity.decode().strip(), 92, top)
    sheet.y -= 3
    sheet.line(f"Fingerprint of the key: {kit['fingerprint']}", "bold")
    sheet.line("The four rows never hold the letters B, I, O or the digit 1: read 8, 0 and L instead.")
    if identity:
        sheet.line(
            "The QR code holds the whole key. A phone may send what it scans to the internet, so type the key instead."
        )

    sheet.heading("With the recovery stick, when its passphrase is lost")
    sheet.text("Start any computer from a Linux live USB stick, open a terminal in the folder of this domain and run:")
    sheet.code("sh restore.sh --page check")

    sheet.heading("Without the stick and without your own computers")
    sheet.text(
        '1. Start any x86_64 computer from a Linux live USB stick, for example Ubuntu, and pick "Try". It keeps nothing '
        "on the disk. Connect it to the internet and download these into one empty folder:"
    )
    age, sops = kit["tools"]["age"], kit["tools"]["sops"]
    age_file, sops_file = f"age-v{age}-linux-amd64.tar.gz", f"sops-v{sops}.linux.amd64"
    for url in (
        f"github.com/FiloSottile/age/releases/download/v{age}/{age_file}",
        f"github.com/getsops/sops/releases/download/v{sops}/{sops_file}",
        *(
            f"{source['repository'].removeprefix('https://')}/archive/{source['branch']}.zip"
            for source in kit["sources"]
        ),
    ):
        sheet.line(url, "code", 8.2, 12)
    sheet.text(
        'A private repository needs a sign-in to GitHub first, or it answers "not found". Sign in with the owner\'s '
        "password and a recovery code."
    )
    for source in kit["sources"]:
        if source["note"]:
            sheet.text(source["note"])
    sheet.y -= 4
    sheet.text(
        "2. Disconnect from the internet. Open a terminal in that folder and unpack everything:"
    )
    sheet.code(
        f"tar xzf {age_file}; mv {sops_file} sops; chmod +x sops",
        'for zip in *.zip; do unzip -q "$zip"; done',
    )
    sheet.text(
        "3. Type the key into memory. Run these two lines as one command, then type rows 1 to 4 without the check numbers. "
        "Nothing shows while you type. Press Enter after each row and Ctrl+D at the end:"
    )
    # One chain: the key is only read when swap is off and the folder is new, private and in memory.
    sheet.code(
        'sudo swapoff -a && [ "$(stat -f -c %T /dev/shm)" = tmpfs ] && mkdir -m 700 /dev/shm/key &&',
        "  (trap 'stty echo' 0 2; stty -echo && tr -d ' ' | tr a-z A-Z > /dev/shm/key/rows)",
    )
    sheet.text(
        "4. Check what you typed. The numbers must equal the check numbers above:"
    )
    sheet.code(
        'while read -r r; do printf %s "$r" | sha256sum | tr -dc 0-9 | cut -c1-4; done < /dev/shm/key/rows',
        f"(printf {PREFIX}; tr -d '\\n' < /dev/shm/key/rows) > /dev/shm/key/key",
        "age/age-keygen -y /dev/shm/key/key | sha256sum | cut -c1-16",
    )
    sheet.text(
        "The last command must print the fingerprint. It prints an error for any wrong letter: the key has its own "
        "checksum, which catches every mistake of up to four letters."
    )
    sheet.text('To type the key again, run "rm -r /dev/shm/key" first and then step 3.')
    sheet.y -= 4
    sheet.text("5. Open a file. Repeat it for each file, with these names:")
    for source in kit["sources"]:
        folder = f"{source['repository'].rsplit('/', 1)[1]}-{source['branch'].replace('/', '-')}"
        for glob in source["files"]:
            sheet.line(f"{folder}/{glob}", "code", 8.2, 12)
    sheet.code("SOPS_AGE_KEY_FILE=/dev/shm/key/key ./sops decrypt FILE")
    sheet.text("6. Turn the computer off when you are done. That erases the key from its memory.")
    sheet.y -= 3
    sheet.line(f"Made for the kit of {kit['created'][:10]}, with age {age} and sops {sops}.", size=8)
    return sheet.pdf()


def _ipptool(printer: str, test: str, document: int | None = None) -> bool:
    command = [BUILD["ipptool"], "-T", "30", *(("-f", f"/proc/self/fd/{document}") if document else ())]
    result = subprocess.run(
        [*command, printer, HERE / "ipp" / test],
        env=CLEAN_ENV,
        pass_fds=(document,) if document else (),
        capture_output=True,
        check=False,
    )
    return result.returncode == 0


def _check_printer(printer: str) -> None:
    address = urlsplit(printer)
    try:
        local = address.hostname == "localhost" or ipaddress.ip_address(address.hostname or "").is_loopback
    except ValueError:
        local = False
    if address.scheme != "ipps" and not (address.scheme == "ipp" and local):
        raise KitError(
            "give the printer as ipps://ADDRESS/ipp/print. Plain ipp:// would send the key readable over the network"
        )
    if not _ipptool(printer, "accepts-pdf.test"):
        raise KitError(f"{printer} does not answer or does not print PDF. Nothing was sent. --by-hand works without it")


def print_page(folder: Path, printer: str) -> None:
    kit = read_kit(folder)
    _check_printer(printer)
    identity = keys.identity_of_kit(folder)
    document = os.memfd_create("page")
    with os.fdopen(document, "wb", buffering=0) as file:
        file.write(make_pdf(kit, key_rows(identity), identity))
        file.seek(0)
        if not _ipptool(printer, "print.test", document):
            raise KitError("the printer refused the page. Look at its display, and take any paper it printed")
    print("The printer has the page. It was never in a file or a print queue on this computer.")
    print("Check it with: recovery-kit verify --page DESCRIPTION")


def write_by_hand(folder: Path, blank: Path) -> None:
    """A page with blanks in a file, which is no secret, and the key on the screen until Enter."""
    kit = read_kit(folder)
    identity = keys.identity_of_kit(folder)
    try:
        with blank.open("xb") as file:
            file.write(make_pdf(kit, None, None))
    except OSError as error:
        raise KitError(f"cannot write the page: {error}") from None
    print(f"{blank} has blanks for the key and holds no secret. Print it anywhere, then copy the key into it.")
    with open("/dev/tty", "r+b", buffering=0) as terminal:
        # The second screen of a terminal has no scrollback.
        terminal.write(b"\x1b[?1049h\x1b[2J\x1b[H")
        try:
            rows = "".join(
                f"{number}  {row:<19}   check {check}\r\n" for number, (row, check) in enumerate(key_rows(identity), 1)
            )
            terminal.write(f"{PREFIX}\r\n{rows}\r\nCopy the rows by hand, then press Enter to clear them.".encode())
            terminal.readline()
        finally:
            terminal.write(b"\x1b[2J\x1b[H\x1b[?1049l")
