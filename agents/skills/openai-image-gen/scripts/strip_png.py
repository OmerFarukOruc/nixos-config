"""Rewrite each still 8-bit PNG in place from its pixels, dropping metadata such as a C2PA manifest."""

import argparse
import os
import shutil
import sys
import tempfile
from pathlib import Path

from generate_image import PNG_ERRORS, pixel_png


def strip(path: Path) -> None:
    _, clean_png = pixel_png(path.read_bytes())
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=path.name, delete=False) as scratch:
        try:
            scratch.write(clean_png)
            scratch.flush()
            os.fsync(scratch.fileno())
            shutil.copymode(path, scratch.name)
            os.replace(scratch.name, path)
        except BaseException:
            os.unlink(scratch.name)
            raise


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("png", type=Path, nargs="+", help="PNG file to rewrite in place")
    failed = 0
    for path in parser.parse_args().png:
        try:
            strip(path)
            print(f"Stripped {path}")
        except PNG_ERRORS as error:
            failed += 1
            print(f"Left unchanged {path}: {error}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
