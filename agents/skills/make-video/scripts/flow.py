#!/usr/bin/env python3
"""Usage: flow.py <command> [arguments]

Drives Google Flow (flow.google.com) in a browser that is signed in and has the
project page open. It never generates anything except in "submit".

Commands:
  balance
      Print the credits left.
  upload <image>...
      Add images to the project, so fill and submit can attach them by name.
  fill <prompt file> --ratio <w:h> --seconds <n> [inputs]
      Set up one video: settings, inputs and prompt, one output. Reads all of
      it back from the page, prints the price, and stops before generating.
      Inputs are names of images in the project (flow.py checks their number,
      not which images Flow attached, so keep names unique), one of:
        --start <image> [--end <image>]   the first frame, and the last one
        --ref <image>...                  reference images, in this order
        (none)                            text only
      A Character for a speaking shot is attached by hand on the page.
      --res <size> defaults to 720p.
  submit <prompt file> --item <take> --ledger <file> [--wait [--timeout <s>]]
         [the options of fill]
      Run fill, check the budget and add the take with ledger.sh, then start
      the generation, which spends credits. --wait then waits for the new
      clip as wait does, counting failed takes from before Generate; when the
      take fails, read the balance and settle it.
  clear
      Empty the prompt and the attached inputs.
  list [<prompt file>...]
      One line per clip, newest first: number, seconds, title, and the prompt
      file it was made from with its take number, such as shots/S04.txt#2,
      counted oldest first. Titles repeat and Flow shortens them.
  wait <prompt file>[#<n>] [--timeout <s>] [--failed <count>]
      Wait until the nth clip made from the prompt file is ready, checking
      every 20 s, and stop early when the page shows more "Failed" takes than
      --failed, printing Flow's message. Without --failed it counts them when
      it starts, so a take that failed earlier is not seen. --timeout defaults
      to 540 s, under a 10-minute tool limit; on exit 3 run the wait command
      the message prints, which carries the count.
  download [--size original|1080p] <prompt file>[#<n>]=<out.mp4>...
      Save the clip that was made from each prompt file. #<n> picks the nth
      clip made from the same prompt, counted oldest first as list shows it,
      and is required when there are several. Run it when list shows every
      take of the batch. The default size is 1080p, which is free and
      takes as long as the original size.

Environment:
  FLOW_BROWSER    the browser command, words split on spaces (default
                  agent-browser), such as "agent-browser --session film"
  FLOW_DOWNLOADS  where that browser saves files (default ~/Downloads)

Exit codes: 0 done; 1 the page did not do what was asked, a take failed, or
the ledger refused; 2 bad arguments; 3 the wait timed out while the take
still renders. The message says what to look at.
"""

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
BROWSER = os.environ.get("FLOW_BROWSER", "agent-browser").split()
DOWNLOADS = pathlib.Path(os.environ.get("FLOW_DOWNLOADS", "~/Downloads")).expanduser()
PROMPT_BOX = 'textbox "What do you want to create\\?"'
MENU_ITEM = {"original": "Original size", "1080p": "1080p Upscaled"}

READ_CLIPS = """(async (first, last) => {
  const wait = ms => new Promise(done => setTimeout(done, ms));
  const clips = [];
  let before = document.querySelector('.info-panel-overlay');
  for (const tile of [...document.querySelectorAll('flow-video-tile')].slice(first, last)) {
    const button = tile.querySelector('button.footer-left');
    const title = button?.getAttribute('aria-label') ?? '';
    const clip = {title, prompt: '', seconds: ''};
    clips.push(clip);
    button?.click();
    // Opening a panel replaces the one before it; a second click does not close it.
    for (let n = 0; button && n < 50; n++) {
      await wait(20);
      const panel = document.querySelector('.info-panel-overlay');
      if (!panel || panel === before || button.getAttribute('aria-expanded') !== 'true' ||
          panel.querySelector('.title')?.textContent.trim() !== title) continue;
      clip.prompt = panel.querySelector('.prompt-text')?.textContent ?? '';
      clip.seconds = [...panel.querySelectorAll('.metadata-row')]
        .map(row => row.innerText.trim()).find(row => /^\\d+s$/.test(row))?.replace('s', '') ?? '';
      if (clip.prompt && clip.seconds) break;
    }
    before = document.querySelector('.info-panel-overlay');
  }
  return JSON.stringify(clips);
})(%d, %d)"""

