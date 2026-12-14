#!/usr/bin/env bash
# Send numeric gauges only to this host's existing collector. No identifiers or logs.
set -euo pipefail
# shellcheck source=/dev/null
. "${DEPLOY_LIB:?}"
cd /var/lib/nixos-upgrade
shopt -s nullglob
queue=(outbox/*.json outbox/*.rejected)
hold=0
if [[ -e committing || -e transaction ]] && [[ $(systemctl show -P ActiveState nixos-upgrade) != activating ]]; then hold=1; fi
# A boot check hold, or a record the lifecycle cannot read, stops every install.
[[ ! -e hold ]] || hold=1
for record in accepted pending; do
  if [[ -e $record ]] && ! record_valid "$record"; then hold=1; fi
done
awk '
  $3 == "evaluation" { start[$4]=$1 }
  $3 == "healthy" { healthy=$1 }
  $3 == "rolled-back" { restores++ }
  $3 ~ /^skipped/ || $3 == "deferred" { skips++ }
  ($3 == "healthy" || $3 == "awaiting-reboot") && start[$4] { duration=$1-start[$4] }
  END {
    print "last_healthy_timestamp", healthy+0
    print "last_event_timestamp", $1+0
    print "last_install_seconds", duration+0
    print "rollbacks", restores+0
    print "skips", skips+0
  }
' events | jq -Rn --arg time "$(date +%s%N)" --arg queue "${#queue[@]}" --arg hold "$hold" '
  def point: {name:("nixos.upgrade." + .[0]),gauge:{dataPoints:[{timeUnixNano:$time,asInt:.[1]}]}};
  {resourceMetrics:[{scopeMetrics:[{scope:{name:"nixos-upgrade"},
    metrics:([inputs | split(" ") | point] + [(["queued_reports",$queue],["recovery_hold",$hold]) | point])}]}]}' |
  curl -fsS --max-time 5 -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:${OTLP_PORT:?}/v1/metrics" |
  jq -e '(.partialSuccess.rejectedDataPoints // 0 | tonumber) == 0' >/dev/null
