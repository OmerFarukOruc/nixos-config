#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "$0")/lib.sh"

usage() {
  cat <<'EOF'
Usage: review-page.sh <out dir> <list.tsv>

Writes <out dir>/index.html, a page where the user plays every take side by
side and picks one per scene, and <out dir>/proxies/, 1080p H.264 copies the
page plays (yuv420p with AAC, so any browser plays them). Prints the page
path. The user answers with the picks in chat; the page sends nothing.

list.tsv: one tab-separated row per take, no header:
  scene  clip file  note  pick  reason
note holds what to look and listen for, such as check-take.sh's numbers and
the sounds on the shot card; pick is * for the agent's pick, else empty;
reason says why. Rows of one scene share a row on the page, in list order.

Exit codes: 0 page written; 1 a clip could not be converted; 2 bad arguments
or a missing tool. Needs ffmpeg; without it and with nix present, the script
runs itself again under nix shell nixpkgs#ffmpeg.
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
out=$1 list=$2
[ -f "$list" ] || {
  echo "no such list: $list" >&2
  exit 2
}
need_ffmpeg "$0" "$@"

esc() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<<"$1"; }

mkdir -p "$out/proxies"
page="$out/index.html"
tmp=$(mktemp "$page.XXXXXX")
status=0
{
  cat <<'EOF'
<!doctype html>
<meta charset="utf-8">
<title>Take review</title>
<style>
body { font: 15px/1.4 system-ui, sans-serif; background: #111; color: #eee; margin: 16px; }
h2 { font-size: 17px; margin: 24px 0 8px; }
.row { display: flex; gap: 12px; overflow-x: auto; }
.take { flex: 0 0 420px; background: #1c1c1c; padding: 8px; border-radius: 6px; } /* theme-drift-ok: standalone page in a video project, not desktop UI */
.take.pick { outline: 2px solid #f5b450; } /* theme-drift-ok: standalone page in a video project, not desktop UI */
video { width: 100%; }
.name { font-weight: 600; }
.note, .reason { color: #bbb; white-space: pre-wrap; }
</style>
<p>Play each take with sound. Reply in chat with your pick per scene, such as "shot 3: take 1".</p>
EOF
  last=''
  while IFS=$'\037' read -r scene clip note pick reason || [ -n "${scene:-}" ]; do
    [ -n "${scene:-}" ] || continue
    [ "${scene:0:1}" != "#" ] || continue
    if [ ! -f "$clip" ]; then
      echo "no such clip: $clip" >&2
      status=1
      continue
    fi
    base=${clip#./}
    base=${base%.*}
    base=${base//\//_}
    proxy="$out/proxies/$base.mp4"
    if [ ! -s "$proxy" ] || [ "$clip" -nt "$proxy" ]; then
      if ! ffmpeg -nostdin -v error -y -i "$clip" -vf "scale=-2:'min(1080,ih)'" -c:v libx264 -preset veryfast -crf 22 -pix_fmt yuv420p -c:a aac -b:a 160k -movflags +faststart "$proxy"; then
        echo "could not convert $clip" >&2
        status=1
        continue
      fi
    fi
    if [ "$scene" != "$last" ]; then
      [ -z "$last" ] || echo "</div>"
      printf '<h2>%s</h2>\n<div class="row">\n' "$(esc "$scene")"
      last=$scene
    fi
    cls=take
    [ "${pick:-}" != "*" ] || cls="take pick"
    printf '<div class="%s"><div class="name">%s%s</div>\n' "$cls" "$(esc "$base")" "$([ "${pick:-}" = "*" ] && echo ' &#9733; agent pick')"
    printf '<video controls preload="metadata" src="proxies/%s.mp4"></video>\n' "$(esc "$base")"
    printf '<div class="note">%s</div>\n' "$(esc "${note:-}")"
    [ -z "${reason:-}" ] || printf '<div class="reason">%s</div>\n' "$(esc "$reason")"
    echo "</div>"
  done < <(tr '\t' '\037' <"$list")
  [ -z "$last" ] || echo "</div>"
} >"$tmp"
chmod 644 "$tmp"
mv "$tmp" "$page"
echo "page $(realpath "$page")"
exit "$status"
