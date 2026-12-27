#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

usage() {
  cat <<'EOF'
Usage: assemble.sh <plan.md> <output base>

Builds the film from the cut list in plan.md: the "## Scenes" table
(Scene | Source | Start | End | Join | Kind | Gain | Content, Gain optional) and the "## Build"
table (Key | Value). Paths in both tables and <output base> are relative to
the folder of plan.md, such as cut/my-film.

Scenes: Source is a clip file, a still image (.png, .jpg or .webp, fitted
inside the frame on card-bg, silent), or a card file (cards/<name>.txt);
Start and End are seconds in the clip, and a still or card row leaves Start
empty and gives its length as End; Join is "cut" or "fade <s>" (a
dissolve of picture and sound into the next scene); Kind is card, music, speech, clip or silent, as
check-export.sh reads it, and a music or silent row plays its clip without
the clip's own sound; Content is free text this script ignores. An optional
Gain column raises or lowers the clip's own sound in dB, with its peaks held
below -1 dBFS and a short fade at each end against clicks (0.04 s, or a
quarter of a shorter clip); empty leaves the
sound alone.

Sounds, an optional "## Sounds" table (File | Start | Offset | Length | Gain |
Fade in | Fade out | Duck), adds effects, ambience and music parts: Start is
seconds in the film or a scene with an offset, such as S04, S04+0.85 or
S04-0.5; Offset is seconds into the file; Length is seconds, default to the
end of the file; Gain is dB; the fades are seconds; Duck "yes" lowers the
sound while the clips' own sound is loud. Only File and Start must be filled.

Card file: one line per text line, "<size>|<colour>|<text>[|box]", sizes in
pixels of the full-size build, centred; "box" draws the card-box colour
behind that line. A narrower format shrinks every line by the same factor so
the widest line fits 90 % of the width (estimated at 0.55 of the size per
character).

Build keys: size (WxH), fps, font (file, default: fc-match sans-serif),
card-bg, card-box (rrggbb), music (a file, or "sounds" when the Sounds table
carries the music instead; then music-offset and music-db do not apply), music-offset (s into the music file), music-db (target mean of
the music-only scenes, default -29), end-fade (s, default 0), formats (extra
aspect ratios, such as "9:16 1:1"), captions (pairs of "full" or a format
and an .srt or .ass file, such as "full=subs.srt 9:16=subs.srt"), poster (s),
loudness (LUFS of the finished film, such as -14 for phones and social apps;
it also holds peaks below -1 dBFS; empty leaves the sound as mixed),
allow-black (start-end ranges), target ("instagram": encodes every film within
Instagram's upload rules at the highest quality they allow, from scenes kept
lossless until then, and checks the rules; needs fps from 23 to 60 and a
width of at most 1920).

Every film is SDR Rec.709 and tagged so. An HDR or wide-gamut clip is refused:
make a Rec.709 copy of it in clips/ first.

Writes <output base>.mp4 (full-size build), <output base>-1080p.mp4
(a preview with a short side of at most 1080),
<output base>-<w>x<h>.mp4 per extra format (clips centre-cropped, cards
rendered again for that format), <output base>-poster.png, a .segments file
beside each film, and runs check-export.sh on each film into
check-<name>/ next to it, with its log in check-<name>.log.

Exit codes: 0 every build and check passed; 1 a check failed; 2 bad input,
a failed build step, or another build of the same <output base> still running.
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
# Two builds of one film write the same files and damage them.
lock=${XDG_RUNTIME_DIR:-/tmp}/assemble-$(realpath -m "$base" | sha256sum | cut -c1-16).lock
exec 9>"$lock"
flock -n 9 || die "another build of $base is still running: wait for it to end"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sep=$'\037'
# Scenes are encoded once more in the final build, so this step trades file size for speed.
draft=(-c:v libx264 -preset ultrafast -crf 10)
to709="out_color_matrix=bt709:out_range=tv:flags=lanczos+accurate_rnd+full_chroma_int"
tag709="setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709:range=tv"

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
music_in_sounds=0
if [ "$music" = sounds ]; then music_in_sounds=1 music=''; fi
moff=${build["music-offset"]:-0}
mdb=${build["music-db"]:--29}
endfade=${build["end-fade"]:-0}
poster=${build["poster"]:-}
final=(-preset medium -crf 17)
mux=(-movflags +faststart)
prime=anull
target=${build["target"]:-}
case $target in
  '') ;;
  instagram)
    gop=$(awk -v f="$fps" 'BEGIN{n = split(f, p, "/"); r = p[1] / (n > 1 ? p[2] : 1); if (r < 23 || r > 60) exit 1; printf "%d", r / 2}') || die "target instagram needs fps from 23 to 60, not $fps"
    [ "$bw" -le 1920 ] || die "target instagram needs a width of at most 1920, not $bw"
    draft=(-c:v libx264 -preset ultrafast -qp 0)
    final=(-preset slow -crf 12 -g "$gop" -bf 2 -flags +cgop)
    mapfile -t mux < <(instagram_mux)
    # Without an edit list players do not skip the AAC encoder's 1024 priming samples, so the sound would play late.
    prime=atrim=start_sample=1024,asetpts=PTS-STARTPTS
    ;;
  *) die "unknown target '$target': only instagram" ;;
