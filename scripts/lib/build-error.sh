# shellcheck shell=bash
build_error() {
  local line
  line=$(sed -n 's/^[[:space:]]*> //p' "$1" | tail -n 1)
  [[ -n $line ]] || line=$(nix_error_line "$1")
  line=$(sed -E 's|/nix/store/[a-z0-9]{32}-|/nix/store/…-|g' <<<"$line")
  printf '%s\n' "${line:0:200}"
}

# nix_error_line LOG: the message of the last Nix error in LOG. Nix prints a
# bare "error:" header, then the trace, then the indented "error: MESSAGE".
nix_error_line() {
  local line
  line=$(grep -E '^[[:space:]]*error: [^[:space:]]' "$1" | tail -n 1 | sed 's/^[[:space:]]*//')
  [[ -n $line ]] || line=$(grep -m 1 '^error:' "$1" || true)
  printf '%s\n' "$line"
}
