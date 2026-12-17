"""recovery-kit: makes, refreshes and tests the offline recovery kits. README.md explains the design."""

import argparse
import sys
from pathlib import Path

import keys
import kit
import page
from common import KitError


def _arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="recovery-kit", description="Offline recovery kits for sops files.")
    commands = parser.add_subparsers(dest="command", required=True)

    def command(name: str, text: str, reads_key: bool) -> argparse.ArgumentParser:
        added = commands.add_parser(name, help=text, description=text)
        if reads_key:
            added.add_argument("--allow-swap", action="store_true", help="work although memory can reach a swap disk")
        return added

    create = command("create", "make a new key and its kit on a mounted stick", reads_key=True)
    create.add_argument("--replace", action="store_true", help="make a new kit and set the existing one aside")
    refresh = command("refresh", "copy the domain's current files to its kit, without the passphrase", reads_key=False)
    refresh.add_argument("--not-ready", action="store_true", help="also copy files that the kit cannot open yet")
    for added in (create, refresh):
        added.add_argument("description", type=Path, help="the private description of the domain, a TOML file")
        added.add_argument("stick", type=Path, help="the folder where the stick is mounted")
        added.add_argument("--any-disk", action="store_true", help="accept a mount that is not a removable disk")

    paper = command("page", "put the key of a kit on paper", reads_key=True)
    paper.add_argument("kit", type=Path, help="the folder of the kit")
    how = paper.add_mutually_exclusive_group(required=True)
    how.add_argument("--printer", metavar="IPPS-URI", help="print on this printer, such as ipps://ADDRESS/ipp/print")
    how.add_argument("--by-hand", metavar="PDF", type=Path, help="write a page with blanks and show the key to copy")

    verify = command("verify", "test one copy alone, with no other key in reach", reads_key=True)
    copy = verify.add_mutually_exclusive_group(required=True)
    copy.add_argument("kit", type=Path, nargs="?", help="the folder of the kit")
    copy.add_argument("--page", metavar="DESCRIPTION", type=Path, help="test the printed page of this domain instead")
    verify.add_argument(
        "--other",
        metavar="KIT-OR-DESCRIPTION",
        type=Path,
        action="append",
        default=[],
        help="another domain, whose files must stay shut; the other kits on the stick by default",
    )
    return parser.parse_args()


def main() -> int:
    arguments = _arguments()
    if arguments.command == "refresh":
        kit.refresh(arguments.description, arguments.stick, arguments.any_disk, arguments.not_ready)
        return 0
    keys.protect_memory(arguments.allow_swap)
    match arguments.command:
        case "create":
            kit.create(arguments.description, arguments.stick, arguments.any_disk, arguments.replace)
        case "page" if arguments.printer:
            page.print_page(arguments.kit, arguments.printer)
        case "page":
            page.write_by_hand(arguments.kit, arguments.by_hand)
        case "verify":
            return kit.verify(arguments.kit, arguments.page, arguments.other)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KitError as error:
        sys.exit(f"recovery-kit: {error}")
    except KeyboardInterrupt:
        sys.exit("\nrecovery-kit: stopped")
