# Plan: <video title>

Project folder: `<path>`. This file, `manifest.md` and the ledgers hold the state of the video; update Status after each stage.

## Decisions

One row per interview branch, with the user's answer or "you decide" and what you chose. Story, Parts and Real subjects have their own sections below.

| Branch | Decision |
|---|---|
| Purpose: audience, feeling, private or published | |
| Shape: length, aspect ratio of the full-size build, resolution, deadline | |
| Language of speech and text, and its style guide | |
| Voice: who says which line, voice source | |
| Music: source and mood | |
| Brand assets: logo file, colours, font | |
| Tools and spending surface: generators, assembly route, where the balance is spent, balance read at start, budget | |
| Who starts paid generations | the user, or the agent through an API runner, the MCP server, or the agent-browser skill |
| Gates | fixed: plan, pilot (when paid generation follows); recommended: look, final files |
| Authorship of the creative drafts | |
| Channels and outputs | one row per channel in Outputs below |
| Editable project required | yes or no |
| Plan approved | date, and the user's words; covers the budget and the text cards |

## Outputs

| Channel | Aspect ratio | Size | Captions | Poster | File in `final/` |
|---|---|---|---|---|---|

A channel that needs another length gets its own plan file, such as `plan-<channel>.md`, with its own Scenes and Build tables.

## Story

The concept in two or three sentences, and the research report or consult answers it rests on.

## Scenes

The cut list that `scripts/assemble.sh` reads; keep exactly these columns.

| Scene | Source | Start | End | Join | Kind | Gain | Content |
|---|---|---|---|---|---|---|---|
| T0 | cards/title.txt | | 3 | fade 0.5 | card | | title card |

- **Source**: a clip path such as `clips/S1_take02_uhd.mp4`, a still image such as `images/logo.png`, or a card file `cards/<name>.txt`. Before a take is picked, write the planned route, such as `generated clip`, and replace it with the path after the pick.
- **Start**, **End**: seconds in the source clip; take them from `check-take.sh`'s kept range. Before the pick, write Start 0 and the planned length as End. A still or card row leaves Start empty and gives its length as End.
- **Join**: to the next scene, `cut` or `fade <s>`.
- **Gain**: dB for the clip's own sound, to even out takes; empty leaves it alone.
- **Content**: free text, which `assemble.sh` ignores.
- **Kind** decides the scene's sound and is the kind `scripts/check-export.sh` checks:

| Kind | Sound in the film |
|---|---|
| card | a text card under music |
| music | music only: a muted clip or a still; `assemble.sh` mutes the clip |
| speech | the clip's own sound, with speech, kept under the music |
| clip | the clip's own sound, without speech, kept under the music |
| silent | no sound: a muted clip or a still in a film without music |

Length of the film = the sum of the scene lengths minus the fade overlaps.

A clip whose speed, crop or colour changes is made as a new file in `clips/`, such as `clips/S14_fast.mp4`, with the command beside it in `run/`, and its Scenes row points at that file.

## Sounds

Effects, ambience and music in parts, laid over the scenes; "none" when the film needs only the Build table's `music`. The skill's `references/sound.md` says how to make and level them.

| File | Start | Offset | Length | Gain | Fade in | Fade out | Duck |
|---|---|---|---|---|---|---|---|
| audio/forest.mp3 | S04 | 5 | 12 | -7 | 0.4 | 1.2 | yes |

Start is seconds in the film or a scene with an offset, such as `S04+0.85`; Offset is seconds into the file; Duck `yes` lowers the sound under the clips' own sound. When this table carries the music, set Build `music` to `sounds`.

## Build

| Key | Value |
|---|---|
| size | 3840x2160 |
| fps | 24 |
| font | |
| card-bg | 000000 |
| card-box | |
| music | |
| music-offset | 0 |
| music-db | -29 |
| end-fade | 0.6 |
| loudness | |
| formats | |
| captions | |
| poster | |
| allow-black | |
| target | |

`scripts/assemble.sh --help` describes each key. Leave a value empty to use the script's default (font: the system's sans-serif font) or to turn the key off; an empty `music` makes a film without music. `poster` is the time of the poster frame, taken from the full-size build. `loudness` is the film's LUFS, such as -14 for phones and social apps. `music` is a file, or `sounds` when the Sounds table carries the music. `target` is `instagram` for a film that goes there; the skill's `references/instagram.md` gives its size and fps.

## Shot cards

One card per generated part, here or in `shots/<scene>.md`: the exact prompt (for Flow in its own file, `shots/<scene>.txt`), the start picture and any end picture, or the inputs with their roles in order, the settings to read back before generating (model, size, length, number of outputs, shown price), every sound the prompt asks for (or "no music, no speech"), the spoken line quoted unchanged, the speaker and the silent listener, and the take name to save. When a vertical or square output is planned, keep the action inside the centre crop of that aspect ratio.

## References and looks

Each real subject and its reference images in `refs/`, with their source. The approved master image of each character or style, once it exists.

## Text cards

Each card's file in `cards/` and its exact text, line breaks included, with font, size and colours. The plan approval covers this text.

## Music and voice

Music source, prompt and mood, and planned level: music-only parts about −28 to −30 dB mean, speech at least 6 dB above the average of the music-only parts, and the film's loudness. Effects and their sources. Voice source for each line.

## Pilot

The pieces the pilot makes, the check that passes each, and the gate message: the review page, each pilot file's full path, `check-take.sh`'s numbers, and each item only the user's eyes or ears can confirm.

## Costs

The budget and its unit, the price per part, the expected total, and the ledger files (`ledger-<unit>.tsv`).

## Tool facts

| Fact | Measured value | Date | How measured |
|---|---|---|---|

## Status

| Stage | State | Evidence |
|---|---|---|
| 1 Interview | done | |
| 2 Plan | waiting for approval | |
| 3 Pilot | not started | |
| 4 Parts | not started | |
| 5 Assemble | not started | |
| 6 Export and check | not started | |
| 7 Report | not started | |
