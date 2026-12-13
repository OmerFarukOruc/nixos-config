#!/usr/bin/env bash
# No host actions. Only a temporary Git repository and fake system commands.
set -euo pipefail
cd "$(dirname "$0")"
bash test-upgrade-core-work.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:$PATH" DEPLOY_HOME=$work AGENTS_HOME=$work AGENTS_USER=test
export REBOOT_WINDOW_LOWER=03:00 REBOOT_WINDOW_UPPER=07:00 INVOCATION_ID=attempt
export RUNNING_REVISION_LIB=$work/revision
sed -e "s|^state=.*|state=$work|" -e "s|/run/|$work/run/|g" \
  -e "s|/nix/var/nix/profiles/system|$work/intended|g" reboot-decision.sh >"$work/reboot"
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
mkdir -p run/booted-system intended
touch {run/booted-system,intended}/{kernel,initrd,kernel-modules} run/nixos-upgrade-start.lock
export REBOOT_WORK=$work/probe REBOOT_NOTICE=$work/notice CORE_WORK=$work/no-work
printf '#!/usr/bin/env bash\nexit 0\n' >no-work
printf '#!/usr/bin/env bash\necho 1000\n' >id
ln -s no-work ps
ln -s no-work runuser
chmod +x no-work id
cp "$OLDPWD/reboot-work.sh" probe
cat >busctl <<'SH'
#!/usr/bin/env bash
[[ ! -e unchecked ]] || exit 1
if [[ -e busy ]]; then
  echo '{"data":[[["shutdown","test","busy","block"]]]}'
else
  echo '{"data":[[]]}'
fi
SH
printf '#!/usr/bin/env bash\necho delivered >> notices\n' >notice
cat >systemctl <<'SH'
#!/usr/bin/env bash
case "$1" in
  list-jobs|--user) ;;
  is-system-running) echo running ;;
  reboot) echo "$*" >>scheduled ;;
  *) exit 1 ;;
esac
SH
chmod +x systemctl busctl probe notice
test "$(command -v systemctl)" = "$work/systemctl"
cat >./date <<'SH'
#!/usr/bin/env bash
case $1 in
  +%H:%M) echo "${CLOCK:-04:00}" ;;
  +%F) echo "${NIGHT:-2026-12-13}" ;;
  *) exit 1 ;;
esac
SH
chmod +x date
CLOCK=07:00 bash reboot
test ! -e scheduled
test ! -e postponed-nights
mv intended/kernel intended/hidden
CLOCK=07:00 bash reboot
test ! -e postponed-nights
bash reboot
test ! -e scheduled
test ! -e postponed-nights
mv intended/hidden intended/kernel
touch busy
test "$(bash probe)" = "shutdown inhibited"
bash reboot
bash reboot
test "$(wc -l <postponed-nights)" = 1
mv intended/kernel intended/hidden
NIGHT=2026-12-14 bash reboot
test "$(cat postponed-nights)" = 2026-12-13
test ! -e notices
mv intended/hidden intended/kernel
NIGHT=2026-12-14 bash reboot
test ! -e scheduled
touch unchecked
[[ $(bash probe) == "unchecked: shutdown locks"* ]]
NIGHT=2026-12-15 bash reboot
test ! -e scheduled
unlink unchecked
NIGHT=2026-12-15 bash reboot
test ! -e scheduled
test "$(wc -l <postponed-nights)" = 3
test "$(wc -l <notices)" = 1
unlink busy
NIGHT=2026-12-15 bash reboot
grep -qx 'reboot --no-block' scheduled
test ! -e run/nixos-upgrade-reboot
cp /proc/sys/kernel/random/boot_id run/nixos-upgrade-reboot
bash reboot release
test ! -e run/nixos-upgrade-reboot
test "$(wc -l <scheduled)" = 1
rm -r intended
ln -s run/booted-system intended
bash reboot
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
