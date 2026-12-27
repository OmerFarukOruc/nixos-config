# Instagram: the best file, and what survives

Instagram encodes every upload again, so the file decides only what it starts from. On 2026-12-27 a 1080x1920 Reel of 3.9 Mbps was served to a viewer without a login as 720x1280 at 0.86 Mbps, 30 fps. The signed-in app was not measured.

## Build

- Set `target` to `instagram` and `loudness` to `-14` in the Build table. `assemble.sh` then keeps the scenes lossless until one final encode, within the [publishing rules](https://developers.facebook.com/docs/instagram-platform/instagram-graph-api/reference/ig-user/media), and `check-export.sh --target instagram` checks them; its `--help` lists them. The sound stays at 256 kbps: the rules name 128 kbps, the ads guide "128 kbps or higher", and the Reel above was accepted at 256.
- A finished file from elsewhere, such as a Vids export, is rebuilt with `assemble.sh` as a plan with one scene, because exports break the keyframe and edit list rules.
- Upload the checked file in `final/`, never the `-1080p` preview.

## Size and frame rate, by source

| Source | size | fps |
|---|---|---|
| Animation drawn in code | 1440x2560, the size of Meta's [ads guide](https://www.facebook.com/business/ads-guide/update/video/instagram-reels); render at that size, because enlarging a 1080 render adds nothing | 60 for smooth motion, 30 for a hand-drawn look in steps |
| Generated clips | their own, 1080x1920 | their own 24, or 48 through `scripts/smooth.sh` when a look at the result passes |
| Phone footage | as filmed, at most 1920 wide | as filmed, at most 60 |

Cards, still images and captions are sized in pixels of the build, so multiply them by 4/3 when a 1080x1920 plan becomes 1440x2560.

HyperFrames, measured with 0.10.59: `hyperframes render <dir> --resolution portrait-1440p --fps 60 --crf 4 -o clips/film.mp4`; 6 s took 10 s. An animation that steps its own timeline, such as `ease:"steps(...)"` at 15 a second, still moves 15 times a second in a 60 fps file, so raise the steps too.

## More frames: smooth.sh

`scripts/smooth.sh <clip> <out.mp4> [fps]` draws the frames between the real ones with RIFE. It adds smoothness, never detail, and it can lose some: a drawn frame is a guess.

- Tested on 2026-12-27 by removing every second frame of three generated 24 fps clips and comparing the redrawn frames with the real ones: slow movement came back nearly the same (SSIM 0.98), rain and fine ink lines came back softer (0.83), and a sudden jump gave ghosts and a cat without ears. RIFE beat ffmpeg's `minterpolate` on each clip's average.
- Prefer 48 for a 24 fps clip: every second frame is then a real one. At 60 only one in five is.
- Look at the result with `scripts/sheet.sh --fps 8` around the fastest movement, hands, faces and lettering. When a frame smears, use the original clip.

An AI upscaler invents texture in the same way. Generate or render at the larger size instead.

## Upload and look

1. Move the file to the phone without a messenger, because messengers compress video. On the phone turn on "Upload at highest quality" in Instagram's settings, under Media quality, before posting.
2. After posting, list what a viewer without a login gets, without downloading it: `nix run nixpkgs#yt-dlp -- --ignore-config -F <reel address>`. Report the largest size and its rate beside the file's.

Large text and firm outlines survive the second encode; hairlines and fine hatching do not.
