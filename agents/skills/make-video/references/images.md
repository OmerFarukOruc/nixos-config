# Generated still images

How to make the master images, scene backgrounds, props and start frames a video needs.

## Generating

Use one route and model for every image of a film, so the look holds and the sizes match the video. Two routes have made a film's images:

- **OpenAI**: read [`../../openai-image-gen/SKILL.md`](../../openai-image-gen/SKILL.md) and follow it for each image: route, model, size, cost and the API call. Only the user can start that skill, so read the file instead of invoking it. Recommend its API route, because it takes exact sizes, such as `1536x864` for 16:9.
- **Nano Banana 3** (`gemini-nano-banana-3`) through the Gemini API: run `scripts/image.py` (`--help`) for each image, with input images for an edit or a reference. It reserves the list price plus $0.05 in the ledger and settles at the price the answer's usage gives, because thinking tokens add to the list price: 31 images at 9:16 4K came as 3060x5440 PNG and cost $0.120 to $0.152 against a list price of $0.113, in 30 to 60 s each (2026-12-20).

## Masters first

- Make one master image per character or style first, approve it at the look gate, and make every later image from the masters, not from the latest scene, so the look does not drift.
- For a subject that exists (a person, a known character, a pet), pass reference images of the real subject as inputs, saved in the project's `refs/` folder and listed in the plan. Its master is an image generated from those references in the video's style, or, when the video keeps the subject's real look, the clearest reference photo. Text alone gives a generic look of the same kind of subject; two reference images of the original gave a master that matched it.
- Describe a character by its look in prompts. A franchise or character name can point to different looks in different sources and can trigger a policy block, so names stay in labels and spoken lines. When a request is blocked for resemblance to an existing character, ask the user instead of rewording the same look.
- Use one plain, light background colour for masters and props that will be cut out or uploaded as a Character, the same in every image.
- Make each master in its own request and look at it before the next. After the look gate, images that do not depend on each other, such as the start pictures of different shots, may go in parallel: eight took 71 s together, and 1 of 38 images was rejected.
- Leave "film still", "film set" and "movie set" out of prompts: they put studio lamps and a camera into two pictures.
- Keep each image's prompt, request settings, ordered inputs with roles, usage and verdict beside it in `images/`, and list approved files in `manifest.md`. Approved files are the source of truth; a prompt alone does not recreate them.

## Start frames

For a realistic film, draw the characters inside the real place, lit by it, rather than pasting a cut-out into a background; cut-outs look pasted in. Ask for the picture to fill the frame edge to edge, with no paper margins or border: masters drawn on paper passed their margins to two start pictures, and a clip copies the frame it starts from. A start frame for a generated clip has a settled pose, the speaker's face unobstructed, room along the path of the movement, a quiet background, and no generated text. Where an approved pose already fits, composite the approved art into the scene with local tools instead of drawing it again.

To remove or change one thing in an approved picture, edit it instead of drawing it again: "Edit image 1. Remove only the blue and white vase on the console table. Keep everything else exactly the same." This removed a vase and a bear without changing the rest.

## Sizes and formats

Use ffmpeg and ffprobe for image files (`nix shell nixpkgs#ffmpeg` when they are missing), because Python imaging libraries can fail to load in a project's own dev shell.

- Measure an image: `ffprobe -v error -select_streams v:0 -show_entries stream=width,height,pix_fmt -of csv=p=0 <file>`. A `pix_fmt` of `rgba`, `bgra`, `argb`, `abgr`, `ya8`, `ya16`, or one that starts with `yuva` or `gbrap`, means the image has transparency.
- Convert an opaque PNG to JPEG for an upload: `ffmpeg -v error -y -i <in.png> -q:v 2 <out.jpg>`. Keep an image with transparency as PNG.
