---
name: make-video
description: "Makes a short video from parts (clips, still images, text cards, music, voice), from an interview and a written plan through generation, assembly and checked export. Use when asked to make or produce a video, film, animated short, slideshow or montage, such as a gift, greeting or product video; to change the text, music or scenes of a video made this way; or to plan or run a test of a video generator such as FLUX, Veo or Flow."
---

# Make a video

A video here is a timeline of parts: supplied or generated clips, still images, text cards, music and voice, assembled into one file per delivery channel. The run has seven stages. The plan file is the gate between talking and making: generation spends credits and money that do not come back, so nothing is generated, uploaded or edited until the user has read and approved the plan.

Keep every file of the video in one project folder from the first file on, so another agent or machine can resume from the files alone. The folder is the one the user names, or `~/Videos/<video-name>/` when the user names none; create it when the interview starts. It is the video's home, not scratch, so the `/tmp/agents` rule for scratch files does not apply to it; throwaway browser screenshots still go to scratch. Reference images live in the project folder too; a path under `/tmp` on one machine is gone on the next. The layout:

| Path | Holds |
|---|---|
| `plan.md` | decisions, the cut list (Scenes and Build tables), shot cards, tool facts and status, from the template |
| `manifest.md` | every take and image: file, source, prompt file, settings, inputs with roles, verdict, reason |
| `ledger-<unit>.tsv` | one spending ledger per unit, such as `ledger-credits.tsv` and `ledger-usd.tsv` |
| `research/`, `consult/` | the research report and the other models' answers |
| `refs/` | reference images of real subjects |
| `images/`, `images/rejected/` | generated stills with their prompt and request files |
| `clips/`, `clips/rejected/` | clips as downloaded, named `<scene>_take<NN>_<res>.mp4` |
| `shots/` | one prompt file per shot |
| `audio/` | music takes with their prompt files, and effects |
| `cards/` | one text file per text card |
| `notes/` | tool facts measured in this run, one `notes/<tool>.md` per tool |
| `run/` | runners and browser helpers, kept as files |
| `review/` | the review page and its proxies |
| `cut/` | full-size builds, previews, per-format files, and check folders `cut/check-<name>/` |
| `final/` | the delivered files, one per channel |

A project made before this layout keeps its own layout. Paths below that start with `scripts/`, `references/` or `assets/` are inside this skill's folder.

## 1. Interview