esac
loudness=${build["loudness"]:-}
loudness=${loudness//−/-}
[[ $loudness =~ ^(-[0-9]+([.][0-9]+)?)?$ ]] || die "loudness must be LUFS below 0, such as -14"
[ -z "$music" ] || [ -f "$music" ] || die "no such music file: $music"

mapfile -t rows < <(table Scenes)
[ "${#rows[@]}" -ge 2 ] || die "Scenes table has no rows"
find_col() {
  local i
  for i in "${!head[@]}"; do [ "${head[$i]}" = "$1" ] && echo "$i" && return; done
  return 0
}
col() {
  local i
  i=$(find_col "$2")
  [ -n "$i" ] || die "$1 table lacks column $2"
  echo "$i"
}
IFS=$sep read -r -a head <<<"${rows[0]}"
cS=$(col Scenes Scene)
cSrc=$(col Scenes Source)
cA=$(col Scenes Start)
cB=$(col Scenes End)
cJ=$(col Scenes Join)
cK=$(col Scenes Kind)
cG=$(find_col Gain)
has_music=$music_in_sounds
[ -z "$music" ] || has_music=1

mapfile -t sounds < <(table Sounds)
if [ "${#sounds[@]}" -ge 2 ]; then
  IFS=$sep read -r -a head <<<"${sounds[0]}"
  sFile=$(col Sounds File)
  sAt=$(col Sounds Start)
  sOff=$(col Sounds Offset)
  sLen=$(col Sounds Length)
  sGain=$(col Sounds Gain)
  sIn=$(col Sounds "Fade in")
  sOut=$(col Sounds "Fade out")
  sDuck=$(col Sounds Duck)
elif [ "$music_in_sounds" = 1 ]; then
  die "Build music is sounds, and the plan has no Sounds table"
fi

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
  ffmpeg -nostdin -v error -y -f lavfi -i "color=c=0x$cardbg:s=${W}x$H:r=$fps:d=$len,format=gbrp" -f lavfi -i "anullsrc=r=48000:cl=stereo" \
    -vf "${vf:-null},scale=$to709,format=yuv420p,$tag709,setsar=1" -t "$len" "${draft[@]}" -c:a aac -b:a 256k "$out"
}

still() {
  local src=$1 W=$2 H=$3 len=$4 out=$5
  ffmpeg -nostdin -v error -y -f lavfi -i "color=c=0x$cardbg:s=${W}x$H:r=$fps:d=$len,format=gbrp" -loop 1 -framerate "$fps" -t "$len" -i "$src" \
    -f lavfi -i "anullsrc=r=48000:cl=stereo" \
    -filter_complex "[1:v]scale=$W:$H:force_original_aspect_ratio=decrease:flags=lanczos,format=gbrap[img];[0:v][img]overlay=(W-w)/2:(H-h)/2:format=gbrp,scale=$to709,format=yuv420p,$tag709,setsar=1[v]" \
    -map "[v]" -map 2:a -t "$len" "${draft[@]}" -c:a aac -b:a 256k "$out"
}

