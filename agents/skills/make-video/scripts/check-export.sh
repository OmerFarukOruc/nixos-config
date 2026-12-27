#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"
args=("$@")

usage() {
  cat <<'EOF'
Usage: check-export.sh [--no-music] [--target instagram] [--allow-black <start>-<end>]... <exported.mp4> <out dir> [segments file]

Use a check folder as <out dir>, such as cut/check-<name>/ in the project
folder, never the delivery folder. The script writes
<out dir>/clean.mp4 (the video and audio streams only; subtitle and caption
tracks removed), <out dir>/sheet.png (one frame per segment) and
<out dir>/frame-<label>.png (a full frame of each card segment), and prints
the streams, each segment's mean and max level, silences, loudness and true
peak, black runs, then FAIL lines and a last line PASS or FAIL.

--no-music: the film has no music, so card segments are not level-checked,
silence within card segments is allowed, and a music segment is an error.
--target instagram: also checks the film against Instagram's upload rules.
--allow-black <start>-<end>: black that the plan intends, such as a dark
scene, in seconds; repeatable; a black run counts as covered when it lies
within the range widened by 0.1 s.

Exit codes: 0 every check passed; 1 a check failed; 2 bad arguments or a
missing tool.

Segments file: one line per scene, "label start end kind", times in seconds,
kind one of:
  card    a text card; its level is checked like music
  music   only music sounds (a muted clip or a still)
  speech  a clip whose own sound, with speech, is kept
  clip    a clip whose own sound, without speech, is kept
  silent  no sound at all (a muted clip or a still in a film without music)
Blank lines and lines starting with # are ignored. Example:
  T0  0.5  3.0  card
  S01 4.0  8.5  music
  S02 9.2 14.0  speech

Checks:
- a malformed segment line, or a missing frame image;
- a card or music segment quieter than -35 dB mean (cards skipped with
  --no-music);
- a speech segment less than 6 dB above the average of the music segments;
- a silence of 0.5 s or more below -50 dB that starts after 0.5 s and ends
  before the last 0.5 s, except within silent segments and, with
  --no-music, card segments;
- black of 0.1 s or more that starts after 0.5 s and ends before the last
  0.5 s, unless an --allow-black range covers it or it lies mostly inside
  card segments, whose frames you look at (black-gap FAIL);
- a true peak above -1 dBFS, which distorts on phones and after an app
  encodes the file again;
- audio segments in a file without an audio stream;
- a decoding error anywhere in the film, which players show as frozen or broken
  pictures;
- a black or silence detector that fails to run;
- with --target instagram: H.264 or HEVC, progressive 4:2:0 in Rec.709, at most
  1920 wide, a constant 23 to 60 fps, a keyframe at least every 0.5 s, video
  of at most 25 Mbps, AAC at 48 kHz in mono or stereo, 3 s to 15 minutes, at
  most 300 MB, the index at the front and no edit lists.

Needs bash, ffmpeg and ffprobe; when ffmpeg or ffprobe is missing and nix is
present, the script runs itself again under `nix shell nixpkgs#ffmpeg`.
EOF
}

no_music=0
target=''
allow=()
while [ $# -gt 0 ]; do
  case $1 in
    --help | -h)
      usage
      exit 0
      ;;
    --no-music)
      no_music=1
      shift
      ;;
    --target)
      [ "${2:-}" = instagram ] || {
        echo "--target needs instagram" >&2
        exit 2
      }
      target=$2
      shift 2
      ;;
    --allow-black)
      [ $# -ge 2 ] && [[ $2 =~ ^[0-9]+([.][0-9]+)?-[0-9]+([.][0-9]+)?$ ]] || {
        echo "--allow-black needs <start>-<end> in seconds" >&2
        exit 2
      }
      allow+=("$2")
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
[ $# -ge 2 ] || {
  usage >&2
  exit 2
}

need_ffmpeg "$0" "${args[@]}"

in=$1 out=$2 seg=${3:-}
case $in in -*) in=./$in ;; esac
[ -f "$in" ] || {
  echo "no such file: $in" >&2
  exit 2
}
[ -z "$seg" ] || [ -f "$seg" ] || {
  echo "no such segments file: $seg" >&2
  exit 2
}
mkdir -p "$out"
clean="$out/clean.mp4"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
cards=() quiet=()
failure() {
  echo "FAIL $*"
  fail=1
}

