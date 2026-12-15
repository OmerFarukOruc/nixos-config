#!/usr/bin/env bash
# Send numeric gauges only to this host's existing collector. No identifiers or logs.
set -euo pipefail
# shellcheck source=/dev/null
. "${DEPLOY_LIB:?}"
cd /var/lib/nixos-upgrade
shopt -s nullglob
queue=(outbox/*.json outbox/*.rejected)
hold=0
if observed_hold >/dev/null; then hold=1; fi
now=$(date +%s)
evaluated=0
[[ ! -r newest ]] || evaluated=$(sed -n 's/^time=//p' newest | head -n 1)
# Until its first evaluation of a validated main succeeds, a host counts from
# the first export that found none, which it records once and never moves.
if ! [[ $evaluated =~ ^[1-9][0-9]*$ ]]; then
  if [[ ! -s enrolled ]]; then
    printf '%s\n' "$now" >enrolled.new && sync enrolled.new && mv -T enrolled.new enrolled && sync .
  fi
  evaluated=$(<enrolled)
  [[ $evaluated =~ ^[1-9][0-9]*$ ]] || evaluated=0
fi
awk '
  $3 == "evaluation" { start[$4]=$1 }
  $3 == "healthy" || $3 == "accepted" { healthy=$1 }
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
' events | jq -Rn --arg time "${now}000000000" --arg queue "${#queue[@]}" --arg hold "$hold" \
  --arg lag "$(upgrade_lag "$now" "$(readlink -f /run/current-system)")" --arg age "$((now - evaluated))" '
  def point: {name:("nixos.upgrade." + .[0]),gauge:{dataPoints:[{timeUnixNano:$time,asInt:.[1]}]}};
  {resourceMetrics:[{scopeMetrics:[{scope:{name:"nixos-upgrade"},
    metrics:([inputs | split(" ") | point] + [(["queued_reports",$queue],["recovery_hold",$hold],
      ["lag_seconds",$lag],["evaluation_age_seconds",$age]) | point])}]}]}' |
  curl -fsS --max-time 5 -H 'Content-Type: application/json' --data-binary @- "http://127.0.0.1:${OTLP_PORT:?}/v1/metrics" |
  jq -e '(.partialSuccess.rejectedDataPoints // 0 | tonumber) == 0' >/dev/null
