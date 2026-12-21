#!/usr/bin/env bash
# usage: gastrodili-health
# Reads the health report of the server gastrodili-web over SSH, as the user
# gastrodili-monitor whose forced command prints it, and keeps one issue
# "Server needs attention" in REPOSITORY open while a unit has failed, / is
# ROOT_LIMIT or /boot BOOT_LIMIT percent full or more, the last upgrade is more than
# UPGRADE_HOURS hours old or the report cannot be read. A server that SSH
# cannot reach, also on a second try RETRY_WAIT seconds later, counts only at
# the second run in a row, because the server reboots at night for a new
# kernel; when this machine is itself offline or off the tailnet the run
# changes nothing. The state is in STATE_DIRECTORY/state (docs/devbox.md,
# gastrodili host health check).
set -Eeuo pipefail
trap 'echo "gastrodili-health: failed at line $LINENO" >&2' ERR

repo=${REPOSITORY:?}
key=${KEY_FILE:?}
retry_wait=${RETRY_WAIT:-30}
root_limit=${ROOT_LIMIT:?}
boot_limit=${BOOT_LIMIT:?}
upgrade_hours=${UPGRADE_HOURS:?}
title='Server needs attention'
declare -A st=()
errors=0
# shellcheck disable=SC2034 # the lib reads both
state=${STATE_DIRECTORY:?}/state numeric_keys='issue|commented|unreachable|last_run'
# shellcheck source=/dev/null
. "${ISSUE_LIB:?}"

# report: prints the server's report. It exits as ssh does, 255 when it could
# not connect or log in, or 124 after a minute; ssh's own messages go to $err.
report() {
  timeout 60 ssh -F /dev/null -T -o BatchMode=yes -o ConnectTimeout=10 \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN_HOSTS" -o GlobalKnownHostsFile=/dev/null \
    -o HostKeyAlgorithms=ssh-ed25519 -o UpdateHostKeys=no -o CheckHostIP=no \
    -o IdentitiesOnly=yes -o IdentityAgent=none -o IdentityFile="$key" \
    -o ClearAllForwardings=yes -o ForwardAgent=no -o ForwardX11=no -o LogLevel=ERROR \
    "$SERVER_LOGIN" 2>"$err"
}

# reach: sets text to the report and returns 0 once the server answered, or
# sets kind to the failure and returns 1 when it could not be reached. ssh's
# own messages can name the host or its address, so only kind is logged.
reach() {
  local code=0
  text=$(report) || code=$?
  if ((code != 255 && code != 124)); then
    if ((code != 0)); then
      text="exit $code"
    fi
    return 0
  fi
  if ((code == 124)); then
    kind='timeout'
  elif grep -q 'Permission denied' "$err"; then
    kind='login refused'
  elif grep -qE 'Host key verification failed|IDENTIFICATION HAS CHANGED' "$err"; then
    kind='host key mismatch'
  else
    kind='no connection'
  fi
  return 1
}

# online: whether this machine's Tailscale is Running and one of CONTROL_URLS
# answers; otherwise prints which of the two failed.
online() {
  local backend url
  backend=$(timeout 20 tailscale status --json --peers=false 2>/dev/null | jq -r '.BackendState | strings') || backend=
  if [[ $backend != Running ]]; then
    echo "Tailscale here is ${backend:-not answering}"
    return 1
  fi
  for url in $CONTROL_URLS; do
    if curl --silent --output /dev/null --max-time 20 -- "$url" 2>/dev/null; then
      return 0
    fi
  done
  echo "none of $CONTROL_URLS answered"
  return 1
}