mux=(-movflags +faststart)
boxes=$(ffprobe -v trace "$in" 2>&1 | grep -oE "type:'(moov|mdat|elst)'" || true)
# Removing an edit list would play what it hides, so only a file without one gets a copy without one.
if [ -n "$target" ] && ! grep -q elst <<<"$boxes"; then mapfile -t mux < <(instagram_mux); fi
ffmpeg -nostdin -v error -y -i "$in" -map 0:v -map '0:a?' -c copy "${mux[@]}" "$clean"
echo "== streams in the export"
ffprobe -v error -show_entries stream=index,codec_type,codec_name -of compact=p=0 "$in"
echo "== clean copy"
ffprobe -v error -show_entries format=duration,size:stream=codec_type,codec_name,width,height,r_frame_rate,sample_rate,channels -of compact=p=0 "$clean"
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$clean")
has_audio=$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$clean" | head -1)
[ -n "$has_audio" ] || echo "no audio stream"
# The other checks can pass on a damaged film, because ffmpeg conceals decoding errors and often exits 0.
if ! ffmpeg -nostdin -v error -i "$clean" -map 0 -f null - >"$tmp/decode.log" 2>&1 || [ -s "$tmp/decode.log" ]; then
  failure "the film does not decode cleanly ($(wc -l <"$tmp/decode.log") error lines): build or export it again"
  head -3 "$tmp/decode.log"
fi

