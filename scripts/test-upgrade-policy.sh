#!/usr/bin/env bash
# shellcheck disable=SC2329,SC2016,SC2034,SC2154 # The cases replace functions and variables of the lifecycle code under test, and write fake commands whose text must not expand here.
# No host actions. Only a temporary Git repository and fake system commands.
set -euo pipefail
cd "$(dirname "$0")"
bash test-upgrade-core-work.sh
bash test-upgrade-core-reconcile.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export PATH="$work:$PATH" DEPLOY_HOME=$work AGENT_HOMES=test:$work
export REBOOT_WINDOW_LOWER=03:00 REBOOT_WINDOW_UPPER=07:00 INVOCATION_ID=attempt
export RUNNING_REVISION_LIB=$work/revision
sed -e "s|^state=.*|state=$work|" -e "s|/run/|$work/run/|g" \
  -e "s|/nix/var/nix/profiles/system|$work/intended|g" reboot-decision.sh >"$work/reboot"
sed -e "s|^state=.*|state=$work|" -e "s|/proc/meminfo|$work/memory|" upgrade-condition.sh >"$work/condition"
sed -e "s|/var/lib/nixos-upgrade|$work|" -e "s|/proc/sys/kernel/random/boot_id|$work/boot-id-now|" \
  -e "s|/sys/firmware/efi/efivars|$work/no-efivars|" \
  -e "s|/etc/nixos-config-deploy/upgrade-lifecycle|$work/no-lifecycle|" lib/deploy-target.sh >"$work/deploy-lib"
export DEPLOY_LIB=$work/deploy-lib SECRETS_LIB=$PWD/lib/secrets-input.sh SECRETS_SNAPSHOT_INBOX=$work/inbox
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
# A tip that awaits validation gives way to the newest validated commit after the
# running one, and never to the running commit or an older one.
commit() {
  git -C local -c user.name=test -c user.email=test@example.invalid commit -qm "$1" --allow-empty
  git -C local rev-parse HEAD
}
cp revision revision-kept
validated=$(commit validated)
tip=$(commit tip)
echo "running_revision() { echo '$main false switch main'; }; install_skip_cause() { return 1; }" >revision
unlink candidate
blocked
response "$validated" success
bash condition
grep -qx "$validated" candidate
grep -qx "$validated" eligible
test -e validation-wait
# Taking a new commit starts the wait again, which the dashboard flags after
# three hours. Taking the same commit again does not.
touch -d "-4 hours" validation-wait
bash condition
test -z "$(find validation-wait -mmin -60)"
rm eligible
bash condition
test -n "$(find validation-wait -mmin -60)"
echo "$main" >eligible
touch -d "-4 hours" validation-wait
bash condition
test -n "$(find validation-wait -mmin -60)"
rm validation-wait
bash condition
test -e validation-wait
unlink candidate
# A newer system staged for the next boot is not replaced by an older commit, and
# a staged revision that main lacks waits for the tip.
for staged in "$tip" 0123456789012345678901234567890123456789 ""; do
  printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-staged\nrevision=%s\nboot_id=now\naccepted=\n' "$staged" >pending
  echo now >boot-id-now
  out=$(bash condition) && exit 1
  [[ $out == "Waiting for successful validation of "* ]]
  test ! -e candidate
done
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-staged\nrevision=%s\nboot_id=now\naccepted=\n' "$main" >pending
bash condition
grep -qx "$validated" candidate
unlink candidate
unlink pending
revert=$(commit 'Revert "validated"')
blocked
git -C local reset -q --hard "$tip"
echo "running_revision() { echo '$validated false switch main'; }; install_skip_cause() { return 1; }" >revision
blocked
response "$tip" success
bash condition
grep -qx "$tip" candidate
test ! -e validation-wait
main=$tip
mv revision-kept revision
# A failure report reads the files of the run that failed, so it holds the next
# run back, a recovery included, until it ends.
unlink candidate
mv systemctl systemctl.real
printf '#!/usr/bin/env bash\n[[ $1 != show ]] || echo activating\n[[ $1 != is-active ]]\n' >systemctl
chmod +x systemctl
touch recover
blocked
test -e recover
unlink recover
mv systemctl.real systemctl
bash condition
mv candidate failed
blocked
# A bundle that arrived after the run that lacked one ends the wait; an older
# one, or any bundle after another failure, does not.
mkdir inbox
touch -d '-2 minutes' inbox/h-old.tar
touch -d '-1 minute' snapshot-wait
blocked
touch inbox/h-new.tar
bash condition
unlink candidate
unlink snapshot-wait
blocked
rm -r inbox
touch transaction now
status=0
bash condition || status=$?
test "$status" = 255
touch hold-reported
blocked
test ! -e now
touch recover
bash condition
grep -qx "$INVOCATION_ID" recovering
test ! -e recover
unlink candidate
blocked
unlink transaction
printf 'version=1\nreason=boot-check-failed\n' >hold
rm -f hold-reported
status=0
bash condition || status=$?
test "$status" = 255
touch hold-reported
blocked
unlink hold
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-staged\nboot_id=staged\naccepted=\n' >pending
echo later >boot-id-now
rm -f hold-reported
status=0
bash condition || status=$?
test "$status" = 1
echo staged >boot-id-now
touch now
bash condition
unlink candidate
printf 'version=2\n' >pending
blocked
unlink pending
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
cat >runuser <<'SH'
#!/usr/bin/env bash
while [[ $1 != -- ]]; do shift; done
shift
exec "$@"
SH
chmod +x no-work id runuser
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
  list-units) [[ ! -e fixing ]] || echo 'update-fixer-agent@1-0.service loaded active running' ;;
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
test "$(bash probe live)" = "shutdown inhibited"
unlink busy
# A working agent and its shell command defer a reboot but no live switch.
mkdir agent-fakes
printf '#!/usr/bin/env bash\necho "Core agent is working"\n' >agent-fakes/core-busy
printf '#!/usr/bin/env bash\necho "1000 4242 claude"\n' >agent-fakes/ps
printf '#!/usr/bin/env bash\necho 2\n' >agent-fakes/pgrep
chmod +x agent-fakes/*
agent_probe() {
  PATH=$work/agent-fakes:$PATH CORE_WORK=$work/agent-fakes/core-busy bash probe "$@"
}
test "$(agent_probe)" = "$(printf 'Core agent is working\nclaude pid 4242 runs 2 shell commands')"
out=$(agent_probe live)
test -z "$out"
touch fixing
test "$(bash probe)" = "the agent of update-fixer is running"
out=$(bash probe live)
test -z "$out"
unlink fixing
# Each listed user is probed under their own name, home and uid, and a probe
# that fails for one of them counts.
mkdir two-fakes
printf '#!/usr/bin/env bash\ncase ${*: -1} in first) echo 1001 ;; second) echo 1002 ;; *) exit 1 ;; esac\n' >two-fakes/id
printf '#!/usr/bin/env bash\nprintf "1002 4242 claude\\n1003 4243 claude\\n"\n' >two-fakes/ps
printf '#!/usr/bin/env bash\necho 2\n' >two-fakes/pgrep
cat >two-fakes/runuser <<'SH'
#!/usr/bin/env bash
[[ $* == "-u first -- env -i HOME=/first XDG_RUNTIME_DIR=/run/user/1001 "* ||
  $* == "-u second -- env -i HOME=/second XDG_RUNTIME_DIR=/run/user/1002 "* ]] || exit 1
shift 3
exec "$@"
SH
# env -i clears PATH, so these two name bash by its path.
printf '#!%s\necho "Core of $HOME is working"\n' "$(command -v bash)" >two-fakes/core-busy
printf '#!%s\n[[ $HOME != /second ]]\n' "$(command -v bash)" >two-fakes/core-broken
chmod +x two-fakes/*
two_probe() {
  AGENT_HOMES="first:/first second:/second" PATH=$work/two-fakes:$PATH CORE_WORK=$work/two-fakes/$1 bash probe
}
test "$(two_probe core-busy)" = "$(printf '%s\n' 'Core of /first is working' 'Core of /second is working' 'claude pid 4242 runs 2 shell commands')"
test "$(two_probe core-broken)" = "$(printf '%s\n' 'unchecked: Core activity probe failed' 'claude pid 4242 runs 2 shell commands')"
# The checks live keeps still report, and fail closed.
touch unchecked
[[ $(agent_probe live) == "unchecked: shutdown locks"* ]]
unlink unchecked
touch busy
test "$(agent_probe live)" = "shutdown inhibited"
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
printf 'version=1\nfallback=failed\ntarget=%s\n' "$work/intended" >hold
[[ $(NIGHT=2026-12-15 bash reboot) == *"the host holds"* ]]
test ! -e scheduled
this_boot=$(</proc/sys/kernel/random/boot_id)
printf 'version=1\nfallback=installed\ntarget=%s\nboot_id=other\n' "$work/intended" >hold
[[ $(NIGHT=2026-12-15 bash reboot) == *"the host holds"* ]]
test ! -e scheduled
printf 'version=1\nfallback=installed\ntarget=%s\nboot_id=%s\n' "$work/intended" "$this_boot" >hold
# The lifecycle tells the decision what the loader starts now.
printf '#!/usr/bin/env bash\n[[ $1 == loader-default ]] && cat %q\n' "$work/loader-now" >loader-lifecycle
chmod +x loader-lifecycle
# The loader no longer starts the fallback: no reboot.
echo "$work/other" >loader-now
[[ $(NIGHT=2026-12-15 LIFECYCLE=$work/loader-lifecycle bash reboot) == *"the host holds"* ]]
test ! -e scheduled
# The loader moves off the fallback after the decision first read it: no
# reboot, and the fallback reboot stays unused.
printf '#!/usr/bin/env bash\nif [[ -e %q ]]; then echo elsewhere; else touch %q; echo %q; fi\n' \
  "$work/loader-read" "$work/loader-read" "$work/intended" >loader-moves
chmod +x loader-moves
[[ $(NIGHT=2026-12-15 LIFECYCLE=$work/loader-moves bash reboot) == *"no longer starts the fallback"* ]]
test ! -e scheduled
if grep -qx 'reboot=used' hold; then exit 1; fi
echo "$work/intended" >loader-now
NIGHT=2026-12-15 LIFECYCLE=$work/loader-lifecycle bash reboot
grep -qx 'reboot=used' hold
grep -qx 'reboot --no-block' scheduled
# The fallback reboot is used up: the same boot does not reboot again.
rm -f run/nixos-upgrade-reboot
[[ $(NIGHT=2026-12-15 LIFECYCLE=$work/loader-lifecycle bash reboot) == *"the host holds"* ]]
test "$(wc -l <scheduled)" = 1
unlink hold
rm scheduled
# A fallback that shares its boot files with the failed system still reboots.
mkdir userspace
for part in kernel initrd kernel-modules; do ln -s "../run/booted-system/$part" "userspace/$part"; done
mv intended kernelchange
ln -s userspace intended
printf 'version=1\nfallback=installed\ntarget=%s\nboot_id=%s\n' "$work/userspace" "$this_boot" >hold
echo "$work/userspace" >loader-now
NIGHT=2026-12-15 LIFECYCLE=$work/loader-lifecycle bash reboot
grep -qx 'reboot --no-block' scheduled
unlink hold
unlink intended
mv kernelchange intended
test ! -e run/nixos-upgrade-reboot
cp /proc/sys/kernel/random/boot_id run/nixos-upgrade-reboot
bash reboot release
test ! -e run/nixos-upgrade-reboot
test "$(wc -l <scheduled)" = 1
rm -r intended
ln -s run/booted-system intended
bash reboot
test ! -e postponed-nights

# Capture the OTLP request without reaching a collector. A staged system that
# passed its boot check counts as a healthy install. A boot check's fallback
# is no restore it verified, so it counts as no rollback; it holds the host.
printf '100 abc evaluation trial\n127 abc healthy trial\n150 def rolled-back retry\n160 ghi accepted check\n170 jkl fallback check\n' >events
mkdir outbox
touch outbox/pending.json
printf '#!/usr/bin/env bash\ncat >payload\necho "{}"\n' >curl
echo 2000 >clock
printf '#!/usr/bin/env bash\ncat %q\n' "$work/clock" >./date
# The hourly install last evaluated a validated main at 1500, and this host has
# lacked that output since 200.
newest_output=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-newest
printf 'version=1\ntime=1500\nrevision=r\ntarget=%s\nbehind_since=200\n' "$newest_output" >newest
export OTLP_PORT=4318
sed -e "s|^cd /var/lib/nixos-upgrade|cd $work|" -e "s|/run/current-system|$work/current-system|" "$OLDPWD/upgrade-metrics.sh" >metrics
ln -s /nix/store/0123456789abcdfghijklmnpqrsvwxyz-older current-system
rm -f payload
bash metrics
jq -e '.resourceMetrics[0].scopeMetrics[0].metrics | map({key:.name,value:.gauge.dataPoints[0].asInt}) | from_entries |
  .["nixos.upgrade.last_healthy_timestamp"]=="160" and .["nixos.upgrade.last_install_seconds"]=="27" and
  .["nixos.upgrade.rollbacks"]=="1" and .["nixos.upgrade.queued_reports"]=="1" and .["nixos.upgrade.recovery_hold"]=="0" and
  .["nixos.upgrade.lag_seconds"]=="1800" and .["nixos.upgrade.evaluation_age_seconds"]=="500" and length==9' payload
gauge() {
  rm -f payload
  bash metrics || return 1
  jq -r --arg name "nixos.upgrade.$1" '.resourceMetrics[0].scopeMetrics[0].metrics[] | select(.name==$name) | .gauge.dataPoints[0].asInt' payload
}
recovery_hold() { gauge recovery_hold; }
# The lag ends only while that output is both accepted and running.
printf 'version=1\nsystem=%s\ncapabilities=ssh\n' "$newest_output" >accepted
test "$(gauge lag_seconds)" = 1800
ln -sfn "$newest_output" current-system
test "$(gauge lag_seconds)" = 0
unlink accepted
# Before its first record, a host counts from its enrollment, the first export
# that found no record. An attempt that fails its evaluation does not move it,
# and neither do skips.
mv newest newest-kept
cp events events-kept
printf '2050 abc evaluation trial-2\n2060 abc failed-evaluation trial-2\n' >>events
test "$(gauge evaluation_age_seconds)" = 0
echo 2600 >clock
test "$(gauge evaluation_age_seconds)" = 600
test "$(gauge lag_seconds)" = 0
printf '2700 abc skipped-validation x\n' >events
test "$(gauge evaluation_age_seconds)" = 600
echo 2000 >clock
mv events-kept events
mv newest-kept newest
test "$(gauge evaluation_age_seconds)" = 500
printf 'version=1\nfallback=failed\n' >hold
test "$(recovery_hold)" = 1
unlink hold
printf 'version=2\n' >accepted
test "$(recovery_hold)" = 1
printf 'version=1\nsystem=/nix/store/x\n' >accepted
test "$(recovery_hold)" = 1
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-x\ncapabilities=ssh\n' >accepted
: >pending
test "$(recovery_hold)" = 1
unlink pending
test "$(recovery_hold)" = 0
# A boot staged in an earlier boot and not checked yet, and a boot not marked
# good yet, hold the installers and so the gauge; a system staged in this boot
# does not.
echo now >boot-id-now
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-staged\nboot_id=earlier\naccepted=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-x\n' >pending
test "$(recovery_hold)" = 1
sed -i 's/^boot_id=.*/boot_id=now/' pending
test "$(recovery_hold)" = 0
unlink pending
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-x\nboot_id=now\n' >unmarked
test "$(recovery_hold)" = 1
unlink unmarked
# A running install's own transaction and committing marker hold nothing;
# another owner's do.
mv systemctl systemctl-kept
printf '#!/usr/bin/env bash\ncase $* in *ActiveState*) echo activating ;; *InvocationID*) echo run-1 ;; esac\n' >systemctl
chmod +x systemctl
echo "run-1 a b c - now" >transaction
touch committing
test "$(recovery_hold)" = 0
echo "run-0 a b c - now" >transaction
test "$(recovery_hold)" = 1
rm transaction committing
mv systemctl-kept systemctl
unlink accepted

# The dashboard shows the same lag, holds and rollbacks.
sed "s|/var/lib/nixos-upgrade|$work|" "$OLDPWD/upgrade-dashboard.sh" >dashboard
mkdir dashboard-bin
printf '#!/usr/bin/env bash\necho devbox\n' >dashboard-bin/hostname
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >dashboard-bin/sudo
chmod +x dashboard-bin/hostname dashboard-bin/sudo
dashboard_column() {
  awk -v name="$1" 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == name) column = i } NR == 2 && column { print $column }' <<<"$(PATH=$work/dashboard-bin:$PATH bash dashboard --watch-devbox || true)"
}
test "$(dashboard_column LAG)" = 30m
test "$(dashboard_column UNDO)" = 1
[[ $(dashboard_column STATUS) != *hold* ]]
printf 'version=1\nsystem=/nix/store/0123456789abcdfghijklmnpqrsvwxyz-staged\nboot_id=earlier\naccepted=\n' >pending
[[ $(dashboard_column STATUS) == *hold* ]]
unlink pending

