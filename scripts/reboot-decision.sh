#!/usr/bin/env bash
set -euo pipefail

state=/var/lib/nixos-upgrade
interlock=/run/nixos-upgrade-reboot
boot=$(</proc/sys/kernel/random/boot_id)
lower=${REBOOT_WINDOW_LOWER:?}
upper=${REBOOT_WINDOW_UPPER:?}
exec 9>"$state/decision.lock"
flock -n -E 75 9 || {
  rc=$?
  ((rc == 75)) && exit 0; exit "$rc"
}

in_window() {
  local clock
  clock=$(date +%H:%M) || return 1
  [[ ! $clock < $lower && $clock < $upper ]]
}

pending() {
  local booted intended
  booted=$(readlink -e /run/booted-system/{kernel,initrd,kernel-modules}) || return 2
  intended=$(readlink -e /nix/var/nix/profiles/system/{kernel,initrd,kernel-modules}) || return 2
  [[ $booted != "$intended" ]]
}

reset_nights() {
  rm -f -- "$state/reboot-episode" "$state/postponed-nights" "$state/reboot-notified" "$state/reboot-notice-failed" "$state/reboot-issue"
}

postpone() {
  local night count
  night=$(date +%F)
  [[ -f $state/reboot-episode ]] || cat /proc/sys/kernel/random/uuid >"$state/reboot-episode"
  echo "reboot-check: postponed $night ($1)"
  grep -qsx "$night" "$state/postponed-nights" || echo "$night" >>"$state/postponed-nights"
  count=$(sort -u "$state/postponed-nights" | wc -l)
  if ((count >= 2)) && [[ ! -e $state/reboot-notified ]]; then
    if timeout -k 5 90 "${REBOOT_NOTICE:?}"; then
      touch "$state/reboot-notified"
      rm -f -- "$state/reboot-notice-failed"
    else
      touch "$state/reboot-notice-failed"
      echo "reboot-check: notification failed, checking the episode again next run" >&2
    fi
  fi
}

# A shutdown job can disappear before the system finishes stopping.
release_if_canceled() {
  local jobs manager
  while true; do
    jobs=$(systemctl list-jobs --no-legend --plain) || return 1
    if ! grep -Eq ' (reboot|shutdown|poweroff|halt)\.target ' <<<"$jobs"; then
      break
    fi
    sleep 1
  done
  manager=$(systemctl is-system-running) || true
  [[ $manager == running || $manager == degraded ]] || return 1
  rm -f -- "$interlock"
}

if [[ -e $interlock ]]; then
  if [[ $(<"$interlock") == "$boot" ]]; then
    if [[ ${1:-} == release ]]; then
      jobs=$(systemctl list-jobs --no-legend --plain) || exit 0
      if grep -Eq ' (reboot|shutdown|poweroff|halt)\.target ' <<<"$jobs"; then exit 0; fi
    fi
    release_if_canceled || exit 0
  else
    rm -f -- "$interlock"
  fi
fi
[[ ${1:-} != release ]] || exit 0
if [[ ! -f $state/boot-id || $(<"$state/boot-id") != "$boot" ]]; then
  reset_nights
  rm -f -- "$state/pending-system"
  echo "$boot" >"$state/boot-id"
fi
if pending; then
  readlink -e /nix/var/nix/profiles/system >"$state/pending-system"
else
  rc=$?
  if ((rc != 1)); then
    echo "reboot-check: unchecked: cannot compare boot files, deferring reboot" >&2
    if in_window && [[ ! -e $state/maintenance && -s $state/pending-system ]] &&
      [[ $(readlink -e /nix/var/nix/profiles/system) == "$(<"$state/pending-system")" ]]; then
      postpone "unchecked boot files"
    fi
    exit 0
  fi
  reset_nights
  rm -f -- "$state/pending-system"
  exit 0
fi
in_window || exit 0
[[ ! -e $state/maintenance ]] || exit 0
if ! work=$("${REBOOT_WORK:?}"); then
  postpone "unchecked probe"
  exit 0
fi
if [[ -n $work ]]; then
  postpone "$work"
  exit 0
fi
if ! exec 8</run/nixos-upgrade-start.lock || ! flock -n -x 8; then
  postpone "managed start or unavailable interlock"
  exit 0
fi
release_start_guard() {
  rm -f -- "$interlock"
  exec 8<&-
  trap - EXIT
}
trap release_start_guard EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
echo "$boot" >"$interlock"
if ! work=$("$REBOOT_WORK"); then
  release_start_guard
  postpone "unchecked final probe"
  exit 0
fi
if [[ -n $work ]]; then
  release_start_guard
  postpone "$work"
  exit 0
fi
[[ ! -e $state/maintenance && $(readlink -e /nix/var/nix/profiles/system) == "$(<"$state/pending-system")" ]] || exit 0
in_window && pending || exit 0
trap - EXIT
rc=0
systemctl reboot --no-block || rc=$?
release_if_canceled || echo "reboot-check: retaining start guard through shutdown" >&2
exit "$rc"