Interview the user before you generate, upload or edit; creating the project folder, reading what the user points at, and starting background research are part of the interview. Ask one question at a time, give your recommended answer with its reason, and wait for the reply (the `grilling` skill's style). When a file, a link the user gave, or a check you can run answers a question, use it instead of asking.

Cover each branch:

- **Purpose**: who it is for, what the viewer should feel, private or published.
- **Shape**: length, aspect ratio of the full-size build, resolution, deadline. For a film that goes to Instagram, read [`references/instagram.md`](references/instagram.md) before you settle these. The Google Vids steps in this skill were measured on a 16:9 Vid; for another aspect ratio, prove it in the pilot or assemble with `scripts/assemble.sh`.
- **Story**: the scenes in order, and the ideas the user already has. When the user has none:
  - for a product or brand video, read `~/.claude/skills/research/SKILL.md` and follow its steps (only the user can start that skill, so read the file instead of invoking it): one background agent with a fresh context works from primary sources about the product and its audience and writes one cited file, `research/report.md`. At the same time, ask two models from different families for concepts through the `model-consult` skill, answers saved in `consult/`. Cover the other branches while they run, then offer 2 or 3 concepts with their sources. Without a background agent, research inline; with one model CLI, run one consult;
  - for a personal video, offer 2 or 3 concepts without research.
- **Parts**: for each scene, its source: supplied footage or photos, a generated clip, a generated still, or a text card. For a brand, the logo file, brand colours and font.
- **Real subjects**: every person, existing character, pet, place or object that must look like the real one. Ask for reference images of each, or permission to search and download them. A look described in text alone comes out generic.
- **Language**: of speech and of on-screen text, and any style guide or skill the user wants for that language.
- **Voice**: who says which line, and the voice source (generated inside the clip, a voiceover, or a recording).
- **Music**: generated, supplied or none; its mood, and a track the user likes as a reference, because a mood in words gave a song the viewers rejected. [`references/sound.md`](references/sound.md) says how to turn a reference into a prompt.
- **Tools and spending**: the generators and the assembly route (`scripts/assemble.sh` or an editor such as Google Vids), and the budget, the spending cap of the run, which the user sets; a balance the user names is not a budget until the user says so. Before you build a runner or write the plan, find the **spending surface**, the place that spends the balance the budget comes from: read the balance there (a credits call of the API, a balance call of the MCP server, or the billing page of the web app through the `agent-browser` skill). One login can hold several accounts or organisations, and an API key may not reach the balance the web app shows. Use the API or MCP server when it spends that balance, and drive the web app only when the balance lives there alone. When the surface shows no balance, as with an OpenAI API key, send the cheapest request the key takes, such as a 16-token text request: HTTP 429 `credit_balance_exhausted` means the key has no credit and costs nothing, and a key with credit pays for a few tokens. Ask who starts each paid generation: the user, or you, through an API runner, the MCP server, or `agent-browser` on the signed-in web app. An API key comes from the user's secret store or environment; never ask the user to paste it.
- **Gates**: the points where the user approves. Two are fixed: the plan, and the pilot whenever paid generation follows it. Recommend two more: the look (the master images, approved before any clip is generated) and the final files.
- **Authorship**: who writes the creative drafts (the story, lines, prompts and card texts): you, another model the user names, or the user.
- **Delivery**: each channel the video goes to, such as a website, YouTube, Instagram or a message, and for each: the aspect ratio, captions burned in or none, whether it needs a poster frame, and the file name in `final/`. A channel that needs another length gets its own plan file with its own Scenes and Build tables, such as `plan-<channel>.md`, built by its own `assemble.sh` run. Ask whether an editable editor project must stay for later changes. For a channel that labels AI content, tell the user that a new encode removes C2PA data but not an invisible watermark such as Google's SynthID, so a label may still appear.

Done when every branch has an answer or the user's "you decide", and you have read back the decisions in one message.

## 2. Plan

Read the reference for each tool and channel the plan uses (listed in stages 4 and 5), then write `plan.md` in the project folder from [`assets/plan-template.md`](assets/plan-template.md). The template's headings bind; write "none" under a heading that does not apply. Give the user the full path and ask for approval. The approval covers the budget and the exact text of every text card; a later change to either asks again.

Done when `plan.md` exists with every heading filled and the user's approval is recorded in its Decisions table with the date. The first generation, upload or edit comes after that line.

## 3. Pilot

Before you make every part, prove each route of the pipeline once, end to end, on the smallest real piece. Docs and earlier notes about a tool are claims until the pilot shows them. Make the hardest shot of the story one of the pilot clips, so the biggest risk shows before the budget is spent.

1. Have one model from another family review every shot prompt against [`references/video-prompts.md`](references/video-prompts.md) and the plan, through `model-consult`; fix each problem it lists.
2. Make the pilot pieces:
   - one clip from each generation route the plan uses (for example one silent clip and one speaking clip), at the cheapest size that shows the look;
   - one text card with its real text, including every special letter of the language (for Turkish `ğ ı İ ş ç ö ü`);
   - the music at its planned level, when the plan has music;
   - one build through the assembly route the plan uses, checked with `scripts/check-export.sh` (stage 6); for `assemble.sh`, write the pilot's own Scenes and Build tables in `pilot.md` in the project folder and run `scripts/assemble.sh pilot.md cut/pilot`.
3. Run `scripts/check-take.sh <clip>...` on every pilot clip. It prints size, frame rate, length, sound, black at the start or end, hard cuts, duplicates and the kept range without black edges. When a vertical or square output is planned, add `--crop <w:h>` and look at the crop sheet it writes. Then look at the clip's frames with `scripts/sheet.sh`, and run `scripts/hear.py` on it to check each sound the shot card asks for.
4. For a generator without a reference file in this skill, measure: the length and size controls, when a take is charged and whether a failed take costs, the download route, whether a seed makes the same take again at a higher size, and the output frame rate and size. Write what the pilot measures into the plan's Tool facts table with the date, and into `notes/<tool>.md`; adding it to this skill is a separate change in the skill's own repository.
5. When paid generation follows, end the turn at the pilot gate with: the review page (`scripts/review-page.sh`, stage 4), the full path of each pilot file, the numbers `check-take.sh` printed, and each item only the user's eyes or ears can confirm, such as every sound the shot cards prompt. On a desktop session add a `! xdg-open <file>` line for each file.

Done when the pilot build passes `check-export.sh`, and, when paid generation follows, the user has approved the pilot in chat.

## 4. Make the parts

Make the parts in rounds, so the budget goes to the shots that are weakest in the film rather than in isolation:

1. Draw a start picture for every shot whose first frame is known ([`references/video-prompts.md`](references/video-prompts.md) says why), from the approved masters.
2. Make one take of every shot; a pilot take that passed counts as its shot's take.
3. Build a rough cut with music and sound through `assemble.sh`, and watch it.
4. Retake only the shots that are weak in the rough cut, changing one thing per retake.

- During the pilot, make one part per request and look at it before you make the next. After the pilot gate, the takes of one approved shot card may go as one batch, and images that do not depend on each other may be made in parallel.
- The browser is one lane: drive it from one script at a time. While a batch renders, do the work that needs no browser, such as the next pictures, the music and the rough cut.
- Read the balance again just before the first paid take; it can differ from the one read during the interview.
- Before each paid generation, read back from the page or the request the settings and the attached inputs, and compare them with the shot card.
- Track spending with `scripts/ledger.sh` (run it with `--help` for the file format), one file per unit: run `init` with the budget and the balance read at the start, `check <price>` before each paid take, `add` at submission, `settle` when the take finishes or fails, and `reconcile <balance now>` with the balance read after each batch; a ledger whose surface shows no balance has no reconcile, and `check` is its only guard. A non-zero exit stops spending until you find the difference or the user raises the budget.
- After you submit a batch, start a background wait on it and end the turn with `ledger.sh show`, the takes still rendering and the expected finish.
- Name each download from the prompt or job the tool shows for it, never from its place in a list, then run `check-take.sh` and `sheet.sh` on it and look at every sheet before you add it to `manifest.md`. `check-take.sh` sees black, cuts and duplicates; the frames show the rest, so look at each one as a viewer would: every body whole and joined to its limbs, every body fitting the space around it (a head through a car roof, a hand on a bed with no arm), every face and place matching the masters. Look at each start picture the same way before you generate from it, and check a fault on the original file before you raise it with the user: a small copy made a left-hand-drive car look right-hand drive.
- Make new scenes from the approved master images, never from the latest scene, so the look does not drift.
- Picks: write `review/list.tsv` from `manifest.md` and `check-take.sh`'s output, one row per take, or per picture at the look gate (scene, file, note, `*` on your pick, reason), run `scripts/review-page.sh review review/list.tsv`, and give the user the page it prints. The user picks in chat; write the picks into the Scenes table.
- Tool notes: [`references/flux-video.md`](references/flux-video.md) for FLUX video, [`references/google-flow.md`](references/google-flow.md) for Flow clips, made in the browser with `scripts/flow.py` or through the Gemini API with `scripts/omni.py`, [`references/images.md`](references/images.md) for generated stills, and [`references/sound.md`](references/sound.md) for music and effects.

Done when every part in the plan has a picked take in `manifest.md` and the Scenes table, every ledger with a start balance reconciles and no row is pending, and the look gate, when the plan lists it, is approved.

## 5. Assemble

The default route is `scripts/assemble.sh`. Use Google Vids when the plan requires an editable project or editor-generated music.

- **assemble.sh**: fill the plan's Scenes and Build tables, taking Start and End from `check-take.sh`'s kept range, write each card file, and give a still image or a logo its own row with the image file as Source. For a film rendered as one file, give each beat its own Scenes row with Start and End in that file, Join `cut` and an empty Gain, so the check writes a frame for each. Leave the Build table's `music` empty for a film without music, and give its muted clips and stills Kind `silent`; then run `scripts/assemble.sh plan.md cut/<name>` from the project folder (`--help` prints the table and card formats). It builds the full-size build, a 1080p preview, one file per extra aspect ratio with cards set again for it, captions, and a poster frame, and runs stage 6's check on each film.
- **Animation drawn in code**, such as graphics and text timed to spoken words: HyperFrames is one good option. It renders an HTML film to one file (`npx hyperframes@<version> render --help`), which goes into the Scenes table as the Source. Pick another tool when it suits the film better, and name the choice and its reason in the plan.
- **Google Vids**: trim clips to the Scenes table locally with ffmpeg (`nix shell nixpkgs#ffmpeg` when it is missing) before you upload them, so the editor only places them; then follow [`references/google-vids.md`](references/google-vids.md), whose helpers are in `scripts/vids.sh`. When the editor blocks a step twice after a fresh look at the cause, the fallback is `assemble.sh`; when the plan requires an editable project, ask the user before you switch.
- For a clip with speech, find where the speech starts and ends with `silencedetect`, and keep at least 0.3 s of the clip before the first word and after the last, so no syllable is lost.
- Set the music level by measurement, never by an editor's percent control: music-only parts at a mean of about −28 to −30 dB, speech parts at least 6 dB above the average of the music-only parts. `assemble.sh` does this from the Build table's `music-db` when `music` is a file.
- For clips with their own sound, even them out with the Scenes table's Gain column, lay effects, ambience and music in parts in the Sounds table (with Build `music` set to `sounds`), and set the film's `loudness`, such as `-14` for phones; `assemble.sh --help` gives the formats and [`references/sound.md`](references/sound.md) the levels that worked.
- For a film that goes to Instagram, set Build `target` to `instagram` and take the size and frame rate from [`references/instagram.md`](references/instagram.md), which also covers the upload.
- To raise a clip's frame rate, run `scripts/smooth.sh` on the picked take and look at the result as [`references/instagram.md`](references/instagram.md) says; a higher Build `fps` alone only repeats frames.

Done when `assemble.sh` exits 0, or on the Vids route when the editor's timeline matches the Scenes table: order, lengths, joins and music.

## 6. Export and check

On the Vids route, export and download the file. Then, on either route, every film is checked with `scripts/check-export.sh <film> cut/check-<name>/ <segments file>` (`assemble.sh` runs it itself and writes the segments file; on the Vids route write it from the Scenes table, `--help` prints the format). The script writes a copy without subtitle and caption tracks, because a Vids MP4 carries automatic captions that misspell names, and prints the streams, the level of each segment, silences, black inside the film, loudness and true peak, then writes a frame sheet and one full frame per card; a true peak above −1 dBFS fails. Pass `--no-music` for a film without music and `--allow-black <start>-<end>` for black the plan intends.

Look at every frame image it writes. A check fails when the script prints a FAIL line, when the format or length differs from the plan, or when a frame shows a scene missing, out of order, or a wrong letter on a card. On a failure, fix the cut list or the editor, build again and rerun the check. Keep the previous delivered file until the new one passes. When another model reviews the cut, check each of its findings on full-size frames before you change anything: a reviewer looking at small frames called a meow a yawn.

Done when each channel's clean copy passes every check, sits in `final/` under the name in the plan, and, when the plan lists the final-files gate, the user has approved it.

## 7. Report

Update `plan.md` (Status, Tool facts, any departure from the plan with its reason) and write a short report beside it: the full path of each file in `final/`, the editor project link on the Vids route, the checks with their numbers, the spending from `ledger.sh show`, the departures, and what the user could still check, such as watching it on a phone. Remove duplicate uploads the run made in a tool's library and close every browser tab you opened. Delete the builds in `cut/` that the delivered files and the report do not need; one run's builds filled 3.8 GB. Share or publish the video only when the plan says so and the final-files gate, when listed, is approved.

A later change, such as new card text or another music level, edits the plan's tables and reruns `assemble.sh`, or on the Vids route reopens the same editor project; then rerun stage 6, replace the files in `final/` and update the report.
