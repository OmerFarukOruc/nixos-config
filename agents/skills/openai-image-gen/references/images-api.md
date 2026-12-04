# Images API

Use the key for the selected OpenAI API project. If the SDK environment specifies an organization or project override, ensure it belongs to the chosen billing context before sending. The helper reads `OPENAI_API_KEY`. When the user has identified a protected key file, load it into the command environment with shell tracing off. For example, prefix the command with `OPENAI_API_KEY="$(< "$key_file")"` where `key_file` holds the file path (on a host using the local OpenAI key convention, `key_file="$HOME/.config/openai/key"`). Keep the key out of arguments, prompts, and logs.

Generate one PNG with the chosen settings and an unused output path. The helper uses the official OpenAI Python SDK with automatic retries disabled. Use Python with `openai` and `pillow` installed, or run it with uv:

```bash
uv run --no-project --with openai --with pillow python "$SKILL_DIR/scripts/images_api.py" \
  --image-model gpt-image-2.6-flare --quality low --size 1536x864 \
  --prompt 'A red ceramic cup on a pale blue table. Leave room on the left for a title.' \
  --output ./slide-draft.png
```

For an edit, pass the target as the first `--reference`. Add another `--reference` for each additional input in prompt order. The helper sends these files through the edits endpoint. For example, add `--reference ./slide-draft.png --complexity low` with the prompt “Change only the cup to yellow. Preserve the framing, shadows, and empty space.” Use `--prompt-file` for a longer brief or `--background transparent` for a cutout.

The helper writes the PNG from the decoded 8-bit pixels, so the file holds none of the response's metadata, and exits without a file when the response is not a still 8-bit PNG. It prints decoded dimensions and transparency, requested model and quality, and returned quality when available. Inspect the saved PNG before delivering. Exit 5 retains the saved file for inspection when the settings could not be verified. It does not authorize a retry. If a connection fails after sending, the billing outcome can be unknown. Report the failure before another attempt.

A live request on 2026-11-24 returned a 1024×1024 PNG and reported low quality with Flare requested. The edit request was checked locally with the SDK; a live edit was outside that check.

For requests beyond the PNG helper, use the official SDK on the selected API project with the same retry and credential handling. Follow the [Images API examples](https://developers.openai.com/api/docs/guides/image-generation) for the requested format or edit control:

- For SVG, use generations, a single output, and no streaming. Decode the returned base64 to an SVG file and inspect the rendered result.
- For an animated GIF, use generations or edits and the guide’s GIF-specific sizes, frame count, and frame duration. Inspect the animation and loop.
- For a markup-guided edit, supply a transparent PNG overlay matching the first image’s dimensions. A mask identifies a region through its alpha channel. Describe the change and what to preserve. Omit `input_fidelity` on Images 2.6 edits.

## Maximum resolutions by aspect ratio

Use `quality=max` for the highest rendering quality. Keep explicit pixel dimensions when supplied. Under the [Images API still-image limits](https://developers.openai.com/api/docs/guides/image-generation), the following nine canvases use the full 8,294,400 pixels. Each edge is divisible by 16 and at most 3840 pixels. The longer edge can be at most three times the shorter edge.

| Ratio | Full-budget canvas | Rotated canvas |
| --- | --- | --- |
| 1:1 | 2880×2880 | Same |
| 100:81 | 3200×2592 | 2592×3200 |
| 36:25 | 3456×2400 | 2400×3456 |
| 25:16 | 3600×2304 | 2304×3600 |
| 16:9 | 3840×2160 | 2160×3840 |

When the destination calls for a particular shape, use the largest canvas at that exact ratio. Common shapes have these maxima.

| Landscape ratio | Maximum width × height | Portrait ratio | Maximum width × height |
| --- | --- | --- | --- |
| 1:1 (square) | 2880×2880 | 1:1 | 2880×2880 |
| 5:4 | 3200×2560 | 4:5 | 2560×3200 |
| 4:3 | 3264×2448 | 3:4 | 2448×3264 |
| 3:2 | 3504×2336 | 2:3 | 2336×3504 |
| 16:10 | 3584×2240 | 10:16 | 2240×3584 |
| 5:3 | 3680×2208 | 3:5 | 2208×3680 |
| 16:9 | 3840×2160 | 9:16 | 2160×3840 |
| 2:1 | 3840×1920 | 1:2 | 1920×3840 |
| 21:9 | 3808×1632 | 9:21 | 1632×3808 |
| 3:1 | 3840×1280 | 1:3 | 1280×3840 |

For a display, derive the ratio from its native pixel dimensions. For any custom ratio, reduce it to lowest terms `a:b` first (for example, 21:9 becomes 7:3). Consider sizes `(16 × a × k) × (16 × b × k)` for positive integers `k`. Choose the largest that meets the edge, aspect-ratio, and total-pixel limits in the skill. If none fits, explain the constraint and offer the nearest supported shape.

## 4K Sunburst cost comparison

Two standard Images API generations on 2026-11-24 used Sunburst, an identical text-only prompt for a vintage camera, high complexity, and opaque PNG output. Both PNGs measured 3840×2160 (8,294,400 pixels), and each response reported the requested quality.

| Quality | Calculator output estimate | API output tokens | Output cost from usage | Total with prompt |
| --- | ---: | ---: | ---: | ---: |
| xhigh | $0.17790 | 5,930 | $0.17790 | $0.178645 |
| max | $0.40026 | 13,342 | $0.40026 | $0.401005 |

Each request used 149 text input tokens and zero image input tokens. At $5 per million text input tokens, the prompt added $0.000745 per image. Image output cost $30 per million tokens. Totals use the published standard rates before credits. The responses supplied usage counts; the account invoice and credit balance were not checked. [Cost calculator](https://developers.openai.com/api/docs/guides/image-generation#calculating-costs) and [standard pricing](https://developers.openai.com/api/docs/pricing#image-generation).

At these settings max cost about 2.25 times as much for image output. Both renders reproduced “ASTRA 35” and “50 mm” legibly. One image per setting establishes a cost example; it gives limited evidence about visual quality on other prompts.

A second text-only pair used the same 4K Sunburst settings and a longer prompt for a six-moth exhibition plate. Each request used 450 text input tokens. Image output again used 5,930 tokens at xhigh and 13,342 at max, giving totals of $0.18015 and $0.40251 including the prompt at the rates above.

In a blind comparison both images reproduced all six captions and the specified marking counts. At native resolution, max carried individual wing scales through the white crescent marks. Xhigh drew sharper crescent edges and more distinctly tapered tails. For these two briefs, xhigh was sufficient for legibility and counts. Offer max when the treatment of fine texture is worth roughly $0.22 extra per 4K image at these rates. With one render per setting per brief, this is a starting recommendation for similar work.
