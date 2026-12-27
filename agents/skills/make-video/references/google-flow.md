# Google Flow clips

Facts about making clips in Google Flow (`flow.google.com`), and with the same model through the Gemini API ([Without the browser](#without-the-browser)), on a Google AI Pro account, measured on 2026-11-24 (16:9 clips) and 2026-12-19 (43 takes of 9:16 clips at 720p with the Omni 1.2 Flash model). Prices and controls change; confirm them in the pilot and record them in the plan's Tool facts table.

## Driving it

Run `scripts/flow.py` (`--help` for the commands) with `FLOW_BROWSER` set to the `agent-browser` command of the signed-in browser and the project page open. It reads every setting and input back before it generates, adds the take to the ledger, and names downloads by the prompt each clip was made from.

1. Keep each shot's prompt in a file, such as `shots/S04.txt`, and upload the start pictures once: `flow.py upload images/S04-start.jpg ...`.
2. Before the first paid take, run `flow.py fill` for one shot, such as `flow.py fill shots/S04.txt --ratio 9:16 --seconds 6 --start S04-start.jpg`: it sets everything and prints the price without generating.
3. For each silent take: `flow.py submit shots/S04.txt --item S04_take01 --ledger ledger-credits.tsv --ratio 9:16 --seconds 6 --start S04-start.jpg --wait`. One submit took about 10 to 20 s. With `--wait` it returns when the clip is ready, stops with Flow's message when a take fails, and exits 3 after 540 s with a `flow.py wait` command to run next, which keeps the count of failed takes from before Generate. A speaking take needs a Character, which `flow.py` cannot attach: set it up by hand, read it back, and run `ledger.sh check` and `add` yourself before Generate.
4. `flow.py list shots/*.txt` shows which clips are done and each one's take number, such as `shots/S04.txt#2`. It knows a take by its prompt text, so before you edit a prompt file that already has takes, copy it to `shots/S04.take01.txt`; the old takes then list and download under that name. `flow.py download shots/S04.txt#1=clips/S04_take01_1080.mp4 ...` saves many clips in one run, `#1` being the oldest take of that prompt: four clips took 29 s, against 54 s per clip by hand.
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
- "This result was blocked because it may include a minor in an unsafe context": Flow refunds the take, so settle it as uncharged after reading the balance. A big-head caricature of a man seen from behind, kneeling over a victim, got it twice on 2026-12-20, also after the victim was redrawn as an adult; side views that showed both adult faces passed on their first take, so the back view is the probable trigger. Show the adults' faces in a violent shot, and ask the user before you change a shot to get past a refusal.
- "We noticed some unusual activity" on a take: Flow refunds it. Stop generating, settle the take as uncharged, read the balance, and tell the user; two such takes in a row ended generation for the 2026-12-19 run.
- The account panel covers the toolbar until its "Close account panel" button is clicked, and a notice at the bottom can cover a button for a few seconds.
- When `flow.py download` stops with "no file arrived", reload the project page (`$FLOW_BROWSER reload`), wait 6 seconds and download one clip per reload. On 2026-12-27 downloads stalled after two files until each one got its own reload.
- A file input is hidden behind the upload button; `scripts/upload-hook.js` exposes it as `#vids-upload-input`. agent-browser's `download` command fails when the browser is attached over CDP, so click the menu item.

## Without the browser

Flow's model is `gemini-omni-1.2-flash` in the Gemini API. Run `scripts/omni.py` (`--help`) to make one clip per call from a prompt file and image files, with no browser; it checks the budget and adds the take with `ledger.sh` before it sends, and `--dry-run` prints the request and the price.

- Choose by the money. Flow spends the credits of the user's Google AI plan, which are already paid for. The API spends new money on a Google Cloud bill: $0.07 a second at 720p and $0.104 at 1080p, with no free tier (2026-12-19). Use Flow while the plan's credits cover the budget. Use the API when they run out, when Flow refuses takes with "unusual activity", when no signed-in browser is at hand, or when many takes should run at once; the plan then names a budget in US dollars and a ledger such as `ledger-usd-video.tsv`, which has no balance to reconcile.
- The limits match Flow's: 9:16 or 16:9, 3 to 15 s, a first and last frame only for 3 to 10 s, up to 6 reference images (3 per character, for 2 characters), and sound in the clip.
- The model decides from the prompt how to use each image, so a start picture needs a line such as "Image 1 is the first frame of the video"; check with `sheet.sh` that the take opens on it.
- For a drawing that should barely move, such as swaying cloth, steam or a small fire, pass the start picture as `--end` too, and write "Image 1 is the first frame of the video and Image 2 is its last frame; both are the same drawing". From the start picture alone, a take drew two extra awnings into a market; with the end picture, three of three takes kept the drawing (1080p, 5 s, 2026-12-27).
- Measured on 2026-12-19 with one 4 s take at 720p from a start picture: $0.28, 46 s from request to saved file, a 720x1280 MP4 at 24 fps with stereo sound. With "Image 1 is the first frame of the video" in the prompt and no `--task`, the take opened on the start picture and did what the prompt asked, sounds included. Not yet measured: whether a failed or refused take is billed, and a character's voice.
- Google's guide to the model, with its prompt tips: `https://aistudio.google.com/docs/omni` (plain Markdown at `/docs/omni.md`).