# The lifecycle's own functions, with its paths under the fixture and fake
# commands, one case per rule. Each case runs alone, so one failure does not
# hide the others.
real_mv=$(command -v mv)
real_grep=$(command -v grep)
real_readlink=$(command -v readlink)
mkdir -p upgrade roots profiles fakes run2 boot/loader/entries efivars pci etc
sed -e "s|/var/lib/nixos-upgrade|$work/upgrade|" -e "s|/nix/var/nix/profiles/system|$work/profiles/system|g" \
  -e "s|/proc/sys/kernel/random/boot_id|$work/boot-id-now|" -e "s|store='\^/nix/store/[^']*'|store='^/'|" \
  -e "s|/sys/firmware/efi/efivars|$work/efivars|" -e "s|/run/booted-system|$work/run2/booted-system|g" \
  -e "s|/run/current-system|$work/run2/current-system|g" \
  -e "s|/boot/|$work/boot/|g" -e "s|/etc/nixos-config-deploy/upgrade-lifecycle|$work/no-lifecycle|" \
  "$OLDPWD/lib/deploy-target.sh" >lifecycle-target
grep -q "store='^/'" lifecycle-target
sed -e "s|^state=.*|state=$work/upgrade|" -e "s|^profile=.*|profile=$work/profiles/system|" \
  -e "s|^roots=.*|roots=$work/roots|" -e "s|/proc/sys/kernel/random/boot_id|$work/boot-id-now|" \
  -e "s|^secrets_state=.*|secrets_state=$work/secrets|" \
  -e "s|/proc/uptime|$work/uptime|" -e "s|/run/booted-system|$work/run2/booted-system|g" \
  -e "s|/run/current-system|$work/run2/current-system|g" -e "s|/boot/|$work/boot/|g" \
  -e "s|/sys/firmware/efi/efivars|$work/efivars|" -e "s|/sys/bus/pci/devices|$work/pci|" \
  -e "s|/etc/systemd/system/nvidia|$work/etc/nvidia|g" -e "s|/run/nixos-upgrade-|$work/run/nixos-upgrade-|g" \
  -e "s|^\. \"\\$.DEPLOY_LIB:?.\"|. $work/lifecycle-target|" -e '/^case \$1 in/,$d' \
  -e 's|^  \[\[ $target == /nix/store/\* \]\]$|  [[ $target == /* ]]|' \
  "$OLDPWD/upgrade-lifecycle.sh" >lifecycle
grep -q "lifecycle-target" lifecycle
deploy_script=$OLDPWD/../deploy.sh
for name in a b; do
  mkdir -p "sys/$name"
  touch "sys/$name"/{kernel,initrd,kernel-modules}
done
store_a=/nix/store/aaaaaaaa-system-a
store_b=/nix/store/bbbbbbbb-system-b
failures=()
export WORK=$work

efivar() {
  {
    printf '\x06\x00\x00\x00'
    printf '%s' "$2" | sed 's/./&\x00/g'
    printf '\x00\x00'
  } >"efivars/$1-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
}

# The lifecycle asks git only for the secrets lock of a revision. LOCK holds one
# for a case that has it.
git() {
  case $3 in
    ls-tree) [[ -z ${LOCK:-} ]] || echo secrets-snapshot/lock.json ;;
    show) printf '%s\n' "$LOCK" ;;
  esac
}

# A fresh state directory: A accepted, B staged in an earlier boot and booted
# from an entry that counts tries.
fresh() {
  if [[ -d boot ]]; then chmod 700 boot; fi
  rm -rf upgrade roots profiles run2 boot efivars pci etc log
  mkdir -p upgrade roots profiles run2 boot/loader/entries efivars pci etc
  echo now >boot-id-now
  echo 100.0 0 >uptime
  efivar LoaderBootCountPath '\loader\entries\nixos-bbb+1-1.conf'
  ln -s "$work/sys/b" run2/booted-system
  ln -s "$work/sys/b" run2/current-system
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service ssh\n' "$work/sys/a" >upgrade/accepted
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=%s\nsource=hourly\nrevision=r\n' "$work/sys/b" "$work/sys/a" >upgrade/pending
  cat >fakes/bless <<'SH'
#!/usr/bin/env bash
case $1 in
  status) echo indeterminate ;;
  good)
    echo "good while accepted=$(sed -n 's/^system=//p' "$WORK/upgrade/accepted")" >>"$WORK/log"
    [[ ! -e $WORK/bless-fails ]]
    ;;
esac
SH
  chmod +x fakes/bless
  cat >fakes/bless-file <<'SH'
#!/usr/bin/env bash
[[ $1 == status ]] || exit 1
if [[ -e $WORK/boot/loader/entries/nixos-bbb+1-1.conf ]]; then echo indeterminate; else echo good; fi
SH
  chmod +x fakes/bless-file
  rm -f bless-fails
}

# Runs a case in a subshell with the lifecycle loaded; a failing command ends it.
run_case() {
  local name=$1 status=0
  shift
  set +e
  (
    set -e
    export BLESS_BOOT=$work/fakes/bless RECOVERY_UNITS=tailscaled.service INVOCATION_ID=attempt
    # shellcheck source=/dev/null
    . ./lifecycle
    set -e
    capabilities() { echo tailscaled.service; }
    make_default() {
      echo "make_default $1" >>"$WORK/log"; return 1
    }
    report_failure() { :; }
    "$@"
  )
  status=$?
  set -e
  if ((status != 0)); then
    echo "FAILED: $name" >&2
    failures+=("$name")
  fi
}

# C1: a failed rename or sync of a record fails the boot entry install.
commit_failing() {
  install_entries() { ln -sfnT "$1" "$WORK/profiles/system"; }
  loader_default() { readlink -f "$WORK/profiles/system"; }
  cat >fakes/mv <<SH
#!/usr/bin/env bash
for last; do :; done
[[ \$last != */upgrade/accepted ]] || exit 1
exec $real_mv "\$@"
SH
  chmod +x fakes/mv
  rm upgrade/accepted upgrade/pending
  local status=0
  PATH=$WORK/fakes:$PATH commit_boot "$WORK/sys/b" hourly r || status=$?
  rm fakes/mv
  test "$status" != 0
  test ! -e upgrade/accepted
}
fresh
run_case "a failed rename of the accepted record fails the commit" commit_failing
commit_unsynced() {
  install_entries() { ln -sfnT "$1" "$WORK/profiles/system"; }
  loader_default() { readlink -f "$WORK/profiles/system"; }
  printf '#!/usr/bin/env bash\nexit 1\n' >fakes/sync
  chmod +x fakes/sync
  rm upgrade/accepted upgrade/pending
  local status=0
  PATH=$WORK/fakes:$PATH commit_boot "$WORK/sys/b" hourly r || status=$?
  rm fakes/sync
  test "$status" != 0
}
fresh
run_case "a failed sync of a record fails the commit" commit_unsynced

# C2: a leftover committing marker holds without a check, a loader write or a
# mark of the boot; a leftover transaction alone still lets the boot be checked.
committing_left() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  touch upgrade/committing
  local status=0
  accept || status=$?
  test "$status" = 1
  test ! -e log
  grep -q "system=$WORK/sys/a" upgrade/accepted
}
fresh
run_case "a leftover committing marker neither checks nor marks the boot" committing_left
transaction_left() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  echo "other $WORK/sys/a $WORK/sys/b $WORK/sys/a" >upgrade/transaction
  accept
  grep -qx checked log
  grep -q "system=$WORK/sys/b" upgrade/accepted
}
fresh
run_case "a leftover transaction alone still checks the boot" transaction_left

# C3: the boot is marked good before it is accepted, and a failed mark keeps
# the staged record for the next check.
bless_first() {
  check_capabilities() { :; }
  accept
  grep -qx "good while accepted=$WORK/sys/a" log
  grep -q "system=$WORK/sys/b" upgrade/accepted
  test ! -e upgrade/pending
}
fresh
run_case "the boot is marked good before it is accepted" bless_first
bless_fails() {
  check_capabilities() { :; }
  touch "$WORK/bless-fails"
  local status=0
  accept || status=$?
  test "$status" = 2
  grep -q "system=$WORK/sys/a" upgrade/accepted
  test -e upgrade/pending
}
fresh
run_case "a failed mark of the boot keeps it staged" bless_fails

# C4: only the deploy that owns the transaction, with its rollback timer
# recorded as stopped, writes boot entries.
commit_unowned() {
  commit_boot() { echo committed >>"$WORK/log"; }
  local status=0
  deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  test "$status" = 85
  echo "deploy:release-2 a b c - now" >upgrade/transaction
  status=0
  deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  test "$status" = 85
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  status=0
  deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  test "$status" = 85
  test ! -e log
  echo release-1 >upgrade/disarmed
  deploy_step commit release-1 /nix/store/x r "" switch
  grep -qx committed log
}
fresh
run_case "a deploy commits only with its own transaction and a stopped timer" commit_unowned

# C5 is in the reboot-decision cases above.

# C6: an entry whose tries ran out is not the default, and the EFI default
# entry takes precedence over loader.conf.
loader_choice() {
  printf 'timeout 0\npreferred nixos-aaa.conf\ndefault nixos-*\n' >boot/loader/loader.conf
  printf 'title A\noptions init=%s/init\n' "$store_a" >boot/loader/entries/nixos-aaa+0-2.conf
  printf 'title B\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bbb.conf
  test -z "$(loader_default)"
  mv boot/loader/entries/nixos-aaa+0-2.conf boot/loader/entries/nixos-aaa+1-1.conf
  test "$(loader_default)" = "$store_a"
  {
    printf '\x06\x00\x00\x00'
    printf 'nixos-bbb.conf' | sed 's/./&\x00/g'
    printf '\x00\x00'
  } \
    >efivars/LoaderEntryDefault-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
  test "$(loader_default)" = "$store_a"
}
fresh
run_case "the loader default skips a spent preferred entry" loader_choice

# C7: a Limine install that exits 0 but reports a failed BIOS stage or sync
# is uncertain, and nothing writes to the boot files again.
uncertain_install() {
  mkdir -p sys/n/bin sys/n/sw/bin sys/p/bin
  printf '#!/usr/bin/env bash\necho "error: Could not determine the size of the device."\necho "Install failed, undoing work..."\n' \
    >sys/n/bin/switch-to-configuration
  printf '#!/usr/bin/env bash\necho restored >>"%s/log"\n' "$WORK" >sys/p/bin/switch-to-configuration
  cat >sys/n/sw/bin/nix-env <<'SH'
#!/usr/bin/env bash
profile=$2
target=$4
n=$(( $(ls -d "$profile"-*-link 2>/dev/null | wc -l) + 1 ))
ln -sfnT "$target" "$profile-$n-link"
ln -sfnT "${profile##*/}-$n-link" "$profile"
SH
  chmod +x sys/n/bin/switch-to-configuration sys/p/bin/switch-to-configuration sys/n/sw/bin/nix-env
  ln -sf "$real_grep" sys/n/sw/bin/grep
  ln -sf "$(command -v bash)" sys/n/sw/bin/bash
  ln -sf "$(command -v ls)" sys/n/sw/bin/ls
  ln -sf "$(command -v wc)" sys/n/sw/bin/wc
  ln -sf "$(command -v ln)" sys/n/sw/bin/ln
  ln -sf "$real_readlink" sys/n/sw/bin/readlink
  ln -sfnT "$WORK/sys/p" profiles/system-1-link
  ln -sfnT system-1-link profiles/system
  local status=0
  install_entries "$WORK/sys/n" || status=$?
  test "$status" = 82
  test ! -e log
}
fresh
run_case "a boot loader install that reports an error is uncertain" uncertain_install

# C9: a boot deploy only stages, even of the system that already runs.
boot_only_stages() {
  newest_generation() { :; }
  install_entries() { ln -sfnT "$1" "$WORK/profiles/system"; }
  loader_default() { readlink -f "$WORK/profiles/system"; }
  rm upgrade/pending
  touch upgrade/disarmed
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  deploy_step commit release-1 "$WORK/sys/b" r "" boot
  grep -q "system=$WORK/sys/b" upgrade/pending
  grep -q "system=$WORK/sys/a" upgrade/accepted
}
fresh
run_case "a boot deploy of the running system only stages it" boot_only_stages

# C10: a failed boot check also leaves the marker that the installer from
# before the hold record reads, and the hold names itself first.
legacy_marker() {
  check_capabilities() {
    echo ssh; return 1
  }
  local status=0
  accept || status=$?
  test "$status" = 1
  read -r owner _ <upgrade/transaction
  test "$owner" = hold
  grep -q '^reason=boot-check-failed' upgrade/hold
  [[ $(upgrade_hold) == "a failed boot check holds the host"* ]]
}
fresh
run_case "a failed boot check leaves the marker older installers read" legacy_marker

# C11: what counts as missing evidence, as not applying, and as failing.
evidence() {
  eval "$(declare -f check_capabilities | sed '1s/check_capabilities/check_now/')"
  check_capabilities() { check_now "$1" 0; }
  printf '#!/usr/bin/env bash\necho "{\\"BackendState\\":\\"Starting\\"}"\n' >fakes/tailscale
  printf '#!/usr/bin/env bash\n[[ $1 != -4 || ! -e %s/route ]] || echo "default via 192.0.2.1 dev eth0"\n' "$WORK" >fakes/ip
  chmod +x fakes/tailscale fakes/ip
  export PATH=$WORK/fakes:$PATH
  local status
  touch route
  status=0
  check_capabilities network >/dev/null || status=$?
  test "$status" = 2
  echo 2000.0 0 >uptime
  status=0
  check_capabilities network >/dev/null || status=$?
  test "$status" = 1
  rm route
  status=0
  check_capabilities network >/dev/null || status=$?
  test "$status" = 1
  # Only the boot check of a laptop that often boots away from any network
  # waits for a route; its install or deploy check skips the network.
  OFFLINE_BOOTS=true check_capabilities network >/dev/null
  status=0
  boot_probe=true OFFLINE_BOOTS=true check_capabilities network >/dev/null || status=$?
  test "$status" = 2
  status=0
  check_capabilities "gpu cdi" >/dev/null || status=$?
  test "$status" = 0
  mkdir -p pci/0000:01:00.0
  echo 0x10de >pci/0000:01:00.0/vendor
  status=0
  capability cdi || status=$?
  test "$status" = 1
  printf 'version=1\nsystem=%s\ncapabilities=network\n' "$WORK/sys/a" >upgrade/accepted
  status=0
  OFFLINE_BOOTS=true deploy_step check release-1 || status=$?
  test "$status" = 1
  rm fakes/tailscale fakes/ip
}
fresh
run_case "missing evidence, hardware modes and slow services are told apart" evidence

# C12: an override keeps the host held at every step and puts the hold back
# when it does not commit.
override_restores() {
  printf 'version=1\nreason=boot-check-failed\ncandidate=b\ntarget=a\nfallback=installed\ncheck=passed\nboot_id=x\n' >upgrade/hold
  echo "hold - - - -" >upgrade/transaction
  begin_transaction attempt "$WORK/sys/a" "$WORK/sys/b" "$WORK/sys/a" true
  test ! -e upgrade/hold
  read -r owner _ _ _ archive _ <upgrade/transaction
  test "$owner" = attempt
  test -e "$archive/hold"
  end_transaction
  grep -q '^reason=boot-check-failed' upgrade/hold
  read -r owner _ <upgrade/transaction
  test "$owner" = hold
}
fresh
run_case "an override that does not commit puts the hold back" override_restores

# C15: an accepted record without its checks is no record to act on.
incomplete_record() {
  printf 'version=1\nsystem=%s\n' "$WORK/sys/a" >upgrade/accepted
  rm upgrade/pending
  [[ $(upgrade_hold) == *"accepted is unreadable or incomplete"* ]]
  local status=0
  accept || status=$?
  test "$status" = 1
}
fresh
run_case "an accepted record without its checks holds" incomplete_record

# Review round 2: a boot check during a live transaction writes nothing; a
# deploy commits nothing under a hold; an override also moves a stale staged
# record aside; a hold that remains keeps the marker older installers read.
live_transaction_waits() {
  ln -sfnT "$WORK/sys/a" run2/booted-system
  echo "deploy:release-1 $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  local status=0
  accept || status=$?
  test "$status" = 2
  test ! -e upgrade/hold
  test -e upgrade/pending
  test ! -e log
}
fresh
run_case "a boot check during a live install or deploy writes nothing" live_transaction_waits
commit_refuses_hold() {
  commit_boot() { echo committed >>"$WORK/log"; }
  printf 'version=1\nreason=fallback-boot\ncandidate=b\ntarget=a\nfallback=loader\ncheck=none\nboot_id=now\n' >upgrade/hold
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  local status=0
  deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  test "$status" = 85
  test ! -e upgrade/committing
  test ! -e log
  read -r owner _ <upgrade/transaction
  test "$owner" = deploy:release-1
}
fresh
run_case "a deploy writes no boot entries while the host holds" commit_refuses_hold
override_moves_pending() {
  ln -sfnT "$WORK/sys/b" profiles/system
  loader_default() { echo "$WORK/sys/b"; }
  printf 'version=1\nreason=deploy-boot-unknown\ncandidate=b\ntarget=a\nfallback=none\ncheck=none\nboot_id=earlier\n' >upgrade/hold
  echo "hold - - - -" >upgrade/transaction
  begin_transaction attempt "$WORK/sys/a" "$WORK/sys/b" "$WORK/sys/a" true
  test ! -e upgrade/pending
  test ! -e upgrade/hold
  end_transaction
  grep -q 'boot_id=earlier' upgrade/pending
  grep -q '^reason=deploy-boot-unknown' upgrade/hold
}
fresh
run_case "an override moves a stale staged record aside and puts it back" override_moves_pending
hold_keeps_marker() {
  printf 'version=1\nreason=fallback-boot\ncandidate=b\ntarget=a\nfallback=loader\ncheck=none\nboot_id=now\n' >upgrade/hold
  echo "attempt $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  end_transaction
  read -r owner _ <upgrade/transaction
  test "$owner" = hold
}
fresh
run_case "a hold that remains keeps the marker for older installers" hold_keeps_marker

