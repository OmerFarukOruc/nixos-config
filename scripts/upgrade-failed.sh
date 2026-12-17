#!/usr/bin/env bash
# usage: nixos-upgrade-failed
# Runs as OnFailure= of nixos-upgrade.service, and from a boot check that holds the host. It names the failure's class
# and its exact failed step or check in failure, then charges that check, whatever the revision of main, in the
# failures record: a check that failed already within six hours, or a temporary failure for the third time, reaches
# the limit, which marks the revision in failed only after any configured INSTALL_REPORT has saved the failure
# locally. A failed boot check, or any failure while the host holds, charges nothing and reports at once.
# Reads MONITOR_SERVICE_RESULT, MONITOR_EXIT_STATUS and MONITOR_INVOCATION_ID from systemd on failure.
set -euo pipefail
# shellcheck source=/dev/null
. "${SECRETS_LIB:?}"

state=/var/lib/nixos-upgrade
cooldown=21600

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
target=''
if [[ -s $state/target ]]; then target=$(<"$state/target"); fi

phase=unknown
if [[ -s $state/phase ]]; then phase=$(<"$state/phase"); fi
printf '%s %s failed-%s %s\n' "$(date +%s)" "$candidate" "$phase" "${MONITOR_INVOCATION_ID:-unknown}" >>"$state/events"

# A store path's hash changes with every rebuild, so a check is named without it.
# A failed derivation keeps its whole path: a changed derivation is another step.
unhashed() {
  sed -E 's|/nix/store/[a-z0-9]{32}-|/nix/store/…-|g' | cut -c1-300
}

# Sets class (build, activation, health, boot-check or unknown) and check, and
# for a secrets snapshot that cannot be used also code and digest.
classify() {
  local step=$phase log='' first drv
  if [[ -s $state/failed-phase ]]; then step=$(<"$state/failed-phase"); fi
  first=$(head -n 1 "$state/failed-units" 2>/dev/null || true)
  if [[ $first == 'boot check failed: '* ]]; then
    class=boot-check
    check="boot check: $(unhashed <<<"${first#boot check failed: }")"
    return
  fi
  if [[ -n ${MONITOR_INVOCATION_ID:-} ]]; then
    log=$(journalctl -u nixos-upgrade "_SYSTEMD_INVOCATION_ID=$MONITOR_INVOCATION_ID" -o cat --no-pager 2>/dev/null || true)
  fi
  case $step in
    snapshot)
      # The journal can name private files, and all of this reaches a public
      # issue, so it comes from the exit code and the digest in the lock alone.
      code=$(sed -n 's/^code=//p' "$state/snapshot-failure" 2>/dev/null || true)
      digest=$(sed -n 's/^digest=//p' "$state/snapshot-failure" 2>/dev/null || true)
      [[ $code =~ ^4[0-9]$ ]] || code=unknown
      [[ $digest =~ ^[0-9a-f]{64}$ ]] || digest=unknown
      class=build
      check="secrets snapshot: $(secrets_failure "$code")"
      return
      ;;
    preflight)
      class=build check=preflight
      # check_secrets_open names private files in the journal, so only its exit
      # code reaches the public issue.
      [[ ${MONITOR_EXIT_STATUS:-} != 89 ]] ||
        check="secrets check: the keys of this host do not open every secret file of the new system, or its age key file cannot be used"
      return
      ;;
    activation | boot)
      class=activation
      if grep -Fq 'Failed to start transient service unit' <<<"$log"; then
        check=temporary
      else
        check="activation: $(sort -u "$state/failed-units" 2>/dev/null | paste -sd ' ' | unhashed)"
        check=${check%: }
      fi
      return
      ;;
    health)
      class=health
      check="health: $(grep -E '^(These session services broke after the switch: |These required checks, or checks the accepted system passed, (fail|have no evidence) now: |Inactive |NVIDIA CDI generator)' <<<"$log" | tail -n 1 | unhashed || true)"
      check=${check%: }
      return
      ;;
    evaluation | build) class=build ;;
    *) class=unknown ;;
  esac
  drv=$(grep -o -m 1 -E "error: (builder for|Cannot build) '/nix/store/[^']*\.drv'" <<<"$log" | grep -o "/nix/store/[^']*" || true)
  if [[ -n $drv ]]; then
    check="build $drv"
  elif grep -Eqi 'unable to download|could(n.t| not) resolve host|temporary failure in name resolution|connection (timed out|reset by peer|refused)|failed to connect to|HTTP error 5[0-9][0-9]|cannot connect to socket' <<<"$log"; then
    check=temporary
  elif first=$(grep -E '^error: ' <<<"$log" | tail -n 1) && [[ -n $first ]]; then
    check="evaluation: $(unhashed <<<"$first")"
  else
    check=unknown
  fi
}

class=unknown check=unknown code='' digest=''
classify
now=$(date +%s)
{
  printf 'class=%s\ncheck=%s\ncandidate=%s\ntime=%s\n' "$class" "$check" "$candidate" "$now"
  [[ -z $code ]] || printf 'code=%s\ndigest=%s\n' "$code" "$digest"
} >"$state/failure"

if ! held && [[ $class != boot-check ]]; then
  # A temporary failure, such as a download that timed out, gets one more try.
  limit=2
  [[ $check != temporary ]] || limit=3
  # Each line holds a time and a digest of the check, which any text can be.
  key=$(printf '%s' "$check" | sha256sum | cut -c1-16)
  charged=$(awk -v now="$now" -v cooldown="$cooldown" '$1 > now - cooldown' "$state/failures" 2>/dev/null || true)
  charged+=$'\n'"$now $key"
  printf '%s\n' "${charged#$'\n'}" >"$state/failures.new"
  mv "$state/failures.new" "$state/failures"
  count=$(awk -v key="$key" '$2 == key' "$state/failures" | wc -l)
  if ((count < limit)); then
    echo "Installing main at ${candidate:0:12} failed ($class: $check). That check failed $count of the $limit times allowed within six hours, so the next hourly run tries again"
    exit 0
  fi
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
    if [[ -n $target ]]; then
      printf '%s %s\n' "$(date +%s)" "$target" >"$state/rejected"
    fi
    message="will retry a changed system or probe again in six hours."
  fi
fi
echo "Installing main at ${candidate:0:12} failed ($class: $check). The installer $message"

if [[ -n ${POPUP_HOST:-} ]]; then
  dbus-send --system / net.nuetzlich.SystemNotifications.Notify \
    "string:Update failed" \
    "string:$POPUP_HOST could not install main at ${candidate:0:12} and $message See: journalctl -u nixos-upgrade" ||
    echo "The Update failed popup could not be sent"
fi
exit "$result"
