#!/usr/bin/env python3
"""Usage: image.py <prompt file> --out <image.png> --item <name> --ledger <file>
                 --ratio <w:h> [--size 1K|2K|4K] [--image <file>...] [--dry-run]

Makes one still with Nano Banana 3 (gemini-nano-banana-3) through the Gemini
API. Each call is a paid request: the script checks the budget and adds the
image with ledger.sh at a reserve price first, then settles it at the price
its usage gives, because thinking tokens add to the list price (measured at
4K: list $0.113, paid $0.120 to $0.152).

--ratio: such as 9:16, 16:9 or 1:1. --size defaults to 4K (3060x5440 at 9:16).
--image: input images in this order; name each one's role in the prompt,
  such as "Image 1 is the picture to edit, Image 2 shows the ring".
--dry-run: print the request (images as file names) and the reserve price,
  spend nothing.

Writes <image.png> and <image>.json: the request without image data, the
inputs in order, the model's text, the usage and the price.

Environment: GEMINI_API_KEY, a key of a Google Cloud project with billing.

Exit codes: 0 done; 1 no image: a request the API rejected as unauthorised,
missing or rate-limited is settled as uncharged, an answer without an image
is settled at the price of its usage, and any other failure after sending
leaves the item pending, because it may be billed; 2 bad arguments, or the ledger refused before
anything was sent.
"""

import argparse
import base64
import json
import math
import os
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
URL = "https://generativelanguage.googleapis.com/v1beta/interactions"
MODEL = "gemini-nano-banana-3"
# US dollars, from aistudio.google.com/docs/pricing: list price per image, and
# per million tokens of image output, of text and thinking output, and of input.
LIST = {"1K": 0.0336, "2K": 0.0504, "4K": 0.113}
PER_M = {"image": 30.0, "text": 7.5, "input": 1.5}
# Thinking added up to $0.039 over the list price in 31 images at 4K.
RESERVE = 0.05
FREE_ERRORS = {401, 403, 404, 429}
TYPES = {
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".webp": "image/webp",
}


class Stop(Exception):
    pass


def ledger(*args):
    done = subprocess.run(
        ["bash", str(HERE / "ledger.sh"), *map(str, args)], check=False
    )
    if done.returncode and args[0] in ("check", "add"):
        raise Stop(f"ledger.sh {args[0]} refused; nothing was sent", 2)
    if done.returncode:
        raise Stop(f"ledger.sh {args[0]} failed for {args[2]}; settle it by hand", 1)


def price_of(usage):
    image = sum(
        part.get("tokens", 0)
        for part in usage.get("output_tokens_by_modality", [])
        if part.get("modality", "").lower() == "image"
    )
    text = (
        usage.get("total_output_tokens", 0)
        - image
        + usage.get("total_thought_tokens", 0)
    )
    dollars = (
        image * PER_M["image"]
        + text * PER_M["text"]
        + usage.get("total_input_tokens", 0) * PER_M["input"]
    ) / 1e6
    return math.ceil(dollars * 1000) / 1000


