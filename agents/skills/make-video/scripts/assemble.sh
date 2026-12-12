#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

usage() {
  cat <<'EOF'
Usage: assemble.sh <plan.md> <output base>

Builds the film from the cut list in plan.md: the "## Scenes" table
(Scene | Source | Start | End | Join | Kind | Content) and the "## Build"
table (Key | Value). Paths in both tables and <output base> are relative to
the folder of plan.md, such as cut/my-film.

Scenes: Source is a clip file, a still image (.png, .jpg or .webp, fitted
inside the frame on card-bg, silent), or a card file (cards/<name>.txt);
Start and End are seconds in the clip, and a still or card row leaves Start
empty and gives its length as End; Join is "cut" or "fade <s>" (a dissolve of picture and sound
into the next scene); Kind is card, music, speech, clip or silent, as
check-export.sh reads it, and a music or silent row plays its clip without
the clip's own sound; Content is free text this script ignores.

Card file: one line per text line, "<size>|<colour>|<text>[|box]", sizes in
pixels of the full-size build, centred; "box" draws the card-box colour
behind that line. A narrower format shrinks every line by the same factor so
the widest line fits 90 % of the width (estimated at 0.55 of the size per
character).

Build keys: size (WxH), fps, font (file, default: fc-match sans-serif),
card-bg, card-box (rrggbb),
music (file), music-offset (s into the music file), music-db (target mean of
the music-only scenes, default -29), end-fade (s, default 0), formats (extra
aspect ratios, such as "9:16 1:1"), captions (pairs of "full" or a format
and an .srt file, such as "full=subs.srt 9:16=subs.srt"), poster (s),
allow-black (start-end ranges).

Writes <output base>.mp4 (full-size build), <output base>-1080p.mp4,
<output base>-<w>x<h>.mp4 per extra format (clips centre-cropped, cards
rendered again for that format), <output base>-poster.png, a .segments file
beside each film, and runs check-export.sh on each film into
check-<name>/ next to it, with its log in check-<name>.log.

Exit codes: 0 every build and check passed; 1 a check failed; 2 bad input
or a failed build step.
EOF
}

case ${1:-} in -h | --help)
  usage
  exit 0
  ;;
esac
[ $# -eq 2 ] || {
  usage >&2
  exit 2
}
here=$(cd "$(dirname "$0")" && pwd)
need_ffmpeg "$0" "$@"

die() {
  echo "$*" >&2
  exit 2
}
plan=$(realpath "$1")
[ -f "$plan" ] || die "no such plan: $1"
cd "$(dirname "$plan")"
base=$2
mkdir -p "$(dirname "$base")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sep=$'\037'

table() {
  awk -v h="## $1" '
    $0 == h {on = 1; next}
    on && /^## / {exit}
    on && /^\|/ {
      if ($0 ~ /^\|[ :|-]+\|?[ ]*$/) next
      n = split($0, c, "|"); out = ""
      for (i = 2; i < n; i++) { gsub(/^[ \t]+|[ \t]+$/, "", c[i]); gsub(/\140/, "", c[i]); out = out (i > 2 ? "\037" : "") c[i] }
      print out; seen = 1; next
    }
    on && seen && !/^\|/ {exit}' "$plan"
}

declare -A build
while IFS=$sep read -r k v; do
  [ -n "${k:-}" ] && [ "$k" != Key ] || continue
  build[$k]=${v:-}
done < <(table Build)
size=${build["size"]:-}
[[ $size =~ ^([0-9]+)x([0-9]+)$ ]] || die "Build table needs size WxH"
bw=${BASH_REMATCH[1]} bh=${BASH_REMATCH[2]}
fps=${build["fps"]:-24}
font=${build["font"]:-}
[ -n "$font" ] || ! command -v fc-match >/dev/null || font=$(fc-match -f '%{file}' sans-serif)
cardbg=${build["card-bg"]:-000000}
cardbox=${build["card-box"]:-}
music=${build["music"]:-}
moff=${build["music-offset"]:-0}
mdb=${build["music-db"]:--29}
endfade=${build["end-fade"]:-0}
poster=${build["poster"]:-}
[ -z "$music" ] || [ -f "$music" ] || die "no such music file: $music"

