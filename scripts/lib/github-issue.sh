# shellcheck shell=bash disable=SC2004,SC2034,SC2154
# Shared by scripts/gastrodili-uptime.sh and scripts/gastrodili-health.sh:
# one GitHub issue per incident, kept in a state file. The caller sets repo
# (owner/name), state (the state file), numeric_keys, the array st and errors,
# and its unit passes the GitHub App's ID and key as the credentials app-id and
# key. The issue is assigned to the repository's owner.

# load: reads key=value lines into st. A line of another shape, or a value of
# a key in numeric_keys (a regex of names) that is not a number, is reported
# and skipped, so a damaged file cannot stop the check.
load() {
  local line key value number=0
  [[ -e $state ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    number=$((number + 1))
    key=${line%%=*} value=${line#*=}
    if [[ $line != *=* || ! $key =~ ^[a-z_]+$ ]] ||
      [[ $key =~ ^(${numeric_keys:?})$ && ! $value =~ ^[0-9]+$ ]]; then
      echo "ignoring line $number of $state: it is not a valid key=value line" >&2
      continue
    fi
    st[$key]=$value
  done <"$state"
}

save() {
  local key
  for key in "${!st[@]}"; do
    if [[ -n ${st[$key]} ]]; then printf '%s=%s\n' "$key" "${st[$key]}"; fi
  done | sort >"$state.new"
  sync -- "$state.new"
  mv -f "$state.new" "$state"
}

stamp() { date -u -d "@$1" '+%Y-%m-%d %H:%M UTC'; }

# token: mints one installation token per run for the GitHub App whose ID and
# key systemd passes as the credentials app-id and key. It runs in the main
# shell, so the calls in command substitutions after it reuse the token.
token() {
  [[ -z ${GH_TOKEN:-} && -n ${CREDENTIALS_DIRECTORY:-} ]] || return 0
  GH_TOKEN=$(timeout 30 gh-token generate --app-id "$(<"$CREDENTIALS_DIRECTORY/app-id")" \
    --key "$CREDENTIALS_DIRECTORY/key" --token-only) || return
  export GH_TOKEN
}

github() { timeout 30 gh "$@"; }

# find_issue TITLE: prints the number of the open issue titled TITLE, if any.
find_issue() {
  github issue list -R "$repo" --state open --limit 1000 --json number,title \
    --jq "first(.[] | select(.title == \"$1\") | .number) // empty"
}

# open_issue TITLE BODY: prints the number of the open issue titled TITLE and
# creates it when none is open, so a create whose reply was lost makes no
# second issue. The assignment makes GitHub notify the owner; a create refused
# with it is made again without it.
open_issue() {
  local number owner=${repo%%/*}
  number=$(find_issue "$1") || return
  if [[ -z $number ]]; then
    if ! number=$(github issue create -R "$repo" --title "$1" --assignee "$owner" --body "$2"); then
      echo "creating the issue with the assignee $owner failed; trying without one" >&2
      number=$(find_issue "$1") || return
      [[ -n $number ]] || number=$(github issue create -R "$repo" --title "$1" --body "$2") || return
    fi
    number=${number##*/}
  fi
  [[ $number =~ ^[0-9]+$ ]] || return
  echo "$number"
}

# close_issue NUMBER COMMENT: posts COMMENT once and closes the issue.
close_issue() {
  if [[ ${st[commented]:-} != "$1" ]]; then
    github issue comment "$1" -R "$repo" --body "$2" >/dev/null || return
    st[commented]=$1
    save
  fi
  github issue close "$1" -R "$repo" >/dev/null
}

# adopt TITLE: once per state file, as after the file was lost, takes an
# open issue titled TITLE as the current incident.
adopt() {
  local number
  if token && number=$(find_issue "$1"); then
    st[adopted]=1
    [[ -z $number ]] || st[issue]=$number
  else
    echo 'could not look for an open issue; trying again at the next run' >&2
    errors=1
  fi
}
