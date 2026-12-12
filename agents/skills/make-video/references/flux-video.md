# FLUX video

Facts about FLUX 3.1 Video from Black Forest Labs (BFL), measured on 2026-12-10 in one run of this skill through the API, the MCP server and FLUX Studio. Treat each as a claim the pilot checks again. Prices change and launch discounts come and go, so read them on the [pricing page](https://docs.bfl.ml/quick_start/pricing.md) and from the price the surface shows before each take; the docs index is `https://docs.bfl.ml/llms.txt`.

Contents: [Model](#model), [Balance](#balance), [API](#api), [MCP server](#mcp-server), [Studio](#studio).

## Model

- Sizes: the API names `hd`, `fhd`, `qhd` and `uhd` (720p, 1080p, 1440p, 2160p). At 16:9 they are 1280x704, 1920x1088, 2560x1440 and 3840x2176, because every edge is a multiple of 32; `assemble.sh` crops such a clip to the plan's size. The larger sizes are the same generation as `hd`, enlarged by a video upsampler.
- Every take comes out at 24 fps with sound.
- There is no seed, so a good test take cannot be made again at a larger size. A test take at `hd` proves the prompt and the look; each final take is a new generation, and a bad hand or face is fixed only by another take.
- Length: whole seconds from 5 to 20. The default `auto` holds 20 s of credits at submission, so always set the length.
- Aspect ratios: 21:9, 2:1, 16:9, 4:3, 1:1, 3:4, 9:16, 9:21, or `auto`.
- Inputs: text only, a start frame, or 1 to 8 references (images, video clips or audio). A start frame and references cannot go in one request.
- Failed and moderated requests are not charged.
- 13 of 14 final 4K takes ended in black, and 2 of them also opened on black, so run `scripts/check-take.sh` on every take and trim to its kept range.

## Balance

Credits belong to an organisation, and one login can hold several. FLUX Studio can show a balance that the organisation of an API key or of the MCP sign-in does not hold. Read the balance on the surface that will spend it, and when two surfaces show different balances, ask the user which organisation holds the budget before you build anything. An API key spends the balance of the organisation that was selected when the key was created.

## API

- Submit with `POST https://api.bfl.ai/v1/flux-3.1-video` and the header `x-key`, a JSON body with `prompt`, `references` (each `{type: "image", base64: "data:image/jpeg;base64,..."}`) or a start frame, `mode`, `aspect_ratio`, `duration` and `resolution`. The answer holds `id`, `cost` (the real charge) and `polling_url`.
- Poll `polling_url` with the same header until `status` is `Ready`; `Pending` and `Generating` mean wait. The video URL is `.result.sample`.
- The result URL expires after 1 hour, so a runner downloads the file as soon as the take is ready.
- Keep a runner as a file in `run/` with a dry-run mode that builds the request and prints its settings without sending it.

## MCP server

- Add it for one project with `claude mcp add --scope local --transport http FLUX https://mcp.bfl.ai`; `--scope local` keeps it out of the repository's `.mcp.json`. Remove it with `claude mcp remove FLUX -s local`.
- The user signs in with `/mcp`; the sign-in page also picks the organisation that pays. The `get_credits` tool reads that organisation's balance.

## Studio

The web app at `https://flux.bfl.ai/studio`, driven through the `agent-browser` skill.

- Controls of the create panel: mode, inputs, length (Auto, 5, 10, 15 or 20 s presets and a 5 to 20 s slider), size, aspect ratio, and the number of takes. Set each one and read it back before Create.
- The price shows next to Create before you submit; record it with `ledger.sh add`. The charge happens when the take finishes.
- A take that fails with "This took too long" is not charged and offers Retry.
- The first upload asks for consent; uploads then stay in the library. A second upload of the same file gets a `-2` name, so attach from the library instead of uploading again.
- The order in which you attach images sets their numbers, so "Image 1" in the prompt is the first image attached.
- Popups can cover the controls; press Escape and look again before the next click.
- The viewer's Download button saves to `~/Downloads`. The viewer can ignore a click and still show the previous take, so before you name a download, read the prompt the viewer shows, and compare the file's hash with the takes already saved.
