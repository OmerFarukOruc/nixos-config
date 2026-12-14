#!/usr/bin/env bash
set -euo pipefail
state=/var/lib/nixos-upgrade
postponed=$state/postponed-nights
postpone_nights=2
now=false
if [[ -e $state/manual && $(<"$state/manual") == "${INVOCATION_ID:?}" ]]; then now=true; fi
clock=$(date +%H:%M)
today=$(date +%F)

skip() {
  echo "$*"
  exit 0
}

in_reboot_window() {
  local lower=${REBOOT_WINDOW_LOWER:-} upper=${REBOOT_WINDOW_UPPER:-}
  [[ -n $lower && -n $upper ]] || return 1
  if [[ $lower < $upper ]]; then
    [[ ! $clock < $lower && $clock < $upper ]]
  else
    [[ ! $clock < $lower || $clock < $upper ]]
  fi
}

window_night() {
  local lower=${REBOOT_WINDOW_LOWER:?} upper=${REBOOT_WINDOW_UPPER:?}
  if [[ ! $lower < $upper && $clock < $upper ]]; then
    date -d "$today -1 day" +%F
  else
    echo "$today"
  fi
}

# A user without a running manager runs no user units. systemctl -M would
# start a manager for that user, which the reboot then stops halfway.
has_manager() {
  local uid
  uid=$(id -u "$1" 2>/dev/null) && [[ -S /run/user/$uid/bus ]]
}

activating_units() {
  local out
  has_manager "$1" || return 0
  out=$(timeout 10 systemctl --user -M "$1@" list-units --type=service --state=activating --no-legend --plain 2>/dev/null) || return
  awk 'NF && $4 != "auto-restart" {print $1}' <<<"$out" | sort
}

running_work() {
  local user=${AGENTS_USER:?} home=${AGENTS_HOME:?} uid herdr out later pid comm shells
  if ! uid=$(id -u "$user" 2>/dev/null); then
    echo "unchecked: every probe, because user $user does not exist"
    return
  fi
  herdr=/etc/profiles/per-user/$user/bin/herdr
  if [[ ! -x $herdr ]]; then
    echo "unchecked: herdr agents, because $herdr is missing"
  elif out=$(cd / && timeout 10 runuser -u "$user" -- env -i HOME="$home" XDG_RUNTIME_DIR="/run/user/$uid" \
    "$herdr" agent list 2>&1); then
    jq -r '.result.agents[] | select(.agent_status == "working" or .agent_status == "blocked")
      | "herdr agent \(.name // .pane_id) is \(.agent_status)"' <<<"$out" 2>/dev/null ||
      echo "unchecked: herdr agents, because herdr agent list printed no agent list"
  elif [[ $out != *server_not_running* ]]; then
    echo "unchecked: herdr agents, because herdr agent list failed: $(head -c 120 <<<"$out" | tr '\n' ' ')"
  fi
  while read -r pid comm; do
    shells=$(pgrep -c -P "$pid" -x 'bash|zsh|sh' || true)
    ((shells == 0)) || echo "$comm pid $pid runs $shells shell commands"
  done < <(ps -u "$uid" -o pid=,comm= | awk '$2 ~ /^\.?(claude|codex|opencode)(-wrapped|2-wrap)?$/')
  if out=$(activating_units "$user"); then
    if [[ -n $out ]]; then
      sleep 10
      if later=$(activating_units "$user"); then
        out=$(comm -12 <(echo "$out") <(echo "$later"))
      else
        out=""
        echo "unchecked: user units, because the user manager of $user did not answer the second probe"
      fi
    fi
    awk 'NF {print "user unit " $1 " is running"}' <<<"$out"
  else
    echo "unchecked: user units, because the user manager of $user did not answer"
  fi
  if out=$(timeout 10 busctl --json=short call org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager ListInhibitors 2>/dev/null); then
    jq -r '.data[0][] | select((.[0] | split(":") | index("shutdown")) and (.[3] | startswith("block")))
      | "\(.[1]) holds a \(.[3]) shutdown lock: \(.[2])"' <<<"$out" 2>/dev/null ||
      echo "unchecked: shutdown locks, because ListInhibitors printed no list"
  else
    echo "unchecked: shutdown locks, because logind did not answer"
  fi
}

forget_nights() {
  rm -f -- "$postponed" || {
    echo "reboot-check: cannot delete $postponed"
    exit 255
  }
}

record_night() {
  grep -qsx -- "$1" "$postponed" && return
  echo "$1" >>"$postponed" || {
    echo "reboot-check: cannot record the night in $postponed"
    exit 255
  }
}

joined() {
  paste -sd ';' | sed 's/;/; /g'
}

if in_reboot_window; then
  found=$(running_work 2>/dev/null) || skip "reboot-check: work probe failed"
  work=$(grep -v '^unchecked: ' <<<"$found" | grep . | joined || true)
  unchecked=$(grep '^unchecked: ' <<<"$found" | sed 's/^unchecked: //' | joined || true)
  not_checked=${unchecked:+ Not checked: $unchecked.}
  [[ -z $unchecked ]] || skip "reboot-check: Incomplete work checks.$not_checked"
  night=$(window_night)
  earlier=$({ grep -vx -- "$night" "$postponed" 2>/dev/null || true; } | sort -u | grep -c . || true)
  if ! $now && [[ -n $work ]] && ((earlier < postpone_nights)); then
    record_night "$night"
    skip "reboot-check: postpones the reboot, because a reboot now would cut off: $work.$not_checked"
  fi
  forget_nights
  if [[ -z $work ]]; then
    echo "reboot-check: nothing that the probes see runs that a reboot would cut off.$not_checked"
  elif $now; then
    echo "reboot-check: upgrade runs by hand, so it goes ahead and a reboot would cut off: $work.$not_checked"
  else
    echo "reboot-check: goes ahead after $earlier postponed nights and a reboot would cut off: $work.$not_checked"
  fi
  clock=$(date +%H:%M)
  in_reboot_window || skip "reboot-check: Reboot window ended during probes."
  shutdown -r +1
fi
