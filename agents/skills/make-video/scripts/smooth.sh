#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: smooth.sh <clip> <out.mp4> [fps]

Raises a clip's frame rate, default 48, by drawing the frames between its own
with RIFE (through video2x, on the GPU), and keeps its sound, size, length and
colour. The picture between two real frames is invented: look at the result
around fast movement before you use it. Where two neighbouring frames differ by
more than SCENE_THRESH percent (default 12), as at a cut, the frame before is
repeated instead. Run it on one take, before the cut, and put the output in
clips/ as a new file, such as clips/S04_take02_48fps.mp4.

The clip needs a whole frame rate, such as 24 or 30, not 29.97. RIFE_MODEL picks the model, default rife-v4.26.

Needs ffmpeg, ffprobe and video2x; when one is missing and nix is present, the
script runs itself again under `nix shell`. Exit codes: 0 done; 1 the result
does not match the clip; 2 bad arguments or a failed step.
EOF
}
die() {
  echo "$*" >&2
  exit 2
}
case ${1:-} in -h | --help)
  usage
  exit 0
  ;;
esac
[ $# -eq 2 ] || [ $# -eq 3 ] || {
  usage >&2
  exit 2
}
if ! command -v ffmpeg >/dev/null || ! command -v ffprobe >/dev/null || ! command -v video2x >/dev/null; then
  if [ -n "${SMOOTH_IN_NIX:-}" ] || ! command -v nix >/dev/null; then die "ffmpeg, ffprobe or video2x not found"; fi
  SMOOTH_IN_NIX=1 exec nix shell nixpkgs#ffmpeg nixpkgs#video2x -c bash "$0" "$@"
fi

in=$1 out=$2 fps=${3:-48}
[ -f "$in" ] || die "no such file: $in"
[ "$(realpath -m "$in")" != "$(realpath -m "$out")" ] || die "write to a new file, not over the clip"
[[ $fps =~ ^[1-9][0-9]*$ ]] || die "fps must be a whole number, not $fps"
probe() { ffprobe -v error -select_streams v:0 -show_entries "$1" -of csv=p=0 "$2" | head -1 | tr -d ,; }
rate=$(probe stream=r_frame_rate "$in")
num=${rate%/*} den=${rate#*/}
[ $((num % den)) -eq 0 ] || die "$in runs at $rate: only whole frame rates"
src=$((num / den))
[ "$fps" -gt "$src" ] || die "$in already has $src frames a second"
mul=2
while [ $((src * mul % fps)) -ne 0 ]; do mul=$((mul + 1)); done
dur=$(probe stream=duration "$in")
[ -n "$dur" ] && [ "$dur" != N/A ] || dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in")

# The picture may start after the sound; the result starts at the clip's own start.
dur=$(awk -v d="$dur" -v v="$(probe stream=start_time "$in")" -v f="$(ffprobe -v error -show_entries format=start_time -of csv=p=0 "$in")" 'BEGIN{o = v - f; print d + (o > 0 ? o : 0)}')

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tags=$(ffprobe -v error -select_streams v:0 -show_entries stream=color_space,color_transfer,color_primaries,color_range -of default=nw=1 "$in" |
  sed -nE '/=unknown$/d; s/^color_space=/colorspace=/p; s/^color_transfer=/color_trc=/p; s/^color_primaries=(.*)/color_primaries=\1/p; s/^color_range=/range=/p' | paste -sd :)
echo "$in: $src to $fps frames a second, RIFE x$mul"
# video2x loses the last frames of a clip, so it gets spare ones to lose.
ffmpeg -nostdin -v error -y -i "$in" -an -vf "fps=$src:start_time=0,tpad=stop_mode=clone:stop=8" -c:v libx264 -qp 0 -preset ultrafast "$work/in.mkv" || die "could not read $in"
video2x -i "$work/in.mkv" -o "$work/rife.mkv" -p rife --rife-model "${RIFE_MODEL:-rife-v4.26}" -m "$mul" -t "${SCENE_THRESH:-12}" \
  --no-copy-streams --no-progress -c libx264 -e crf=1 -e preset=ultrafast >"$work/log" 2>&1 || {
    tail -5 "$work/log" >&2
    die "RIFE failed on $in"
  }
ffmpeg -nostdin -v error -y -r $((src * mul)) -i "$work/rife.mkv" -i "$in" -map 0:v -map '1:a?' \
  -vf "tpad=stop_mode=clone:stop=-1,fps=$fps:round=down:start_time=0,format=yuv420p${tags:+,setparams=$tags}" \
  -t "$dur" -c:v libx264 -preset slow -crf 8 -c:a copy -movflags +faststart "$out" || die "could not write $out"
got=$(probe stream=r_frame_rate "$out") len=$(probe stream=duration "$out")
if [ "$got" != "$fps/1" ] || ! awk -v a="$dur" -v b="$len" 'BEGIN{d = a - b; exit !(d < 0.05 && d > -0.05)}'; then
  echo "$out has $got frames a second and $len s, not $fps and $dur s" >&2
  exit 1
fi
echo "wrote $out, $len s"
