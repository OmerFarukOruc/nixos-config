#!/usr/bin/env python3
"""Usage: omni.py <prompt file> --out <clip.mp4> --item <take> --ledger <file>
                 --ratio 9:16|16:9 --seconds <n> [--res <size>] [inputs]
                 [--task <task>] [--dry-run]

Makes one clip with Gemini Omni Flash through the Gemini API, the model Google
Flow uses, without a browser. Each call is a paid request: the script checks
the budget and adds the take with ledger.sh first, then settles it when the
answer comes. Run several at once for several takes; the ledger is locked.

Inputs are image files, one of:
  --start <image> [--end <image>]   Image 1, and Image 2, meant as the first
                                    and last frame; with --end the clip is 3
                                    to 10 s long
  --ref <image>...                  up to 6 reference images, in this order
  (none)                            text only
The model decides from the prompt how to use each image, so name each one's
role there, such as "Image 1 is the first frame of the video" (the script
refuses a prompt that names no role for an attached image), and check with
sheet.sh that a take opens on its start picture.

--res: 360p, 720p (default), 1080p or 4k; the last two are enlarged by Google
  and cost more. The price per second is in PRICES below, read on 2026-12-19.
--task: image_to_video, reference_to_video or text_to_video, only when the
  prompt alone does not make the model use the images as meant; Google's
  guide says a task adds strict limits.
--dry-run: print the request (images as file names) and the price, spend
  nothing.

Writes <clip.mp4> and <clip>.json (the settings, inputs, price and the
interaction id, which a later edit of the clip needs).

Environment: GEMINI_API_KEY, a key of a Google Cloud project with billing.

Exit codes: 0 done; 1 no clip: a request the API rejected as invalid, unauthorised
or rate-limited is settled as uncharged, and any other failure after sending
leaves the take pending, because it may be billed; 2 bad arguments, or the
ledger refused before anything was sent.
"""

import argparse
import base64
import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
API = "https://generativelanguage.googleapis.com/v1beta"
MODEL = "gemini-omni-1.2-flash"
# US dollars per second of video, from aistudio.google.com/docs/pricing.
PRICES = {"360p": 0.023, "720p": 0.07, "1080p": 0.104, "4k": 0.209}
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
        raise Stop(
            f"ledger.sh {args[0]} failed for {args[2]} after the request was sent: "
            "the take may be billed and its clip may be saved; settle it by hand",
            1,
        )


def image(path):
    kind = TYPES.get(path.suffix.lower())
    if not kind:
        raise Stop(f"{path}: use a .jpg, .png or .webp image", 2)
    data = base64.b64encode(path.read_bytes()).decode()
    return {"type": "image", "data": data, "mime_type": kind}


def request(args, prompt):
    images = [args.start, args.end] if args.start else args.ref
    body = {
        "model": MODEL,
        "input": [*(image(p) for p in images if p), {"type": "text", "text": prompt}],
        "response_format": {
            "type": "video",
            "aspect_ratio": args.ratio,
            "resolution": args.res,
            "duration": f"{args.seconds}s",
            "delivery": "uri",
        },
        "store": True,
    }
    if args.task:
        body["generation_config"] = {"video_config": {"task": args.task}}
    return body, args.task


def call(url, key, body=None, timeout=900):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method="POST" if data else "GET")
    req.add_header("x-goog-api-key", key)
    if data:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as answer:
            return answer.read()
    except urllib.error.HTTPError as problem:
        text = problem.read().decode(errors="replace")[:600]
        raise Stop(
            f"the API answered {problem.code}: {text}", 1, problem.code
        ) from None


def video_of(answer):
    # Google's guide shows the video under steps and, in one example, under output_video.
    if isinstance(answer.get("output_video"), dict):
        return answer["output_video"]
    for step in answer.get("steps", []):
        if step.get("type") != "model_output":
            continue
        for part in step.get("content", []):
            if part.get("type") == "video":
                return part
    return None


def fetch(part, key, out):
    if part.get("data"):
        out.write_bytes(base64.b64decode(part["data"]))
        return
    uri = part.get("uri", "")
    name = uri.split("/v1beta/", 1)[-1].split(":", 1)[0]
    if not name.startswith("files/"):
        raise Stop(f"the answer holds no video data or file: {uri[:120]}", 1)
    end = time.monotonic() + 600
    while True:
        state = json.loads(call(f"{API}/{name}", key)).get("state")
        if state == "ACTIVE":
            break
        if state == "FAILED" or time.monotonic() > end:
            raise Stop(f"the video file {name} is {state}", 1)
        time.sleep(5)
    out.write_bytes(call(f"{API}/{name}:download?alt=media", key))


def pending(item):
    print(
        f"{item} stays pending in the ledger: the request was sent and may be "
        "billed. Check the Cloud billing report, then settle it.",
        file=sys.stderr,
    )


def is_mp4(path):
    with path.open("rb") as clip:
        head = clip.read(12)
    return len(head) == 12 and head[4:8] == b"ftyp"


