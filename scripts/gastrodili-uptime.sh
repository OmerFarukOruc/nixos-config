#!/usr/bin/env bash
# usage: gastrodili-uptime probe|stale
# probe: requests TARGET as a reader would and keeps one issue "Site
# unavailable" in REPOSITORY open per confirmed outage. stale: reads the last
# completed probe run from MONITOR_LOGIN over SSH and keeps one issue "Uptime
# monitor stale" open while that run is older than STALE_AFTER seconds or
# cannot be read. Each keeps its state in STATE_DIRECTORY/state
# (docs/devbox.md, gastrodili uptime check).
set -euo pipefail

mode=${1:-}
repo=${REPOSITORY:?}
owner=${repo%%/*}
state=${STATE_DIRECTORY:?}/state
timeout=${TIMEOUT:-20}
retry_wait=${RETRY_WAIT:-20}
declare -A st=()
errors=0

load() {
  local key value
  [[ -e $state ]] || return 0
  while IFS='=' read -r key value; do
    [[ $key =~ ^[a-z_]+$ ]] && st[$key]=$value
  done <"$state"
}

save() {
  local key
  for key in "${!st[@]}"; do
    [[ -z ${st[$key]} ]] || printf '%s=%s\n' "$key" "${st[$key]}"
  done | sort >"$state.new"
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

# Every GitHub call goes through here, as the GitHub App whose ID and key
# systemd passes as the credentials app-id and key.
github() {
  if [[ -z ${GH_TOKEN:-} && -n ${CREDENTIALS_DIRECTORY:-} ]]; then
    GH_TOKEN=$(gh-token generate --app-id "$(<"$CREDENTIALS_DIRECTORY/app-id")" \
      --key "$CREDENTIALS_DIRECTORY/key" --token-only) || return
    export GH_TOKEN
  fi
  timeout 60 gh "$@"
}

# open_issue TITLE BODY: prints the number of the open issue titled TITLE and
# creates it when none is open, so a create whose reply was lost makes no
# second issue. The assignment makes GitHub notify the owner.
open_issue() {
  local number
  number=$(github issue list -R "$repo" --state open --limit 100 --json number,title \
    --jq "first(.[] | select(.title == \"$1\") | .number) // empty") || return
  if [[ -z $number ]]; then
    number=$(github issue create -R "$repo" --title "$1" --assignee "$owner" --body "$2") || return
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

# check: one request for the home page. Prints the failure kind and returns 1
# unless the final address is EXPECTED_HOST over HTTPS, the status is 200 and
# the body holds MARKER. The body is read here and deleted, never logged.
check() {
  local out code=0 status final scheme authority expected
  out=$(curl --silent --proto =https --user-agent "$USER_AGENT" --max-time "$timeout" \
    --location --max-redirs "${MAX_REDIRECTS:-5}" "${trust[@]}" --output "$body" \
    --write-out '%{http_code} %{url_effective}' -- "$TARGET" 2>/dev/null) || code=$?
  case $code in
    0) ;;
    6) echo DNS ;;
    47) echo 'redirect loop' ;;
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

online() {
  curl --silent --output /dev/null --max-time "$timeout" "${trust[@]}" -- "$CONTROL_URL" 2>/dev/null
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
      echo "check failed again: $kind, and $CONTROL_URL did not answer either"
      result='monitor offline'
    fi
  fi

  case $result in
    down)
      if [[ -z ${st[down_since]:-} ]]; then
        st[down_since]=$now st[kind]=$kind
      fi
      st[up_since]=
      echo "site unavailable: $kind"
      if [[ -z ${st[issue]:-} ]]; then
        if number=$(open_issue 'Site unavailable' "$(down_body)"); then
          st[issue]=$number
          echo "opened issue $number"
        else
          echo 'could not open the issue; trying again at the next run' >&2
          errors=1
        fi
      fi
      ;;
    up)
      if [[ -n ${st[down_since]:-} ]]; then
        st[up_since]=${st[up_since]:-$now}
        save
        if number=${st[issue]:-$(open_issue 'Site unavailable' "$(down_body)")} &&
          close_issue "$number" "$(up_comment)"; then
          echo "site loads again; closed issue $number"
          st=()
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
  echo "The page loads again since $(stamp "${st[up_since]}"). The outage lasted $(span $((st[up_since] - st[down_since]))) by the five-minute check."
}

# read_last_run: prints the time of the probe's last completed run.
read_last_run() {
  local text
  text=$(timeout 30 ssh -o BatchMode=yes -o ConnectTimeout=10 "$MONITOR_LOGIN" cat "$MONITOR_STATE") || return
  [[ $text =~ (^|$'\n')last_run=([0-9]+) ]] || return
  echo "${BASH_REMATCH[2]}"
}

stale() {
  local now last number stale_text=''
  now=$(date +%s)
  if last=$(read_last_run) || { sleep "$retry_wait" && last=$(read_last_run); }; then
    if ((now - last > STALE_AFTER)); then
      stale_text="The uptime check on $MONITOR_LOGIN has not completed a run for more than $((STALE_AFTER / 60)) minutes, as $HOSTNAME saw at $(stamp "$now"). Its last completed run was at $(stamp "$last")."
    fi
  else
    stale_text="$HOSTNAME could not read the state of the uptime check on $MONITOR_LOGIN over SSH at $(stamp "$now"), on two attempts $retry_wait s apart."
  fi

  if [[ -n $stale_text ]]; then
    echo "monitor stale: $stale_text"
    if [[ -z ${st[issue]:-} ]]; then
      if number=$(open_issue 'Uptime monitor stale' "$(stale_body "$stale_text")"); then
        st[issue]=$number
        echo "opened issue $number"
      else
        echo 'could not open the issue; trying again at the next run' >&2
        errors=1
      fi
    fi
  elif [[ -n ${st[issue]:-} ]]; then
    if close_issue "${st[issue]}" "The uptime check ran again at $(stamp "$last")."; then
      echo "monitor runs again; closed issue ${st[issue]}"
      st=()
    else
      echo 'could not close the issue; trying again at the next run' >&2
      errors=1
    fi
  else
    echo "monitor fresh: last run at $(stamp "$last")"
  fi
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
