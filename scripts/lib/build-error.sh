# shellcheck shell=bash
# build_error LOG: the line of a failed build in LOG that names the cause: the
# last line of the builder's output that says a patch no longer applies, or
# else the builder's last line, or else the Nix error message. GNU patch goes on
# to the next file after a failed hunk, so the builder's last line names a file.
build_error() {
  local output line
  output=$(sed -n 's/^[[:space:]]*> //p' "$1")
  line=$(patch_failure_lines - <<<"$output" | tail -n 1 || true)
  [[ -n $line ]] || line=$(tail -n 1 <<<"$output")
  [[ -n $line ]] || line=$(nix_error_line "$1")
  line=$(sed -E 's|/nix/store/[a-z0-9]{32}-|/nix/store/…-|g' <<<"$line")
  printf '%s\n' "${line:0:200}"
}

patch_failure_lines() {
  grep -E 'out of [0-9]+ hunks? (FAILED|ignored)|malformed patch|doesn.t match anything in' "$1"
}

# nix_error_line LOG: the message of the last Nix error in LOG. Nix prints a
# bare "error:" header, then the trace, then the indented "error: MESSAGE".
nix_error_line() {
  local line
  line=$(grep -E '^[[:space:]]*error: [^[:space:]]' "$1" | tail -n 1 | sed 's/^[[:space:]]*//')
  [[ -n $line ]] || line=$(grep -m 1 '^error:' "$1" || true)
  printf '%s\n' "$line"
}
