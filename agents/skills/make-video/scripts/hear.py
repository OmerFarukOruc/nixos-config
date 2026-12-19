#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["numpy", "torch", "torchaudio", "transformers"]
# [[tool.uv.index]]
# name = "pytorch-cpu"
# url = "https://download.pytorch.org/whl/cpu"
# explicit = true
# [tool.uv.sources]
# torch = { index = "pytorch-cpu" }
# torchaudio = { index = "pytorch-cpu" }
# ///
"""Usage: hear.py [--no-speech] [--language <code>] <audio or video>...
       hear.py --levels [--step <s>] <file> [<other file>]

Tells what a clip sounds like, for an agent that cannot listen.

Default: for each second, the level in dB and the sounds a model names in it
(AudioSet labels such as Meow, Growling, Splash, Music, Speech, with scores
from 0 to 1), then the words a speech model writes down in the seconds where
a speech label scores above 0.2. The speech model writes words into noise
too, such as "Thank you for watching!", so trust words only where the
seconds above them name Speech. --language, such as tr, sets the language of
the words instead of guessing it.

--levels: the level in dB of each step (default 1 s), no models. With a
second file it prints both and their difference, such as clip sound against
music.

The first run downloads the models, about 1.3 GB, into the Hugging Face cache
(~/.cache/huggingface/hub). Needs uv, which installs the Python packages on
the first run, and ffmpeg on PATH or nix.

Exit codes: 0 done; 1 a file could not be read; 2 bad arguments.
"""

import argparse
import math
import os
import re
import shutil
import subprocess
import sys

try:
    import numpy as np
except ImportError:
    # Started as "python3 hear.py": let uv install the packages listed at the top.
    os.execvp("uv", ["uv", "run", "--script", __file__, *sys.argv[1:]])

RATE = 16000
SOUNDS = "MIT/ast-finetuned-audioset-10-10-0.4593"
SPEECH = "openai/whisper-small"
SPEECH_SCORE = 0.2


def ffmpeg():
    if shutil.which("ffmpeg"):
        return ["ffmpeg"]
    return ["nix", "shell", "nixpkgs#ffmpeg", "-c", "ffmpeg"]


def samples(path):
    done = subprocess.run(
        [*ffmpeg(), "-nostdin", "-v", "error", "-i", path, "-vn", "-ac", "1"]
        + ["-ar", str(RATE), "-f", "f32le", "-"],
        capture_output=True,
        check=False,
    )
    if done.returncode or not done.stdout:
        raise OSError(f"cannot read {path}: {done.stderr.decode()[-300:].strip()}")
    return np.frombuffer(done.stdout, dtype=np.float32).copy()


def db(part):
    """Level in dB, or None past the end of a shorter file."""
    return 20 * np.log10(np.sqrt(np.mean(part**2)) + 1e-9) if len(part) else None


def levels(paths, step):
    tracks = [samples(p) for p in paths]
    size = int(step * RATE)
    print("time", *paths, *(["difference"] if len(paths) == 2 else []), sep="\t")
    for start in range(0, max(len(t) for t in tracks), size):
        row = [db(t[start : start + size]) for t in tracks]
        both = len(row) == 2 and None not in row
        extra = [f"{row[0] - row[1]:+.0f}" if both else "-"] if len(row) == 2 else []
        shown = ("-" if v is None else f"{v:.0f}" for v in row)
        print(f"{start / RATE:.1f}", *shown, *extra, sep="\t")


def spans(seconds, length):
    """Merge the seconds that hold speech into spans with half a second around them."""
    found = []
    for s in seconds:
        start, end = max(0.0, s - 0.5), min(length, s + 1.5)
        if found and start <= found[-1][1]:
            found[-1][1] = end
        else:
            found.append([start, end])
    return found


def describe(paths, speech, language):
    import torch
    from transformers import (
        ASTFeatureExtractor,
        ASTForAudioClassification,
        pipeline,
    )
    from transformers.utils import logging

    logging.set_verbosity_error()
    logging.disable_progress_bar()
    features = ASTFeatureExtractor.from_pretrained(SOUNDS)
    model = ASTForAudioClassification.from_pretrained(SOUNDS).eval()
    labels = model.config.id2label
    talking = [
        i
        for i, name in labels.items()
        if "speech" in name.lower() or name.startswith(("Conversation", "Narration"))
    ]
    words = pipeline("automatic-speech-recognition", model=SPEECH) if speech else None
    for path in paths:
        audio = samples(path)
        print(f"== {path}")
        voiced = []
        for second in range(max(1, math.ceil(len(audio) / RATE))):
            # Two seconds around each second give the model enough to name a short sound.
            part = audio[
                max(0, int((second - 0.5) * RATE)) : int((second + 1.5) * RATE)
            ]
            with torch.no_grad():
                inputs = features(part, sampling_rate=RATE, return_tensors="pt")
                scores = torch.sigmoid(model(**inputs).logits[0])
            score = float(scores[talking].max())
            if score > SPEECH_SCORE:
                voiced.append((second, score))
            top = scores.topk(5)
            named = ", ".join(
                f"{labels[int(i)]} {v:.2f}"
                for v, i in zip(top.values, top.indices)
                if v > 0.05
            )
            level = db(audio[second * RATE : (second + 1) * RATE])
            print(f"{second:3d}s {level:4.0f} dB  {named}")
        if not words:
            continue
        if not voiced:
            print(f"words: none, no second scores above {SPEECH_SCORE} for speech")
            continue
        # The speech model writes words into any noise, so it hears only the seconds with speech.
        options = {"task": "transcribe", **({"language": language} if language else {})}
        for start, end in spans([s for s, _ in voiced], len(audio) / RATE):
            part = audio[int(start * RATE) : int(end * RATE)]
            text = words({"raw": part, "sampling_rate": RATE}, generate_kwargs=options)
            score = max(v for s, v in voiced if start <= s < end)
            said = re.sub(
                r"(\S+)(?: \1){3,}",
                lambda m: f"{m[1]} (x{m[0].count(' ') + 1})",
                text["text"].strip(),
            )
            print(f"words {start:.1f}-{end:.1f}s, speech {score:.2f}: {said[:200]}")


def main():
    parser = argparse.ArgumentParser(usage=__doc__, add_help=False)
    parser.add_argument("-h", "--help", action="store_true")
    parser.add_argument("--levels", action="store_true")
    parser.add_argument("--step", type=float, default=1.0)
    parser.add_argument("--no-speech", action="store_true")
    parser.add_argument("--language")
    parser.add_argument("files", nargs="*")
    args = parser.parse_args()
    if args.help:
        print(__doc__)
        return 0
    if not args.files or (args.levels and len(args.files) > 2) or args.step <= 0:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        if args.levels:
            levels(args.files, args.step)
        else:
            describe(args.files, not args.no_speech, args.language)
    except OSError as problem:
        print(f"ERROR {problem}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
