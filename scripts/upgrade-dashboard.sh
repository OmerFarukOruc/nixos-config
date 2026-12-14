#!/usr/bin/env bash
# Run from a workstation with the same SSH aliases as deploy.sh.
set -euo pipefail
# shellcheck source=/dev/null
. "${DEPLOY_LIB:-$(dirname "$0")/lib/deploy-target.sh}"
hosts=(nixos-desktop nixos-rog nixos-latitude devbox)
case ${1:-} in
  --watch-devbox) hosts=(devbox) ;;
  '') ;;
  *)
    echo "usage: $0 [--watch-devbox]" >&2; exit 2
    ;;
esac

collect() {
  local host=$1 login=$1
  [[ $host != devbox ]] || login=root@devbox
  local -a command=(ssh -o BatchMode=yes -o ConnectTimeout=10 "$login" 'sudo -n bash -s')
  if [[ $(hostname) == "$host" ]]; then command=(sudo -n bash -s); fi
  {
    declare -f record_valid
    cat <<'REMOTE'
set -euo pipefail
cd /var/lib/nixos-upgrade
shopt -s nullglob
queue=(outbox/*.json outbox/*.rejected)
now=$(date +%s)
alert=false
status=
flag() { status="${status:+$status,}$1"; alert=true; }
if [[ -e transaction || -e committing ]]; then
  [[ $(systemctl show -P ActiveState nixos-upgrade) == activating ]] || flag hold
fi
# A boot check hold, or a record the lifecycle cannot read, stops every install.
held=false
[[ ! -e hold ]] || held=true
for record in accepted pending; do
  if [[ -e $record ]] && ! record_valid "$record"; then held=true; fi
done
if $held && [[ $status != *hold* ]]; then flag hold; fi
if [[ -e validation-wait ]] && ((now - $(stat -c %Y validation-wait) > 10800)); then flag validation; fi
if [[ -e pending-boot ]] && ((now - $(stat -c %Y pending-boot) > 345600)); then flag reboot; fi
if [[ -e failed ]]; then flag rejected; fi
if ((${#queue[@]} > 0)); then
  for item in "${queue[@]}"; do
    if ((now - $(stat -c %Y "$item" || echo "$now") > 1800)); then flag delivery; break; fi
  done
fi
systemctl is-active --quiet nixos-upgrade.timer || flag timer
systemctl is-active --quiet tailscaled.service || flag network
if [[ -s events ]]; then
  age=$(( (now - $(stat -c %Y events)) / 60 ))
  ((age <= 210)) || flag stale
  awk '
    $3 == "evaluation" { start[$4]=$1 }
    $3 == "healthy" || $3 == "awaiting-reboot" {
      if (start[$4]) { elapsed=$1-start[$4]; count++ }
    }
    $3 == "rolled-back" { restores++ }
    $3 ~ /^skipped/ || $3 == "deferred" { skips++ }
    END { printf "%-12s %-19s %5d %6d %6d %7d", substr($2,1,12),$3,count,restores,skips,elapsed }
  ' events
  printf ' %5sm' "$age"
else
  printf "%-12s %-19s %5s %6s %6s %7s %6s" - - - - - - -
  flag no-events
fi
printf ' %6s %s\n' "${#queue[@]}" "${status:-ok}"
! $alert
REMOTE
  } | timeout 30 "${command[@]}"
}

printf '%-16s %-12s %-19s %5s %6s %6s %7s %6s %6s %s\n' HOST REVISION EVENT OK UNDO SKIP LAST_S AGE QUEUE STATUS
result=0
for host in "${hosts[@]}"; do
  printf '%-16s ' "$host"
  if row=$(collect "$host"); then
    echo "$row"
  else
    echo "${row:-unreachable or unreadable}"
    result=1
  fi
done
exit "$result"
