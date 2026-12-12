#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
args=("$@")

usage() {
  cat <<'EOF'
Usage: check-take.sh [--crop <w:h>] <clip>...

Checks each downloaded clip before it goes into manifest.md and prints, per
clip: size, frame rate, duration and whether it has sound; a black opening
(a black run that starts within the first 0.1 s) and a black ending (a run
that reaches within 0.1 s of the end), with times; hard cuts inside the clip;
mean and max volume; and the kept range without the black edges, which goes
into the plan's Scenes table.

WARN lines: a black edge, no audio stream, a hard cut, and a duplicate (the
same SHA-256 as another .mp4 in the clip's folder or its rejected/ folder).

--crop <w:h> also writes <clip>.crop-<w>x<h>.png, six frames of the centre
crop of that aspect ratio, for a planned vertical or square output.

Exit codes: 0 every clip read, with or without WARN lines; 1 a clip could not
be read or checked, or has no frame outside black; 2 bad arguments or a
missing tool.

Needs bash, ffmpeg and ffprobe; when ffmpeg or ffprobe is missing and nix is
present, the script runs itself again under nix shell nixpkgs#ffmpeg.
EOF
}

crop=''
while [ $# -gt 0 ]; do
  case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    --crop)
      [ $# -ge 2 ] && [[ $2 =~ ^[0-9]+:[0-9]+$ ]] || {
        echo "--crop needs a ratio such as 9:16" >&2
        exit 2
      }
      crop=$2
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *) break ;;
  esac
done
[ $# -ge 1 ] || {
  usage >&2
  exit 2
}

need_ffmpeg "$0" "${args[@]}"

near_black() {
  local t=$1 bs be
  while read -r bs be; do
    [ -n "${bs:-}" ] || continue
    if awk -v t="$t" -v s="$bs" -v e="$be" 'BEGIN{exit !((t > s - 0.15 && t < s + 0.15) || (t > e - 0.15 && t < e + 0.15))}'; then
      return 0
    fi
  done <<<"$black"
  return 1
}

status=0
for clip in "$@"; do
  case $clip in -*) clip=./$clip ;; esac
  echo "== $clip"
  if [ ! -f "$clip" ] || ! dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$clip" 2>/dev/null) || [ -z "$dur" ] || [ "$dur" = N/A ]; then
    echo "ERROR cannot read $clip"
    status=1
    continue
  fi
  video=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height,r_frame_rate -of csv=p=0:s=x "$clip")
  has_audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$clip" | head -1)
  echo "video $video, duration $dur s, audio $([ -n "$has_audio" ] && echo yes || echo no)"
  [ -n "$has_audio" ] || echo "WARN no audio stream"

  if ! black=$(black_runs "$clip") || ! cuts=$(detect "$clip" 's/.*lavfi\.scd\.time: ([0-9.]+).*/\1/p' -an -vf "scale=320:-2,scdet=threshold=20"); then
    echo "ERROR cannot check $clip"
    status=1
    continue
  fi
  keep_start=0 keep_end=$dur
  while read -r bs be; do
    [ -n "${bs:-}" ] || continue
    echo "black $bs to $be"
    if awk -v s="$bs" 'BEGIN{exit !(s <= 0.1)}'; then
      echo "WARN black opening to $be s"
      keep_start=$be
    fi
    if awk -v e="$be" -v d="$dur" 'BEGIN{exit !(e >= d - 0.1)}'; then
      echo "WARN black ending from $bs s"
      keep_end=$bs
    fi
  done <<<"$black"

  while read -r t; do
    [ -n "${t:-}" ] || continue
    near_black "$t" || echo "WARN hard cut at $t s"
  done <<<"$cuts"

  if [ -n "$has_audio" ]; then
    ffmpeg -nostdin -nostats -v info -i "$clip" -vn -af volumedetect -f null - 2>&1 |
      sed -nE 's/.*(mean|max)_volume: (-?[0-9.]+ dB).*/\1 \2/p' | paste -sd ' ' | sed 's/^/volume /'
  fi
  if awk -v a="$keep_start" -v b="$keep_end" 'BEGIN{exit !(b <= a)}'; then
    echo "ERROR no usable frames: the clip is black from start to end"
    status=1
  else
    printf 'keep %.2f to %.2f\n' "$keep_start" "$keep_end"
  fi

  sum=$(sha256sum "$clip" | cut -d' ' -f1)
  size=$(stat -c %s "$clip")
  dir=$(dirname "$clip")
  for other in "$dir"/*.mp4 "$dir"/rejected/*.mp4; do
    [ -f "$other" ] || continue
    [ "$(realpath "$other")" = "$(realpath "$clip")" ] && continue
    [ "$(stat -c %s "$other")" = "$size" ] || continue
    [ "$(sha256sum "$other" | cut -d' ' -f1)" = "$sum" ] && echo "WARN duplicate of $other"
  done

  if [ -n "$crop" ]; then
    cw=${crop%%:*} ch=${crop##*:}
    out="${clip%.*}.crop-${cw}x${ch}.png"
    if ffmpeg -nostdin -v error -y -i "$clip" -vf "crop='min(iw,ih*$cw/$ch)':'min(ih,iw*$ch/$cw)',fps=6/$dur,scale=-2:360,tile=6x1" -frames:v 1 "$out" && [ -s "$out" ]; then
      echo "crop sheet $out"
    else
      echo "ERROR no crop sheet for $clip"
      status=1
    fi
  fi
done
exit "$status"
