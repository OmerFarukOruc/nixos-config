#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
args=("$@")

usage() {
  cat <<'EOF'
Usage: sheet.sh [--fps <n>] [--from <s>] [--to <s>] <out dir> <video>...

Writes frame sheets to look at: the frames of each video in order, with the
time in seconds printed on each, as <out dir>/<video name>-<page>.jpg, and
prints each path. Run it on every take before you judge it, and on a cut to
see every join.

--fps <n>: frames per second of video, default 2. Use 8 with --from and --to
  for a fast movement, such as a fall or a hand closing.
--from, --to: seconds in the video, default the whole video.

Exit codes: 0 every sheet written; 1 a video could not be read; 2 bad
arguments or a missing tool.
EOF
}

fps=2 from=0 to=''
while [ $# -gt 0 ]; do
  case $1 in
    -h | --help)
      usage
      exit 0
      ;;
    --fps | --from | --to)
      if [ $# -lt 2 ] || ! is_num "$2"; then
        echo "$1 needs a number" >&2
        exit 2
      fi
      declare "${1#--}=$2"
      shift 2
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 2
      ;;
    *) break ;;
  esac
done
[ $# -ge 2 ] || {
  usage >&2
  exit 2
}
need_ffmpeg "$0" "${args[@]}"

out=$1
shift
mkdir -p "$out"
font=$(fc-match -f '%{file}' sans-serif 2>/dev/null || true)
status=0
for video in "$@"; do
  name=$(basename "${video%.*}")
  if ! size=$(ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x "$video" 2>/dev/null) || [ -z "$size" ]; then
    echo "ERROR cannot read $video" >&2
    status=1
    continue
  fi
  # Sheets stay under 1500 pixels, the size an image model sees without shrinking.
  if [ "${size%x*}" -gt "${size#*x}" ]; then
    width=480 tile=3x5
  else
    width=240 tile=6x3
  fi
  range=(-ss "$from")
  [ -z "$to" ] || range+=(-to "$to")
  rm -f "$out/$name"-[0-9][0-9].jpg
  ok=1
  ffmpeg -nostdin -v error -y "${range[@]}" -i "$video" -an \
    -vf "fps=$fps:round=up:start_time=0,scale=$width:-2,drawtext=${font:+fontfile=$font:}text='%{pts\:flt\:$from}':x=6:y=6:fontsize=22:fontcolor=white:box=1:boxcolor=black@0.6:boxborderw=4,tile=$tile:padding=4" \
    -q:v 3 "$out/$name-%02d.jpg" || ok=0
  if [ "$ok" = 0 ] || ! compgen -G "$out/$name-[0-9][0-9].jpg"; then
    echo "ERROR no frame sheet from $video" >&2
    status=1
  fi
done
exit "$status"
