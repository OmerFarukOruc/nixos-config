#!/usr/bin/env bash
# usage: gastrodili-uptime probe|stale
# probe: requests TARGET as a reader would and keeps one issue "Site
# unavailable" in REPOSITORY open per confirmed outage. stale: reads the last
# completed probe run from MONITOR_LOGIN over SSH and keeps one issue "Uptime
# monitor stale" open while that run is older than STALE_AFTER seconds, the
# monitor has been offline that long, or the state has been unreadable that
# long, which covers a reboot of the monitor host. Each keeps
# its state in STATE_DIRECTORY/state (docs/devbox.md, gastrodili uptime check).
set -Eeuo pipefail
trap 'echo "gastrodili-uptime: failed at line $LINENO" >&2' ERR

mode=${1:-}
repo=${REPOSITORY:?}
owner=${repo%%/*}
state=${STATE_DIRECTORY:?}/state
timeout=${TIMEOUT:-20}
retry_wait=${RETRY_WAIT:-20}
declare -A st=()
errors=0

# load: reads key=value lines. A line of another shape, or a time or issue
# number that is not a number, is reported and skipped, so a damaged file
# cannot stop the check.
load() {
  local line key value number=0
  [[ -e $state ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    number=$((number + 1))
    key=${line%%=*} value=${line#*=}
    if [[ $line != *=* || ! $key =~ ^[a-z_]+$ ]] ||
      [[ $key =~ ^(issue|commented|last_run|down_since|up_since|offline_since|unreadable_since|checked)$ && ! $value =~ ^[0-9]+$ ]]; then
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

span() {
  local minutes=$(($1 / 60))
  if ((minutes < 1)); then
    echo 'under a minute'
  elif ((minutes < 60)); then
    echo "$minutes min"
  else
    echo "$((minutes / 60)) h $((minutes % 60)) min"
  fi
}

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
  local number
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

# check: one request for the home page. Prints the failure kind and returns 1
# unless the final address is EXPECTED_HOST over HTTPS, the status is 200 and
# the body holds MARKER. The body is read here and deleted, never logged.
check() {
  local out code=0 status final scheme authority expected
  out=$(curl --silent --proto =https --user-agent "$USER_AGENT" --max-time "$timeout" \
    --location --max-redirs "${MAX_REDIRECTS:-5}" --max-filesize "${MAX_BYTES:-10000000}" "${trust[@]}" --output "$body" \
    --write-out '%{http_code} %{url_effective}' -- "$TARGET" 2>/dev/null) || code=$?
  case $code in
    0) ;;
    # --proto =https refuses a redirect to another scheme with exit 1.
    1) echo 'wrong host' ;;
    6) echo DNS ;;
    47) echo 'redirect loop' ;;
    # A page over MAX_BYTES is not the home page.
    63) echo 'marker missing' ;;
    35 | 51 | 53 | 54 | 58 | 59 | 60 | 66 | 77 | 80 | 82 | 83 | 90 | 91) echo certificate ;;
    *) echo 'connection or timeout' ;;
  esac
  ((code == 0)) || return 1
  read -r status final <<<"$out"
  scheme=${final%%://*}
  authority=${final#*://}
  authority=${authority%%[/?#]*}
  authority=${authority##*@}
  [[ $authority == *:* ]] || authority+=:443
  expected=$EXPECTED_HOST
  [[ $expected == *:* ]] || expected+=:443
  if [[ $scheme != https || ${authority,,} != "${expected,,}" ]]; then
    echo 'wrong host'
    return 1
  fi
  if [[ $status != 200 ]]; then
    echo 'wrong status'
    return 1
  fi
  if ! grep -qF -- "$MARKER" "$body"; then
    echo 'marker missing'
    return 1
  fi
}

# online: whether any of CONTROL_URLS answers with any HTTP response.
online() {
  local url
  for url in $CONTROL_URLS; do
    if curl --silent --output /dev/null --max-time "$timeout" "${trust[@]}" -- "$url" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

probe() {
  local now result kind number
  now=$(date +%s)
  if [[ -e $STATE_DIRECTORY/suspended ]]; then
    result=suspended
  elif kind=$(check); then
    result=up
  else
    echo "check failed: $kind; checking again in $retry_wait s"
    sleep "$retry_wait"
    if kind=$(check); then
      echo 'second check passed'
      result=up
    elif online; then
      result=down
    else
      echo "check failed again: $kind, and none of $CONTROL_URLS answered either"
      result='monitor offline'
    fi
  fi

  if [[ $result == 'monitor offline' ]]; then
    st[offline_since]=${st[offline_since]:-$now}
  else
    st[offline_since]=
  fi

  case $result in
    down)
      if [[ -z ${st[down_since]:-} ]]; then
        st[down_since]=$now st[kind]=$kind
      fi
      st[up_since]='' st[commented]=''
      echo "site unavailable: $kind"
      if [[ -z ${st[issue]:-} ]]; then
        if token && number=$(open_issue 'Site unavailable' "$(down_body)"); then
          st[issue]=$number st[adopted]=1
          echo "opened issue $number"
        else
          echo 'could not open the issue; trying again at the next run' >&2
          errors=1
        fi
      fi
      ;;
    up)
      if [[ -z ${st[down_since]:-} && -z ${st[adopted]:-} ]]; then
        adopt 'Site unavailable'
        if [[ -n ${st[issue]:-} ]]; then
          echo "issue ${st[issue]} is open with no outage on record here"
        fi
      fi
      if [[ -n ${st[down_since]:-} || -n ${st[issue]:-} ]]; then
        st[up_since]=${st[up_since]:-$now}
        save
        if token && number=${st[issue]:-$(open_issue 'Site unavailable' "$(down_body)")} &&
          close_issue "$number" "$(up_comment)"; then
          echo "site loads again; closed issue $number"
          st=([adopted]=1)
        else
          echo 'could not close the issue; trying again at the next run' >&2
          errors=1
        fi
      fi
      ;;
  esac
  st[last_result]=$result st[last_run]=$(date +%s)
  save
  echo "result: $result"
}

down_body() {
  printf '%s\n' \
    "The uptime check on $HOSTNAME could not load $TARGET at $(stamp "${st[down_since]}"), on two attempts $retry_wait s apart, while the monitor itself was online." \
    '' "- Failure: ${st[kind]}" "- Target: $TARGET" '' \
    'The check comments and closes this issue when the page loads again. What to check first is in docs/runbooks/uptime.md.'
}

up_comment() {
  if [[ -n ${st[down_since]:-} ]]; then
    echo "The page loads again since $(stamp "${st[up_since]}"). The outage lasted $(span $((st[up_since] - st[down_since]))) by the five-minute check."
  else
    echo "The page loads again since $(stamp "${st[up_since]}"). The check on $HOSTNAME lost its record of this outage, so its length is unknown."
  fi
}

# read_monitor: prints the probe's state file from the monitor host.
read_monitor() {
  timeout 30 ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=yes \
    -o UserKnownHostsFile="$MONITOR_KNOWN_HOSTS" -o GlobalKnownHostsFile=/dev/null \
    "$MONITOR_LOGIN" cat "$MONITOR_STATE"
}

stale() {
  local now text last offline number stale_text='' unreadable=false
  now=$(date +%s)
  if text=$(read_monitor) || { sleep "$retry_wait" && text=$(read_monitor); }; then
    st[unreadable_since]=
    last=$(sed -n 's/^last_run=\([0-9]\{1,\}\)$/\1/p' <<<"$text" | tail -n 1)
    offline=$(sed -n 's/^offline_since=\([0-9]\{1,\}\)$/\1/p' <<<"$text" | tail -n 1)
    if [[ -z $last ]]; then
      stale_text="The state of the uptime check on $MONITOR_LOGIN, read by $HOSTNAME at $(stamp "$now"), holds no time of a completed run."
    elif ((now - last > STALE_AFTER)); then
      stale_text="The uptime check on $MONITOR_LOGIN has not completed a run for more than $((STALE_AFTER / 60)) minutes, as $HOSTNAME saw at $(stamp "$now"). Its last completed run was at $(stamp "$last")."
    elif [[ -n $offline ]] && ((now - offline > STALE_AFTER)); then
      stale_text="The uptime check on $MONITOR_LOGIN has found its own network offline since $(stamp "$offline"), as $HOSTNAME saw at $(stamp "$now"), so it could not check the site."
    fi
  else
    st[unreadable_since]=${st[unreadable_since]:-$now}
    if ((now - st[unreadable_since] > STALE_AFTER)); then
      stale_text="$HOSTNAME has not been able to read the state of the uptime check on $MONITOR_LOGIN over SSH since $(stamp "${st[unreadable_since]}"), at every run up to $(stamp "$now")."
    else
      unreadable=true
    fi
  fi

  if [[ -z ${st[issue]:-} && -z ${st[adopted]:-} ]]; then
    adopt 'Uptime monitor stale'
  fi

  if [[ -n $stale_text ]]; then
    echo "monitor stale: $stale_text"
    if [[ -z ${st[issue]:-} ]]; then
      if token && number=$(open_issue 'Uptime monitor stale' "$(stale_body "$stale_text")"); then
        st[issue]=$number
        echo "opened issue $number"
      else
        echo 'could not open the issue; trying again at the next run' >&2
        errors=1
      fi
    fi
  elif $unreadable; then
    echo "monitor state unreadable since $(stamp "${st[unreadable_since]}"); an issue opens after $((STALE_AFTER / 60)) minutes of this"
  elif [[ -n ${st[issue]:-} ]]; then
    if token && close_issue "${st[issue]}" "The uptime check ran again at $(stamp "$last") and finds its network online."; then
      echo "monitor runs again; closed issue ${st[issue]}"
      st=([adopted]=1)
    else
      echo 'could not close the issue; trying again at the next run' >&2
      errors=1
    fi
  else
    echo "monitor fresh: last run at $(stamp "$last")"
  fi
  st[checked]=$now
  save
}

stale_body() {
  printf '%s\n' \
    "$1" '' \
    'Site downtime goes unreported while this issue is open; it does not mean the site is down. The check closes this issue when the monitor runs again. What to check first is in docs/runbooks/uptime.md.'
}

trust=()
[[ -z ${CA_FILE:-} ]] || trust=(--cacert "$CA_FILE")
load
case $mode in
  probe)
    body=$(mktemp)
    trap 'rm -f -- "$body"' EXIT
    probe
    ;;
  stale) stale ;;
  *)
    echo 'usage: gastrodili-uptime probe|stale' >&2
    exit 2
    ;;
esac
exit "$errors"