clip() {
  local src=$1 a=$2 b=$3 W=$4 H=$5 out=$6 mute=$7 gain=$8 af="aresample=48000,aformat=channel_layouts=stereo"
  local fd
  fd=$(awk -v l="$(calc "$b - $a")" 'BEGIN{d = l / 4; printf "%.4f", (d < 0.04 ? d : 0.04)}')
  [ -z "$gain" ] || af+=",volume=${gain}dB,alimiter=limit=0.89:level=false,afade=t=in:d=$fd,afade=t=out:st=$(calc "$b - $a - $fd"):d=$fd"
  local matrix rate
  case $(ffprobe -v error -select_streams v:0 -show_entries stream=color_space,color_transfer,color_primaries -of csv=p=0 "$src") in
    *smpte2084* | *arib-std-b67*) die "$src is HDR: make an SDR Rec.709 copy in clips/ first" ;;
    *bt2020* | *smpte43[12]*) die "$src is wide-gamut: make a Rec.709 copy in clips/ first (ffmpeg -vf zscale=p=bt709:t=bt709:m=bt709, with pin, tin and min for a tag the clip lacks)" ;;
  esac
  case $(ffprobe -v error -select_streams v:0 -show_entries stream=color_space -of csv=p=0 "$src") in
    smpte170m* | bt470bg*) matrix=bt601 ;;
    *) matrix=bt709 ;;
  esac
  rate=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$src")
  awk -v a="${rate%%,*}" -v b="$fps" 'function r(x, p, n) {n = split(x, p, "/"); return p[1] / (n > 1 && p[2] > 0 ? p[2] : 1)} BEGIN{exit !(r(a) < r(b) - 0.01)}' &&
    echo "note: $src has ${rate%%,*} frames a second and the film $fps, so frames repeat (scripts/smooth.sh)"
  local vfc="scale=$W:$H:force_original_aspect_ratio=increase:in_color_matrix=$matrix:$to709,crop=$W:$H,setsar=1,fps=$fps,format=yuv420p,$tag709"
  if [ "$mute" = 0 ] && [ -n "$(ffprobe -v error -select_streams a -show_entries stream=index -of csv=p=0 "$src")" ]; then
    ffmpeg -nostdin -v error -y -ss "$a" -to "$b" -i "$src" -vf "$vfc" -af "$af" \
      "${draft[@]}" -c:a aac -b:a 256k "$out"
  else
    ffmpeg -nostdin -v error -y -ss "$a" -to "$b" -i "$src" -f lavfi -i "anullsrc=r=48000:cl=stereo" -vf "$vfc" -map 0:v -map 1:a -shortest \
      "${draft[@]}" -c:a aac -b:a 256k "$out"
  fi
}

