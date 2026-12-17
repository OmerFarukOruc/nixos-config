"""The commands of recovery-kit. README.md explains the design."""

import argparse
from collections.abc import Callable
from pathlib import Path

import keys
import kit
import page
from common import KitError
from stick import Stick, is_stick


def _arguments(words: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="recovery-kit", description="Offline recovery kits for sops files.")
    commands = parser.add_subparsers(dest="command", required=True)

    def command(name: str, text: str) -> argparse.ArgumentParser:
        return commands.add_parser(name, help=text, description=text)

    create = command("create", "make a new key and its kit on a mounted stick")
    create.add_argument("--replace", action="store_true", help="make a new kit and set the existing one aside")
    refresh = command("refresh", "copy the domain's current files to its kit, without the passphrase")
    for added in (create, refresh):
        added.add_argument("description", type=Path, help="the private description of the domain, a TOML file")
        added.add_argument("stick", type=Path, help="the folder where the stick is mounted")

    paper = command("page", "put the key of a kit on paper")
    paper.add_argument("kit", type=Path, help="the folder of the kit")
    how = paper.add_mutually_exclusive_group(required=True)
    how.add_argument("--printer", metavar="IPPS-URI", help="print on this printer, such as ipps://ADDRESS/ipp/print")
    how.add_argument("--by-hand", metavar="PDF", type=Path, help="write a page with blanks and show the key to copy")

    verify = command("verify", "test one copy alone, with no other key in reach")
    copy = verify.add_mutually_exclusive_group(required=True)
    copy.add_argument("kit", type=Path, nargs="?", help="the folder of the kit")
    copy.add_argument("--page", metavar="DESCRIPTION", type=Path, help="test the printed page of this domain instead")
    verify.add_argument(
        "--other",
        metavar="KIT-OR-DESCRIPTION",
        type=Path,
        action="append",
        default=[],
        help="another domain, whose files must stay shut, next to the other kits on the stick",
    )
    return parser.parse_args(words)


def main(words: list[str], stick_test: Callable[[str], bool] = is_stick, swaps: Path = Path("/proc/swaps")) -> int:
    """Run one command. Only the tests give another test for a stick or another list of swap areas."""
    arguments = _arguments(words)
    try:
        if arguments.command == "refresh":
            kit.refresh(arguments.description, Stick(arguments.stick, stick_test))
            return 0
        keys.protect_memory(swaps)
        match arguments.command:
            case "create":
                kit.create(arguments.description, Stick(arguments.stick, stick_test), arguments.replace)
            case "page" if arguments.printer:
                page.print_page(arguments.kit, arguments.printer)
            case "page":
                page.write_by_hand(arguments.kit, arguments.by_hand)
            case "verify":
                return kit.verify(arguments.kit, arguments.page, arguments.other)
        return 0
    except (KitError, OSError) as error:
        raise SystemExit(f"recovery-kit: {error}") from None
    except KeyboardInterrupt:
        raise SystemExit("\nrecovery-kit: stopped") from None