TILE_CENTRE = """(() => {
  const tile = document.querySelectorAll('flow-video-tile')[%d];
  tile.scrollIntoView({block: 'center'});
  const box = tile.getBoundingClientRect();
  return Math.round(box.x + box.width / 2) + ' ' + Math.round(box.y + box.height / 2);
})()"""

PROMPT_TEXT = """document.querySelector('[role=textbox][aria-label="What do you want to create?"]')?.innerText ?? ''"""

TO_TOP = """(() => {
  document.querySelectorAll('main, main *').forEach(box => { if (box.scrollTop) box.scrollTop = 0; });
  return 'top';
})()"""

FAILED_COUNT = "document.body.innerText.split('Failed').length - 1"

FAILED_TEXT = """(() => {
  const text = document.body.innerText;
  const at = text.indexOf('Failed');
  return at < 0 ? '' : text.slice(at, at + 300).replace(/\\s+/g, ' ');
})()"""

TILE_COUNT = "document.querySelectorAll('flow-video-tile').length"

OPEN_CLIP = """(() => location.pathname.includes('/edit/')
  ? document.querySelector('video')?.src.match(/\\/video\\/([0-9a-f]{8})/)?.[1] ?? '' : '')()"""


class Stop(Exception):
    pass


class NotYet(Stop):
    pass


def browser(*args, stdin=None):
    done = subprocess.run(
        [*BROWSER, *args],
        check=False,
        input=stdin,
        capture_output=True,
        text=True,
        timeout=120,
    )
    if done.returncode:
        raise Stop(f"browser {args[0]}: {(done.stdout + done.stderr).strip()[:300]}")
    return done.stdout


def evaluate(script):
    return json.loads(browser("eval", "--stdin", stdin=script))


def snapshot():
    return browser("snapshot", "-i").splitlines()


def find(pattern, lines=None):
    for line in snapshot() if lines is None else lines:
        ref = re.search(r"\bref=(e\d+)", line)
        if ref and re.search(pattern, line):
            return "@" + ref[1]
    return None


def wait_for(pattern, seconds=10):
    end = time.monotonic() + seconds
    while True:
        ref = find(pattern)
        if ref:
            return ref
        if time.monotonic() > end:
            raise Stop(f"the page shows no {pattern}")
        time.sleep(0.4)


def click(pattern, seconds=10):
    """Click, and wait out a notice that covers the control for a few seconds."""
    for attempt in range(4):
        ref = wait_for(pattern, seconds)
        try:
            browser("click", ref)
            return
        except Stop:
            if attempt == 3:
                raise
            time.sleep(2.5)


def squash(text):
    return re.sub(r"\s+", " ", text).strip()


def attached(lines):
    return sum(bool(re.search(r'button "(Image i|I)ngredient"', li)) for li in lines)


def composer():
    """Bring back the video prompt box when a menu or the agent mode hides it."""
    browser("press", "Escape")
    time.sleep(0.4)
    lines = snapshot()
    if not find(PROMPT_BOX, lines):
        if find('button "Flow Agent"', lines):
            click('button "Flow Agent"')
        wait_for(PROMPT_BOX)


def clear():
    composer()
    lines = snapshot()
    if find('button "Clear prompt"', lines):
        click('button "Clear prompt"')
        time.sleep(0.8)
    lines = snapshot()
    if attached(lines) or find('button "Clear prompt"', lines):
        raise Stop("inputs or text are still attached; remove them on the page")


def settings(route, ratio, res, seconds):
    click('button "Settings trigger"')
    wait_for('slider "Length"')
    wanted = ["Video", route, ratio, res, "x1"]
    for name in wanted:
        lines = snapshot()
        if not find(f'radio "{name}" \\[checked=true', lines):
            click(f'radio "{name}"')
            time.sleep(0.5)
    ref = wait_for('slider "Length"')
    # The slider counts from 0, which is 3 seconds.
    shown = re.search(r'slider "Length" [^\n]*: (\d+)', "\n".join(snapshot()))
    if not shown:
        raise Stop("the length slider shows no value")
    steps = seconds - 3 - int(shown[1])
    browser("focus", ref)
    for _ in range(abs(steps)):
        browser("press", "ArrowRight" if steps > 0 else "ArrowLeft")
    lines = snapshot()
    missing = [n for n in wanted if not find(f'radio "{n}" \\[checked=true', lines)]
    price = re.search(r'link "(\d+) credits?"', "\n".join(lines))
    browser("press", "Escape")
    time.sleep(0.6)
    bar = squash(
        evaluate(
            "document.querySelector('[aria-label=\"Settings trigger\"]').innerText"
        )
    )
    if missing or not price or not re.search(rf"\b{seconds}s\b", bar):
        raise Stop(f"settings not taken: missing {missing}, the page shows '{bar}'")
    return int(price[1]), bar