mapfile -t rows < <(table Scenes)
[ "${#rows[@]}" -ge 2 ] || die "Scenes table has no rows"
IFS=$sep read -r -a head <<<"${rows[0]}"
col() {
  local i
  for i in "${!head[@]}"; do [ "${head[$i]}" = "$1" ] && echo "$i" && return; done
  die "Scenes table lacks column $1"
}
cS=$(col Scene)
cSrc=$(col Source)
cA=$(col Start)
cB=$(col End)
cJ=$(col Join)
cK=$(col Kind)

dur_of() { ffprobe -v error -show_entries format=duration -of csv=p=0 "$1"; }
calc() { awk "BEGIN{printf \"%.4f\", $1}"; }

card() {
  local src=$1 W=$2 H=$3 len=$4 out=$5 tag=$6
  local scale total=0 y vf="" n=0 sz col txt box px
  [ -n "$font" ] && [ -f "$font" ] || die "a card needs the Build font file"
  scale=$(LC_ALL=C.UTF-8 awk -F'|' -v w="$W" 'NF >= 3 {x = length($3) * 0.55 * $1; if (x > m) m = x} END{s = m > 0 ? 0.9 * w / m : 1; if (s > 1) s = 1; print s}' "$src")
  while IFS='|' read -r sz col txt box || [ -n "${sz:-}" ]; do
    [ -n "${sz:-}" ] || continue
    total=$(calc "$total + $sz * $scale * 1.5")
  done <"$src"
  y=$(calc "($H - $total) / 2")
  while IFS='|' read -r sz col txt box || [ -n "${sz:-}" ]; do
    [ -n "${sz:-}" ] || continue
    n=$((n + 1))
    printf '%s' "$txt" >"$work/$tag-$n.txt"
    px=$(awk -v s="$sz" -v k="$scale" 'BEGIN{printf "%d", s * k}')
    vf+="${vf:+,}drawtext=fontfile=$font:textfile=$work/$tag-$n.txt:expansion=none:fontsize=$px:fontcolor=0x$col:x=(w-tw)/2:y=$(awk -v y="$y" -v l="$px" 'BEGIN{printf "%d", y + l * 0.25}')"
    if [ "${box:-}" = box ] && [ -n "$cardbox" ]; then vf+=":box=1:boxcolor=0x$cardbox:boxborderw=$((px / 4))"; fi
    y=$(calc "$y + $px * 1.5")
  done <"$src"
  ffmpeg -nostdin -v error -y -f lavfi -i "color=c=0x$cardbg:s=${W}x$H:r=$fps:d=$len" -f lavfi -i "anullsrc=r=48000:cl=stereo" \
    -vf "${vf:-null},format=yuv420p,setsar=1" -t "$len" -c:v libx264 -preset medium -crf 16 -c:a aac -b:a 256k "$out"
}

still() {
  local src=$1 W=$2 H=$3 len=$4 out=$5
  ffmpeg -nostdin -v error -y -f lavfi -i "color=c=0x$cardbg:s=${W}x$H:r=$fps:d=$len" -loop 1 -framerate "$fps" -t "$len" -i "$src" \
    -f lavfi -i "anullsrc=r=48000:cl=stereo" \
    -filter_complex "[1:v]scale=$W:$H:force_original_aspect_ratio=decrease,format=rgba[img];[0:v][img]overlay=(W-w)/2:(H-h)/2:format=auto,setsar=1,format=yuv420p[v]" \
    -map "[v]" -map 2:a -t "$len" -c:v libx264 -preset medium -crf 16 -c:a aac -b:a 256k "$out"
}

