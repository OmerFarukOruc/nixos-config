#!/usr/bin/env bash
set -euo pipefail

state=/var/lib/nixos-upgrade
repo=$state/repo.git
home=${DEPLOY_HOME:?}
deploy_state=$home/.local/state/nixos-config-deploy
# shellcheck source=/dev/null
. "${DEPLOY_LIB:?}"
# A failure report reads the candidate and the diagnostics of the run that
# failed, so no run starts while one is queued or runs.
case $(systemctl show -P ActiveState nixos-upgrade-failed.service 2>/dev/null) in
  activating | active | deactivating | reloading) reporting=true ;;
  *) [[ -n $(systemctl list-jobs --no-legend nixos-upgrade-failed.service 2>/dev/null) ]] && reporting=true || reporting=false ;;
esac
if $reporting; then
  echo "A failure report still runs, so this run skips; the next run tries again."
  exit 1
fi
rm -f -- "$state/manual" "$state/recovering"
recover=false
if [[ -e $state/recover ]]; then
  recover=true
  rm -f -- "$state/recover"
fi
if held=$(upgrade_hold); then
  if ! $recover; then
    rm -f -- "$state/now"
    echo "This host holds: $held. Run upgrade --recover, or deploy.sh --recover, after reading docs/recovery.md."
    # A boot not yet checked resolves itself; anything else needs a report.
    # A crash may have prevented OnFailure from running. A failed condition
    # (255) requests a report until the local outbox confirms the hold.
    if [[ $held != *"not checked yet"* && ! -e $state/hold-reported ]]; then
      echo recovery-required >"$state/phase"
      exit 255
    fi
    exit 1
  fi
  echo "Recovering although this host holds: $held"
fi
rm -f -- "$state/hold-reported" "$state/candidate" "$state/phase"
now=$recover
if [[ -e $state/now ]]; then
  now=true
  rm -f -- "$state/now"
fi

skip() {
  printf '%s %s %s %s\n' "$(date +%s)" "${main:--}" "${reason:-skipped}" "${INVOCATION_ID:-manual}" >>"$state/events"
  echo "$*"
  exit 1
}

if systemctl is-active --quiet deploy-rollback.timer; then
  skip "A deploy's rollback timer is pending, so this run skips."
fi
if systemctl is-active --quiet deploy-activate.service deploy-boot.service; then
  skip "A deploy's activation or boot entry install still runs, so this run skips."
fi
if [[ -e $deploy_state/deploy.lock ]] && ! flock -n "$deploy_state/deploy.lock" true; then
  skip "deploy.sh holds the deploy lock, so this run skips."
fi
mountpoint -q /boot || skip "/boot is not mounted, so this run skips."
free=$(df --output=avail -k /boot | tail -n 1)
((free >= 1048576)) || skip "/boot has $((free / 1024)) MiB free, below the 1 GiB a new kernel and initrd need, so this run skips."

# A power cut must not leave empty objects behind a fetched ref, or every later
# evaluation of that revision fails.
[[ -d $repo ]] || git -c core.fsync=committed clone --quiet --bare --single-branch --branch main "${REPOSITORY:?}" "$repo"
git -c maintenance.autoDetach=false -c core.fsync=committed -C "$repo" fetch --quiet origin +main:main || skip "Fetching main failed, so this run skips; the next run tries again."
main=$(git -C "$repo" rev-parse main)

# shellcheck source=/dev/null
. "${RUNNING_REVISION_LIB:?}"
read -r revision dirty action branch <<<"$(HOME=$home running_revision)" || true
# A manual upgrade remains a recovery path during a GitHub Actions outage. When
# the tip has no successful run yet, the hour takes the newest commit that has and
# that neither the running system nor one staged for the next boot holds, so a
# push during a validation costs no hour and no host goes back.
awaits=false
if ! $now && [[ ! -f $state/eligible || $(<"$state/eligible") != "$main" ]]; then
  validated=$(curl -fsS --compressed --max-time 20 "https://api.github.com/repos/OmerFarukOruc/nixos-config/actions/workflows/validate.yml/runs?branch=main&status=success&per_page=100" |
    jq -r '.workflow_runs[] | select(.head_branch == "main" and .conclusion == "success" and
      .path == ".github/workflows/validate.yml" and
      (.event == "push" or .event == "workflow_run" or .event == "workflow_dispatch")) | .head_sha') || validated=
  if ! grep -qxF "$main" <<<"$validated"; then
    awaits=true
    newest=""
    held=("$revision")
    [[ ! -e $state/pending ]] || held+=("$(sed -n 's/^revision=//p' "$state/pending")")
    for held_revision in "${held[@]}"; do
      git -C "$repo" merge-base --is-ancestor "$held_revision" main 2>/dev/null || held=()
    done
    if ((${#held[@]})); then
      newest=$(git -C "$repo" rev-list --first-parent main --not "${held[@]}" | grep -xFf <(printf '%s\n' "$validated") | sed -n 1p) || newest=
    fi
    # A revert that awaits validation holds the hosts, so none installs what it undoes.
    # grep reads the whole log: with -q it could end git early and hide a match under pipefail.
    if [[ -z $newest ]] || git -C "$repo" log --format=%s "$newest..main" | grep -iE '^revert\b' >/dev/null; then
      if [[ ! -e $state/validation-wait ]]; then touch "$state/validation-wait"; fi
      reason=skipped-validation
      skip "Waiting for successful validation of ${main:0:12}."
    fi
    echo "main at ${main:0:12} awaits validation, so this run takes ${newest:0:12}, the newest validated commit."
    main=$newest
    # The dashboard flags a wait of three hours. Taking a new commit starts it again; taking the
    # same one again does not, as when it changes nothing on this host and the tip keeps failing.
    [[ -e $state/validation-wait && -f $state/eligible && $(<"$state/eligible") == "$newest" ]] || touch "$state/validation-wait"
  fi
  echo "$main" >"$state/eligible"
fi

$awaits || rm -f "$state/validation-wait"

if ! $now && cause=$(install_skip_cause "$repo" main "$revision" "$dirty" "$action" "$branch"); then
  skip "This host runs $cause, so this run skips. Run upgrade to replace it with main."
fi

# A run that lacked a usable secrets bundle waits for one, not for six hours.
bundle_arrived() {
  local bundle
  [[ -e $state/snapshot-wait ]] || return 1
  for bundle in "${SECRETS_SNAPSHOT_INBOX:-/var/lib/secrets-snapshot/inbox}"/*.tar; do
    [[ ! $bundle -nt $state/snapshot-wait ]] || return 0
  done
  return 1
}

if ! $now && [[ -f $state/failed && $(<"$state/failed") == "$main" ]] && (($(date +%s) - $(stat -c %Y "$state/failed") < 21600)) && ! bundle_arrived; then
  skip "Installing main at ${main:0:12} is marked as failed, so this run skips for up to six hours. Run upgrade to try again."
fi
available=$(awk '$1 == "MemAvailable:" { print $2 }' /proc/meminfo)
if ! $now && ((available < 10485760)); then
  skip "MemAvailable is $((available / 1024)) MiB, below the 10 GiB an evaluation of main needs, so this run skips."
fi
if $now; then echo "${INVOCATION_ID:?}" >"$state/manual"; fi
if $recover; then echo "${INVOCATION_ID:?}" >"$state/recovering"; fi
echo "$main" >"$state/candidate"
echo "Installing main at ${main:0:12}."
