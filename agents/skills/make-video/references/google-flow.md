# Google Flow clips

Facts about making clips in Google Flow (`flow.google.com`) on a Google AI Pro account, measured on 2026-11-24 (16:9 clips) and 2026-12-19 (43 takes of 9:16 clips at 720p with the Omni 1.2 Flash model). Prices and controls change; confirm them in the pilot and record them in the plan's Tool facts table.

## Driving it

Run `scripts/flow.py` (`--help` for the commands) with `FLOW_BROWSER` set to the `agent-browser` command of the signed-in browser and the project page open. It reads every setting and input back before it generates, adds the take to the ledger, and names downloads by the prompt each clip was made from.

1. Keep each shot's prompt in a file, such as `shots/S04.txt`, and upload the start pictures once: `flow.py upload images/S04-start.jpg ...`.
2. Before the first paid take, run `flow.py fill` for one shot, such as `flow.py fill shots/S04.txt --ratio 9:16 --seconds 6 --start S04-start.jpg`: it sets everything and prints the price without generating.
3. For each silent take: `flow.py submit shots/S04.txt --item S04_take01 --ledger ledger-credits.tsv --ratio 9:16 --seconds 6 --start S04-start.jpg` for each take. One submit took about 10 to 20 s. A speaking take needs a Character, which `flow.py` cannot attach: set it up by hand, read it back, and run `ledger.sh check` and `add` yourself before Generate.
4. `flow.py list shots/*.txt` shows which clips are done and each one's take number, such as `shots/S04.txt#2`. `flow.py download shots/S04.txt#1=clips/S04_take01_1080.mp4 ...` saves many clips in one run, `#1` being the oldest take of that prompt: four clips took 29 s, against 54 s per clip by hand.
5. `flow.py balance` after each batch, for `ledger.sh reconcile`.

## Before the first upload

- Turn off "Help improve Flow" under More options on the home page, so uploads and outputs are not used to train models. Check the visible watermark setting too.
- The image upload accepts `.png .jpg .jpeg .webp .gif .heif .heic`.

## Settings and prices

- 720p with one output cost 3 credits per second on 2026-12-19, and the price shows in the settings before you generate. The default makes 2 outputs; set x1.
- Length is 3 to 15 s; seconds 11 to 15 cost double (2026-11-24), so keep each clip at 10 s or less.
- A 720p clip downloads as "720p Original size" or "1080p Upscaled" at no cost and in the same time; "4K Upscaled" is not offered on Pro. On 2026-11-24 a 360p clip offered only "720p Upscaled".
- The "Flow Agent" mode replaces the prompt box ("Describe your goal" instead of "What do you want to create?"); keep it off.

## Routes

- **Frames**: a start picture, and optionally an end picture where the shot must land. 18 of the 19 generated shots of the 2026-12-19 film used it; see the start-picture rule in [video-prompts.md](video-prompts.md).
- **Ingredients**: reference images (three worked), for a shot whose first frame is free, and for speech: a Character (1 or 2 images and a voice, called with `@Name`, free to create) speaks only on this route. `flow.py` attaches images only, so attach a Character by hand on the page and read it back before Generate.
- A speaking clip longer than its line lets the silent Character speak in the leftover seconds. Keep a speaking clip about 6 s for a line of 11 to 14 syllables, and write that the listener "stays completely silent throughout the entire clip without saying a single word".
- Flow keeps the last inputs for the next generation; `flow.py` clears them and counts what is attached.

## Gotchas

- Titles are made up by Flow, repeat ("Two cats falling into mud" four times) and get cut short with "…". Takes can finish in another order than they were sent. Name a clip by its prompt; downloads by title or by place in the list saved a wrong clip under a right name.
- "We noticed some unusual activity" on a take: Flow refunds it. Stop generating, settle the take as uncharged, read the balance, and tell the user; two such takes in a row ended generation for the 2026-12-19 run.
- The account panel covers the toolbar until its "Close account panel" button is clicked, and a notice at the bottom can cover a button for a few seconds.
- A file input is hidden behind the upload button; `scripts/upload-hook.js` exposes it as `#vids-upload-input`. agent-browser's `download` command fails when the browser is attached over CDP, so click the menu item.
