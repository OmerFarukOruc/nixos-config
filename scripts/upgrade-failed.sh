#!/usr/bin/env bash
# usage: nixos-upgrade-failed
# Runs as OnFailure= of nixos-upgrade.service, and from a boot check that holds the host. The first failure of a revision of main records it in retry, so the
# next hourly run tries it again. A second failure, or a failure of a revision already marked failed, marks it in
# failed only after any configured INSTALL_REPORT has saved the failure locally.
# Reads MONITOR_SERVICE_RESULT from systemd on failure.
set -euo pipefail

state=/var/lib/nixos-upgrade

held() {
  [[ -e $state/transaction || -e $state/committing || -e $state/hold ]]
}

if [[ ${MONITOR_SERVICE_RESULT:-} == signal && ! -e $state/transaction ]]; then
  echo "nixos-upgrade was stopped by a signal, so main is not recorded as failed"
  exit 0
fi
if [[ ! -f $state/candidate ]]; then
  echo "nixos-upgrade failed before it chose a revision of main, so nothing is recorded"
  exit 0
fi
candidate=$(<"$state/candidate")

phase=unknown
if [[ -s $state/phase ]]; then phase=$(<"$state/phase"); fi
printf '%s %s failed-%s %s\n' "$(date +%s)" "$candidate" "$phase" "${MONITOR_INVOCATION_ID:-unknown}" >>"$state/events"

marked() {
  [[ -f $state/$1 && $(<"$state/$1") == "$candidate" ]]
}

if ! held && ! marked failed && ! marked retry; then
  echo "$candidate" >"$state/retry"
  echo "Installing main at ${candidate:0:12} failed once, so the next hourly run tries it again before it is marked as failed"
  exit 0
fi
# Leave the revision retryable if the local report could not be saved.
result=0
if [[ -n ${INSTALL_REPORT:-} ]] && ! timeout 120 "$INSTALL_REPORT" failed; then
  result=1
  message="could not queue the failure report. See journalctl -u nixos-upgrade-failed."
else
  echo "$candidate" >"$state/failed"
  if held; then
    touch "$state/hold-reported"
    message="needs operator recovery before it can retry."
  else
    if [[ -s $state/target ]]; then
      printf '%s %s\n' "$(date +%s)" "$(<"$state/target")" >"$state/rejected"
    fi
    message="will retry a changed system or probe again in six hours."
  fi
fi
echo "Installing main at ${candidate:0:12} failed again. The installer $message"

if [[ -n ${POPUP_HOST:-} ]]; then
  dbus-send --system / net.nuetzlich.SystemNotifications.Notify \
    "string:Update failed" \
    "string:$POPUP_HOST could not install main at ${candidate:0:12} and $message See: journalctl -u nixos-upgrade" ||
    echo "The Update failed popup could not be sent"
fi
exit "$result"
