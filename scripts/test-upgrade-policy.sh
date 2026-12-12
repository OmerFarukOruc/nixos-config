#!/usr/bin/env bash
# No host actions. Only a temporary Git repository and fake system commands.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:$PATH" DEPLOY_HOME=$work AGENTS_HOME=$work AGENTS_USER=test
export REBOOT_WINDOW_LOWER=03:00 REBOOT_WINDOW_UPPER=07:00 INVOCATION_ID=attempt
export RUNNING_REVISION_LIB=$work/revision
sed -e "s|^state=.*|state=$work|" -e "s|^  shutdown |  $work/shutdown |" lib/upgrade-reboot.sh >"$work/reboot"
sed -e "s|^state=.*|state=$work|" -e "s|/proc/meminfo|$work/memory|" upgrade-condition.sh >"$work/condition"
cd "$work"
echo 'running_revision() { echo "unknown false switch main"; }; install_skip_cause() { return 1; }' >revision
echo 'MemAvailable: 20480000 kB' >memory
# A push hook can export the caller's repository into the fixture.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
git init -q -b main local
git -C local -c user.name=test -c user.email=test@example.invalid commit -qm fixture --allow-empty
export REPOSITORY="$work/local"
main=$(git -C local rev-parse HEAD)
cat >systemctl <<'SH'
#!/usr/bin/env bash
[[ $1 != is-active ]]
SH
printf '#!/usr/bin/env bash\nexit 0\n' >mountpoint
printf '#!/usr/bin/env bash\necho 9999999\n' >./df
printf '#!/usr/bin/env bash\ncat response\n' >curl
chmod +x systemctl mountpoint df curl
response() {
  jq -n --arg sha "$1" --arg result "$2" '{workflow_runs:[{head_sha:$sha,head_branch:"main",conclusion:$result,event:"workflow_run",path:".github/workflows/validate.yml"}]}' >response
}
blocked() {
  if bash condition; then
    echo "accepted a blocked release" >&2; exit 1
  fi
  test ! -s candidate
}
response unrelated success
blocked
test -e validation-wait
response "$main" failure
blocked
response "$main" success
bash condition
grep -qx "$main" candidate
test ! -e validation-wait
mv candidate failed
blocked
touch transaction now
status=0
bash condition || status=$?
test "$status" = 255
touch hold-reported
blocked
test ! -e now
unlink transaction
touch now
bash condition
grep -qx "$INVOCATION_ID" manual
unlink manual
sed -i "s|herdr=/etc/.*|herdr=$work/herdr|" reboot
printf '#!/usr/bin/env bash\necho 1000\n' >id
chmod +x id
cat >./date <<'SH'
#!/usr/bin/env bash
case $1 in
  +%H:%M) echo "${CLOCK:-04:00}" ;;
  +%F) echo "${NIGHT:-2026-12-13}" ;;
  *) exit 1 ;;
esac
SH
cat >busctl <<'SH'
#!/usr/bin/env bash
[[ ! -e unchecked ]] || exit 1
if [[ -e busy ]]; then
  echo '{"data":[[["shutdown","test","busy","block"]]]}'
else
  echo '{"data":[[]]}'
fi
SH
printf '#!/usr/bin/env bash\nexit 0\n' >systemctl
printf '#!/usr/bin/env bash\necho '\''{"result":{"agents":[]}}'\''\n' >herdr
printf '#!/usr/bin/env bash\necho "$*" >>"%s/scheduled"\n' "$work" >shutdown
chmod +x date busctl systemctl herdr shutdown
ln -s "$work/herdr" runuser
ln -s "$work/systemctl" ps
test "$(command -v shutdown)" = "$work/shutdown"
CLOCK=07:00 bash reboot
test ! -e scheduled
touch busy
bash reboot
bash reboot
test "$(wc -l <postponed-nights)" = 1
NIGHT=2026-12-14 bash reboot
test ! -e scheduled
touch unchecked
NIGHT=2026-12-15 bash reboot
test ! -e scheduled
unlink unchecked
NIGHT=2026-12-15 bash reboot
grep -qx -- '-r +1' scheduled
test ! -e postponed-nights

# Capture the OTLP request without reaching a collector.
printf '100 abc evaluation trial\n127 abc healthy trial\n150 def rolled-back retry\n' >events
mkdir outbox
touch outbox/pending.json
printf '#!/usr/bin/env bash\ncat >payload\necho "{}"\n' >curl
printf '#!/usr/bin/env bash\necho 1234000000000\n' >./date
export OTLP_PORT=4318
sed "s|^cd /var/lib/nixos-upgrade|cd $work|" "$OLDPWD/upgrade-metrics.sh" >metrics
bash metrics
jq -e '.resourceMetrics[0].scopeMetrics[0].metrics | map({key:.name,value:.gauge.dataPoints[0].asInt}) | from_entries |
  .["nixos.upgrade.last_install_seconds"]=="27" and .["nixos.upgrade.rollbacks"]=="1" and .["nixos.upgrade.queued_reports"]=="1" and length==7' payload