levels() {
  ffmpeg -nostdin -nostats -v info -ss "$2" -to "$3" -i "$1" -vn -af volumedetect -f null - 2>&1 |
    sed -nE 's/.*(mean|max)_volume: (-?[0-9.]+) dB.*/\2/p' | paste -sd ' '
}
covered() {
  local s=$1 e=$2 tol=$3
  shift 3
  [ $# -gt 0 ] || return 1
  printf '%s\n' "$@" | awk -v s="$s" -v e="$e" -v t="$tol" '
    {a[NR] = $1 - t; b[NR] = $2 + t}
    END {
      pos = s
      do { moved = 0; for (i in a) if (a[i] <= pos && b[i] > pos) { pos = b[i]; moved = 1 } } while (moved && pos < e)
      exit !(pos >= e)
    }'
}
mostly_card() {
  local s=$1 e=$2
  [ "${#cards[@]}" -gt 0 ] || return 1
  printf '%s\n' "${cards[@]}" | awk -v s="$s" -v e="$e" '
    {lo = $1 > s ? $1 : s; hi = $2 < e ? $2 : e; if (hi > lo) sum += hi - lo}
    END {exit !(sum >= (e - s) / 2)}'
}

if [ -n "$seg" ]; then
  echo "== segments (mean dB, max dB)"
  music_sum=0 music_n=0 i=0
  speech=() frames=() cards=() quiet=()
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    read -r label start end kind extra <<<"$line" || true
    [ -z "${label:-}" ] || [ "${label:0:1}" = "#" ] && continue
    if [ -z "${kind:-}" ] || [ -n "${extra:-}" ]; then
      failure "segment line '$line': needs 4 fields"
      continue
    fi
    case $kind in card | music | speech | clip | silent) ;; *)
      failure "segment $label: unknown kind '$kind'"
      continue
      ;;
    esac
    if [ "$kind" = music ] && [ "$no_music" = 1 ]; then
      failure "segment $label: kind music in a film run with --no-music"
      continue
    fi
    if ! is_num "$start" || ! is_num "$end" || ! awk -v s="$start" -v e="$end" -v d="$dur" 'BEGIN{exit !(s < e && e <= d + 0.05)}'; then
      failure "segment $label: times $start to $end are not numbers inside 0 to $dur with start before end"
      continue
    fi
    mean='' max=''
    if [ -n "$has_audio" ]; then
      read -r mean max <<<"$(levels "$clean" "$start" "$end")" || true
    elif [ "$kind" != card ] && [ "$kind" != silent ]; then
      failure "segment $label: kind $kind needs audio, and the file has no audio stream"
    fi
    printf '%-6s %6s-%-6s %-6s %7s %7s\n' "$label" "$start" "$end" "$kind" "${mean:--}" "${max:--}"
    if [ -n "$has_audio" ]; then
      if [ -z "$mean" ]; then
        failure "segment $label: no level measured"
      else
        case $kind in
          card | music)
            if [ "$kind" = card ] && [ "$no_music" = 1 ]; then
              quiet+=("$start $end")
            elif awk -v m="$mean" 'BEGIN{exit !(m < -35)}'; then failure "segment $label: $kind at $mean dB mean, quieter than -35 dB"; fi
            if [ "$kind" = music ]; then
              music_sum=$(awk -v a="$music_sum" -v m="$mean" 'BEGIN{print a + m}')
              music_n=$((music_n + 1))
            fi
            ;;
          speech) speech+=("$label $mean") ;;
          silent) quiet+=("$start $end") ;;
        esac
      fi
    fi
    mid=$(awk -v s="$start" -v e="$end" 'BEGIN{printf "%.2f", (s + e) / 2}')
    tile=$(printf '%s/sheet-%03d.png' "$tmp" "$i")
    if ! ffmpeg -nostdin -v error -y -ss "$mid" -i "$clean" -frames:v 1 -vf scale=480:-2 "$tile" || [ ! -s "$tile" ]; then
      failure "segment $label: no frame at $mid s"
    else
      i=$((i + 1))
    fi
    if [ "$kind" = card ]; then
      cards+=("$start $end")
      if ffmpeg -nostdin -v error -y -ss "$mid" -i "$clean" -frames:v 1 "$out/frame-$label.png" && [ -s "$out/frame-$label.png" ]; then
        frames+=("$out/frame-$label.png")
      else
        failure "segment $label: no full frame at $mid s"
      fi
    fi
  done <"$seg"
  if [ "${#speech[@]}" -gt 0 ]; then
    if [ "$music_n" -gt 0 ]; then
      echo "music segments average $(awk -v a="$music_sum" -v n="$music_n" 'BEGIN{printf "%.1f", a / n}') dB"
      for s in "${speech[@]}"; do
        read -r slabel smean <<<"$s"
        if awk -v m="$smean" -v a="$music_sum" -v n="$music_n" 'BEGIN{exit !(m - a / n < 6)}'; then
          failure "segment $slabel: speech at $smean dB is less than 6 dB above the music average"
        fi
      done
    else
      echo "no music segments: speech level not compared"
    fi
  fi
  rm -f "$out/sheet.png"
  if [ "$i" -gt 0 ]; then
    cols=4
    [ "$i" -lt 4 ] && cols=$i
    rows=$(((i + cols - 1) / cols))
    ffmpeg -nostdin -v error -y -i "$tmp/sheet-%03d.png" -vf "tile=${cols}x${rows}" "$out/sheet.png" || true
  fi
  if [ -s "$out/sheet.png" ]; then
    echo "== frames to look at: $out/sheet.png ${frames[*]:-}"
  else
    failure "no frame sheet written"
  fi
fi

if [ -n "$has_audio" ]; then
  echo "== silences (-50 dB, 0.5 s)"
  if sil=$(detect "$clean" 's/.*silence_start: (-?[0-9.]+).*/\1/p; s/.*silence_end: ([0-9.]+).*/\1/p' -vn -af silencedetect=noise=-50dB:d=0.5); then
    sil=$(paste - - <<<"$sil" | awk -v d="$dur" 'NF == 1 {print $1, d; next} {print}')
  else
    failure "the silence detector did not run"
    sil=''
  fi
  while read -r s e; do
    [ -n "${s:-}" ] || continue
    echo "silence $s to $e"
    if awk -v s="$s" -v e="$e" -v d="$dur" 'BEGIN{exit !(s > 0.5 && e < d - 0.5)}' && ! covered "$s" "$e" 0.5 "${quiet[@]}"; then
      failure "silent gap inside the film from $s to $e s"
    fi
  done <<<"$sil"
  echo "== loudness"
  loudness=$(ffmpeg -nostdin -nostats -i "$clean" -vn -af ebur128=peak=true:framelog=quiet -f null - 2>&1 | grep -E '^\s+(I|Peak):' | tail -2 || true)
  echo "$loudness"
  peak=$(sed -nE 's/.*Peak: +(-?[0-9.]+|-?inf) dBFS.*/\1/p' <<<"$loudness")
  if [ -z "$peak" ]; then
    failure "the loudness meter did not run"
  elif [ "$peak" != -inf ] && awk -v p="$peak" 'BEGIN{exit !(p > -1)}'; then
    failure "peak at $peak dBFS is above -1 dBFS: set loudness in the plan's Build table, or turn the editor's volumes down"
  fi