clip() {
  local src=$1 a=$2 b=$3 W=$4 H=$5 out=$6 mute=$7
  local vfc="scale=$W:$H:force_original_aspect_ratio=increase,crop=$W:$H,setsar=1,fps=$fps,format=yuv420p"
  if [ "$mute" = 0 ] && [ -n "$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$src")" ]; then
    ffmpeg -nostdin -v error -y -ss "$a" -to "$b" -i "$src" -vf "$vfc" -af "aresample=48000,aformat=channel_layouts=stereo" \
      -c:v libx264 -preset medium -crf 16 -c:a aac -b:a 256k "$out"
  else
    ffmpeg -nostdin -v error -y -ss "$a" -to "$b" -i "$src" -f lavfi -i "anullsrc=r=48000:cl=stereo" -vf "$vfc" -map 0:v -map 1:a -shortest \
      -c:v libx264 -preset medium -crf 16 -c:a aac -b:a 256k "$out"
  fi
}

render() {
  local W=$1 H=$2 tag=$3 outf=$4 i=0 row ftag=${3//:/x}
  local -a segs=() joins=() kinds=() labels=() f
  for row in "${rows[@]:1}"; do
    IFS=$sep read -r -a f <<<"$row"
    local label=${f[$cS]:-} src=${f[$cSrc]:-} a=${f[$cA]:-} b=${f[$cB]:-} join=${f[$cJ]:-cut} kind=${f[$cK]:-}
    local seg="$work/$ftag-$i.mp4"
    case $kind in card | music | speech | clip | silent) ;; *) die "scene $label: unknown kind '$kind'" ;; esac
    [ -f "$src" ] || die "scene $label: no such source $src"
    [[ $b =~ ^[0-9]+([.][0-9]+)?$ ]] || die "scene $label: End must be seconds"
    if [[ $src == *.txt ]]; then
      card "$src" "$W" "$H" "$b" "$seg" "$ftag-$i" || die "scene $label: card build failed"
    elif [[ ${src,,} =~ [.](png|jpe?g|webp)$ ]]; then
      still "$src" "$W" "$H" "$b" "$seg" || die "scene $label: still build failed"
    else
      mute=0
      [ "$kind" != music ] && [ "$kind" != silent ] || mute=1
      clip "$src" "${a:-0}" "$b" "$W" "$H" "$seg" "$mute" || die "scene $label: clip build failed"
    fi
    segs+=("$seg") joins+=("$join") kinds+=("$kind") labels+=("$label")
    i=$((i + 1))
  done

  local -a inputs=() lens=() starts=(0)
  local graph="" v="[n0]" au="[0:a]" t k d off fl st j
  for k in "${!segs[@]}"; do
    inputs+=(-i "${segs[$k]}")
    graph+="[$k:v]settb=AVTB[n$k];"
    lens+=("$(dur_of "${segs[$k]}")")
  done
  t=${lens[0]}
  for ((k = 1; k < ${#segs[@]}; k++)); do
    j=${joins[$((k - 1))]}
    if [[ $j =~ ^fade\ ([0-9]+([.][0-9]+)?)$ ]]; then
      d=${BASH_REMATCH[1]}
      off=$(calc "$t - $d")
      graph+="${v}[n${k}]xfade=transition=fade:duration=${d}:offset=${off}[v${k}];${au}[${k}:a]acrossfade=d=${d}[a${k}];"
      starts+=("$off")
      t=$(calc "$t + ${lens[$k]} - $d")
    elif [ "$j" = cut ]; then
      graph+="${v}${au}[n${k}][${k}:a]concat=n=2:v=1:a=1[v${k}][a${k}];"
      starts+=("$t")
      t=$(calc "$t + ${lens[$k]}")
    else
      die "scene ${labels[$((k - 1))]}: Join must be cut or fade <s>, not '$j'"
    fi
    v="[v${k}]" au="[a${k}]"
  done
  : >"${outf%.mp4}.segments"
  for k in "${!segs[@]}"; do
    awk -v n="${labels[$k]}" -v s="${starts[$k]}" -v l="${lens[$k]}" -v k="${kinds[$k]}" \
      'BEGIN{m = (l / 4 < 0.3 ? l / 4 : 0.3); printf "%s %.2f %.2f %s\n", n, s + m, s + l - m, k}' >>"${outf%.mp4}.segments"
  done
  fl=$t
  if awk -v f="$endfade" 'BEGIN{exit !(f > 0)}'; then
    st=$(calc "$t - $endfade")
    graph+="${v}fade=t=out:st=${st}:d=${endfade}[vf];${au}afade=t=out:st=${st}:d=${endfade}[af];"
    v="[vf]" au="[af]"
  fi
  local -a minput=()
  if [ -n "$music" ]; then
    local mmean gain mi=${#segs[@]}
    mmean=$(ffmpeg -nostdin -nostats -v info -ss "$moff" -t "$fl" -i "$music" -vn -af volumedetect -f null - 2>&1 | sed -nE 's/.*mean_volume: (-?[0-9.]+) dB.*/\1/p')
    [ -n "$mmean" ] || die "could not measure the music"
    gain=$(calc "$mdb - $mmean")
    minput=(-ss "$moff" -t "$fl" -i "$music")
    graph+="[${mi}:a]aresample=48000,aformat=channel_layouts=stereo,volume=${gain}dB,afade=t=out:st=$(awk -v t="$fl" 'BEGIN{printf "%.3f", (t > 1.5 ? t - 1.5 : 0)}'):d=1.5[mus];${au}[mus]amix=inputs=2:normalize=0:duration=first[amx];"
    au="[amx]"
  fi
  local pair cap
  for pair in ${build["captions"]:-}; do
    [ "${pair%%=*}" = "$tag" ] || continue
    cap=${pair#*=}
    [ -f "$cap" ] || die "no such captions file: $cap"
    graph+="${v}subtitles=filename=${cap}[vc];"
    v="[vc]"
  done
  graph+="${v}null[vout];${au}anull[aout]"
  ffmpeg -nostdin -v error -y "${inputs[@]}" "${minput[@]}" -filter_complex "$graph" -map "[vout]" -map "[aout]" \
    -c:v libx264 -preset medium -crf 17 -pix_fmt yuv420p -c:a aac -b:a 256k -movflags +faststart "$outf" || die "build of $outf failed"
}

status=0
check() {
  local film=$1 name r
  local -a opts=()
  name=$(basename "${film%.mp4}")
  [ -n "$music" ] || opts+=(--no-music)
  for r in ${build["allow-black"]:-}; do opts+=(--allow-black "$r"); done
  if bash "$here/check-export.sh" "${opts[@]}" "$film" "$(dirname "$film")/check-$name" "${film%.mp4}.segments" >"$(dirname "$film")/check-$name.log" 2>&1; then
    echo "PASS $film"
  else
    echo "FAIL $film (see $(dirname "$film")/check-$name.log)"
    status=1
  fi
}

render "$bw" "$bh" full "$base.mp4"
echo "built $base.mp4"
check "$base.mp4"
ffmpeg -nostdin -v error -y -i "$base.mp4" -vf "scale=-2:'min(1080,ih)'" -c:v libx264 -preset medium -crf 20 -pix_fmt yuv420p -c:a copy -movflags +faststart "$base-1080p.mp4" || die "preview failed"
echo "built $base-1080p.mp4"
if [ -n "$poster" ]; then
  rm -f "$base-poster.png"
  ffmpeg -nostdin -v error -y -ss "$poster" -i "$base.mp4" -frames:v 1 "$base-poster.png" && [ -s "$base-poster.png" ] || die "no poster frame at $poster s"
  echo "built $base-poster.png"
fi
for r in ${build["formats"]:-}; do
  [[ $r =~ ^([0-9]+):([0-9]+)$ ]] || die "format must be w:h, not $r"
  rw=${BASH_REMATCH[1]} rh=${BASH_REMATCH[2]}
  if awk -v rw="$rw" -v rh="$rh" -v w="$bw" -v h="$bh" 'BEGIN{exit !(rw / rh < w / h)}'; then
    W=$(awk -v h="$bh" -v rw="$rw" -v rh="$rh" 'BEGIN{x = int(h * rw / rh); print x - x % 2}') H=$bh
  else
    W=$bw H=$(awk -v w="$bw" -v rw="$rw" -v rh="$rh" 'BEGIN{x = int(w * rh / rw); print x - x % 2}')
  fi
  render "$W" "$H" "$r" "$base-${W}x$H.mp4"
  echo "built $base-${W}x$H.mp4"
  check "$base-${W}x$H.mp4"
done
exit "$status"