def attach(button, name):
    if not find('textbox "Search assets"'):
        click(button)
    box = wait_for('textbox "Search assets"')
    browser("fill", box, name)
    time.sleep(1.2)
    click(f'option "{re.escape(name)}( Image| Video)?"', 6)
    time.sleep(1)
    if find('textbox "Search assets"') and find('button "Add to prompt"'):
        click('button "Add to prompt"')
        time.sleep(1)


def fill(args):
    prompt = args.prompt.read_text().strip()
    if not prompt:
        raise Stop(f"{args.prompt} is empty")
    clear()
    route = "Ingredients" if args.ref else "Frames"
    price, bar = settings(route, args.ratio, args.res, args.seconds)
    if attached(snapshot()):
        raise Stop("the page kept inputs of an earlier video; run clear")
    inputs = []
    if args.start:
        attach('button "Start" \\[', args.start)
        inputs.append(args.start)
    if args.end:
        attach('button "End" \\[', args.end)
        inputs.append(args.end)
    for name in args.ref:
        attach('button "Add ingredients to the prompt box"', name)
        inputs.append(name)
    if find('textbox "Search assets"'):
        browser("press", "Escape")
        time.sleep(0.5)
    browser("click", wait_for(PROMPT_BOX))
    browser("press", "Control+a")
    browser("press", "Backspace")
    browser("keyboard", "inserttext", prompt)
    time.sleep(0.8)
    count = attached(snapshot())
    shown = evaluate(PROMPT_TEXT)
    if count != len(inputs):
        raise Stop(f"{count} inputs attached, {len(inputs)} wanted")
    if squash(prompt) != squash(shown):
        raise Stop("the prompt on the page differs from the file")
    print(f"ready: {bar}, inputs {inputs or 'none'}, prompt matches, {price} credits")
    return price


def ledger(*args):
    done = subprocess.run(
        ["bash", str(HERE / "ledger.sh"), *map(str, args)], check=False
    )
    if done.returncode:
        raise Stop(f"ledger.sh {args[0]} refused; nothing was generated")


def refusals():
    return evaluate("document.body.innerText.split('unusual activity').length - 1")


def submit(args):
    if args.wait:
        # Read the clips before fill, which then sets and checks the composer.
        text = squash(args.prompt.read_text())
        nth = len(takes(clips(), text)) + 1
    price = fill(args)
    if args.wait:
        failed = evaluate(FAILED_COUNT)
    ledger("check", args.ledger, price)
    ledger("add", args.ledger, args.item, price)
    before = refusals()
    try:
        click('button "Start generation"')
    except Stop:
        ledger("settle", args.ledger, args.item, "uncharged")
        raise
    time.sleep(3.5)
    if refusals() > before:
        raise Stop(
            f"{args.item}: Flow reports unusual activity. Stop generating, read the "
            "balance, settle the take, and tell the user"
        )
    print(f"submitted {args.item}", flush=True)
    if args.wait:
        try:
            await_clip(args.prompt, text, nth, failed, args.timeout)
        except NotYet:
            raise
        except Stop as problem:
            raise Stop(
                f"{problem}. Read the balance, settle {args.item}, and tell the user"
            ) from None


def toolbar():
    """Show the top buttons, which the page hides while it is scrolled down."""
    browser("press", "Escape")
    evaluate(TO_TOP)
    wait_for('button "Account details"')


def balance(_):
    toolbar()
    click('button "Account details"')
    credits = r'link "([\d,.]+) Google Flow credits"'
    wait_for(credits, 15)
    number = re.findall(credits, "\n".join(snapshot()))[0]
    if find('button "Close account panel"'):
        click('button "Close account panel"')
    print(re.sub(r"\D", "", number))