# check TEXT: reads version 1 of the report (nixosModules/gastrodili-web.nix,
# health report) and fills problems with one line of issue text and keys with
# one word for each failed condition. Only values that match their pattern
# reach the issue, never a line of the report itself.
check() {
  local line n now='' root='' boot='' upgrade='' source='' none=0 bad='' units=() hours
  problems=() keys=()
  mapfile -t lines <<<"$1"
  n=${#lines[@]}
  if [[ $1 =~ ^exit\ ([0-9]+)$ ]]; then
    bad="the report program on the server exited with status ${BASH_REMATCH[1]}"
  elif ((n < 2)) || [[ ${lines[0]} != 'gastrodili-health 1' || ${lines[n - 1]} != end ]]; then
    bad='it lacks the first line "gastrodili-health 1" or the last line "end"'
  else
    for line in "${lines[@]:1:n-2}"; do
      if [[ -z $now && $line =~ ^time\ ([1-9][0-9]{0,11})$ ]]; then
        now=${BASH_REMATCH[1]}
      elif [[ $line == 'failed none' ]]; then
        none=$((none + 1))
      elif [[ $line =~ ^failed\ ([A-Za-z0-9:_.@\\-]{1,256})$ ]]; then
        units+=("${BASH_REMATCH[1]}")
      elif [[ -z $root && $line =~ ^disk\ /\ (0|[1-9][0-9]?|100)$ ]]; then
        root=${BASH_REMATCH[1]}
      elif [[ -z $boot && $line =~ ^disk\ /boot\ (0|[1-9][0-9]?|100)$ ]]; then
        boot=${BASH_REMATCH[1]}
      elif [[ -z $upgrade && $line =~ ^upgrade\ (nightly|switch)\ ([1-9][0-9]{0,11})$ ]]; then
        source=${BASH_REMATCH[1]} upgrade=${BASH_REMATCH[2]}
      else
        bad='it holds a line that is not part of the report or a value out of range'
        break
      fi
    done
    if [[ -z $bad ]]; then
      if [[ -z $now || -z $root || -z $boot || -z $upgrade ]]; then
        bad='it lacks the time, a disk or the upgrade'
      elif ! ((none == 1 && ${#units[@]} == 0 || none == 0 && ${#units[@]} > 0)); then
        bad='its failed units are both listed and "none"'
      fi
    fi
  fi
  if [[ -n $bad ]]; then
    problems=("The server's health report could not be read: $bad.")
    keys=(unreadable)
    return
  fi
  if ((${#units[@]})); then
    problems+=("Failed units: $(printf '%s\n' "${units[@]}" | sort -u | paste -sd ' ' | sed 's/ /, /g')")
    mapfile -t -O "${#keys[@]}" keys < <(printf 'unit:%s\n' "${units[@]}" | sort -u)
  fi
  if ((root >= root_limit)); then
    problems+=("/ is $root% full, at or over the limit of $root_limit%")
    keys+=(disk:/)
  fi
  if ((boot >= boot_limit)); then
    problems+=("/boot is $boot% full, at or over the limit of $boot_limit%")
    keys+=(disk:/boot)
  fi
  if ((now - upgrade > upgrade_hours * 3600)); then
    hours=$(((now - upgrade) / 3600))
    if [[ $source == nightly ]]; then
      problems+=("The last successful nightly upgrade finished $hours hours ago, more than the limit of $upgrade_hours hours")
    else
      problems+=("No nightly upgrade has succeeded since the server began to record them; its running system was installed $hours hours ago, more than the limit of $upgrade_hours hours")
    fi
    keys+=(upgrade)
  fi
}

list() { printf -- '- %s\n' "${problems[@]}"; }

body() {
  printf '%s\n' "The health check on $HOSTNAME found the server gastrodili-web needing attention at $(stamp "$now"):" ''
  list
  printf '%s\n' '' \
    'The check comments here when the set of failed conditions changes and closes this issue at its first passing run. What each condition means and what to do is in docs/devbox.md of nixos-config, gastrodili host health check.'
}

changed() {
  printf '%s\n' "The failed conditions changed at $(stamp "$now"):" ''
  list
}

failing() {
  local conditions number
  conditions=$(printf '%s\n' "${keys[@]}" | sort -u | paste -sd ' ')
  echo "server needs attention: $conditions"
  if [[ -z ${st[issue]:-} && -z ${st[adopted]:-} ]]; then
    adopt "$title"
  fi
  if [[ -z ${st[issue]:-} ]]; then
    if token && number=$(open_issue "$title" "$(body)"); then
      st[issue]=$number st[adopted]=1 st[conditions]=$conditions st[commented]=''
      echo "opened issue $number"
    else
      echo 'could not open the issue; trying again at the next run' >&2
      errors=1
    fi
  elif [[ ${st[conditions]:-} != "$conditions" ]]; then
    if token && github issue comment "${st[issue]}" -R "$repo" --body "$(changed)" >/dev/null; then
      st[conditions]=$conditions
      echo "commented on issue ${st[issue]}: the failed conditions changed"
    else
      echo 'could not comment on the issue; trying again at the next run' >&2
      errors=1
    fi
  fi
}

passing() {
  if [[ -z ${st[issue]:-} && -z ${st[adopted]:-} ]]; then
    adopt "$title"
  fi
  if [[ -n ${st[issue]:-} ]]; then
    save
    if token && close_issue "${st[issue]}" "Every condition passes again at $(stamp "$now")."; then
      echo "server healthy again; closed issue ${st[issue]}"
      st=([adopted]=1)
    else
      echo 'could not close the issue; trying again at the next run' >&2
      errors=1
    fi
  fi
}

if [[ ! -r $key ]]; then
  echo "gastrodili-health: the SSH key $key is missing or unreadable, so nothing was checked. Make it on this machine with ssh-keygen -t ed25519 -N '' -f $key, put its public half in oruc.gastrodiliWeb.monitorKeys and deploy the server; docs/devbox.md, gastrodili host health check." >&2
  exit 1
fi
err=$(mktemp)
trap 'rm -f -- "$err"' EXIT
load
now=$(date +%s)
text='' kind='' why=''
if reach || { echo "could not reach the server: $kind; trying again in $retry_wait s" && sleep "$retry_wait" && reach; }; then
  result=reached
elif why=$(online); then
  result=unreachable
else
  echo "could not reach the server: $kind, and $why"
  echo 'result: monitor offline'
  exit 0
fi

problems=() keys=()
if [[ $result == reached ]]; then
  st[unreachable]=''
  check "$text"
else
  st[unreachable]=$((${st[unreachable]:-0} + 1))
  if ((st[unreachable] >= 2)); then
    problems=("The server could not be reached over SSH at two hourly runs in a row, each tried twice; the last failure was: $kind.")
    keys=(unreachable)
  fi
fi

if ((${#keys[@]})); then
  failing
  result=failing
elif [[ $result == reached ]]; then
  passing
  result=passing
else
  echo "could not reach the server: $kind; an issue opens if the next run cannot reach it either"
fi
st[last_result]=$result st[last_run]=$now
save
echo "result: $result"
exit "$errors"
