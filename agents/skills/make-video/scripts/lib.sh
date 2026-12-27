# shellcheck shell=bash
need_ffmpeg() {
  command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null && return 0
  command -v nix >/dev/null || {
    echo "ffmpeg or ffprobe not found, and no nix to fetch them" >&2
    exit 2
  }
  exec nix shell nixpkgs#ffmpeg -c bash "$@"
}

# Instagram's publishing rules want the index first and no edit lists.
instagram_mux() { printf '%s\n' -movflags +faststart+negative_cts_offsets -use_editlist 0; }

is_num() { [[ $1 =~ ^[0-9]+([.][0-9]+)?$ ]]; }

detect() {
  local file=$1 pattern=$2 log
  shift 2
  log=$(mktemp)
  if ! ffmpeg -nostdin -nostats -v info -i "$file" "$@" -f null - >"$log" 2>&1; then
    echo "ffmpeg failed on $* for $file:" >&2
    tail -3 "$log" >&2
    rm -f "$log"
    return 1
  fi
  sed -nE "$pattern" "$log"
  rm -f "$log"
}

black_runs() {
  detect "$1" 's/.*black_start:([0-9.]+) black_end:([0-9.]+).*/\1 \2/p' -an -vf blackdetect=d=0.1:pix_th=0.08
}