# Errors that stop a request before any video is made.
FREE_ERRORS = {401, 403, 404, 429}


def main():
    parser = argparse.ArgumentParser(usage=__doc__, add_help=False)
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("prompt", nargs="?", type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--item")
    parser.add_argument("--ledger", type=pathlib.Path)
    parser.add_argument("--ratio", choices=["9:16", "16:9"])
    parser.add_argument("--seconds", type=int)
    parser.add_argument("--res", choices=PRICES, default="720p")
    parser.add_argument("--start", type=pathlib.Path)
    parser.add_argument("--end", type=pathlib.Path)
    parser.add_argument("--ref", nargs="+", type=pathlib.Path, default=[])
    parser.add_argument(
        "--task", choices=["image_to_video", "reference_to_video", "text_to_video"]
    )
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    if args.help:
        print(__doc__)
        return 0
    needed = [args.prompt, args.out, args.item, args.ledger, args.ratio, args.seconds]
    if any(v is None for v in needed):
        parser.error(
            "give a prompt file, --out, --item, --ledger, --ratio and --seconds"
        )
    longest = 10 if args.end else 15
    if not 3 <= args.seconds <= longest:
        parser.error(f"--seconds must be 3 to {longest}")
    if args.ref and (args.start or args.end):
        parser.error("use --start and --end, or --ref, not both")
    if args.end and not args.start:
        parser.error("--end needs --start")
    if len(args.ref) > 6:
        parser.error("at most 6 reference images")
    for path in [args.prompt, args.start, args.end, *args.ref]:
        if path and not path.is_file():
            parser.error(f"no such file: {path}")
    if args.out.exists() or not args.out.parent.is_dir():
        parser.error(f"{args.out} exists, or its folder does not")
    if args.out.suffix != ".mp4":
        parser.error("--out must end in .mp4")
    prompt = args.prompt.read_text().strip()
    if not prompt:
        parser.error(f"{args.prompt} is empty")
    images = [p for p in [args.start, args.end, *args.ref] if p]
    unnamed = [
        f"Image {n}" for n in range(1, len(images) + 1) if f"Image {n}" not in prompt
    ]
    if unnamed:
        parser.error(
            f"name the role of {', '.join(unnamed)} in the prompt, such as "
            '"Image 1 is the first frame of the video"'
        )
    price = round(PRICES[args.res] * args.seconds, 3)
    try:
        body, task = request(args, prompt)
        inputs = [str(p) for p in [args.start, args.end, *args.ref] if p]
        record = {
            "item": args.item,
            "model": MODEL,
            "prompt_file": str(args.prompt),
            "settings": body["response_format"],
            "task": task,
            "inputs": inputs,
            "price_usd": price,
        }
        if args.dry_run:
            shown = json.loads(json.dumps(body))
            names = iter(inputs)
            for part in shown["input"]:
                if part["type"] == "image":
                    part["data"] = f"<{next(names)}>"
            print(json.dumps(shown, indent=1, ensure_ascii=False))
            print(f"dry run: {args.item} would cost {price} USD; nothing sent")
            return 0
        key = os.environ.get("GEMINI_API_KEY")
        if not key:
            raise Stop("GEMINI_API_KEY is not set", 2)
        ledger("check", args.ledger, price)
        ledger("add", args.ledger, args.item, price)
        started = time.monotonic()
        try:
            answer = json.loads(call(f"{API}/interactions", key, body))
        except Stop as problem:
            # A request the API rejected before generating cost nothing.
            code = problem.args[2] if len(problem.args) > 2 else 0
            if code in FREE_ERRORS or (
                code == 400 and "invalid_request" in problem.args[0]
            ):
                ledger("settle", args.ledger, args.item, "uncharged")
            else:
                pending(args.item)
            raise
        except (OSError, ValueError):
            pending(args.item)
            raise
        try:
            part = video_of(answer)
            if not part:
                status = answer.get("status")
                raise Stop(
                    f"no video in the answer (status {status}): {json.dumps(answer)[:600]}",
                    1,
                )
            fetch(part, key, args.out)
            if not is_mp4(args.out):
                args.out.rename(args.out.with_suffix(".bad"))
                raise Stop(
                    f"the API sent no MP4; its answer is in {args.out.with_suffix('.bad')}",
                    1,
                )
        except (Stop, OSError, ValueError):
            pending(args.item)
            raise
        ledger("settle", args.ledger, args.item, "charged")
        record["interaction"] = answer.get("id")
        record["seconds_taken"] = round(time.monotonic() - started)
        args.out.with_suffix(".json").write_text(json.dumps(record, indent=1) + "\n")
        print(f"saved {args.out} in {record['seconds_taken']} s, {price} USD")
    except Stop as problem:
        print(f"STOP: {problem.args[0]}", file=sys.stderr)
        return problem.args[1] if len(problem.args) > 1 else 1
    except (OSError, ValueError) as problem:
        print(f"STOP: {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