fi

instagram_rules() {
  local v a gap size
  v=$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,pix_fmt,field_order,color_space,color_transfer,color_primaries,r_frame_rate,avg_frame_rate,bit_rate -of default=nw=1 "$clean")
  a=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels -of default=nw=1 "$clean")
  gap=$(ffprobe -v error -select_streams v:0 -show_entries packet=pts_time,flags -of csv=p=0 "$clean" |
    awk -F, -v d="$dur" '$2 ~ /K/ {if (n++ && $1 - p > m) m = $1 - p; p = $1} END{if (d - p > m) m = d - p; printf "%.3f", m}')
  size=$(stat -Lc %s "$clean")
  printf '%s\n' "$v" "$a" | awk -F= -v d="$dur" -v gap="$gap" -v size="$size" -v audio="$has_audio" '
    function rate(x, p, n) {n = split(x, p, "/"); return n > 1 && p[2] > 0 ? p[1] / p[2] : p[1]}
    function bad(x) {print x}
    $1 == "codec_name" {if (!c++) vc = $2; else ac = $2; next}
    {k[$1] = $2}
    END {
      if (vc != "h264" && vc != "hevc") bad("video codec " vc ", not H.264 or HEVC")
      if (k["width"] > 1920) bad("width " k["width"] " is above 1920")
      if (k["pix_fmt"] != "yuv420p") bad("pixel format " k["pix_fmt"] ", not yuv420p")
      if (k["field_order"] != "progressive") bad("scan " k["field_order"] ", not progressive")
      if (k["color_space"] != "bt709" || k["color_transfer"] != "bt709" || k["color_primaries"] != "bt709") bad("colour is not tagged Rec.709")
      f = rate(k["avg_frame_rate"])
      if (f < 22.99 || f > 60.01) bad("frame rate " k["avg_frame_rate"] " is outside 23 to 60")
      if (rate(k["r_frame_rate"]) - f > 0.01 || f - rate(k["r_frame_rate"]) > 0.01) bad("the frame rate is not constant")
      if (gap > 0.5 + 1.5 / f) bad("keyframes are up to " gap " s apart, more than 0.5 s")
      if (k["bit_rate"] > 25000000) bad("video bitrate " k["bit_rate"] " is above 25 Mbps")
      if (audio != "" && (ac != "aac" || k["sample_rate"] != 48000 || k["channels"] > 2)) bad("sound is not AAC at 48 kHz in mono or stereo")
      if (d < 3 || d > 900) bad("length " d " s is outside 3 s to 15 minutes")
      if (size > 300000000) bad("file of " size " bytes is above 300 MB")
    }'
  [ "$(grep -m1 -oE 'moov|mdat' <<<"$boxes")" = moov ] || echo "the index (moov) is not at the front"
  ! grep -q elst <<<"$boxes" || echo "the file has edit lists"
}
if [ "$target" = instagram ]; then
  echo "== Instagram's upload rules"
  broken=$(instagram_rules) || failure "instagram: the rules check did not run"
  while IFS= read -r line; do
    [ -z "$line" ] || failure "instagram: $line"
  done <<<"$broken"
fi

echo "== black runs (0.1 s, pixel threshold 0.08)"
black=$(black_runs "$clean") || {
  failure "the black detector did not run"
  black=''
}
while read -r bs be; do
  [ -n "${bs:-}" ] || continue
  echo "black $bs to $be"
  awk -v s="$bs" -v e="$be" -v d="$dur" 'BEGIN{exit !(s > 0.5 && e < d - 0.5)}' || continue
  if covered "$bs" "$be" 0.1 "${allow[@]/-/ }"; then
    echo "allowed by --allow-black"
  elif mostly_card "$bs" "$be"; then
    echo "mostly inside card segments: look at their frames"
  else
    failure "black gap inside the film from $bs to $be s"
  fi
done <<<"$black"

if [ "$fail" = 0 ]; then echo "PASS: all checks"; else echo "FAIL: see the lines above"; fi
exit "$fail"
