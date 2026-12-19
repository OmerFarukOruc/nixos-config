codex_answers() {
  local out=$1 home=$2
  shift 2
  mkdir -p "$out"
  if (cd "$out" && CODEX_HOME="$home" timeout -k 10 120 codex exec --ephemeral --skip-git-repo-check -s read-only \
    -o "$out/reply" "$@" "Reply with only the word OK." </dev/null >"$out/log" 2>&1) &&
    [[ "$(tr -d '[:space:]' <"$out/reply")" == OK ]]; then
    return 0
  fi
  grep -v '^[[:space:]]*$' "$out/log" | tail -n 1 | cut -c1-200
  return 1
}