def upload(args):
    missing = [str(p) for p in args.images if not p.is_file()]
    if missing:
        raise Stop(f"no such file: {', '.join(missing)}")
    toolbar()
    names = [f'button "{p.name}"' for p in args.images]

    def count():
        lines = snapshot()
        return [sum(name in line for line in lines) for name in names]

    before = count()
    browser("eval", "--stdin", stdin=(HERE / "upload-hook.js").read_text())
    click('button "Add media menu"')
    click('menuitem "Upload')
    time.sleep(1)
    browser("upload", "#vids-upload-input", *[str(p.resolve()) for p in args.images])
    end = time.monotonic() + 90
    while any(now <= was for now, was in zip(count(), before)):
        if time.monotonic() > end:
            raise Stop("not every image appeared within 90 s; look at the page")
        time.sleep(2)
    print(f"uploaded {len(names)}: {' '.join(p.name for p in args.images)}")


def clips():
    """Read in groups of ten, because the browser ends a script after 30 s."""
    browser("press", "Escape")
    found = []
    while True:
        group = json.loads(evaluate(READ_CLIPS % (len(found), len(found) + 10)))
        found += group
        if len(group) < 10:
            browser("press", "Escape")
            return found


def takes(found, text):
    """List indexes of the clips made from one prompt, oldest first."""
    return [i for i, clip in enumerate(found) if squash(clip["prompt"]) == text][::-1]


def list_clips(args):
    texts = {squash(p.read_text()): p for p in args.prompts}
    found = clips()
    for number, clip in enumerate(found, 1):
        text = squash(clip["prompt"])
        name = "-"
        if text in texts:
            name = f"{texts[text]}#{takes(found, text).index(number - 1) + 1}"
        print(number, clip["seconds"] or "-", clip["title"] or "-", name, sep="\t")


def await_clip(path, text, nth, failed, timeout):
    """Return once the nth clip made from text has its length shown."""
    end = time.monotonic() + timeout
    while True:
        found = clips()
        ready = [i for i in takes(found, text) if found[i]["seconds"]]
        if len(ready) >= nth:
            print(f"ready: {path}#{nth} is clip {ready[nth - 1] + 1} of the list")
            return
        if evaluate(FAILED_COUNT) > failed:
            raise Stop(
                f"a take failed while waiting for {path}#{nth}: {evaluate(FAILED_TEXT)}"
            )
        if time.monotonic() > end:
            raise NotYet(
                f"{path}#{nth} is not ready after {timeout} s; run "
                f"flow.py wait {path}#{nth} --failed {failed}"
            )
        time.sleep(20)


def wait(args):
    source, _, number = args.take.partition("#")
    path = pathlib.Path(source)
    failed = evaluate(FAILED_COUNT) if args.failed is None else args.failed
    await_clip(path, squash(path.read_text()), int(number or 1), failed, args.timeout)


def parse_spec(spec):
    source, eq, out = spec.rpartition("=")
    match = re.fullmatch(r"(.+?)(?:#([1-9]\d*))?", source)
    if not eq or not match or "#" in match[1]:
        raise Stop(f"write <prompt file>[#<n>]=<out.mp4> with n from 1, not {spec}")
    name = pathlib.Path(match[1])
    if not name.is_file():
        raise Stop(f"no such prompt file: {name}")
    return squash(name.read_text()), name, int(match[2] or 0), pathlib.Path(out)


def wanted_clip(spec, found):
    text, name, nth, _ = spec
    hits = takes(found, text)
    if not hits:
        raise Stop(f"no clip was made from {name}")
    if not nth and len(hits) > 1:
        raise Stop(f"{len(hits)} clips were made from {name}; say which: {name}#1")
    if (nth or 1) > len(hits):
        raise Stop(f"only {len(hits)} clips were made from {name}")
    return hits[(nth or 1) - 1]


def saved(clip_id, size):
    tail = "_1080p" if size == "1080p" else ""
    name = re.compile(rf"_{clip_id}{tail}( ?\(\d+\))?\.mp4$")
    return {p for p in DOWNLOADS.iterdir() if name.search(p.name)}


