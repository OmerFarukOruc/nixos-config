# Instagram: the best file, and what survives

Instagram encodes every upload again, so the file decides only what it starts from. On 2026-12-27 a 1080x1920 Reel of 3.9 Mbps was served to a viewer without a login as 720x1280 at 0.86 Mbps, 30 fps. The signed-in app was not measured. The head of Instagram said in 2024 that videos with more views get a better encode ([report](https://www.engadget.com/social-media/mosseri-confirms-instagram-reduces-video-quality-for-posts-that-arent-raking-in-views-233033536.html)), so a low rate on a Reel with few views does not prove a fault in the file.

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

Card text sizes are pixels of the build, so multiply them by 4/3 when a 1080x1920 plan becomes 1440x2560; still images and captions scale with the build. A picture needs at least as many pixels as it fills in the build: 1440 across for one that spans a 1440x2560 frame.

Instagram's [creator page](https://creators.instagram.com/blog/best-camera-settings-instagram-reels/) (read 2026-12-27) asks for 2K, 60 fps and HDR. Keep the film in SDR, the only colour `assemble.sh` writes: drawings have no HDR range to gain, and a conversion can shift a flat ground colour.

HyperFrames, measured with 0.10.59: `hyperframes render <dir> --resolution portrait-1440p --fps 60 --crf 4 -o clips/film.mp4`; 6 s took 10 s. Lay the composition out at 1080x1920: the flag keeps that layout and draws it finer. An animation that steps its own timeline, such as `ease:"steps(...)"` at 15 a second, still moves 15 times a second in a 60 fps file, so raise the steps too.

## Free zones

Keep text, logos and faces out of the top 14%, the bottom 35% and 6% at each side, where Instagram lays its caption and buttons. That leaves x 65 to 1015 and y 269 to 1248 on 1080x1920, and x 87 to 1353 and y 359 to 1664 on 1440x2560. Meta asks this of [ads](https://www.facebook.com/business/ads-guide/update/video/instagram-reels) (read 2026-12-27); for other Reels it is the safe default. `assemble.sh` places text without regard to them:

- **Subtitles:** in an animation drawn in code, draw them in the HTML. For other films an `.srt` burns in at the very bottom, inside the covered part. Convert it with `ffmpeg -i subs.srt subs.ass`, change the end of its `Style:` line from `2,10,10,10,1` to `2,24,24,101,1` (side and bottom margins), and give Build `captions` the `.ass` file.
- **Cards:** a card is centred on the whole frame, so keep its text under 576 px tall on 1080x1920 and 768 px on 1440x2560.

## More frames: smooth.sh

`scripts/smooth.sh <clip> <out.mp4> [fps]` draws the frames between the real ones with RIFE. It adds smoothness, never detail, and it can lose some: a drawn frame is a guess.

- Tested on 2026-12-27 by removing every second frame of three generated 24 fps clips and comparing the redrawn frames with the real ones: slow movement came back nearly the same (SSIM 0.98), rain and fine ink lines came back softer (0.83), and a sudden jump gave ghosts and a cat without ears. RIFE beat ffmpeg's `minterpolate` on each clip's average.
- For a fast take without a cut, such as a chase, set `SCENE_THRESH=100`. The default of 12 can take the movement itself for cuts; the script then repeats frames without a message, and the movement stutters.
- Prefer 48 for a 24 fps clip: every second frame is then a real one. At 60 only one in five is.
- Look at the result with `scripts/sheet.sh --fps 8` around the fastest movement, hands, faces and lettering. When a frame smears, use the original clip.

An AI upscaler invents texture in the same way. Generate or render at the larger size instead.

## Upload and look

1. Move the file to the phone without a messenger, because messengers compress video. On the phone turn on "Upload at highest quality" in Instagram's settings, under Media quality, before posting. Post from the app: in [one blog's test](https://lpic.cc/en/blog/meta-reels-threads-ig-quality-test) of one clip the iPhone app's copy was slightly closer to the original than the browser's (SSIM 0.951 to 0.937), which is weak evidence.
2. After posting, list what a viewer without a login gets, without downloading it: `nix run nixpkgs#yt-dlp -- --ignore-config -F <reel address>`. Report the largest size and its rate beside the file's.

Large text and firm outlines survive the second encode; hairlines and fine hatching do not.