# Adds the Sounds table to the graph of render(), whose variables it reads and writes.
add_sounds() {
  local row file at from off len gain fin fout duck left k n=0 mixed="" bus=$au
  local -a s
  [ "${#sounds[@]}" -ge 2 ] || return 0
  for row in "${sounds[@]:1}"; do
    IFS=$sep read -r -a s <<<"$row"
    file=${s[$sFile]:-} at=${s[$sAt]:-} off=${s[$sOff]:-0} len=${s[$sLen]:-} gain=${s[$sGain]:-0}
    fin=${s[$sIn]:-0} fout=${s[$sOut]:-0} duck=${s[$sDuck]:-}
    [ -f "$file" ] || die "Sounds: no such file '$file'"
    from=''
    for k in "${!labels[@]}"; do
      if [ "$at" = "${labels[$k]}" ]; then
        from=${starts[$k]}
        break
      elif [[ $at == "${labels[$k]}"[+-]* ]] && is_num "${at:${#labels[$k]}+1}"; then
        from=$(calc "${starts[$k]} ${at:${#labels[$k]}:1} ${at:${#labels[$k]}+1}")
      fi
    done
    [ -n "$from" ] || ! is_num "$at" || from=$at
    awk -v s="${from:--1}" -v t="$t" 'BEGIN{exit !(s >= 0 && s < t)}' || die "Sounds: $file: Start '$at' is not a time or scene inside the film"
    for k in "$off" "${len:-0}" "$fin" "$fout"; do is_num "$k" || die "Sounds: $file: '$k' is not seconds"; done
    [[ $gain =~ ^[+-]?[0-9]+([.][0-9]+)?$ ]] || die "Sounds: $file: Gain must be dB, such as -4"
    case $duck in "" | no | yes) ;; *) die "Sounds: $file: Duck must be yes or empty" ;; esac
    left=$(calc "$(dur_of "$file") - $off")
    len=$(awk -v l="${len:-$left}" -v a="$left" -v f="$t" -v s="$from" 'BEGIN{if (l > a) l = a; if (l > f - s) l = f - s; print l}')
    awk -v l="$len" 'BEGIN{exit !(l > 0)}' || die "Sounds: $file ends before Offset $off"
    ainput+=(-i "$file")
    graph+="[$((${#segs[@]} + n)):a]atrim=start=$off:duration=$len,asetpts=PTS-STARTPTS,aresample=48000,aformat=channel_layouts=stereo,volume=${gain}dB"
    [ "$fin" = 0 ] || graph+=",afade=t=in:d=$fin"
    [ "$fout" = 0 ] || graph+=",afade=t=out:st=$(awk -v l="$len" -v o="$fout" 'BEGIN{printf "%.3f", (l > o ? l - o : 0)}'):d=$fout"
    graph+=",adelay=$(awk -v s="$from" 'BEGIN{printf "%d", s * 1000 + 0.5}'):all=1[s$n];"
    if [ "$duck" = yes ]; then
      graph+="${bus}asplit[bus$n][key$n];[key$n]apad[pad$n];[s$n][pad$n]sidechaincompress=threshold=0.09:ratio=2.5:attack=25:release=300[d$n];"
      bus="[bus$n]" mixed+="[d$n]"
    else
      mixed+="[s$n]"
    fi
    n=$((n + 1))
  done
  graph+="${bus}${mixed}amix=inputs=$((n + 1)):normalize=0:duration=first[snd];"
  au="[snd]"
}