def download(args):
    specs = [parse_spec(spec) for spec in args.clips]
    for *_, out in specs:
        if out.exists():
            raise Stop(f"{out} exists")
        if not out.parent.is_dir():
            raise Stop(f"no folder for {out}")
    found = clips()
    for spec in specs:
        wanted_clip(spec, found)
    waiting = []
    for spec in specs:
        # A clip that finishes meanwhile adds a tile at the top and moves the others.
        if evaluate(TILE_COUNT) != len(found):
            found = clips()
        index = wanted_clip(spec, found)
        x, y = evaluate(TILE_CENTRE % index).split()
        time.sleep(0.5)
        browser("mouse", "move", x, y)
        browser("mouse", "down")
        browser("mouse", "up")
        end = time.monotonic() + 15
        while not (clip_id := evaluate(OPEN_CLIP)):
            if time.monotonic() > end:
                raise Stop(f"clip {index + 1} did not open")
            time.sleep(0.3)
        before = saved(clip_id, args.size)
        click('button "Download media"')
        click(f'menuitem "[^"]*{MENU_ITEM[args.size]}')
        waiting.append((clip_id, before, spec[3]))
        time.sleep(0.5)
        click('button "Back button to go to previous page"')
        wait_for(PROMPT_BOX)
    end = time.monotonic() + 120 + 60 * len(waiting)
    while waiting:
        for entry in list(waiting):
            clip_id, before, out = entry
            new = saved(clip_id, args.size) - before
            if new:
                # A file on another disk has to be copied, which rename cannot do.
                subprocess.run(["mv", "-n", str(new.pop()), str(out)], check=True)
                print(f"saved {out}", flush=True)
                waiting.remove(entry)
        if waiting and time.monotonic() > end:
            left = ", ".join(str(out) for _, _, out in waiting)
            raise Stop(f"no file arrived in {DOWNLOADS} for {left}")
        time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser(usage=__doc__, add_help=False)
    parser.add_argument("-h", "--help", action="store_true")
    commands = parser.add_subparsers(dest="command")
    make = argparse.ArgumentParser(add_help=False)
    make.add_argument("prompt", type=pathlib.Path)
    make.add_argument("--ratio", required=True)
    make.add_argument("--seconds", required=True, type=int)
    make.add_argument("--res", default="720p")
    make.add_argument("--start")
    make.add_argument("--end")
    make.add_argument("--ref", nargs="+", default=[])
    for name, run in {"balance": balance, "clear": lambda _: clear()}.items():
        commands.add_parser(name).set_defaults(run=run)
    commands.add_parser("fill", parents=[make]).set_defaults(run=fill)
    sub = commands.add_parser("submit", parents=[make])
    sub.add_argument("--item", required=True)
    sub.add_argument("--ledger", required=True, type=pathlib.Path)
    sub.add_argument("--wait", action="store_true")
    sub.add_argument("--timeout", type=int, default=540)
    sub.set_defaults(run=submit)
    up = commands.add_parser("upload")
    up.add_argument("images", nargs="+", type=pathlib.Path)
    up.set_defaults(run=upload)
    ls = commands.add_parser("list")
    ls.add_argument("prompts", nargs="*", type=pathlib.Path)
    ls.set_defaults(run=list_clips)
    wt = commands.add_parser("wait")
    wt.add_argument("take")
    wt.add_argument("--timeout", type=int, default=540)
    wt.add_argument("--failed", type=int)
    wt.set_defaults(run=wait)
    down = commands.add_parser("download")
    down.add_argument("--size", choices=MENU_ITEM, default="1080p")
    down.add_argument("clips", nargs="+")
    down.set_defaults(run=download)
    args = parser.parse_args()
    if args.help or not args.command:
        print(__doc__)
        return 0 if args.help else 2
    if getattr(args, "ref", None) and (args.start or args.end):
        parser.error("use --start and --end, or --ref, not both")
    if getattr(args, "end", None) and not args.start:
        parser.error("--end needs --start")
    take = getattr(args, "take", "")
    if take and not re.fullmatch(r"[^#]+(#[1-9]\d*)?", take):
        parser.error(f"write <prompt file>[#<n>] with n from 1, not {take}")
    take_file = pathlib.Path(take.partition("#")[0]) if take else None
    for path in [
        getattr(args, "prompt", None),
        *getattr(args, "prompts", []),
        take_file,
    ]:
        if path and not path.is_file():
            parser.error(f"no such prompt file: {path}")
    try:
        args.run(args)
    except NotYet as problem:
        print(f"WAIT: {problem}", file=sys.stderr)
        return 3
    except (Stop, subprocess.TimeoutExpired, OSError) as problem:
        print(f"STOP: {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
