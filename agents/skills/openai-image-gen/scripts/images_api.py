import argparse
import base64
import os
from contextlib import ExitStack
from pathlib import Path

from generate_image import (
    IMAGE_TOOL_MODELS,
    PNG_ERRORS,
    VALID_BACKGROUND,
    VALID_QUALITY,
    die,
    load_prompt,
    pixel_png,
    validate_size,
)
from openai import APIError, APIStatusError, OpenAI


def main():
    parser = argparse.ArgumentParser(
        description="Generate or edit one PNG through the OpenAI Images API."
    )
    parser.add_argument("--image-model", choices=IMAGE_TOOL_MODELS, required=True)
    parser.add_argument("--quality", choices=sorted(VALID_QUALITY), required=True)
    parser.add_argument("--size", type=validate_size, required=True)
    parser.add_argument("--complexity", choices=("low", "medium", "high"))
    parser.add_argument("--background", choices=sorted(VALID_BACKGROUND))
    parser.add_argument("--reference", type=Path, action="append", default=[])
    parser.add_argument("--prompt")
    parser.add_argument("--prompt-file")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    params = {
        "model": args.image_model,
        "quality": args.quality,
        "size": args.size,
        "prompt": load_prompt(args),
        "output_format": "png",
        "n": 1,
    }
    if not params["prompt"].strip():
        parser.error("Supply a nonempty prompt.")
    for path in args.reference:
        if not path.is_file():
            parser.error(f"Reference file missing: {path}")
    if args.complexity:
        params["complexity"] = args.complexity
    if args.background:
        params["background"] = args.background
    if (
        args.output.suffix.lower() != ".png"
        or args.output.exists()
        or not args.output.parent.is_dir()
    ):
        parser.error("--output needs an unused .png path inside an existing directory")
    if not os.getenv("OPENAI_API_KEY"):
        parser.error("Supply OPENAI_API_KEY from the selected API project.")
    with ExitStack() as stack:
        client = stack.enter_context(
            OpenAI(base_url="https://api.openai.com/v1", max_retries=0)
        )
        try:
            if args.reference:
                inputs = [
                    stack.enter_context(path.open("rb")) for path in args.reference
                ]
                result = client.images.edit(image=inputs, **params)
            else:
                result = client.images.generate(**params)
        except APIStatusError as error:
            raise SystemExit(
                f"Images API returned HTTP {error.status_code} ({error.code})."
            ) from None
        except APIError as error:
            raise SystemExit(
                f"Images API request failed ({type(error).__name__})."
            ) from None
    if not result.data or not result.data[0].b64_json:
        raise SystemExit("Images API returned no image data.")
    try:
        response_png = base64.b64decode(result.data[0].b64_json, validate=True)
    except ValueError:
        raise SystemExit(
            "Invalid image encoding in a completed API response. Check usage before retrying."
        ) from None
    try:
        pixels, clean_png = pixel_png(response_png)
    except PNG_ERRORS as error:
        raise SystemExit(
            f"The completed API response is not a still 8-bit PNG ({error}); nothing was saved. Check usage before retrying."
        ) from None
    with args.output.open("xb") as output:
        output.write(clean_png)
    size = f"{pixels.width}x{pixels.height}"
    transparent = pixels.mode == "RGBA" and pixels.getchannel("A").getextrema()[0] < 255
    print(f"Saved {args.output}; PNG {size}; transparent pixels: {transparent}")
    print(
        f"Requested {args.image_model}, quality {args.quality}; returned quality: {result.quality}"
    )
    if (
        args.size not in ("auto", size)
        or args.quality not in ("auto", result.quality)
        or (args.background == "transparent" and not transparent)
        or (args.background == "opaque" and transparent)
    ):
        die("Saved image has mismatched or unverified settings.", code=5)


if __name__ == "__main__":
    main()