# Review round 2: every exit of a recovery that does not commit brings the
# hold it overrode back.
recover_restores_hold() {
  printf 'version=1\nreason=boot-check-failed\ncandidate=b\ntarget=a\nfallback=installed\ncheck=passed\nboot_id=x\n' >upgrade/hold
  echo "hold - - - -" >upgrade/transaction
  echo boot >upgrade/phase
  begin_transaction attempt "$WORK/sys/a" "$WORK/sys/b" "$WORK/sys/a" true
  touch upgrade/committing
  local status=0
  recover || status=$?
  test "$status" = 1
  grep -q '^reason=boot-check-failed' upgrade/hold
  rm upgrade/hold upgrade/committing
  ln -sfnT "$WORK/sys/b" profiles/system
  status=0
  recover || status=$?
  test "$status" = 1
  grep -q '^reason=boot-check-failed' upgrade/hold
}
fresh
run_case "a recovery that does not commit brings the hold back" recover_restores_hold

# Review round 2: a deploy commit whose cleanup fails does not report success.
commit_cleanup_fails() {
  commit_boot() { :; }
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  cat >fakes/rm <<SH
#!/usr/bin/env bash
for arg; do [[ \$arg != */upgrade/transaction ]] || exit 1; done
exec $(command -v rm) "\$@"
SH
  chmod +x fakes/rm
  local status=0
  PATH=$WORK/fakes:$PATH deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  rm fakes/rm
  test "$status" != 0
}
fresh
run_case "a deploy commit whose cleanup fails reports it" commit_cleanup_fails

# Review round 2: a record with a blank or malformed line is unreadable.
malformed_record() {
  printf 'version=1\n\nsystem=%s\ncapabilities=ssh\n' "$WORK/sys/a" >upgrade/accepted
  if record_valid accepted; then return 1; fi
  printf 'version=1\nsystem=%s\ngarbage\ncapabilities=ssh\n' "$WORK/sys/a" >upgrade/accepted
  if record_valid accepted; then return 1; fi
  printf 'version=1\nsystem=%s\ncapabilities=ssh' "$WORK/sys/a" >upgrade/accepted
  record_valid accepted
}
fresh
run_case "a record with a blank or malformed line is unreadable" malformed_record

# Review round 2: Limine's own errors name the program first, and a failed
# BIOS stage install reports only its exit status through the wrapper.
limine_errors() {
  mkdir -p sys/m/bin
  printf '#!/usr/bin/env bash\necho "/nix/store/x-limine/bin/limine: error: \`/dev/vda\`: No such file or directory"\n' >sys/m/bin/switch-to-configuration
  chmod +x sys/m/bin/switch-to-configuration
  local status=0
  install_boot "$WORK/sys/m" || status=$?
  test "$status" = 82
}
fresh
run_case "a boot loader install whose Limine names itself in an error is uncertain" limine_errors

# Review round 2: a unit that is inactive fails its check (systemctl
# is-active exits 3 for it, which is no hardware mode), and a network passes
# only with a default route and Tailscale running.
inactive_unit_fails() {
  printf '#!/usr/bin/env bash\nexit 3\n' >fakes/systemctl
  chmod +x fakes/systemctl
  local status=0
  PATH=$WORK/fakes:$PATH capability sshd.service || status=$?
  rm fakes/systemctl
  test "$status" = 1
}
fresh
run_case "an inactive unit fails its check" inactive_unit_fails
network_needs_route() {
  printf '#!/usr/bin/env bash\necho "{\\"BackendState\\":\\"Running\\"}"\n' >fakes/tailscale
  cat >fakes/ip <<SH
#!/usr/bin/env bash
[[ ! -e $WORK/ip-fails ]] || exit 1
[[ ! -e $WORK/route\$1 ]] || echo "default via 192.0.2.1 dev eth0"
exit 0
SH
  chmod +x fakes/tailscale fakes/ip
  local status=0
  PATH=$WORK/fakes:$PATH capability network || status=$?
  test "$status" = 4
  # A live check of an offline host skips the network; its boot waits for it.
  status=0
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH capability network || status=$?
  test "$status" = 3
  status=0
  boot_probe=true OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH capability network || status=$?
  test "$status" = 2
  if [[ -d /proc/sys/net/ipv6 ]]; then
    touch route-6
    PATH=$WORK/fakes:$PATH capability network
    rm route-6
  fi
  touch route-4
  PATH=$WORK/fakes:$PATH capability network
  touch ip-fails
  status=0
  boot_probe=true OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH capability network || status=$?
  test "$status" = 1
  rm fakes/tailscale fakes/ip route-4 ip-fails
}
fresh
run_case "Tailscale running without a default route is no network, which an offline host's live check skips" network_needs_route

# Review round 2: the boot counts as good only once systemd-bless-boot says
# so; a status it cannot read or an entry with no tries left is marked again.
bless_states() {
  local state_now
  for state_now in dirty bad indeterminate; do
    printf '#!/usr/bin/env bash\ncase $1 in status) echo %s ;; good) echo good >>"%s/log" ;; esac\n' "$state_now" "$WORK" >fakes/bless2
    chmod +x fakes/bless2
    BLESS_BOOT=$WORK/fakes/bless2 bless_boot
  done
  test "$(grep -c good log)" = 3
  printf '#!/usr/bin/env bash\ncase $1 in status) exit 1 ;; good) echo good >>"%s/log" ;; esac\n' "$WORK" >fakes/bless2
  local status=0
  BLESS_BOOT=$WORK/fakes/bless2 bless_boot || status=$?
  test "$status" != 0
  printf '#!/usr/bin/env bash\ncase $1 in status) echo clean ;; good) exit 1 ;; esac\n' >fakes/bless2
  BLESS_BOOT=$WORK/fakes/bless2 bless_boot
}
fresh
run_case "a boot counts as good only once systemd-bless-boot says so" bless_states

# Review round 2: systemd-boot's order: one-shot, EFI preferred and
# loader.conf preferred while they have tries, then EFI default and
# loader.conf default even with none.
loader_order() {
  local store_c=/nix/store/cccccccc-system-c store_d=/nix/store/dddddddd-system-d
  printf 'timeout 0\npreferred nixos-aaa.conf\ndefault nixos-ddd.conf\n' >boot/loader/loader.conf
  printf 'title A\noptions init=%s/init\n' "$store_a" >boot/loader/entries/nixos-aaa+1-1.conf
  printf 'title B\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bbb.conf
  printf 'title C\noptions init=%s/init\n' "$store_c" >boot/loader/entries/nixos-ccc+0-2.conf
  printf 'title D\noptions init=%s/init\n' "$store_d" >boot/loader/entries/nixos-ddd+0-2.conf
  efivar LoaderEntryDefault nixos-bbb.conf
  test "$(loader_default)" = "$store_a"
  efivar LoaderEntryPreferred nixos-bbb.conf
  test "$(loader_default)" = "$store_b"
  efivar LoaderEntryPreferred nixos-ccc.conf
  test "$(loader_default)" = "$store_a"
  mv boot/loader/entries/nixos-aaa+1-1.conf boot/loader/entries/nixos-aaa+0-2.conf
  test "$(loader_default)" = "$store_b"
  rm efivars/LoaderEntryDefault-*
  test "$(loader_default)" = "$store_d"
  efivar LoaderEntryOneShot nixos-ccc.conf
  test "$(loader_default)" = "$store_c"
}
fresh
run_case "the loader default follows systemd-boot's order" loader_order

# Review round 2: a delayed hold from a deploy that lost the transaction does
# not name another deploy's candidate; a restore that leaves the loader on
# another system is uncertain.
hold_from_other_deploy() {
  echo "deploy:release-2 a candidate-2 c - now" >upgrade/transaction
  local status=0
  deploy_step hold release-1 || status=$?
  test "$status" = 85
  test ! -e upgrade/hold
  read -r owner _ <upgrade/transaction
  test "$owner" = deploy:release-2
}
fresh
run_case "a delayed hold leaves another deploy's transaction alone" hold_from_other_deploy
restore_unverified() {
  newest_generation() { :; }
  install_entries() {
    ln -sfnT "$WORK/sys/a" "$WORK/profiles/system"; return 73
  }
  loader_default() { echo "$WORK/sys/b"; }
  local status=0
  commit_boot "$WORK/sys/b" hourly r || status=$?
  test "$status" = 82
}
fresh
run_case "a restore that leaves the loader on another system is uncertain" restore_unverified

# Review round 2: a staged record over another accepted system, or with a
# repeated field, is no record to act on.
inconsistent_records() {
  record_valid pending
  printf 'version=1\nsystem=%s\ncapabilities=ssh\n' "$WORK/sys/b" >upgrade/accepted
  record_valid pending
  printf 'version=1\nsystem=/elsewhere\ncapabilities=ssh\n' >upgrade/accepted
  if record_valid pending; then return 1; fi
  printf 'version=1\nsystem=%s\nsystem=/elsewhere\ncapabilities=ssh\n' "$WORK/sys/a" >upgrade/accepted
  if record_valid accepted; then return 1; fi
}
fresh
run_case "a staged record over another accepted system or a repeated field is unreadable" inconsistent_records

# Review round 2: a deploy whose boot entries fall back restores the running
# system outside the lock, so the boot check that activation starts can run.
restore_outside_lock() {
  commit_boot() { return 73; }
  activate() {
    if flock -n "$WORK/upgrade/lifecycle.lock" true; then echo unlocked >>"$WORK/log"; fi
    ln -sfnT "$1" "$WORK/run2/current-system"
  }
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  local status=0
  deploy_step commit release-1 "$WORK/sys/b" r "$WORK/sys/a" switch || status=$?
  test "$status" = 73
  grep -qx unlocked log
  test ! -e upgrade/transaction
}
fresh
run_case "a deploy restores the running system outside the lock" restore_outside_lock

# Review round 2: deploy.sh sends a candidate without the lifecycle every
# function its boot entry install calls.
legacy_install_functions() {
  local names
  names=$(grep -o 'declare -f activate[a-z_ ]*install_entries' "$deploy_script" | sed 's/^declare -f //')
  mkdir -p sys/n2/bin sys/n2/sw/bin
  printf '#!/usr/bin/env bash\nexit 0\n' >sys/n2/bin/switch-to-configuration
  printf '#!/usr/bin/env bash\nln -sfnT "$4" "$2-2-link"\nln -sfnT "${2##*/}-2-link" "$2"\n' >sys/n2/sw/bin/nix-env
  chmod +x sys/n2/bin/switch-to-configuration sys/n2/sw/bin/nix-env
  local tool
  for tool in bash grep readlink ln; do ln -sf "$(command -v "$tool")" "sys/n2/sw/bin/$tool"; done
  ln -sfnT "$WORK/sys/a" profiles/system-1-link
  ln -sfnT system-1-link profiles/system
  # shellcheck disable=SC2086 # one name per word
  # Only the functions deploy.sh sends, as in the unit on the target.
  env -i PATH="$WORK/sys/n2/sw/bin" "$(command -v bash)" -c "$(declare -f $names); install_entries \"\$0\"" "$WORK/sys/n2"
}
fresh
run_case "a deploy to a candidate without the lifecycle sends every function its install calls" legacy_install_functions