def main():
    parser = argparse.ArgumentParser(usage=__doc__, add_help=False)
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("prompt", nargs="?", type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--item")
    parser.add_argument("--ledger", type=pathlib.Path)
    parser.add_argument("--ratio")
    parser.add_argument("--size", choices=LIST, default="4K")
    parser.add_argument("--image", nargs="+", type=pathlib.Path, default=[])
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if args.help:
        print(__doc__)
        return 0
    if None in (args.prompt, args.out, args.item, args.ledger, args.ratio):
        parser.error("give a prompt file, --out, --item, --ledger and --ratio")
    if not re.fullmatch(r"[1-9]\d?:[1-9]\d?", args.ratio):
        parser.error(f"--ratio is width:height, such as 9:16, not {args.ratio}")
    for path in [args.prompt, *args.image]:
        if not path.is_file():
            parser.error(f"no such file: {path}")
        if path in args.image and path.suffix.lower() not in TYPES:
            parser.error(f"{path}: use a .jpg, .png or .webp image")
    if args.out.exists() or not args.out.parent.is_dir() or args.out.suffix != ".png":
        parser.error(f"{args.out} must be a new .png in an existing folder")
    prompt = args.prompt.read_text().strip()
    unnamed = [
        f"Image {n}"
        for n in range(1, len(args.image) + 1)
        if not re.search(rf"\bimage {n}\b", prompt, re.IGNORECASE)
    ]
    if unnamed:
        parser.error(f"name the role of {', '.join(unnamed)} in the prompt")
    body = {
        "model": MODEL,
        "input": [{"type": "text", "text": prompt}]
        + [
            {"type": "image", "mime_type": TYPES[p.suffix.lower()], "data": str(p)}
            for p in args.image
        ],
        "response_format": {
            "type": "image",
            "mime_type": "image/png",
            "aspect_ratio": args.ratio,
            "image_size": args.size,
        },
    }
    shown = json.loads(json.dumps(body))
    reserve = round(LIST[args.size] + RESERVE, 3)
    if args.dry_run:
        print(json.dumps(shown, indent=1, ensure_ascii=False))
        print(f"dry run: {args.item} reserves {reserve} USD; nothing sent")
        return 0
    try:
        key = os.environ.get("GEMINI_API_KEY")
        if not key:
            raise Stop("GEMINI_API_KEY is not set", 2)
        for part in body["input"][1:]:
            part["data"] = base64.b64encode(
                pathlib.Path(part["data"]).read_bytes()
            ).decode()
        ledger("check", args.ledger, reserve)
        ledger("add", args.ledger, args.item, reserve)
        req = urllib.request.Request(URL, data=json.dumps(body).encode(), method="POST")
        for name, value in {
            "x-goog-api-key": key,
            "Content-Type": "application/json",
            "Api-Revision": "2026-05-20",
        }.items():
            req.add_header(name, value)
        try:
            with urllib.request.urlopen(req, timeout=600) as answer:
                reply = json.loads(answer.read())
        except urllib.error.HTTPError as problem:
            # Only a request refused before generating is known to be free.
            if problem.code in FREE_ERRORS:
                ledger("settle", args.ledger, args.item, "uncharged")
            else:
                print(f"{args.item} stays pending: it may be billed", file=sys.stderr)
            raise Stop(
                f"the API answered {problem.code}: {problem.read().decode(errors='replace')[:600]}",
                1,
            ) from None
        except (OSError, ValueError):
            print(
                f"{args.item} stays pending: the request was sent and may be billed",
                file=sys.stderr,
            )
            raise
        parts = [
            part
            for step in reply.get("steps", [])
            if step.get("type") == "model_output"
            for part in step.get("content", [])
        ]
        images = [p for p in parts if p.get("type") == "image" and p.get("data")]
        text = "\n".join(p.get("text", "") for p in parts if p.get("type") == "text")
        usage = reply.get("usage", {})
        if not images:
            if usage.get("total_tokens"):
                ledger("settle", args.ledger, args.item, "charged", price_of(usage))
            else:
                ledger("settle", args.ledger, args.item, "uncharged")
            raise Stop(
                f"no image in the answer; the model said: {text[:600] or json.dumps(reply)[:600]}",
                1,
            )
        args.out.write_bytes(base64.b64decode(images[-1]["data"]))
        # An answer without the image token count still costs the list price.
        price = max(price_of(usage), LIST[args.size])
        ledger("settle", args.ledger, args.item, "charged", price)
        record = {
            "item": args.item,
            "request": shown,
            "inputs": [str(p) for p in args.image],
            "text": text,
            "usage": usage,
            "price_usd": price,
        }
        args.out.with_suffix(".json").write_text(
            json.dumps(record, indent=1, ensure_ascii=False) + "\n"
        )
        print(f"saved {args.out}, {price} USD")
    except Stop as problem:
        print(f"STOP: {problem.args[0]}", file=sys.stderr)
        return problem.args[1] if len(problem.args) > 1 else 1
    except (OSError, ValueError) as problem:
        print(f"STOP: {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