render() {
  local W=$1 H=$2 tag=$3 outf=$4 i=0 row ftag=${3//:/x}
  local -a segs=() joins=() kinds=() labels=() f
  for row in "${rows[@]:1}"; do
    IFS=$sep read -r -a f <<<"$row"
    local label=${f[$cS]:-} src=${f[$cSrc]:-} a=${f[$cA]:-} b=${f[$cB]:-} join=${f[$cJ]:-cut} kind=${f[$cK]:-} gain=''
    [ -z "$cG" ] || gain=${f[$cG]:-}
    [[ $gain =~ ^([+-]?[0-9]+([.][0-9]+)?)?$ ]] || die "scene $label: Gain must be dB, such as -4"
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
      clip "$src" "${a:-0}" "$b" "$W" "$H" "$seg" "$mute" "$gain" || die "scene $label: clip build failed"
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
  local -a ainput=()
  add_sounds
  if awk -v f="$endfade" 'BEGIN{exit !(f > 0)}'; then
    st=$(calc "$t - $endfade")
    graph+="${v}fade=t=out:st=${st}:d=${endfade}[vf];${au}afade=t=out:st=${st}:d=${endfade}[af];"
    v="[vf]" au="[af]"
  fi
  local -a minput=()
  if [ -n "$music" ]; then
    local mmean gain mi=$((${#segs[@]} + ${#ainput[@]} / 2))
    mmean=$(ffmpeg -nostdin -nostats -v info -ss "$moff" -t "$fl" -i "$music" -vn -af volumedetect -f null - 2>&1 | sed -nE 's/.*mean_volume: (-?[0-9.]+) dB.*/\1/p')
    [ -n "$mmean" ] || die "could not measure the music"
    gain=$(calc "$mdb - $mmean")
    minput=(-ss "$moff" -t "$fl" -i "$music")
    graph+="[${mi}:a]aresample=48000,aformat=channel_layouts=stereo,volume=${gain}dB,afade=t=out:st=$(awk -v t="$fl" 'BEGIN{printf "%.3f", (t > 1.5 ? t - 1.5 : 0)}'):d=1.5[mus];${au}[mus]amix=inputs=2:normalize=0:duration=first[amx];"
    au="[amx]"
  fi
  local pair srt
  for pair in ${build["captions"]:-}; do
    [ "${pair%%=*}" = "$tag" ] || continue
    srt=${pair#*=}
    [ -f "$srt" ] || die "no such captions file: $srt"
    graph+="${v}subtitles=filename=${srt}[vc];"
    v="[vc]"
  done
  graph+="${v}null[vout];${au}${prime}[aout]"
  local mix=$outf
  local -a cap=()
  if [ "$target" = instagram ]; then
    # At most 25 Mbps and 300 MB, with room for the sound and for short bursts.
    cap=(-maxrate "$(awk -v t="$fl" 'BEGIN{r = 285e6 * 8 / t - 3e5; printf "%d", (r < 20e6 ? r : 20e6)}')" -bufsize 10M)
  fi
  local -a acodec=(-c:a aac -b:a 256k)
  if [ -n "$loudness" ]; then mix="$work/$ftag-mix.mov" acodec=(-c:a pcm_s24le); fi
  ffmpeg -nostdin -v error -y "${inputs[@]}" "${ainput[@]}" "${minput[@]}" -filter_complex "$graph" -map "[vout]" -map "[aout]" \
    -c:v libx264 "${final[@]}" "${cap[@]}" -pix_fmt yuv420p "${acodec[@]}" "${mux[@]}" "$mix" || die "build of $outf failed"
  [ -z "$loudness" ] || master "$mix" "$outf"
}

lufs() {
  ffmpeg -nostdin -nostats -i "$1" -vn -af ebur128=framelog=quiet -f null - 2>&1 | sed -nE 's/^ +I: +(-?[0-9.]+) LUFS.*/\1/p' | tail -1
}

encode_sound() {
  ffmpeg -nostdin -v error -y -i "$1" -map 0:v -map 0:a -c:v copy \
    -af "volume=${3}dB,aresample=192000,alimiter=limit=0.76:attack=3:release=60:level=false,aresample=48000" \
    -c:a aac -b:a 256k "${mux[@]}" "$2" || die "loudness pass of $2 failed"
}

master() {
  local mix=$1 outf=$2 gain=0 now
  now=$(lufs "$mix")
  [ -n "$now" ] || die "could not measure the loudness of $outf"
  if awk -v n="$now" 'BEGIN{exit !(n <= -70)}'; then
    echo "$outf is silent: loudness left alone"
    encode_sound "$mix" "$outf" 0
    return
  fi
  # The limiter takes away some of the gain, so each pass corrects it from what it measures.
  for _ in 1 2 3 4; do
    gain=$(calc "$gain + $loudness - $now")
    encode_sound "$mix" "$outf" "$gain"
    now=$(lufs "$outf")
    if awk -v n="$now" -v t="$loudness" 'BEGIN{d = n - t; exit !(d < 0.3 && d > -0.3)}'; then
      echo "loudness of $outf: $now LUFS, target $loudness"
      return
    fi
  done
  die "loudness of $outf is $now LUFS after four passes, target $loudness: lower the loudest parts"
}

status=0
check() {
  local film=$1 name r
  local -a opts=()
  name=$(basename "${film%.mp4}")
  [ "$has_music" = 1 ] || opts+=(--no-music)
  [ -z "$target" ] || opts+=(--target "$target")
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
ffmpeg -nostdin -v error -y -i "$base.mp4" -vf "scale='if(gt(iw,ih),-2,min(1080,iw))':'if(gt(iw,ih),min(1080,ih),-2)'" -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p -c:a copy -movflags +faststart "$base-1080p.mp4" || die "preview failed"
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