# Review round 4: what marks a boot good. Only this check marks it, and only
# a boot that passed, a fallback that passed, or a boot of the accepted
# system. A host without counted entries, such as one that boots BIOS, has
# nothing to mark, and systemd-bless-boot refuses it.
bios_accepts() {
  check_capabilities() { :; }
  unset BLESS_BOOT
  rm -f efivars/*
  printf '#!/usr/bin/env bash\necho "Not booted with EFI, skipping." >&2\nexit 1\n' >fakes/bless
  accept
  grep -q "system=$WORK/sys/b" upgrade/accepted
  test ! -e upgrade/pending
}
fresh
run_case "a boot without counted entries is accepted without systemd-bless-boot" bios_accepts
unstaged_boot_unmarked() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  mkdir -p upgrade/recovered/1
  mv upgrade/pending upgrade/recovered/1/
  echo "deploy:release-1 $WORK/sys/b c $WORK/sys/b $WORK/upgrade/recovered/1 earlier" >upgrade/transaction
  accept
  test ! -e log
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  accept
  grep -qx "good while accepted=$WORK/sys/a" log
}
fresh
run_case "a boot whose staged record an override moved aside is not marked, the accepted system's is" unstaged_boot_unmarked
cut_publication() {
  check_capabilities() {
    echo failed; return 1
  }
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service ssh\n' "$WORK/sys/b" >upgrade/accepted
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=/nix/store/xxxxxxxx-elsewhere\nsource=hourly\nrevision=r\n' "$WORK/sys/b" >upgrade/pending
  local status=0
  accept || status=$?
  test "$status" = 1
  test ! -e upgrade/pending
  grep -qx 'fallback=failed' upgrade/hold
  if grep -qs 'good\|make_default' log; then return 1; fi
  rm upgrade/hold upgrade/transaction
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=/nix/store/xxxxxxxx-elsewhere\nsource=hourly\nrevision=r\n' "$WORK/sys/b" >upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  status=0
  accept || status=$?
  test "$status" = 1
  grep -qx "target=$WORK/sys/b" upgrade/hold
  if grep -qs 'good\|make_default' log; then return 1; fi
}
fresh
run_case "a staged accepted system is checked like any other, and nothing else takes over" cut_publication
obsolete_pending_dropped() {
  loader_default() { readlink -f "$WORK/profiles/system"; }
  ln -sfnT "$WORK/sys/a" profiles/system
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  test ! -e upgrade/pending
  end_transaction
  test ! -e upgrade/pending
  ln -sfnT "$WORK/sys/b" profiles/system
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=%s\nsource=hourly\nrevision=r\n' "$WORK/sys/b" "$WORK/sys/a" >upgrade/pending
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  end_transaction
  grep -q "system=$WORK/sys/b" upgrade/pending
}
fresh
run_case "an override puts a staged record back only while it is the boot default" obsolete_pending_dropped
commit_stale_boot() {
  commit_boot() { echo committed >>"$WORK/log"; }
  echo "deploy:release-1 a b c - earlier" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  local status=0
  deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  test "$status" = 85
  test ! -e log
}
fresh
run_case "a deploy whose transaction began before the last boot writes no boot entries" commit_stale_boot
duplicate_version() {
  printf 'version=1\nversion=2\nsystem=%s\ncapabilities=ssh\n' "$WORK/sys/a" >upgrade/accepted
  if record_valid accepted; then return 1; fi
}
fresh
run_case "a record with a second version line is unreadable" duplicate_version
trial_keeps_capabilities() {
  record() { :; }
  wait_ready() { :; }
  activate() { ln -sfnT "$1" "$WORK/run2/current-system"; }
  check_capabilities() {
    echo network; return 1
  }
  mkdir -p upgrade/baseline
  : >upgrade/baseline/session
  local status=0
  trial "$WORK/sys/b" 2>/dev/null || status=$?
  test "$status" != 0
  check_capabilities() { :; }
  trial "$WORK/sys/b"
}
fresh
run_case "an hourly trial keeps every check the accepted system passed" trial_keeps_capabilities
loader_unread() {
  mkdir -p boot/limine
  printf 'timeout: 0\ndefault_entry: 2\n\n/NixOS\n  kernel_path: x\n  cmdline: init=%s/init\n' "$store_a" >boot/limine/limine.conf
  test -z "$(loader_default)"
  sed -i 's/default_entry: 2/default_entry: 1/' boot/limine/limine.conf
  test "$(loader_default)" = "$store_a"
  rm -r boot/limine
  printf 'timeout 0\ndefault nixos-bbb\n' >boot/loader/loader.conf
  printf 'title B\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bbb.conf
  test -z "$(loader_default)"
  efivar LoaderEntryDefault nixos-bbb
  test -z "$(loader_default)"
  efivar LoaderEntryDefault nixos-bbb.conf
  test "$(loader_default)" = "$store_b"
}
fresh
run_case "a loader choice this does not read, or an id without .conf, gives no default" loader_unread
failed_restore_other_owner() {
  commit_boot() { return 73; }
  mkdir -p upgrade/recovered/2
  printf 'version=1\nreason=deploy-boot-unknown\n' >upgrade/recovered/2/hold
  activate() {
    echo "deploy:release-2 a b c $WORK/upgrade/recovered/2 now" >"$WORK/upgrade/transaction"; return 1
  }
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  local status=0
  deploy_step commit release-1 "$WORK/sys/b" r "$WORK/sys/a" switch || status=$?
  test "$status" = 82
  test ! -e upgrade/hold
  read -r owner _ <upgrade/transaction
  test "$owner" = deploy:release-2
}
fresh
run_case "a failed restore leaves a transaction another run took to it" failed_restore_other_owner

# Review round 5.
fallback_generation_marked() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  rm upgrade/pending
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=passed\nboot_id=earlier\n' "$WORK/sys/b" >upgrade/hold
  accept
  grep -qx checked log
  grep -q "^good while" log
}
fresh
run_case "each counted boot of a checked fallback is checked and marked good" fallback_generation_marked
unknown_loader_keeps_pending() {
  loader_default() { :; }
  ln -sfnT "$WORK/sys/b" profiles/system
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  test ! -e upgrade/pending
  end_transaction
  grep -q "system=$WORK/sys/b" upgrade/pending
}
fresh
run_case "an override keeps a staged record while the loader default is unknown" unknown_loader_keeps_pending
other_system_runs() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  ln -sfnT "$WORK/sys/a" run2/current-system
  local status=0
  accept || status=$?
  test "$status" = 2
  test ! -e log
  grep -q "system=$WORK/sys/a" upgrade/accepted
  grep -q "system=$WORK/sys/b" upgrade/pending
}
fresh
run_case "a boot whose running system is another is not checked" other_system_runs
loader_overrides() {
  mkdir -p boot/limine
  printf 'timeout: 0\ndefault_entry: 1\nremember_last_entry: no\n\n/NixOS\n  cmdline: init=%s/init\n' "$store_a" >boot/limine/limine.conf
  test "$(loader_default)" = "$store_a"
  efivar LoaderEntryOneShot 'NixOS'
  test -z "$(loader_default)"
  rm efivars/LoaderEntryOneShot-*
  sed -i 's/default_entry: 1/default_entry: 1 Recovery/' boot/limine/limine.conf
  test -z "$(loader_default)"
  sed -i '/default_entry/d' boot/limine/limine.conf
  test "$(loader_default)" = "$store_a"
  efivar LoaderEntryDefault 'NixOS'
  test -z "$(loader_default)"
  rm -r boot/limine efivars/LoaderEntryDefault-*
  printf 'timeout 0\ndefault nixos-bbb.conf\n' >boot/loader/loader.conf
  printf 'title A\noptions init=%s/init\n' "$store_a" >boot/loader/entries/nixos-aaa+1-1.conf
  printf 'title B\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bbb.conf
  test "$(loader_default)" = "$store_b"
  efivar LoaderEntryOneShot NIXOS-AAA.CONF
  test "$(loader_default)" = "$store_a"
}
fresh
run_case "a loader override this does not resolve gives no default, and ids fold case" loader_overrides
admission_writers() {
  local remote
  remote=$(awk '/declare -f upgrade_hold record_valid/ { found = 1; next } found && /<<.REMOTE.$/ { on = 1; next } on && /^REMOTE$/ { exit } on { print }' "$deploy_script")
  grep -q 'deploy-boot.service' <<<"$remote"
  mkdir -p home bin2
  cat >bin2/systemctl <<SH
#!/usr/bin/env bash
case "\$*" in
  "show -p ActiveState --value deploy-boot.service") [[ ! -e "$WORK/query-fails" ]] || exit 1; echo active ;;
  "show -p ExecStart --value deploy-boot.service") echo "{ argv[]=/bin/bash -c script \$(cat "$WORK/unit-release") /nix/store/x ; }" ;;
  "show -p ActiveState --value "*) echo inactive ;;
esac
SH
  chmod +x bin2/systemctl
  echo release-2 >unit-release
  local out
  out=$(printf 'owner=me release=release-1 recover=true retake=true\nupgrade_hold() { return 1; }\n%s\n' "$remote" |
    HOME=$WORK/home PATH=$WORK/bin2:$PATH bash 2>&1) || true
  [[ $out == busy* ]]
  echo release-1 >unit-release
  out=$(printf 'owner=me release=release-1 recover=true retake=true\nupgrade_hold() { return 1; }\n%s\n' "$remote" |
    HOME=$WORK/home PATH=$WORK/bin2:$PATH bash 2>&1) || true
  [[ $out == locked* ]]
}
admission_unknown_state() {
  touch query-fails
  admission_writers_busy
}
fresh
run_case "a lock taken again waits for another deploy's boot writer" admission_writers
superseded_hold() {
  printf 'owner=deploy:release-2\noutcome=committed\n' >upgrade/settled
  local status=0
  deploy_step hold release-1 || status=$?
  test "$status" = 85
  test ! -e upgrade/hold
}
fresh
run_case "a delayed hold after the transaction ended records nothing" superseded_hold
publish_keeps_checked() {
  check_capabilities() { :; }
  accept
  grep -qx "capabilities=tailscaled.service ssh network" upgrade/accepted
  grep -q "system=$WORK/sys/b" upgrade/accepted
}
fresh
run_case "an acceptance keeps the checks that passed" publish_keeps_checked
counted_without_path() {
  check_capabilities() { :; }
  rm efivars/LoaderBootCountPath-*
  efivar LoaderEntrySelected nixos-bbb.conf
  printf 'title B\noptions init=%s/init\n' "$WORK/sys/b" >boot/loader/entries/nixos-bbb+1-1.conf
  local status=0
  accept || status=$?
  test "$status" = 2
  grep -q "system=$WORK/sys/b" upgrade/pending
  mv boot/loader/entries/nixos-bbb+1-1.conf boot/loader/entries/nixos-bbb.conf
  accept
  grep -q "system=$WORK/sys/b" upgrade/accepted
}
fresh
run_case "a counted entry without LoaderBootCountPath is not taken as marked" counted_without_path

# Review round 6.
admission_writers_busy() {
  local remote out
  remote=$(awk '/declare -f upgrade_hold record_valid/ { found = 1; next } found && /<<.REMOTE.$/ { on = 1; next } on && /^REMOTE$/ { exit } on { print }' "$deploy_script")
  mkdir -p home bin2
  cat >bin2/systemctl <<SH
#!/usr/bin/env bash
case "\$*" in
  "show -p ActiveState --value deploy-boot.service") [[ ! -e "$WORK/query-fails" ]] || exit 1; echo inactive ;;
  "show -p ActiveState --value "*) echo inactive ;;
esac
SH
  chmod +x bin2/systemctl
  out=$(printf 'owner=me release=release-1 recover=true retake=true\nupgrade_hold() { return 1; }\n%s\n' "$remote" |
    HOME=$WORK/home PATH=$WORK/bin2:$PATH bash 2>&1) || true
  [[ $out == busy* ]]
}
fresh
run_case "writer admission counts a state it cannot read as busy" admission_unknown_state
offline_boot_passes() {
  printf '#!/usr/bin/env bash\n[[ $1 != -4 || ! -e %s/route ]] || echo "default via 192.0.2.1 dev eth0"\n' "$WORK" >fakes/ip
  printf '#!/usr/bin/env bash\n[[ -e %s/route ]] && echo "{\\"BackendState\\":\\"Running\\"}"\nexit 0\n' "$WORK" >fakes/tailscale
  chmod +x fakes/ip fakes/tailscale
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service network\nrevision=ra\n' "$WORK/sys/a" >upgrade/accepted
  systemctl() { [[ $1 == is-active ]]; }
  local status=0
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH accept || status=$?
  test "$status" = 2
  grep -qx "good while accepted=$WORK/sys/a" log
  grep -q "system=$WORK/sys/a" upgrade/accepted
  grep -q "system=$WORK/sys/b" upgrade/pending
  [[ $(upgrade_hold) == *"not checked yet"* ]]
  touch route
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH accept
  grep -q "system=$WORK/sys/b" upgrade/accepted
  grep -qx "capabilities=tailscaled.service network" upgrade/accepted
  test ! -e upgrade/pending
}
fresh
run_case "a staged boot without a route is marked good on local checks and stays staged until the network passes" offline_boot_passes
accepted_boot_waits_marked() {
  check_capabilities() {
    echo "$1" >>"$WORK/checked"
    [[ " $1 " != *" network "* ]] || {
      echo network; return 2
    }
  }
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service ssh network\n' "$WORK/sys/a" >upgrade/accepted
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  accept
  grep -qx "tailscaled.service ssh" checked
  grep -q "^good while" log
  test ! -e upgrade/hold
  test ! -e upgrade/unmarked
}
fresh
run_case "a counted boot of the accepted system is marked good on its local checks alone" accepted_boot_waits_marked
accepted_boot_fails_holds() {
  check_capabilities() {
    echo ssh; return 1
  }
  report_failure() { echo "report $revision" >>"$WORK/log"; }
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service ssh\nrevision=ra\n' "$WORK/sys/a" >upgrade/accepted
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  local status=0
  accept || status=$?
  test "$status" = 1
  grep -qx 'fallback=failed' upgrade/hold
  grep -qx "candidate=$WORK/sys/a" upgrade/hold
  [[ $(upgrade_hold) == *"boot check"* ]]
  grep -qx "report ra" log
  if grep -qs "^good while" log; then return 1; fi
}
fresh
run_case "a counted boot of the accepted system that fails holds the host" accepted_boot_fails_holds
passed_fallback_fails_holds() {
  check_capabilities() {
    echo ssh; return 1
  }
  rm upgrade/pending
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=passed\nboot_id=earlier\n' "$WORK/sys/b" >upgrade/hold
  local status=0
  accept || status=$?
  test "$status" = 1
  grep -qx 'check=failed' upgrade/hold
}
fresh
run_case "a counted boot of a checked fallback that fails records it" passed_fallback_fails_holds
switched_during_check() {
  check_capabilities() { ln -sfnT "$WORK/sys/a" "$WORK/run2/current-system"; }
  local status=0
  accept || status=$?
  test "$status" = 2
  if grep -qs "^good while" log; then return 1; fi
  grep -q "system=$WORK/sys/b" upgrade/pending
  grep -q "system=$WORK/sys/a" upgrade/accepted
}
fresh
run_case "a runtime switch during the check marks and publishes nothing" switched_during_check
activation_waits() {
  touch upgrade/lifecycle.lock
  (
    exec 9>upgrade/lifecycle.lock
    flock 9
    touch locked
    sleep 3
  ) &
  local holder=$! started waited
  until [[ -e locked ]]; do sleep 0.1; done
  started=${EPOCHREALTIME/./}
  WAIT_CHECK_SECONDS=20 wait_check
  waited=$(((${EPOCHREALTIME/./} - started) / 1000))
  wait "$holder"
  ((waited >= 2000))
}
fresh
run_case "an activation waits for a running boot check" activation_waits
lost_result_outcome() {
  commit_boot() { :; }
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  deploy_step commit release-1 /nix/store/x r "" switch
  unlock
  test "$(deploy_step hold release-1)" = committed
  test ! -e upgrade/hold
  printf 'owner=deploy:release-1\noutcome=ended\n' >upgrade/settled
  echo "hold - - - -" >upgrade/transaction
  test "$(deploy_step hold release-1)" = ended
  rm upgrade/settled upgrade/transaction
  test "$(deploy_step hold release-1)" = held
  grep -q '^reason=deploy-boot-unknown' upgrade/hold
}
fresh
run_case "a deploy whose result was lost learns its committed outcome, or holds when unknown" lost_result_outcome
sysfail_unchanged() {
  printf 'timeout 0\ndefault nixos-bbb.conf\n' >boot/loader/loader.conf
  printf 'title B\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bbb.conf
  printf 'title B2\noptions init=%s/init\n' "$store_b" >boot/loader/entries/nixos-bb2.conf
  efivar LoaderEntrySysFail nixos-gone.conf
  test "$(loader_default)" = "$store_b"
  efivar LoaderEntrySysFail nixos-bb2.conf
  test "$(loader_default)" = "$store_b"
  printf 'title A\noptions init=%s/init\n' "$store_a" >boot/loader/entries/nixos-aaa.conf
  efivar LoaderEntrySysFail nixos-aaa.conf
  test "$(loader_default)" = "$store_b"
}
fresh
run_case "a LoaderEntrySysFail entry changes nothing, as systemd-boot 262 selects the default first" sysfail_unchanged
malformed_pending_restored() {
  printf 'version=1\nboot_id=earlier\n' >upgrade/pending
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  test ! -e upgrade/pending
  end_transaction
  grep -qx 'boot_id=earlier' upgrade/pending
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=%s\nsource=hourly\nrevision=r\n' "$WORK/sys/b" "$WORK/sys/a" >upgrade/pending
  loader_default() { :; }
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  end_transaction
  grep -q "system=$WORK/sys/b" upgrade/pending
  # A record that is not valid comes back unchanged even where the profile
  # names another system.
  ln -sfnT "$WORK/sys/a" profiles/system
  local text
  for text in "system=relative" "system=$WORK/sys/b
system=$WORK/sys/a"; do
    printf 'version=1\n%s\nboot_id=earlier\naccepted=%s\n' "$text" "$WORK/sys/a" >upgrade/pending
    cp upgrade/pending pending-before
    begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
    test ! -e upgrade/pending
    end_transaction
    cmp upgrade/pending pending-before
  done
}
fresh
run_case "an override puts back an unreadable staged record, and one it cannot place" malformed_pending_restored
limine_exact_default() {
  mkdir -p boot/limine
  printf 'timeout: 0\ndefault_entry: Recovery: 1\n\n/NixOS\n  cmdline: init=%s/init\n' "$store_a" >boot/limine/limine.conf
  test -z "$(loader_default)"
}
fresh
run_case "a Limine default_entry other than exactly 1 gives no default" limine_exact_default

# Review round 7.
identity_never_marks() {
  check_capabilities() { echo checked >>"$WORK/log"; }
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/b" run2/current-system
  local status=0
  accept || status=$?
  test "$status" = 2
  if grep -qs "^good while" log; then return 1; fi
  grep -q "system=$WORK/sys/a" upgrade/unmarked
  [[ $(upgrade_hold) == *"not checked yet"* ]]
  ln -sfnT "$WORK/sys/b" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  rm upgrade/unmarked
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=passed\nboot_id=earlier\n' "$WORK/sys/b" >upgrade/hold
  status=0
  accept || status=$?
  test "$status" = 2
  if grep -qs "^good while" log; then return 1; fi
  test ! -e upgrade/hold || grep -qx 'check=passed' upgrade/hold
}
fresh
run_case "a boot whose running system is another is never marked good" identity_never_marks
failed_mark_holds() {
  check_capabilities() { :; }
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  touch bless-fails
  local status=0
  accept || status=$?
  test "$status" = 2
  [[ $(upgrade_hold) == *"not checked yet"* ]]
  rm bless-fails
  accept
  test ! -e upgrade/unmarked
  printf '#!/usr/bin/env bash\necho good\n' >fakes/bless
  if upgrade_hold; then return 1; fi
  write_record unmarked "system=$WORK/sys/a" boot_id=earlier
  accept
  test ! -e upgrade/unmarked
}
fresh
run_case "a counted boot holds both installers until it is marked good" failed_mark_holds
switch_lock_defers() {
  check_capabilities() {
    echo ssh; return 1
  }
  make_default() {
    echo "make_default $1" >>"$WORK/log"
    [[ -e $WORK/switch-free ]] || return 75
  }
  local status=0
  accept || status=$?
  test "$status" = 1
  grep -qx 'fallback=deferred' upgrade/hold
  grep -qx 'attempt=used' upgrade/hold
  touch switch-free
  status=0
  accept || status=$?
  test "$status" = 1
  grep -qx 'fallback=installed' upgrade/hold
  test "$(grep -c "make_default $WORK/sys/a" log)" = 2
}
fresh
run_case "a fallback install that meets an activation's switch lock is written on the next check" switch_lock_defers
settle_failure_holds() {
  commit_boot() { :; }
  cat >fakes/mv <<SH
#!/usr/bin/env bash
for last; do :; done
[[ \$last != */upgrade/settled ]] || exit 1
exec $real_mv "\$@"
SH
  chmod +x fakes/mv
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  local status=0
  PATH=$WORK/fakes:$PATH deploy_step commit release-1 /nix/store/x r "" switch || status=$?
  unlock
  test "$status" = 82
  test -e upgrade/committing
  mkdir -p sys/a/bin
  printf '#!/usr/bin/env bash\necho switched >>"%s/log"\n' "$WORK" >sys/a/bin/switch-to-configuration
  chmod +x sys/a/bin/switch-to-configuration
  echo "attempt $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  touch upgrade/phase
  status=0
  PATH=$WORK/fakes:$PATH finish_commit || status=$?
  test "$status" != 0
  test -e upgrade/committing
  status=0
  recover || status=$?
  rm fakes/mv
  test "$status" = 1
  if grep -qs switched log; then return 1; fi
  grep -qx recovery-required upgrade/phase
}
fresh
run_case "a commit whose settled record fails keeps committing, so nothing rolls back" settle_failure_holds
deploy_hold_entry() {
  sed -e "s|^state=.*|state=$WORK/upgrade|" -e "s|^profile=.*|profile=$WORK/profiles/system|" \
    -e "s|^roots=.*|roots=$WORK/roots|" -e "s|/proc/sys/kernel/random/boot_id|$WORK/boot-id-now|" \
    -e "s|^\. \"\\$.DEPLOY_LIB:?.\"|. $WORK/lifecycle-target|" "$OLDPWD/upgrade-lifecycle.sh" >lifecycle-entry
  local out status=0
  out=$(bash lifecycle-entry deploy-hold release-9) || status=$?
  test "$status" = 0
  test "$out" = held
  grep -q '^reason=deploy-boot-unknown' upgrade/hold
}
fresh
run_case "a lost result with no settled record holds through the command itself" deploy_hold_entry
release_names_system() {
  local remote out
  remote=$(awk '/declare -f check_candidate check_esp_space/ { found = 1; next } found && /<<.REMOTE.$/ { on = 1; next } on && /^REMOTE$/ { exit } on { print }' "$deploy_script")
  local releases=.local/state/nixos-config-deploy/releases
  mkdir -p "home/$releases/rel1" "home/$releases/rel2" bin3
  # A test deploy from a dirty tree runs B; a clean switch then builds B again
  # and fails or loses its connection before its activation succeeds.
  printf 'revision=abc\ndirty=true\naction=test\nbranch=work\nboot_id=now\nsystem=%s\n' "$WORK/sys/b" >"home/$releases/rel1.source"
  printf 'revision=def\ndirty=false\naction=switch\nbranch=main\n' >"home/$releases/rel2.source"
  touch -d '-2 minutes' "home/$releases/rel1.source"
  printf '#!/usr/bin/env bash\necho %s\n' "$WORK/sys/b" >bin3/nix
  printf '#!/usr/bin/env bash\nexec "$@"\n' >bin3/heavy
  printf '#!/usr/bin/env bash\nexit 0\n' >bin3/dix
  chmod +x bin3/nix bin3/heavy bin3/dix
  out=$(printf 'check_candidate() { :; }\ncheck_core() { :; }\n%s\n' "$remote" | HOME=$WORK/home PATH=$WORK/bin3:$PATH bash -s host "$releases/rel2" switch)
  test "${out##*$'\n'}" = "$WORK/sys/b"
  sed -e "s|/run/current-system|$WORK/run2/current-system|" -e "s|/var/lib/nixos-upgrade|$WORK/upgrade|" \
    -e "s|/proc/sys/kernel/random/boot_id|$WORK/boot-id-now|" "$OLDPWD/lib/running-revision.sh" >running-revision
  # shellcheck source=/dev/null
  . ./running-revision
  test "$(HOME=$WORK/home running_revision)" = "abc true test work"
  local record
  record=$(sed -n 's/^record=//p' <<<"$out")
  test "$record" = "$WORK/home/$releases/rel2.source"
  eval "$(sed -n '/^activate_named() {/,/^}/p' "$deploy_script" |
    sed -e "s|/run/current-system|$WORK/run2/current-system|" -e "s|/proc/sys/kernel/random/boot_id|$WORK/boot-id-now|")"
  # A failed activation names nothing, even with B already running.
  activate() { return 1; }
  local status=0
  activate_named "$WORK/sys/b" "$record" || status=$?
  test "$status" = 1
  if grep -q '^system=' "$record"; then return 1; fi
  test "$(HOME=$WORK/home running_revision)" = "abc true test work"
  # A record that cannot be written fails the activation.
  activate() { :; }
  status=0
  activate_named "$WORK/sys/b" "$WORK/missing/rel.source" 2>/dev/null || status=$?
  test "$status" = 1
  # A record without its revision or action is refused.
  printf 'dirty=false\n' >"home/$releases/rel3.source"
  status=0
  activate_named "$WORK/sys/b" "$WORK/home/$releases/rel3.source" 2>/dev/null || status=$?
  test "$status" = 1
  test "$(cat "home/$releases/rel3.source")" = dirty=false
  activate_named "$WORK/sys/b" "$record"
  grep -qx "system=$WORK/sys/b" "$record"
  grep -qx boot_id=now "$record"
  test "$(HOME=$WORK/home running_revision)" = "def false switch main"
  # The installed record and a release record order by when each named B.
  touch -d '-1 minute' "$record"
  printf 'system=%s\nrevision=ghi\n' "$WORK/sys/b" >upgrade/installed
  test "$(HOME=$WORK/home running_revision)" = "ghi false switch main"
  touch -d '-2 minutes' upgrade/installed
  test "$(HOME=$WORK/home running_revision)" = "def false switch main"
}
fresh
run_case "a release names its system on the target only once its own activation succeeded, and the newest naming wins" release_names_system
commit_names_release() {
  commit_boot() { :; }
  echo "deploy:release-1 a b c - now" >upgrade/transaction
  echo release-1 >upgrade/disarmed
  printf 'revision=r\ndirty=false\naction=boot\nbranch=main\n' >rel.source
  deploy_step commit release-1 "$WORK/sys/b" r "" boot "$WORK/rel.source"
  unlock
  grep -qx "system=$WORK/sys/b" rel.source
  grep -qx outcome=committed upgrade/settled
  # A failed naming write keeps the transaction and the committing marker.
  rm upgrade/settled
  echo "deploy:release-2 a b c - now" >upgrade/transaction
  local status=0
  deploy_step commit release-2 "$WORK/sys/b" r "" boot "$WORK/missing/rel.source" 2>/dev/null || status=$?
  unlock
  test "$status" = 82
  test -e upgrade/committing
  grep -q '^deploy:release-2 ' upgrade/transaction
  test ! -e upgrade/settled
}
fresh
run_case "a boot entry install names its release before the transaction settles, and holds when it cannot" commit_names_release

