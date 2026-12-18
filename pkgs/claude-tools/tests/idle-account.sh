# shellcheck shell=bash
# Sourced by rotate-e2e.sh and agent-e2e.sh. A caller sets tools and writes "$dir/real-usage.json" before it calls a function.

signed_in() {
  jq -e --arg n "$1" '.accounts[] | select(.name == $n) | .state == "ok" or .state == "expiring"' \
    "${dir:?}/real-usage.json" >/dev/null
}

has_room() {
  jq -e --arg n "$1" '.accounts[] | select(.name == $n) | (.five_hour.used // 0) < 70 and (.seven_day.used // 0) < 80' \
    "${dir:?}/real-usage.json" >/dev/null
}

manual_names() {
  jq -r '.accounts | to_entries[] | select(.value.manual == true) | .key' \
    "${CLAUDE_TOOLS_DATA:-$HOME/.config/claude-tools}/accounts.json"
}

no_claude_on() {
  local d p
  d=$("${tools:?}" accounts dir "$1")
  [[ -n "$d" ]] || return 1
  for p in $(pgrep -x 'claude|\.claude-wrapped'); do
    tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF -e "CLAUDE_CONFIG_DIR=$d" -e "CLAUDE_CONFIG_DIR=$d/" && return 1
  done
  return 0
}

idle_profile() {
  local n manual
  manual=$(manual_names)
  for n in $("${tools:?}" accounts names); do
    printf '%s\n' "$@" | grep -qxF -- "$n" && continue
    grep -qxF -- "$n" <<<"$manual" && continue
    { signed_in "$n" && has_room "$n" && no_claude_on "$n"; } || continue
    echo "$n"
    return
  done
}

idle_account() {
  local n
  for n in $("${tools:?}" accounts names); do
    printf '%s\n' "$@" | grep -qxF -- "$n" && continue
    no_claude_on "$n" || continue
    echo "$n"
    return
  done
}