# Review round 8.
required_checks() {
  rm -f checked
  check_capabilities() { echo "$1" >>"$WORK/checked"; }
  local RECOVERY_UNITS="tailscaled.service sshd.service"
  # An accepted record from a boot without SSH or a network marks and
  # accepts nothing without them.
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service\n' "$WORK/sys/a" >upgrade/accepted
  accept
  grep -q "system=$WORK/sys/b" upgrade/accepted
  test "$(sed -n 1p checked)" = "tailscaled.service sshd.service ssh"
  test "$(sed -n 2p checked)" = "tailscaled.service sshd.service ssh network"
  grep -qx "capabilities=tailscaled.service sshd.service ssh network" upgrade/accepted
  # The fallback's own check needs the network too.
  rm checked
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service\n' "$WORK/sys/a" >upgrade/accepted
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=installed\ncheck=none\nboot_id=earlier\n' "$WORK/sys/b" >upgrade/hold
  accept
  grep -qx 'check=passed' upgrade/hold
  test "$(sed -n 2p checked)" = "tailscaled.service sshd.service ssh network"
  # The accepted system's counted boot needs SSH whatever its record names.
  rm checked upgrade/hold
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  accept
  test "$(cat checked)" = "tailscaled.service sshd.service ssh"
}
fresh
run_case "a boot needs SSH where sshd runs, and its acceptance the network, whatever the accepted record names" required_checks
deferred_writes_first() {
  rm upgrade/pending
  printf 'version=1\nreason=boot-check-failed\ncandidate=%s\ntarget=%s\nattempt=used\nfallback=deferred\ncheck=none\nboot_id=earlier\n' "$WORK/sys/b" "$WORK/sys/a" >upgrade/hold
  make_default() {
    grep '^fallback=' "$WORK/upgrade/hold" >>"$WORK/log"
    [[ ! -e $WORK/switch-busy ]] || return 75
    return 1
  }
  touch switch-busy
  local status=0
  accept || status=$?
  test "$status" = 1
  test "$(cat log)" = fallback=writing
  grep -qx 'fallback=deferred' upgrade/hold
  # A write that fails for any other reason is no contention.
  rm switch-busy
  status=0
  accept || status=$?
  test "$status" = 1
  test "$(sed -n 2p log)" = fallback=writing
  grep -qx 'fallback=failed' upgrade/hold
  # A cut in the write leaves writing, which holds as interrupted.
  sed -i 's/^fallback=.*/fallback=writing/' upgrade/hold
  status=0
  accept || status=$?
  test "$status" = 1
  grep -qx 'fallback=interrupted' upgrade/hold
  test "$(wc -l <log)" = 2
}
fresh
run_case "a deferred fallback records each boot entry write before it starts, and only contention defers it again" deferred_writes_first
loader_fallback_writes_first() {
  check_capabilities() { :; }
  rm upgrade/pending
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=none\nboot_id=now\n' "$WORK/sys/b" >upgrade/hold
  make_default() {
    grep '^fallback=' "$WORK/upgrade/hold" >>"$WORK/log"
    [[ ! -e $WORK/switch-busy ]] || return 75
  }
  touch switch-busy
  local status=0
  accept || status=$?
  test "$status" = 2
  grep -qx 'fallback=loader' upgrade/hold
  rm switch-busy
  accept
  test "$(grep '^fallback=' log | paste -sd ' ')" = "fallback=writing fallback=writing"
  # The fallback the loader chose stays loader, so the night decision does
  # not reboot the host into the system it already runs.
  grep -qx 'fallback=loader' upgrade/hold
  grep -qx 'check=passed' upgrade/hold
}
fresh
run_case "a fallback the loader chose is made the boot default from writing and stays loader" loader_fallback_writes_first
unmarked_unwritten_holds() {
  check_capabilities() { :; }
  cat >fakes/mv <<SH
#!/usr/bin/env bash
for last; do :; done
[[ \$last != */upgrade/unmarked ]] || exit 1
exec $real_mv "\$@"
SH
  chmod +x fakes/mv
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  ln -sfnT "$WORK/sys/a" run2/current-system
  local status=0
  PATH=$WORK/fakes:$PATH accept || status=$?
  unlock
  test "$status" = 1
  if grep -qs "^good while" log; then return 1; fi
  # The counted entry keeps its name until it is marked good, and holds.
  touch boot/loader/entries/nixos-bbb+1-1.conf
  [[ $(BLESS_BOOT=$WORK/fakes/bless-file upgrade_hold) == *"not checked yet"* ]]
  rm boot/loader/entries/nixos-bbb+1-1.conf
  if BLESS_BOOT=$WORK/fakes/bless-file upgrade_hold; then return 1; fi
  touch boot/loader/entries/nixos-bbb+1-1.conf
  # An older record stays until the new one is written.
  write_record unmarked "system=$WORK/sys/a" boot_id=earlier
  status=0
  PATH=$WORK/fakes:$PATH accept || status=$?
  unlock
  test "$status" = 1
  grep -qx boot_id=earlier upgrade/unmarked
  rm fakes/mv
  accept
  test ! -e upgrade/unmarked
}
fresh
run_case "a counted boot whose unmarked record cannot be written fails its check and holds" unmarked_unwritten_holds
live_transaction_no_mark() {
  check_capabilities() { :; }
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  echo "attempt $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  local status=0
  accept || status=$?
  test "$status" = 2
  test ! -e upgrade/unmarked
  # A commit retires the mark of a system it replaced as accepted.
  write_record unmarked "system=$WORK/sys/a" boot_id=now
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service\n' "$WORK/sys/b" >upgrade/accepted
  finish_commit
  test ! -e upgrade/unmarked
  write_record unmarked "system=$WORK/sys/b" boot_id=now
  echo "attempt $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  finish_commit
  test -e upgrade/unmarked
}
fresh
run_case "a boot check during a live transaction marks nothing, and a commit retires a replaced system's mark" live_transaction_no_mark
recovery_rewrites_staged() {
  cat >fakes/nix <<SH
#!/usr/bin/env bash
if [[ \$1 == build ]]; then ln -sfnT "$WORK/sys/b" "$WORK/upgrade/built"; fi
echo "$WORK/sys/b"
SH
  mkdir -p sys/b/bin
  printf '#!/usr/bin/env bash\n' >sys/b/bin/switch-to-configuration
  chmod +x fakes/nix sys/b/bin/switch-to-configuration
  ln -sfnT "$WORK/sys/b" profiles/system
  sed -i 's/^boot_id=.*/boot_id=now/' upgrade/pending
  check_candidate() { :; }
  baseline() { :; }
  boot_matches() { return 1; }
  pin() {
    echo "pin $1" >>"$WORK/log"
    exit 9
  }
  local status=0
  (HOST=h REBOOTS=true revision=r PATH=$WORK/fakes:$PATH install) || status=$?
  test "$status" = 0
  grep -qx awaiting-reboot upgrade/phase
  echo attempt >upgrade/recovering
  status=0
  (HOST=h REBOOTS=true revision=r PATH=$WORK/fakes:$PATH install) || status=$?
  test "$status" = 9
  grep -qx 'pin previous' log
}
fresh
run_case "a recovery writes the boot entries again over a staged install" recovery_rewrites_staged
# A system built with a secrets snapshot, for public CI (kind=fixture) or for a
# host (kind=live), carries etc/secrets-snapshot. For a revision without a
# lock, check_candidate refuses one by its name alone, in the system or in any
# specialisation, in every mode, before anything else, and refuses a system or
# specialisation whose etc it cannot look into.
layout_system() {
  rm -rf "sys/$1"
  mkdir -p "sys/$1/bin" "sys/$1/etc" "sys/$1/sw/bin"
  printf '#!/usr/bin/env bash\necho "switched $1" >>"%s/log"\n' "$WORK" >"sys/$1/bin/switch-to-configuration"
  printf '#!/usr/bin/env bash\n' >"sys/$1/sw/bin/systemd-analyze"
  touch "sys/$1/sw/bin/sign-installed-limine" "sys/$1"/{kernel,initrd}
  chmod +x "sys/$1/bin/switch-to-configuration" "sys/$1/sw/bin/systemd-analyze"
}
layout_markers_refused() {
  local name subject mode status out
  layout_system plain
  layout_system plain-child
  mkdir sys/plain/specialisation
  ln -s "$WORK/sys/plain-child" sys/plain/specialisation/child
  ln -s "$WORK/sys/plain-child" sys/plain/specialisation/.hidden
  layout_system fixture
  printf 'kind=fixture\nhost=h\ndigest=0\n' >sys/fixture/etc/secrets-snapshot
  layout_system live
  printf 'kind=live\nhost=h\ndigest=0\n' >sys/live/etc/secrets-snapshot
  layout_system dangling
  ln -s "$WORK/nowhere" sys/dangling/etc/secrets-snapshot
  layout_system directory
  mkdir sys/directory/etc/secrets-snapshot
  # Reading a FIFO would wait for a writer forever; the check never reads.
  layout_system fifo
  mkfifo sys/fifo/etc/secrets-snapshot
  layout_system marked-child
  printf 'kind=fixture\n' >sys/marked-child/etc/secrets-snapshot
  layout_system nested
  mkdir sys/nested/specialisation
  ln -s "$WORK/sys/plain-child" sys/nested/specialisation/a
  ln -s "$WORK/sys/marked-child" sys/nested/specialisation/b
  layout_system hidden
  mkdir sys/hidden/specialisation
  ln -s "$WORK/sys/marked-child" sys/hidden/specialisation/.quiet
  layout_system broken-child
  mkdir sys/broken-child/specialisation
  ln -s "$WORK/nowhere" sys/broken-child/specialisation/gone
  layout_system file-list
  touch sys/file-list/specialisation
  layout_system etc-dangling-child
  rm -r sys/etc-dangling-child/etc
  ln -s "$WORK/nowhere" sys/etc-dangling-child/etc
  layout_system etc-dangling
  mkdir sys/etc-dangling/specialisation
  ln -s "$WORK/sys/etc-dangling-child" sys/etc-dangling/specialisation/child
  layout_system etc-file-child
  rm -r sys/etc-file-child/etc
  printf '#!/usr/bin/env bash\n' >sys/etc-file-child/etc
  chmod +x sys/etc-file-child/etc
  layout_system etc-file
  mkdir sys/etc-file/specialisation
  ln -s "$WORK/sys/etc-file-child" sys/etc-file/specialisation/child
  layout_system no-etc
  rm -r sys/no-etc/etc
  # Each refused system, and the path its refusal names.
  local -a refused=(
    fixture/etc/secrets-snapshot
    live/etc/secrets-snapshot
    dangling/etc/secrets-snapshot
    directory/etc/secrets-snapshot
    fifo/etc/secrets-snapshot
    nested/specialisation/b/etc/secrets-snapshot
    hidden/specialisation/.quiet/etc/secrets-snapshot
    broken-child/specialisation/gone/etc
    file-list/specialisation
    etc-dangling/specialisation/child/etc
    etc-file/specialisation/child/etc
    no-etc/etc
  )
  for mode in test switch boot; do
    # The control without a marker passes the layout check: test mode passes
    # every check, and switch and boot stop at the fake ESP's free space (74).
    status=0
    check_candidate "$WORK/sys/plain" "$mode" h >/dev/null 2>&1 || status=$?
    if [[ $mode == test ]]; then test "$status" = 0; else test "$status" = 74; fi
    for subject in "${refused[@]}"; do
      name=${subject%%/*}
      status=0
      out=$(timeout 10 bash -c "$(declare -f check_candidate check_secrets_layout check_esp_space); check_candidate \"\$@\"" _ "$WORK/sys/$name" "$mode" h 2>&1) || status=$?
      echo "$name $mode $status" >>"$WORK/layout-statuses"
      test "$status" = 86
      # It names what it refused by path, and prints nothing of the file.
      [[ $out == *"$WORK/sys/$subject"* && $out != *kind=* ]]
    done
  done
  test "$(grep -c ' 86$' "$WORK/layout-statuses")" = 36
  # A caller may run check_candidate in a condition, where errexit is off.
  status=0
  check_candidate "$WORK/sys/fixture" test h >/dev/null 2>&1 || status=$?
  test "$status" = 86
  test ! -e "$WORK/log"
}
fresh
run_case "a revision without a lock refuses a candidate with a secrets marker, or with such a specialisation, in every mode" layout_markers_refused
# For a revision with a lock, the system and every specialisation must carry
# the marker of the live snapshot that the lock names for this host.
lock_markers() {
  local name subject mode status out digest
  digest=$(printf 'a%.0s' {1..64})
  marked() {
    layout_system "$1"
    printf '%b' "$2" >"sys/$1/etc/secrets-snapshot"
  }
  with_child() {
    marked "$1" "$good"
    mkdir "sys/$1/specialisation"
    ln -s "$WORK/sys/$2" "sys/$1/specialisation/$3"
  }
  local good="kind=live\nhost=h\ndigest=$digest\n"
  marked live-child "$good"
  with_child live live-child child
  ln -s "$WORK/sys/live-child" sys/live/specialisation/.hidden
  marked fixture "kind=fixture\nhost=h\ndigest=$digest\n"
  marked other-host "kind=live\nhost=other\ndigest=$digest\n"
  marked other-digest "kind=live\nhost=h\ndigest=${digest/a/b}\n"
  marked no-digest 'kind=live\nhost=h\n'
  marked longer "${good}kind=fixture\n"
  marked empty ''
  marked nul "kind=li\\0ve\nhost=h\ndigest=$digest\n"
  marked unended "${good%??}"
  layout_system unmarked
  layout_system fifo
  mkfifo sys/fifo/etc/secrets-snapshot
  with_child unmarked-child unmarked child
  with_child fixture-child fixture child
  with_child old-child other-digest .quiet
  local -a refused=(
    fixture/etc other-host/etc other-digest/etc no-digest/etc longer/etc empty/etc nul/etc unended/etc unmarked/etc fifo/etc
    unmarked-child/specialisation/child/etc fixture-child/specialisation/child/etc old-child/specialisation/.quiet/etc
  )
  for mode in test switch boot; do
    status=0
    check_candidate "$WORK/sys/live" "$mode" h "$digest" >/dev/null 2>&1 || status=$?
    if [[ $mode == test ]]; then test "$status" = 0; else test "$status" = 74; fi
    for subject in "${refused[@]}"; do
      name=${subject%%/*}
      status=0
      out=$(timeout 10 bash -c "$(declare -f check_candidate check_secrets_layout check_esp_space); check_candidate \"\$@\"" _ "$WORK/sys/$name" "$mode" h "$digest" 2>&1) || status=$?
      if [[ $status != 86 || $out != *"$WORK/sys/$subject/secrets-snapshot"* ]]; then
        echo "$name in mode $mode: exit $status: $out" >&2
        return 1
      fi
    done
  done
  test ! -e "$WORK/log"
}
fresh
run_case "a revision with a lock accepts only its own live snapshot, in the system and every specialisation" lock_markers
# The system and each specialisation bring the check that this host's keys open
# their secrets. A part that installs secrets without it gets the check of the
# running system, with its own manifests, and is refused when there is none. A part
# without secrets needs none.
secrets_open() {
  local name status out
  mkdir -p sys/{none,open,shut,child,bare}/etc/nixos-config-deploy sys/child/specialisation/b/etc/nixos-config-deploy
  for name in open shut child bare child/specialisation/b; do
    echo '/nix/store/x/bin/sops-install-secrets manifest' >"sys/$name/activate"
  done
  for name in open child; do printf '#!/bin/sh\necho "$0" >>"%s/opened"\n' "$WORK" >"sys/$name/etc/nixos-config-deploy/secrets-readable"; done
  for name in shut child/specialisation/b; do
    printf '#!/bin/sh\necho "No key of this host opens the secret file x.yaml." >&2\nexit 1\n' >"sys/$name/etc/nixos-config-deploy/secrets-readable"
  done
  chmod +x sys/{open,shut,child,child/specialisation/b}/etc/nixos-config-deploy/secrets-readable
  printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@"\n' >fakes/sudo
  chmod +x fakes/sudo
  for name in none:0 open:0 shut:89 child:89 bare:89; do
    status=0
    out=$(PATH=$WORK/fakes:$PATH check_secrets_open "$WORK/sys/${name%:*}" 2>&1) || status=$?
    if [[ $status != "${name#*:}" ]]; then
      echo "check_secrets_open of ${name%:*} exited $status: $out"
      return 1
    fi
    ((status == 0)) || [[ $out == *'Nothing on the target changed'* ]]
  done
  test "$(wc -l <opened)" = 2
  mkdir -p sys/b/etc/nixos-config-deploy
  printf '#!/bin/sh\necho "$@" >"%s/manifests"\n' "$WORK" >sys/b/etc/nixos-config-deploy/secrets-readable
  chmod +x sys/b/etc/nixos-config-deploy/secrets-readable
  local users=/nix/store/00000000000000000000000000000000-manifest-for-users.json
  local regular=/nix/store/11111111111111111111111111111111-manifest.json
  if PATH=$WORK/fakes:$PATH check_secrets_open "$WORK/sys/bare" 2>/dev/null; then return 1; fi
  printf '%s\n' "x/bin/sops-install-secrets $regular" "x/bin/sops-install-secrets -ignore-passwd $users" >sys/bare/activate
  PATH=$WORK/fakes:$PATH check_secrets_open "$WORK/sys/bare"
  test "$(<manifests)" = "$users $regular"
  echo '/nix/store/x-age/bin/age-keygen -o /var/lib/sops-nix/key.txt' >>sys/bare/activate
  PATH=$WORK/fakes:$PATH check_secrets_open "$WORK/sys/bare"
  test "$(<manifests)" = "--generates-key $users $regular"
  status=0
  out=$(PATH=$WORK/fakes:$PATH check_candidate "$WORK/sys/shut" test h 2>&1) || status=$?
  test "$status" = 89
  [[ $out == *'secret file x.yaml.'* ]]
}
fresh
run_case "an installer refuses a system whose secrets this host's keys do not open, or that does not bring the check" secrets_open
# The hourly install stops at its preflight on such a system: no pin, no
# transaction, no activation and no profile change. The same run without the
# marker goes on to pin the previous system, so the marker alone stops it.
# install runs outside any condition, with errexit, as the unit runs it.
layout_hourly_refused() {
  layout_system f
  printf 'kind=fixture\nhost=h\ndigest=0\n' >sys/f/etc/secrets-snapshot
  cat >fakes/nix <<SH
#!/usr/bin/env bash
if [[ \$1 == build ]]; then ln -sfnT "$WORK/sys/f" "$WORK/upgrade/built"; fi
echo "$WORK/sys/f"
SH
  printf '#!/usr/bin/env bash\necho 99999999999\n' >fakes/df
  printf '#!/usr/bin/env bash\nexit 0\n' >fakes/mountpoint
  chmod +x fakes/nix fakes/df fakes/mountpoint
  ln -sfnT "$WORK/sys/b" profiles/system
  sed -i 's/^boot_id=.*/boot_id=now/' upgrade/pending
  baseline() { echo baseline >>"$WORK/log"; }
  boot_matches() { return 1; }
  pin() {
    echo "pin $1" >>"$WORK/log"
    exit 9
  }
  local status
  set +e
  (
    set -e
    HOST=h revision=r PATH=$WORK/fakes:$PATH install
  ) 2>"$WORK/err"
  status=$?
  set -e
  test "$status" = 86
  grep -qx preflight upgrade/phase
  grep -qF "$WORK/sys/f/etc/secrets-snapshot" "$WORK/err"
  [[ $(<"$WORK/err") != *kind=* ]]
  test ! -e upgrade/transaction
  test ! -e log
  test "$(readlink profiles/system)" = "$WORK/sys/b"
  test "$(readlink run2/current-system)" = "$WORK/sys/b"
  rm sys/f/etc/secrets-snapshot
  set +e
  (
    set -e
    HOST=h revision=r PATH=$WORK/fakes:$PATH install
  )
  status=$?
  set -e
  rm fakes/df fakes/mountpoint
  test "$status" = 9
  grep -qx 'pin previous' log
}
fresh
run_case "an hourly install refuses a system built by the secrets snapshot layout before it changes anything" layout_hourly_refused
# An install of a revision with a lock stages once, gives the evaluation and the
# build the same input, and checks the system against the staged digest. Without
# a usable bundle it stops before Nix runs.
hourly_with_lock() {
  local LOCK='{"hosts":{"h":"d1"}}' status
  layout_system f
  printf 'kind=live\nhost=h\ndigest=d1\n' >sys/f/etc/secrets-snapshot
  cat >fakes/nix <<SH
#!/usr/bin/env bash
printf 'nix %s %s\n' "\$1" "\$(grep -o -- '--override-input secrets [^ ]*' <<<"\$*")" >>"$WORK/log"
if [[ \$1 == build ]]; then ln -sfnT "$WORK/sys/f" "$WORK/upgrade/built"; fi
echo "$WORK/sys/f"
SH
  printf '#!/usr/bin/env bash\necho 99999999999\n' >fakes/df
  printf '#!/usr/bin/env bash\nexit 0\n' >fakes/mountpoint
  chmod +x fakes/nix fakes/df fakes/mountpoint
  ln -sfnT "$WORK/sys/b" profiles/system
  sed -i 's/^boot_id=.*/boot_id=now/' upgrade/pending
  baseline() { :; }
  boot_matches() { return 1; }
  pin() { exit 9; }
  secrets_input() {
    echo "stage $(<"$1") $2" >>"$WORK/log"
    SECRETS_INPUT=(--override-input secrets "path:/staged") SECRETS_DIGEST=$digest
    return "$stage_status"
  }
  attempt() {
    rm -f log
    set +e
    (
      set -e
      HOST=h revision=r PATH=$WORK/fakes:$PATH install
    ) 2>"$WORK/err"
    status=$?
    set -e
  }
  local digest=d1 stage_status=42
  attempt
  test "$status" = 42
  test "$(<log)" = 'stage {"hosts":{"h":"d1"}} h'
  diff - upgrade/snapshot-failure <<<$'code=42\ndigest=d1'
  grep -q deliver-secrets err
  grep -qx snapshot upgrade/phase
  test -e upgrade/snapshot-wait
  test ! -e upgrade/transaction
  grep -qx 'Secrets snapshot: the bundle that this revision names has not been delivered (exit 42).' err
  # A new copy of the bundle does not help here.
  stage_status=41
  attempt
  test "$status" = 41
  if grep -q deliver-secrets err; then return 1; fi
  stage_status=0
  attempt
  test "$status" = 9
  test ! -e upgrade/snapshot-wait
  test ! -e upgrade/snapshot-failure
  diff - log <<'EOF'
stage {"hosts":{"h":"d1"}} h
nix eval --override-input secrets path:/staged
nix build --override-input secrets path:/staged
EOF
  digest=d2
  attempt
  test "$status" = 86
  rm fakes/df fakes/mountpoint
}
fresh
run_case "an hourly install of a revision with a lock stages once and stops without its bundle" hourly_with_lock
# The candidate's own Core check, the one its Home Manager activation runs
# first, as the user it names: here the user who runs the test, whom the real
# id names, not the fixture's.
real_id=$(type -aP id | grep -vxF "$work/id" | head -n 1)
core_check() {
  id() { "$real_id" "$@"; }
  user=$(id -un)
  mkdir -p sys/b/etc/nixos-config-deploy/core-check
  printf '#!/bin/sh\n%s\n' "$1" >"sys/b/etc/nixos-config-deploy/core-check/$user"
  chmod +x "sys/b/etc/nixos-config-deploy/core-check/$user"
}
core_refusal_defers() {
  cat >fakes/nix <<SH
#!/usr/bin/env bash
if [[ \$1 == build ]]; then ln -sfnT "$WORK/sys/b" "$WORK/upgrade/built"; fi
echo "$WORK/sys/b"
SH
  mkdir -p sys/b/bin
  printf '#!/usr/bin/env bash\n' >sys/b/bin/switch-to-configuration
  chmod +x fakes/nix sys/b/bin/switch-to-configuration
  rm upgrade/pending
  check_candidate() { :; }
  baseline() { :; }
  boot_matches() { return 0; }
  pin() {
    echo "pin $1" >>"$WORK/log"
    exit 9
  }
  local out status=0
  core_check 'echo "hc-serve-0123abcd: drain before changing Core builds" >&2; exit 1'
  out=$( (HOST=h revision=r PATH=$WORK/fakes:$PATH install) 2>&1) || status=$?
  test "$status" = 0
  grep -qx deferred upgrade/phase
  [[ $out == *"Core check. $user: hc-serve-0123abcd: drain before changing Core builds"* ]]
  test ! -e upgrade/transaction
  if grep -qs '^pin' log; then return 1; fi
  # A boot-only install leaves Core alone until the reboot, so the check does not hold it.
  boot_matches() { return 1; }
  status=0
  (HOST=h REBOOTS=true revision=r PATH=$WORK/fakes:$PATH install) >/dev/null 2>&1 || status=$?
  test "$status" = 9
  rm log
  boot_matches() { return 0; }
  core_check 'exit 0'
  status=0
  (HOST=h revision=r PATH=$WORK/fakes:$PATH install) >/dev/null 2>&1 || status=$?
  test "$status" = 9
  grep -qx 'pin previous' log
  rm -r sys/b/etc
}
fresh
run_case "a live install defers while the new system's Core check refuses" core_refusal_defers
# A live install on a host that reboots. The probe prints the file live-work, and
# "Core agent is working" unless it is asked only about work a switch would cut
# off. SECONDS is a plain variable here, so only a pause of the install's wait
# moves it on. A pause also logs its length and whether the install refuses
# managed starts meanwhile, and calls on_pause, which a case replaces. An
# install that goes on ends at its first pin with 9.
live_install_setup() {
  cat >fakes/nix <<SH
#!/usr/bin/env bash
if [[ \$1 == build ]]; then ln -sfnT "$WORK/sys/b" "$WORK/upgrade/built"; fi
echo "$WORK/sys/b"
SH
  mkdir -p sys/b/bin
  printf '#!/usr/bin/env bash\n' >sys/b/bin/switch-to-configuration
  printf '#!/usr/bin/env bash\n[[ $1 == live ]] || echo "Core agent is working"\ncat %q 2>/dev/null || true\n' "$WORK/live-work" >fakes/work
  chmod +x fakes/nix fakes/work sys/b/bin/switch-to-configuration
  rm upgrade/pending
  rm -f live-work run/nixos-upgrade-activating
  ln -sfnT "$WORK/sys/b" profiles/system
  check_candidate() { :; }
  baseline() { echo "baseline $(start_guard)" >>"$WORK/log"; }
  boot_matches() { return 0; }
  start_guard() {
    local marker=absent lock=free
    [[ ! -e $WORK/run/nixos-upgrade-activating ]] || marker=present
    flock -n "$WORK/run/nixos-upgrade-start.lock" true || lock=held
    echo "marker=$marker lock=$lock"
  }
  on_pause() { :; }
  unset SECONDS
  SECONDS=0
  sleep() {
    echo "pause $1 $(start_guard)" >>"$WORK/log"
    SECONDS=$((SECONDS + $1))
    on_pause
  }
  pin() {
    echo "pin $1 $(start_guard)" >>"$WORK/log"
    exit 9
  }
  core_check 'exit 0'
}
# Sets out and status.
live_install() {
  touch log
  set +e
  out=$(
    set -e
    HOST=h REBOOTS=true REBOOT_WORK=$WORK/fakes/work revision=r PATH=$WORK/fakes:$PATH install 2>&1
  )
  status=$?
  set -e
  rm -r sys/b/etc
}
live_install_went_on() {
  test "$status" = 9
  # The health baseline must describe the host after the wait, or the trial
  # checks services that ended or misses ones that started during it.
  test "$(tail -n 2 log)" = 'baseline marker=present lock=held
pin previous marker=present lock=held'
  if grep -q '^Activation postponed' <<<"$out"; then return 1; fi
}
# Deferred with this one message, which upgrade and install-report read.
live_install_deferred() {
  test "$status" = 0
  grep -qx deferred upgrade/phase
  test "$(grep '^Activation postponed' <<<"$out")" = "$1"
  test ! -e upgrade/transaction
  test ! -e run/nixos-upgrade-activating
  if grep -q '^pin' log; then return 1; fi
}
waited_to_limit() {
  test "$(awk '$1 == "pause" { total += $2 } END { print total }' log)" = 60
  test "$(grep -c '^Waiting up to 60 seconds' <<<"$out")" = 1
}
live_probe_scope() {
  local out status
  live_install_setup
  live_install
  live_install_went_on
  if grep -q '^pause' log; then return 1; fi
}
fresh
run_case "a live install on a host that reboots ignores working agents" live_probe_scope
live_wait_ends() {
  local out status
  live_install_setup
  echo "user unit short.service is running" >live-work
  on_pause() {
    if (($(grep -c '^pause' log) == 3)); then rm live-work; fi
  }
  live_install
  live_install_went_on
  test "$(grep '^pause' log | sort | uniq -c | xargs)" = "3 pause 2 marker=absent lock=free"
  test "$(grep '^Waiting' <<<"$out")" = "Waiting up to 60 seconds for running work to end: user unit short.service is running"
}
fresh
run_case "a live install waits for a short job and refuses no managed start meanwhile" live_wait_ends
live_wait_limit() {
  local out status
  live_install_setup
  echo "active factory scopes" >live-work
  live_install
  live_install_deferred "Activation postponed by the work probe or maintenance hold. active factory scopes"
  waited_to_limit
  if grep '^pause' log | grep -qv 'marker=absent lock=free'; then return 1; fi
}
fresh
run_case "a live install defers when work outlasts its wait" live_wait_limit
live_wait_late_work() {
  local out status
  live_install_setup
  cat >fakes/work <<SH
#!/usr/bin/env bash
if [[ -e $WORK/run/nixos-upgrade-activating && ! -e $WORK/late-work ]]; then
  touch $WORK/late-work
  echo "user unit late.service is running"
fi
SH
  live_install
  rm late-work
  live_install_went_on
  test "$(grep '^pause' log)" = "pause 2 marker=absent lock=free"
}
fresh
run_case "a live install lets managed starts go on when work began before its lock" live_wait_late_work
live_wait_start_lock() {
  local out status
  live_install_setup
  # A managed start holds the lock shared. The install inherits descriptor 7, so
  # a pause can end that start.
  exec 7<run/nixos-upgrade-start.lock
  flock -s 7
  live_install
  live_install_deferred "Activation postponed while a managed start holds the lock."
  waited_to_limit
  if grep '^pause' log | grep -qv 'marker=absent'; then return 1; fi
  rm log
  core_check 'exit 0'
  on_pause() { flock -u 7; }
  live_install
  live_install_went_on
  test "$(grep -c '^pause' log)" = 1
}
fresh
run_case "a live install waits for a managed start that holds the lock" live_wait_start_lock
live_wait_held_host() {
  local out status held
  live_install_setup
  echo "active factory scopes" >live-work
  for held in upgrade/maintenance run/nixos-upgrade-reboot; do
    core_check 'exit 0'
    touch "$held"
    live_install
    rm "$held"
    live_install_deferred "Activation postponed by the work probe or maintenance hold. active factory scopes"
    if grep -q '^pause' log; then return 1; fi
  done
  # A hold on an idle host defers too, and one that begins during a wait ends it.
  core_check 'exit 0'
  on_pause() { touch upgrade/maintenance; }
  live_install
  live_install_deferred "Activation postponed by the work probe or maintenance hold. active factory scopes"
  test "$(grep -c '^pause' log)" = 1
  rm live-work log
  core_check 'exit 0'
  live_install
  live_install_deferred "Activation postponed by the work probe or maintenance hold. "
  if grep -q '^pause' log; then return 1; fi
}
fresh
run_case "a live install defers at once under a maintenance hold or a pending reboot" live_wait_held_host
live_wait_failed_probe() {
  local out status
  live_install_setup
  printf '#!/usr/bin/env bash\nexit 1\n' >fakes/work
  live_install
  live_install_deferred "Activation postponed by the work probe or maintenance hold. "
  waited_to_limit
  rm log
  core_check 'exit 0'
  printf '#!/usr/bin/env bash\n[[ ! -e %q ]]\n' "$WORK/run/nixos-upgrade-activating" >fakes/work
  live_install
  live_install_deferred "Activation postponed by the work probe or maintenance hold. "
  waited_to_limit
  if grep '^pause' log | grep -qv 'marker=absent lock=free'; then return 1; fi
}
fresh
run_case "a live install never takes a failed work probe for an idle host" live_wait_failed_probe
deploy_core_refusal() {
  local remote out status=0
  remote=$(awk '/declare -f check_candidate check_esp_space/ { found = 1; next } found && /<<.REMOTE.$/ { on = 1; next } on && /^REMOTE$/ { exit } on { print }' "$deploy_script")
  mkdir -p bin4 home/.local/state/nixos-config-deploy/releases
  printf '#!/usr/bin/env bash\necho %s\n' "$WORK/sys/b" >bin4/nix
  printf '#!/usr/bin/env bash\nexec "$@"\n' >bin4/heavy
  printf '#!/usr/bin/env bash\nexit 0\n' >bin4/dix
  chmod +x bin4/nix bin4/heavy bin4/dix
  core_check 'echo "hc-serve-0123abcd: drain before changing Core builds" >&2; exit 1'
  out=$(printf 'check_candidate() { :; }\n%s\n%s\n%s\n' "$(declare -f id check_core)" "real_id=$real_id" "$remote" |
    HOME=$WORK/home PATH=$WORK/bin4:$PATH bash -s host .local/state/nixos-config-deploy/releases/r switch 2>&1) || status=$?
  test "$status" = 87
  [[ $out == *"$user: hc-serve-0123abcd: drain before changing Core builds"* ]]
  out=$(printf 'check_candidate() { :; }\n%s\n%s\n%s\n' "$(declare -f id check_core)" "real_id=$real_id" "$remote" |
    HOME=$WORK/home PATH=$WORK/bin4:$PATH bash -s host .local/state/nixos-config-deploy/releases/r boot 2>/dev/null)
  test "$(tail -n 1 <<<"$out")" = "$WORK/sys/b"
  rm -r sys/b/etc
}
fresh
run_case "a deploy that would activate stops with 87 while the new system's Core check refuses" deploy_core_refusal
# check_core as the hourly install runs it, as root through runuser, and as
# deploy.sh runs it, as the user itself: the check runs as its user, with that
# user's runtime directory and home. A user that the account lookup does not
# find is skipped only when /etc/passwd does not list it either.
core_check_accounts() {
  local uid home out status as_uid
  core_check 'exit 0'
  uid=$(id -u "$user")
  home=$(getent passwd "$user" | cut -d: -f6)
  core_check "if [ \"\$XDG_RUNTIME_DIR\" != /run/user/$uid ] || [ \"\$HOME\" != '$home' ]; then
  echo \"wrong environment: \$XDG_RUNTIME_DIR \$HOME\" >&2
  exit 1
fi
if [ -e '$WORK/core-refuses' ]; then
  read -r reason <'$WORK/core-refuses'
  echo \"\$reason\" >&2
  exit 1
fi"
  mkdir -p corebin
  cat >corebin/runuser <<SH
#!/usr/bin/env bash
[[ \$1 == -u && \$2 == "$user" && \$3 == -- ]] || { echo "runuser \$*" >&2; exit 1; }
echo "\$2" >>"$WORK/runuser.log"
shift 3
exec "\$@"
SH
  chmod +x corebin/runuser
  PATH=$WORK/corebin:$PATH
  id() { if [[ $* == -u ]]; then echo "$as_uid"; else "$real_id" "$@"; fi; }
  for as_uid in "$uid" 0; do
    check_core sys/b
    test ! -e runuser.log || [[ $as_uid == 0 ]]
    status=0
    echo "hc-serve-0123abcd: drain before changing Core builds" >core-refuses
    out=$(check_core sys/b) || status=$?
    rm core-refuses
    test "$status" = 1
    test "$out" = "$user: hc-serve-0123abcd: drain before changing Core builds"
  done
  test "$(paste -sd ' ' runuser.log)" = "$user $user"
  as_uid=$((uid + 1))
  status=0
  out=$(check_core sys/b) || status=$?
  test "$status" = 1
  test "$out" = "$user: the Core check cannot run as user $as_uid"
  as_uid=$uid
  mv "sys/b/etc/nixos-config-deploy/core-check/$user" sys/b/etc/nixos-config-deploy/core-check/core-check-absent
  printf '#!/usr/bin/env bash\nexit 2\n' >corebin/getent
  chmod +x corebin/getent
  check_core sys/b
  mv sys/b/etc/nixos-config-deploy/core-check/core-check-absent "sys/b/etc/nixos-config-deploy/core-check/$user"
  status=0
  out=$(check_core sys/b) || status=$?
  test "$status" = 1
  test "$out" = "$user: the account lookup found no such user, but /etc/passwd lists it"
  printf '#!/usr/bin/env bash\nexit 1\n' >corebin/getent
  status=0
  out=$(check_core sys/b) || status=$?
  test "$status" = 1
  test "$out" = "$user: the account lookup failed with exit 1"
  rm -r sys/b/etc corebin runuser.log
}
fresh
run_case "the Core check runs as its user, through runuser for root, and refuses an account lookup that /etc/passwd contradicts" core_check_accounts
lock_refusal_from_output() {
  mkdir -p sys/a/bin
  local out status
  for out in 'Could not acquire lock' 'Could not acquire lock - Resource temporarily unavailable' 'error: install failed'; do
    printf '#!/usr/bin/env bash\necho %q\nexit 11\n' "$out" >sys/a/bin/switch-to-configuration
    chmod +x sys/a/bin/switch-to-configuration
    status=0
    install_boot "$WORK/sys/a" >/dev/null || status=$?
    echo "$status" >>statuses
  done
  printf '#!/usr/bin/env bash\necho "error: install failed"\n' >sys/a/bin/switch-to-configuration
  status=0
  install_boot "$WORK/sys/a" >/dev/null 2>&1 || status=$?
  echo "$status" >>statuses
  test "$(paste -sd ' ' statuses)" = "75 1 1 82"
  eval "$(sed -n '/^make_default() {/,/^}/p' lifecycle)"
  newest_generation() { :; }
  local code
  for code in 75 82 1; do
    install_boot() { return "$code"; }
    out=0
    make_default "$WORK/sys/a" || out=$?
    echo "$out" >>made
  done
  test "$(paste -sd ' ' made)" = "75 1 1"
}
fresh
run_case "only switch-to-configuration's own lock refusal defers a boot entry install" lock_refusal_from_output
full_store_paths() {
  # shellcheck source=/dev/null
  . "$WORK/deploy-lib"
  local name=0123456789abcdfghijklmnpqrsvwxyz path
  printf 'version=1\nsystem=/nix/store/%s-nixos-system-a\ncapabilities=ssh\n' "$name" >accepted
  record_valid accepted
  for path in /nix/store/b "/nix/store/$name" "/nix/store/${name/0/e}-system" "/nix/store/$name-a/b"; do
    printf 'version=1\nsystem=%s\ncapabilities=ssh\n' "$path" >accepted
    if record_valid accepted; then return 1; fi
  done
  rm accepted
}
fresh
run_case "a record names a whole store path" full_store_paths
restore_exact() {
  printf 'version=1\nboot_id=earlier\n\n' >upgrade/pending
  printf 'version=1\nreason=r\n\n' >upgrade/hold
  cp upgrade/pending pending-before
  cp upgrade/hold hold-before
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  test ! -e upgrade/pending
  end_transaction
  cmp upgrade/pending pending-before
  cmp upgrade/hold hold-before
}
fresh
run_case "an override puts back each record byte for byte" restore_exact
committing_not_committed() {
  printf 'owner=deploy:release-1\noutcome=committed\n' >upgrade/settled
  touch upgrade/committing
  test "$(deploy_step hold release-1)" = held
  rm upgrade/committing
  test "$(deploy_step hold release-1)" = committed
}
fresh
run_case "a lost result whose committing marker remains is held, not committed" committing_not_committed

# Review round 9.
live_acceptance_required() {
  rm -f checked
  check_capabilities() { echo "$1" >>"$WORK/checked"; }
  local RECOVERY_UNITS="tailscaled.service sshd.service"
  rm upgrade/accepted upgrade/pending
  keeps_capabilities
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service\n' "$WORK/sys/a" >upgrade/accepted
  keeps_capabilities
  test "$(wc -l <checked)" = 2
  test "$(sed -n 1p checked)" = "tailscaled.service sshd.service ssh network"
  test "$(sed -n 2p checked)" = "tailscaled.service sshd.service ssh network"
  check_capabilities() {
    echo network; return 1
  }
  local status=0
  keeps_capabilities 2>/dev/null || status=$?
  test "$status" = 1
  # A live acceptance records the required checks with the accepted ones.
  check_capabilities() { :; }
  newest_generation() { :; }
  install_entries() { ln -sfnT "$1" "$WORK/profiles/system"; }
  loader_default() { echo "$WORK/sys/b"; }
  boot_matches() { :; }
  commit_boot "$WORK/sys/b" deploy r
  grep -qx "capabilities=tailscaled.service sshd.service ssh network" upgrade/accepted
}
fresh
run_case "a live switch, deploy or trial needs SSH and the network whatever the accepted record names" live_acceptance_required
intent_write_keeps_pending() {
  check_capabilities() { :; }
  rm upgrade/pending
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=none\nboot_id=now\n' "$WORK/sys/b" >upgrade/hold
  cat >fakes/mv <<SH
#!/usr/bin/env bash
for last; do :; done
[[ \$last != */upgrade/hold ]] || ! $real_grep -q '^fallback=writing' "\$2" || exit 1
exec $real_mv "\$@"
SH
  chmod +x fakes/mv
  make_default() { echo "make_default $1" >>"$WORK/log"; }
  local status=0
  PATH=$WORK/fakes:$PATH accept || status=$?
  unlock
  test "$status" = 2
  grep -qx 'check=none' upgrade/hold
  grep -qx 'fallback=loader' upgrade/hold
  if grep -qs make_default log; then return 1; fi
  rm fakes/mv
  accept
  grep -qx 'check=passed' upgrade/hold
  grep -qs "make_default $WORK/sys/b" log
}
fresh
run_case "a fallback install whose intent cannot be recorded stays pending" intent_write_keeps_pending
unresolved_pending_kept() {
  printf 'version=1\nsystem=%s\nboot_id=earlier\naccepted=%s\nsource=hourly\nrevision=r\n' "$WORK/sys/gone" "$WORK/sys/a" >upgrade/pending
  cp upgrade/pending pending-before
  ln -sfnT "$WORK/sys/a" profiles/system
  begin_transaction attempt "$WORK/sys/a" c "$WORK/sys/b" true
  test ! -e upgrade/pending
  end_transaction
  cmp upgrade/pending pending-before
}
fresh
run_case "an override puts back a staged record whose system does not exist" unresolved_pending_kept

# Review round 10.
admission_as_user() {
  {
    cat lifecycle
    sed -n '/^case \$1 in/,$p' "$OLDPWD/upgrade-lifecycle.sh"
  } >lifecycle-program
  sed -e "s|/var/lib/nixos-upgrade|$WORK/upgrade|" -e "s|/proc/sys/kernel/random/boot_id|$WORK/boot-id-now|" \
    -e "s|/sys/firmware/efi/efivars|$WORK/efivars|" -e "s|/run/booted-system|$WORK/run2/booted-system|g" \
    -e "s|/boot/|$WORK/boot/|g" -e "s|/etc/nixos-config-deploy/upgrade-lifecycle|$WORK/lifecycle-program|" \
    -e "s|store='\^/nix/store/[^']*'|store='^/'|" "$OLDPWD/lib/deploy-target.sh" >admission-lib
  grep -q "store='^/'" admission-lib
  mkdir -p sudo-bin
  # Only root reads the ESP; this sudo lets the program it runs read it.
  cat >sudo-bin/sudo <<'SH'
#!/usr/bin/env bash
[[ $1 == -n && ! -e $WORK/sudo-fails ]] || exit 1
shift
chmod 700 "$WORK/boot"
status=0
"$@" || status=$?
chmod 000 "$WORK/boot"
exit "$status"
SH
  chmod +x lifecycle-program sudo-bin/sudo
  local entries=boot/loader/entries counter=$WORK/fakes/bless-file
  admission() { BLESS_BOOT=$counter PATH=$WORK/sudo-bin:$PATH bash -c '. "$1"; upgrade_hold' _ "$WORK/admission-lib"; }
  rm upgrade/pending
  ln -sfnT "$WORK/sys/a" run2/booted-system
  touch "$entries/nixos-bbb+1-1.conf"
  chmod 000 boot
  [[ $(admission) == *"not checked yet"* ]]
  # Marking renames the entry and leaves LoaderBootCountPath as it was.
  chmod 700 boot
  mv "$entries/nixos-bbb+1-1.conf" "$entries/nixos-bbb.conf"
  chmod 000 boot
  if admission; then return 1; fi
  touch sudo-fails
  [[ $(admission) == *"not checked yet"* ]]
  rm sudo-fails
  # Without LoaderBootCountPath the entry systemd-boot selected decides.
  chmod 700 boot
  rm efivars/LoaderBootCountPath-*
  efivar LoaderEntrySelected nixos-bbb.conf
  mv "$entries/nixos-bbb.conf" "$entries/nixos-bbb+1-1.conf"
  chmod 000 boot
  [[ $(admission) == *"not checked yet"* ]]
  # A host whose loader counts no tries never holds on it.
  counter=
  if admission; then return 1; fi
  counter=$WORK/fakes/bless-file
  chmod 700 boot
  mv "$entries/nixos-bbb+1-1.conf" "$entries/nixos-bbb.conf"
  if admission; then return 1; fi
  # A running lifecycle from before boot-marked exits 64 and counts no boots;
  # any other failure holds.
  printf '#!/usr/bin/env bash\nexit 64\n' >lifecycle-program
  if admission; then return 1; fi
  printf '#!/usr/bin/env bash\nexit 1\n' >lifecycle-program
  [[ $(admission) == *"not checked yet"* ]]
}
fresh
run_case "a deploy user who cannot read the ESP is admitted once the boot is marked good, and held while it counts" admission_as_user
provenance_order() {
  local releases=home/.local/state/nixos-config-deploy/releases status=0
  mkdir -p "$releases"
  sed -e "s|/run/current-system|$WORK/run2/current-system|" -e "s|/var/lib/nixos-upgrade|$WORK/upgrade|" \
    -e "s|/proc/sys/kernel/random/boot_id|$WORK/boot-id-now|" "$OLDPWD/lib/running-revision.sh" >running-revision
  # shellcheck source=/dev/null
  . ./running-revision
  # A release record that is missing or incomplete is refused.
  deploy_step name rel-1 "$WORK/sys/b" "$WORK/$releases/gone.source" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  test ! -e "$releases/gone.source"
  printf 'dirty=true\n' >"$releases/partial.source"
  status=0
  deploy_step name rel-1 "$WORK/sys/b" "$WORK/$releases/partial.source" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  test "$(cat "$releases/partial.source")" = dirty=true
  # Each naming takes the next number of the host's sequence, whatever the
  # clock says.
  printf 'revision=abc\ndirty=true\naction=switch\nbranch=work\n' >"$releases/rel1.source"
  deploy_step name rel-1 "$WORK/sys/b" "$WORK/$releases/rel1.source"
  unlock
  grep -qx sequence=1 "$releases/rel1.source"
  test "$(HOME=$WORK/home running_revision)" = "abc true switch work"
  write_installed "$WORK/sys/b" def
  touch -d '-1 hour' upgrade/installed
  test "$(HOME=$WORK/home running_revision)" = "def false switch main"
  printf 'revision=ghi\ndirty=true\naction=test\nbranch=work\n' >"$releases/rel2.source"
  deploy_step name rel-2 "$WORK/sys/b" "$WORK/$releases/rel2.source"
  unlock
  touch -d '-2 hours' "$releases/rel2.source"
  test "$(HOME=$WORK/home running_revision)" = "ghi true test work"
  # A test deploy names nothing after a reboot, and a release nothing once
  # its rollback restored the previous system.
  echo later >boot-id-now
  test "$(HOME=$WORK/home running_revision)" = "def false switch main"
  echo now >boot-id-now
  deploy_step abort rel-2 "$WORK/$releases/rel2.source" "$WORK/sys/b"
  unlock
  test "$(HOME=$WORK/home running_revision)" = "def false switch main"
}
fresh
run_case "the host's sequence orders the records that name the running system, and a rolled back or earlier-boot test names nothing" provenance_order
intent_sync_restored() {
  check_capabilities() { :; }
  rm upgrade/pending
  printf 'version=1\nreason=fallback-boot\ncandidate=c\ntarget=%s\nattempt=used\nfallback=loader\ncheck=none\nboot_id=now\n' "$WORK/sys/b" >upgrade/hold
  local real_sync status=0
  real_sync=$(command -v sync)
  cat >fakes/sync <<SH
#!/usr/bin/env bash
[[ \$1 != $WORK/upgrade ]] || ! $real_grep -q '^fallback=writing' $WORK/upgrade/hold || exit 1
exec $real_sync "\$@"
SH
  chmod +x fakes/sync
  make_default() { echo "make_default $1" >>"$WORK/log"; }
  PATH=$WORK/fakes:$PATH accept 2>/dev/null || status=$?
  unlock
  test "$status" = 2
  grep -qx 'fallback=loader' upgrade/hold
  grep -qx 'check=none' upgrade/hold
  if grep -qs make_default log; then return 1; fi
  # When the previous value cannot be put back either, the host holds.
  cat >fakes/mv <<SH
#!/usr/bin/env bash
for last; do :; done
[[ \$last != */upgrade/hold ]] || $real_grep -q '^fallback=writing' "\$2" || exit 1
exec $real_mv "\$@"
SH
  chmod +x fakes/mv
  status=0
  PATH=$WORK/fakes:$PATH accept 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  grep -qx 'fallback=writing' upgrade/hold
  grep -qx 'check=none' upgrade/hold
  if grep -qs make_default log; then return 1; fi
  # A put-back whose directory sync fails holds too, and checks nothing.
  rm fakes/mv
  sed -i 's/^fallback=.*/fallback=loader/' upgrade/hold
  touch sync-fails
  cat >fakes/sync <<SH
#!/usr/bin/env bash
[[ \$1 != $WORK/upgrade || ! -e $WORK/sync-fails ]] || exit 1
exec $real_sync "\$@"
SH
  status=0
  PATH=$WORK/fakes:$PATH accept 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  grep -qx 'check=none' upgrade/hold
  if grep -qs make_default log; then return 1; fi
  if grep -qs '^good while' log; then return 1; fi
  rm fakes/sync sync-fails
}
fresh
run_case "a fallback intent whose directory sync fails puts the previous value back, or holds without a check" intent_sync_restored

# Review round 11.
offline_trial() {
  check_capabilities() { :; }
  activate() { ln -sfnT "$1" "$WORK/run2/current-system"; }
  systemctl() { [[ $1 == is-active ]]; }
  mkdir -p upgrade/baseline
  touch upgrade/baseline/tailscaled.service upgrade/baseline/network upgrade/baseline/session
  printf '#!/usr/bin/env bash\necho "{\\"BackendState\\":\\"Starting\\"}"\n' >fakes/tailscale
  printf '#!/usr/bin/env bash\nexit 0\n' >fakes/ip
  chmod +x fakes/tailscale fakes/ip
  # An offline host whose route went away with the activation keeps the trial.
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH trial "$WORK/sys/a"
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH probe restore
  # Any other host still needs the tailnet it had.
  if PATH=$WORK/fakes:$PATH probe restore; then return 1; fi
  rm fakes/tailscale fakes/ip
}
fresh
run_case "an offline host's trial and restore do not need the tailnet without a route" offline_trial
trial_records_checks() {
  check_capabilities() { :; }
  activate() { ln -sfnT "$1" "$WORK/run2/current-system"; }
  systemctl() { [[ $1 == is-active ]]; }
  unset -f capabilities
  eval "$(sed -n '/^capabilities() {/,/^}/p' lifecycle)"
  mkdir -p upgrade/baseline
  : >upgrade/baseline/session
  printf '#!/usr/bin/env bash\necho "{\\"BackendState\\":\\"Running\\"}"\n' >fakes/tailscale
  printf '#!/usr/bin/env bash\necho "default via 192.0.2.1 dev eth0"\n' >fakes/ip
  chmod +x fakes/tailscale fakes/ip
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH trial "$WORK/sys/a"
  grep -qx invocation=attempt upgrade/trial-checks
  [[ " $(get trial-checks passed) " == *" tailscaled.service "* && " $(get trial-checks passed) " == *" network "* ]]
  # Without a route the trial skips the network, which then proves nothing.
  printf '#!/usr/bin/env bash\nexit 0\n' >fakes/ip
  OFFLINE_BOOTS=true PATH=$WORK/fakes:$PATH trial "$WORK/sys/a"
  [[ " $(get trial-checks passed) " != *" network "* ]]
  rm fakes/tailscale fakes/ip
}
fresh
run_case "a trial records the checks that passed, leaving out a skipped one" trial_records_checks
retire_needs_restore() {
  local releases=home/.local/state/nixos-config-deploy/releases status=0
  mkdir -p "$releases"
  printf 'revision=r\ndirty=true\naction=switch\nbranch=work\nsystem=%s\n' "$WORK/sys/b" >"$releases/rel.source"
  echo "deploy:rel-1 $WORK/sys/a $WORK/sys/b $WORK/sys/a - now" >upgrade/transaction
  # The rollback retires its release only once the previous system runs.
  deploy_step abort rel-1 "$WORK/$releases/rel.source" "$WORK/sys/a" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  test -e upgrade/transaction
  if grep -q '^retired=' "$releases/rel.source"; then return 1; fi
  # A retirement that cannot be written keeps the transaction, which holds.
  ln -sfnT "$WORK/sys/a" run2/current-system
  mkdir "$releases/dir.source"
  status=0
  deploy_step abort rel-1 "$WORK/$releases/dir.source" "$WORK/sys/a" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  test -e upgrade/transaction
  [[ $(upgrade_hold) == *"interrupted install"* ]]
  deploy_step abort rel-1 "$WORK/$releases/rel.source" "$WORK/sys/a"
  unlock
  grep -qx retired=1 "$releases/rel.source"
  test ! -e upgrade/transaction
}
fresh
run_case "a rollback retires its release only once the previous system runs, and holds when it cannot" retire_needs_restore
installed_before_report() {
  check_capabilities() { :; }
  printf '#!/usr/bin/env bash\necho "report $1" >>%s/log\n' "$WORK" >fakes/report
  chmod +x fakes/report
  write_installed() { return 1; }
  local status=0
  INSTALL_REPORT=$WORK/fakes/report accept 2>/dev/null || status=$?
  unlock
  test "$status" = 2
  test -e upgrade/pending
  if grep -qs '^report' log; then return 1; fi
  unset -f write_installed
  eval "$(sed -n '/^write_installed() {/,/^}/p' lifecycle)"
  INSTALL_REPORT=$WORK/fakes/report accept
  grep -qx 'report installed' log
  grep -qx "system=$WORK/sys/b" upgrade/installed
  grep -qx "system=$WORK/sys/b" upgrade/accepted
}
fresh
run_case "an install whose record cannot be written stays staged and reports nothing" installed_before_report
boot_records_checks() {
  check_capabilities() { :; }
  capabilities() { echo "tailscaled.service gpu"; }
  accept
  unlock
  grep -qx "system=$WORK/sys/b" upgrade/boot-checks
  grep -qx 'passed=tailscaled.service gpu' upgrade/boot-checks
}
fresh
run_case "an accepted boot records the checks that passed" boot_records_checks
complete_release() {
  local releases=home/.local/state/nixos-config-deploy/releases status=0
  mkdir -p "$releases"
  # Without dirty= the hourly condition would read the wrong fields.
  printf 'revision=r\naction=switch\nbranch=main\n' >"$releases/rel.source"
  deploy_step name rel-1 "$WORK/sys/b" "$WORK/$releases/rel.source" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  if grep -q '^system=' "$releases/rel.source"; then return 1; fi
  printf 'revision=r\ndirty=false\ndirty=true\naction=switch\nbranch=main\n' >"$releases/twice.source"
  status=0
  deploy_step name rel-1 "$WORK/sys/b" "$WORK/$releases/twice.source" 2>/dev/null || status=$?
  unlock
  test "$status" = 1
  # Promotion recreates no record.
  local remote
  remote=$(awk '/declare -f release_complete/ { found = 1; next } found && /<<.REMOTE.$/ { on = 1; next } on && /^REMOTE$/ { exit } on { print }' "$deploy_script")
  mkdir -p home/.local/state/nixos-config-deploy/releases/gone
  status=0
  printf '%s\n%s\n' "$(declare -f release_complete)" "$remote" |
    HOME=$WORK/home bash -s .local/state/nixos-config-deploy/releases/gone "$WORK/sys/b" 2>/dev/null || status=$?
  test "$status" = 1
  test ! -e "$releases/gone.source"
}
fresh
run_case "a release record without every field the hourly install reads is neither named nor promoted" complete_release

# The lag record (note_lag). Each evaluation of a validated main records its
# output, also when the run then defers. The time the host fell behind
# outlasts new outputs and commits that keep the output, and ends only while
# the newest output is both the accepted and the running system.
lag_setup() {
  date() { echo "$clock"; }
  mkdir -p sys/c sys/d sys/e
  cat >fakes/nix <<SH
#!/usr/bin/env bash
[[ \$1 != build ]] || exit 1
cat "$WORK/evaluates"
SH
  chmod +x fakes/nix
  rm upgrade/pending
  evaluate() {
    clock=$1
    echo "$3" >evaluates
    # The output failed before, so the run defers it right after the evaluation.
    echo "$((clock - 10)) $3" >upgrade/rejected
    (HOST=h revision=$2 PATH=$WORK/fakes:$PATH install)
    grep -qx skipped-rejected upgrade/phase
  }
  # A switch, a deploy or a boot check accepts a system that runs.
  switch_to() {
    clock=$1
    ln -sfnT "$WORK/sys/$2" run2/current-system
    publish_accepted "$WORK/sys/$2" deploy r
  }
}
lag_record() {
  local clock
  lag_setup
  echo r1 >upgrade/eligible
  evaluate 100 r1 "$WORK/sys/c"
  grep -qx behind_since=100 upgrade/newest
  test "$(upgrade_lag 160 "$WORK/sys/b")" = 60
  echo r2 >upgrade/eligible
  evaluate 200 r2 "$WORK/sys/d"
  grep -qx behind_since=100 upgrade/newest
  grep -qx "target=$WORK/sys/d" upgrade/newest
  switch_to 300 d
  grep -qx behind_since=0 upgrade/newest
  grep -qx time=200 upgrade/newest
  test "$(upgrade_lag 310 "$WORK/sys/d")" = 0
  # A new output starts a lag, and a commit that keeps the output changes nothing.
  echo r3 >upgrade/eligible
  evaluate 500 r3 "$WORK/sys/e"
  echo r4 >upgrade/eligible
  evaluate 600 r4 "$WORK/sys/e"
  grep -qx behind_since=500 upgrade/newest
  test "$(upgrade_lag 700 "$WORK/sys/d")" = 200
}
fresh
run_case "the lag runs from the first evaluation whose output the host lacks until it has the newest output" lag_record
lag_after_acceptance() {
  local clock
  lag_setup
  echo r1 >upgrade/eligible
  evaluate 100 r1 "$WORK/sys/c"
  # A deploy of the newest output ends a long lag, and a later deploy of
  # another system starts a new one instead of bringing the old one back.
  switch_to 176000 c
  test "$(upgrade_lag 176010 "$WORK/sys/c")" = 0
  switch_to 176020 d
  test "$(upgrade_lag 176030 "$WORK/sys/d")" = 10
  # Moving away from the newest output starts the lag at once.
  switch_to 176100 c
  switch_to 176200 e
  test "$(upgrade_lag 176250 "$WORK/sys/e")" = 50
  # A lag record that cannot be written leaves the acceptance as it was, even
  # when its warning cannot be printed.
  mkdir upgrade/newest.new
  switch_to 176300 c 2>&-
  grep -qx "system=$WORK/sys/c" upgrade/accepted
  rmdir upgrade/newest.new
}
fresh
run_case "a change of the accepted system starts or ends the lag at once" lag_after_acceptance
lag_running_system() {
  local clock
  lag_setup
  echo r1 >upgrade/eligible
  switch_to 100 c
  evaluate 200 r1 "$WORK/sys/c"
  grep -qx behind_since=0 upgrade/newest
  # An older generation booted by hand runs while the newest output stays
  # accepted: the boot check, which its timer runs every 15 minutes, starts
  # the lag.
  ln -sfnT "$WORK/sys/a" run2/current-system
  test "$(upgrade_lag 250 "$WORK/sys/a")" = 0
  clock=300
  accept || true
  unlock
  grep -qx behind_since=300 upgrade/newest
  test "$(upgrade_lag 400 "$WORK/sys/a")" = 100
  # A trial, or a staged boot, of the newest output that is not accepted yet
  # is still behind.
  printf 'version=1\nsystem=%s\ncapabilities=tailscaled.service\n' "$WORK/sys/a" >upgrade/accepted
  ln -sfnT "$WORK/sys/c" run2/current-system
  clock=500
  accept || true
  unlock
  grep -qx behind_since=300 upgrade/newest
  test "$(upgrade_lag 600 "$WORK/sys/c")" = 300
  switch_to 700 c
  test "$(upgrade_lag 800 "$WORK/sys/c")" = 0
}
fresh
run_case "the lag counts until the newest output is the running system as well as the accepted one" lag_running_system
lag_lock_optional() {
  local clock real_flock start
  lag_setup
  echo r1 >upgrade/eligible
  real_flock=$(command -v flock)
  # An hourly install whose own lock works; only the record's acquisition
  # (flock -w) fails, and the run goes on to its deferral.
  mkdir -p flock-fails
  cat >flock-fails/flock <<SH
#!/usr/bin/env bash
echo "flock \$*" >>"$WORK/log"
[[ \$1 != -w ]] || exit 1
exec $real_flock "\$@"
SH
  chmod +x flock-fails/flock
  PATH=$WORK/flock-fails:$PATH evaluate 100 r1 "$WORK/sys/c" 2>/dev/null
  grep -qx 'flock 9' log
  grep -qx 'flock -w 10 9' log
  test ! -e upgrade/newest
  # Only the record's acquisition meets a lock that another process holds for
  # 15 seconds, and gives it up sooner.
  cat >flock-fails/flock <<SH
#!/usr/bin/env bash
if [[ \$1 == -w ]]; then
  lock=\$(readlink /proc/self/fd/9)
  $real_flock "\$lock" sleep 15 &
  until ! $real_flock -n "\$lock" true; do sleep 0.1; done
fi
exec $real_flock "\$@"
SH
  start=$SECONDS
  PATH=$WORK/flock-fails:$PATH evaluate 200 r1 "$WORK/sys/c" 2>/dev/null
  ((SECONDS - start < 14))
  test ! -e upgrade/newest
  "$real_flock" upgrade/lifecycle.lock true
}
fresh
run_case "a failed or busy lock skips the lag record and never stops the install" lag_lock_optional
lag_manual_unvalidated() {
  local clock status=0
  lag_setup
  echo r1 >upgrade/eligible
  evaluate 100 r1 "$WORK/sys/c"
  cp upgrade/newest newest-before
  # A manual upgrade of a main without a validation evaluates a new output,
  # takes the full path and fails its build.
  echo attempt >upgrade/manual
  clock=200
  echo "$WORK/sys/d" >evaluates
  # Under ||, errexit would not end the run at its failed build.
  set +e
  (set -e && HOST=h revision=r2 PATH=$WORK/fakes:$PATH install) 2>/dev/null
  status=$?
  set -e
  test "$status" != 0
  grep -qx build upgrade/phase
  cmp upgrade/newest newest-before
}
fresh
run_case "a manual upgrade of a main without a validation keeps the lag record" lag_manual_unvalidated

if ((${#failures[@]})); then
  printf 'failed: %s\n' "${failures[@]}" >&2
  exit 1
fi
