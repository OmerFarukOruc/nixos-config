#!/usr/bin/env bash
# Exercise both producers and the delivery command without talking to a host or GitHub.
set -euo pipefail
cd "$(dirname "$0")"
export HOME
HOME=$(mktemp -d)
trap 'rm -rf -- "$HOME"' EXIT
real_date=$(command -v date)
export PATH="$HOME:$PATH" HOST=test SSH_LOGIN=test@test APP_ID_FILE="$HOME/key" KEY_FILE="$HOME/key" VALUES_FILE="$HOME/values"
export INSTALL_REPORT="$HOME/install-report" MONITOR_INVOCATION_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export SECRETS_LIB=$PWD/lib/secrets-input.sh
echo dummy >"$KEY_FILE"
echo private-unit >"$VALUES_FILE"
for script in install-report upgrade-failed; do
  sed "s|/var/lib/nixos-upgrade|$HOME/state|g; s|/run/current-system|$HOME/current|g; s|/run/booted-system|$HOME/booted|g; s|/nix/var/nix/profiles/system|$HOME/profile|g" "$script.sh" >"$HOME/$script"
  chmod +x "$HOME/$script"
done
mkdir "$HOME/state" "$HOME/current" "$HOME/booted"
ln -s "$HOME/current" "$HOME/profile"
export RECOVERY_UNITS="sshd.service tailscaled.service"
touch "$HOME/current"/{kernel,initrd,kernel-modules}
for part in kernel initrd kernel-modules; do ln -s "$HOME/current/$part" "$HOME/booted/$part"; done
ln -sfn "$HOME/current/initrd" "$HOME/booted/kernel"
cat >"$HOME/gh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ -e $HOME/online ]] || exit 1
case "$1 $2" in
  'issue list' | 'api repos/'*'issues?state=open'*)
    if [[ -f $HOME/stale-closed || ( -f $HOME/issue && ! -f $HOME/stale ) ]]; then echo 42; fi ;;
  'api repos/'*'/issues/999') echo 'HTTP/2.0 410 Gone'; exit 1 ;;
  'api repos/'*'/issues/42') printf 'HTTP/2.0 200 OK\r\n\r\n'; if [[ -f $HOME/issue ]]; then echo open; else echo closed; fi ;;
  'issue create')
    [[ ! -f $HOME/issue ]]
    printf '%s\n' "$@" >"$HOME/issue"
    echo create >>"$HOME/actions"
    if [[ -e $HOME/stale ]]; then echo https://github.com/OmerFarukOruc/nixos-config/issues/42; exit 0; fi
    exit 1 ;; # GitHub accepted the request but the response was lost.
  'issue view') if [[ -f $HOME/issue ]]; then sed 's/$/\r/' "$HOME/issue"; else cat "$HOME/closed"; fi ;;
  'api '*) cat "$HOME/comments" ;;
  'issue comment')
    printf '%s\n' "$@" >>"$HOME/comments"
    echo comment >>"$HOME/actions"
    if [[ ! -e $HOME/lost ]]; then touch "$HOME/lost"; exit 1; fi ;;
  'issue close') echo close >>"$HOME/actions"; mv "$HOME/issue" "$HOME/closed" ;;
  'label create' | 'issue edit') ;;
  *) exit 2 ;;
esac
EOF
for tool in gh-token gitleaks; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/$tool"
done
cat >"$HOME/journalctl" <<'EOF'
#!/usr/bin/env bash
cat "$HOME/journal" 2>/dev/null || true
EOF
# The clock of both scripts, so each step happens after the one before.
cat >"$HOME/date" <<EOF
#!/usr/bin/env bash
if [[ \$1 == +%s ]]; then cat "\$HOME/clock"; else exec $real_date "\$@"; fi
EOF
"$real_date" +%s >"$HOME/clock"
cat >"$HOME/systemctl" <<'EOF'
#!/usr/bin/env bash
case "$1 ${3:-}" in
  'is-active sshd.service') [[ -e $HOME/ready ]] ;;
  'is-active tailscaled.service') ;;
  is-active*) exit 3 ;;
  'show '*) echo inactive ;;
esac
EOF
chmod +x "$HOME"/{gh,gh-token,gitleaks,journalctl,date,systemctl}

# The admission of a run (upgrade-condition.sh) of the main of a local
# repository that validated.
# A push hook exports the caller's repository, which git init would make bare.
while read -r name; do unset "$name"; done < <(git rev-parse --local-env-vars)
git init -q -b main "$HOME/origin"
git -C "$HOME/origin" -c user.name=test -c user.email=test@example.invalid commit -qm fixture --allow-empty
main=$(git -C "$HOME/origin" rev-parse HEAD)
sed "s|/var/lib/nixos-upgrade|$HOME/state|g; s|/proc/meminfo|$HOME/memory|" upgrade-condition.sh >"$HOME/condition"
sed "s|/var/lib/nixos-upgrade|$HOME/state|g; s|/proc/sys/kernel/random/boot_id|$HOME/boot-id|; s|/sys/firmware/efi/efivars|$HOME/no-efivars|; s|/etc/nixos-config-deploy/upgrade-lifecycle|$HOME/no-lifecycle|" \
  lib/deploy-target.sh >"$HOME/deploy-lib"
echo 'running_revision() { echo "unknown false switch main"; }; install_skip_cause() { return 1; }' >"$HOME/revision"
echo 'MemAvailable: 20480000 kB' >"$HOME/memory"
echo boot >"$HOME/boot-id"
jq -n --arg sha "$main" '{workflow_runs:[{head_sha:$sha,head_branch:"main",conclusion:"success",event:"push",path:".github/workflows/validate.yml"}]}' >"$HOME/response"
cat >"$HOME/curl" <<'EOF'
#!/usr/bin/env bash
cat "$HOME/response"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/mountpoint"
printf '#!/usr/bin/env bash\necho 9999999\n' >"$HOME/df"
chmod +x "$HOME"/{curl,mountpoint,df}
export REPOSITORY="$HOME/origin" DEPLOY_HOME=$HOME DEPLOY_LIB=$HOME/deploy-lib RUNNING_REVISION_LIB=$HOME/revision
admits() {
  bash "$HOME/condition" >/dev/null && [[ $(<"$HOME/state/candidate") == "$main" ]]
}
touch "$HOME/comments"

tick() {
  echo "$(($(<"$HOME/clock") + ${1:-60}))" >"$HOME/clock"
}

# An hourly install of a revision, as install-report sees it afterwards: one
# whose run passed its activation and health checks (trial), one that only
# built and staged it (build), or the boot check of a staged system (boot).
# A trial or a boot check records the checks named in $3 passing.
installs() {
  local revision=$1 id=install-$RANDOM$RANDOM
  tick
  echo "revision=$revision" >"$HOME/state/installed"
  echo "$(<"$HOME/clock") $revision build $id" >>"$HOME/state/events"
  case $2 in
    trial)
      echo "$(<"$HOME/clock") $revision health $id" >>"$HOME/state/events"
      printf 'version=1\ninvocation=%s\npassed=%s\ntime=%s\n' "$id" "${3:-}" "$(<"$HOME/clock")" >"$HOME/state/trial-checks"
      INVOCATION_ID=$id install-report installed
      ;;
    build) INVOCATION_ID=$id install-report installed ;;
    boot)
      printf 'version=1\nsystem=%s\ncapabilities=ssh\nsource=boot\nrevision=%s\ntime=%s\n' \
        "$HOME/current" "$revision" "$(<"$HOME/clock")" >"$HOME/state/accepted"
      printf 'version=1\nsystem=%s\npassed=%s\ntime=%s\n' "$HOME/current" "${3:-}" "$(<"$HOME/clock")" >"$HOME/state/boot-checks"
      INVOCATION_ID=accept-$id install-report installed
      ;;
  esac
}

fails() {
  tick
  echo "$1" >"$HOME/state/candidate"
  upgrade-failed
}

candidate=$(printf '1%.0s' {1..40})
fixed=$(printf '2%.0s' {1..40})
echo "$candidate" >"$HOME/state/candidate"
echo rolled-back >"$HOME/state/phase"
echo activation >"$HOME/state/failed-phase"
printf '%s\n' private-unit.service example.service >"$HOME/state/failed-units"
echo "switching to system configuration" >"$HOME/journal"
upgrade-failed
upgrade-failed
test -s "$HOME/state/failed"
compgen -G "$HOME/state/outbox/*.json" >/dev/null || {
  echo "No durable failure after two attempts" >&2; exit 1
}
echo "$fixed" >"$HOME/state/candidate"
installs "$fixed" trial
ln -sfn "$HOME/current/kernel" "$HOME/booted/kernel"
installs "$fixed" trial
if install-report drain; then exit 1; fi
touch "$HOME/online"
if install-report drain; then exit 1; fi
grep -Fq "$candidate" "$HOME/issue"
grep -Fq example.service "$HOME/issue"
if grep -Eq 'private-unit|nixos-upgrade[.]service|keeps running' "$HOME/issue"; then exit 1; fi
install-report drain
diff -u <(echo create) "$HOME/actions"
touch "$HOME/ready"
installs "$fixed" trial
if install-report drain; then exit 1; fi
install-report drain
install-report drain
grep -Fq "$fixed" "$HOME/comments"
diff -u <(printf 'create\ncomment\nclose\n') "$HOME/actions"

# Recover before the first successful contact with GitHub.
mv "$HOME/online" "$HOME/offline"
mv "$HOME/comments" "$HOME/previous"
echo "$candidate" >"$HOME/state/candidate"
touch "$HOME/comments"
upgrade-failed
installs "$fixed" trial
installs "$fixed" trial
mv "$HOME/offline" "$HOME/online"
touch "$HOME/stale"
install-report drain
diff -u <(printf 'create\ncomment\nclose\ncreate\ncomment\nclose\n') "$HOME/actions"

# An unavailable local spool must not block a new revision or silence its popup.
cat >"$HOME/dbus-send" <<'EOF'
#!/usr/bin/env bash
echo "$*" >"$HOME/popup"
EOF
chmod +x "$HOME/dbus-send"
echo "$fixed" >"$HOME/state/candidate"
tick 30000
upgrade-failed
if POPUP_HOST=test INSTALL_REPORT=false upgrade-failed; then exit 1; fi
test -s "$HOME/popup"
[[ $(<"$HOME/state/failed") != "$fixed" ]]

# A deleted issue must not strand the next failure behind a stale number.
echo 999 >"$HOME/state/reported"
upgrade-failed
install-report drain
test -s "$HOME/issue"
grep -Fq "$fixed" "$HOME/issue"

# A stale list can still return the issue just closed by this drain.
touch "$HOME/stale-closed"
installs "$fixed" trial
upgrade-failed
install-report drain
test -s "$HOME/issue"
diff -u <(printf 'comment\nclose\ncreate\n') <(tail -3 "$HOME/actions")

bad=$HOME/state/outbox/00000000000000000001-bad.json
echo '{"mode":"failed","title":"","body":"bad","id":"bad"}' >"$bad"
install-report drain
test -s "$bad.rejected"

# Preflight fails before a trial can record failed units.
echo preflight >"$HOME/state/phase"
rm "$HOME/state/failed-phase" "$HOME/state/failed-units"
echo "ESP has insufficient space" >"$HOME/journal"
upgrade-failed
upgrade-failed
grep -Fq 'ESP has insufficient space' "$HOME"/state/outbox/*.json

# Each case below starts from an empty state directory, with the active
# system booted, and checks what the producers queue.
failures=0
expect() {
  if ! "$@"; then
    echo "FAIL ($case): $*" >&2
    failures=$((failures + 1))
  fi
}
fresh() {
  case=$1
  rm -rf "$HOME/state" "$HOME/booted" "$HOME"/{issue,closed,stale,stale-closed,online}
  mkdir "$HOME/state"
  ln -s "$HOME/current" "$HOME/booted"
  : >"$HOME/comments"
  : >"$HOME/actions"
}
queued() {
  local event
  for event in "$HOME"/state/outbox/*.json; do
    [[ ! -e $event ]] || jq -r .mode "$event"
  done | paste -sd ' '
}
is() {
  [[ $1 == "$2" ]]
}
queued_as() {
  jq -e "$1" "$HOME"/state/outbox/*.json >/dev/null
}
legacy() {
  mkdir -p "$HOME/state/outbox"
  jq -n --arg mode "$1" --arg body "$2" --arg id "legacy-$1" '{mode:$mode, title:"t", body:$body, id:$id}' \
    >"$HOME/state/outbox/0000000000000000000$3-legacy.json"
}
accepted_by_boot() {
  tick
  printf 'version=1\nsystem=%s\ncapabilities=ssh\nsource=boot\nrevision=%s\ntime=%s\n' \
    "$HOME/current" "$1" "$(<"$HOME/clock")" >"$HOME/state/accepted"
  printf 'version=1\nsystem=%s\npassed=%s\ntime=%s\n' "$HOME/current" "$2" "$(<"$HOME/clock")" >"$HOME/state/boot-checks"
  echo "$(<"$HOME/clock") $1 accepted accept-$RANDOM" >>"$HOME/state/events"
}
A=$(printf 'a%.0s' {1..40}) B=$(printf 'b%.0s' {1..40}) C=$(printf 'c%.0s' {1..40}) D=$(printf 'd%.0s' {1..40})
step="error: builder for '/nix/store/$(printf '0%.0s' {1..32})-step-1.drv' failed with exit code 1"

fresh 'a failed check needs that check to pass again'
echo rolled-back >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'These required checks, or checks the accepted system passed, fail now: ssh' >"$HOME/journal"
fails "$A"
fails "$A"
expect is "$(queued)" failed
expect queued_as '.class == "health" and .needs == "cap:ssh health"'
installs "$B" build
installs "$B" boot
expect is "$(queued)" failed
mkdir "$HOME/state/baseline"
touch "$HOME/state/baseline/ssh"
installs "$C" trial
expect is "$(queued)" 'failed installed'

fresh 'a health step that skipped the failed check proves nothing'
echo rolled-back >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'These session services broke after the switch: foo.service' >"$HOME/journal"
fails "$A"
fails "$A"
mkdir "$HOME/state/baseline"
: >"$HOME/state/baseline/session"
installs "$B" trial
expect is "$(queued)" failed
echo foo.service >"$HOME/state/baseline/session"
installs "$C" trial
expect is "$(queued)" 'failed installed'

fresh 'commits failing on the same build step reach the limit'
echo build >"$HOME/state/phase"
echo "$step" >"$HOME/journal"
fails "$A"
expect is "$(queued)" ''
fails "$B"
fails "$C"
expect is "$(cat "$HOME/state/failed" 2>/dev/null)" "$C"
expect is "$(queued)" 'failed failed'
# A changed derivation is another step, so it gets its retry.
echo "error: builder for '/nix/store/$(printf '1%.0s' {1..32})-step-1.drv' failed with exit code 1" >"$HOME/journal"
fails "$D"
expect is "$(queued)" 'failed failed'
# A later install closes a build failure.
installs "$D" build
expect is "$(queued)" 'failed failed installed'

fresh 'a check reaches the limit whatever its text'
echo rolled-back >"$HOME/state/phase"
echo activation >"$HOME/state/failed-phase"
printf '%s\n' 'foo\x2dbar.service' >"$HOME/state/failed-units"
fails "$A"
fails "$A"
expect is "$(queued)" failed
echo health >"$HOME/state/failed-phase"
printf 'Inactive a\tb.service\n' >"$HOME/journal"
fails "$B"
fails "$B"
expect is "$(queued)" 'failed failed'

# lacks CODE DIGEST: what the installer leaves when it cannot use the bundle.
lacks() {
  echo snapshot >"$HOME/state/phase"
  printf 'code=%s\ndigest=%s\n' "$1" "$2" >"$HOME/state/snapshot-failure"
}
one=$(printf '1%.0s' {1..64}) two=$(printf '2%.0s' {1..64})

fresh 'a missing secrets bundle is reported as one check, with what to do'
lacks 42 "$one"
fails "$A"
expect is "$(queued)" ''
fails "$B"
expect is "$(queued)" failed
expect queued_as '.class == "build" and .needs == "build" and (.title | endswith("(secrets snapshot)"))'
expect queued_as '.check == "secrets snapshot: the bundle that this revision names has not been delivered"'
expect queued_as ".body | contains(\"$one\") and contains(\"deliver-secrets.sh\")"
installs "$B" build
expect is "$(queued)" 'failed installed'

fresh 'a snapshot failure reports no line of the journal'
printf '%s\n' 'secrets-snapshot: /home/someone/clinic-notes/unusual-name.yaml cannot be read' \
  'Secrets snapshot: /home/someone/clinic-notes/unusual-name.yaml.' 'error: unusual-name.yaml' >"$HOME/journal"
for record in "43 $one" '47 clinic-notes' 'clinic-notes unusual-name.yaml'; do
  # shellcheck disable=SC2086 # a code and a digest
  lacks $record
  fails "$A"
  fails "$A"
done
rm "$HOME/state/snapshot-failure"
fails "$A"
fails "$A"
# The last three runs have no valid code or digest, so they are one failure.
expect is "$(queued)" 'failed failed'
if grep -rE 'clinic-notes|unusual-name' "$HOME/state/outbox" "$HOME/state/incidents" "$HOME/state/failure"; then expect false; fi
if grep -q 'deliver-secrets' "$HOME"/state/outbox/*.json; then expect false; fi
expect grep -q "Snapshot: $one.nReason: the inbox or the delivered bundle cannot be read" "$HOME"/state/outbox/*.json

fresh 'a failed secrets check is reported once, without a line of the journal'
touch "$HOME/online" "$HOME/stale"
echo preflight >"$HOME/state/phase"
echo 'No key of this host opens the secret file unusual-name.yaml.' >"$HOME/journal"
for revision in "$A" "$A" "$B" "$C"; do
  MONITOR_EXIT_STATUS=89 fails "$revision"
  install-report drain
done
expect is "$(paste -sd ' ' "$HOME/actions")" create
expect grep -q 'secrets check' "$HOME/issue"
if grep -rq unusual-name "$HOME/issue" "$HOME/state/outbox" "$HOME/state/incidents" "$HOME/state/failure"; then expect false; fi
installs "$C" build
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" 'create comment close'

fresh 'an open snapshot failure gets one public post, and its recovery another'
touch "$HOME/online" "$HOME/stale"
lacks 42 "$one"
for revision in "$A" "$A" "$B" "$C"; do
  fails "$revision"
  install-report drain
done
tick 21601
for revision in "$C" "$C"; do
  fails "$revision"
  install-report drain
done
expect is "$(paste -sd ' ' "$HOME/actions")" create
expect is "$(wc -l <"$HOME/state/incidents")" 1
# Without GitHub, one waiting event is enough.
rm "$HOME/online"
fails "$D"
fails "$D"
expect is "$(queued)" failed
touch "$HOME/online"
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" create
# Another requested snapshot, or another reason, is another failure.
lacks 42 "$two"
fails "$D"
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" 'create comment'
# An issue closed by hand no longer shows the failure.
mv "$HOME/issue" "$HOME/closed"
fails "$D"
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" 'create comment create'
installs "$D" build
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" 'create comment create comment close'
# A failure that comes back after its recovery is new.
lacks 42 "$two"
fails "$D"
install-report drain
expect is "$(paste -sd ' ' "$HOME/actions")" 'create comment create comment close create'

fresh 'a failure ages out of the limit after six hours'
echo build >"$HOME/state/phase"
echo "$step" >"$HOME/journal"
fails "$A"
tick 21539
fails "$B"
expect is "$(queued)" failed
fresh 'a failure ages out of the limit after six hours'
echo build >"$HOME/state/phase"
echo "$step" >"$HOME/journal"
fails "$A"
tick 21540
fails "$B"
expect is "$(queued)" ''

fresh 'failures with no name share one check'
echo build >"$HOME/state/phase"
: >"$HOME/journal"
fails "$A"
echo deferred >"$HOME/state/phase"
fails "$B"
expect is "$(queued)" failed

fresh 'a temporary failure recovers on the same commit'
expect admits
echo build >"$HOME/state/phase"
echo "$step" >"$HOME/journal"
fails "$main"
expect admits
echo build >"$HOME/state/phase"
echo "error: unable to download 'https://cache.nixos.org/x.narinfo': HTTP error 503" >"$HOME/journal"
fails "$main"
expect is "$(queued)" ''
expect admits
installs "$main" trial
expect is "$(queued)" ''
# Temporary failures are bounded too, and the limit holds the revision back.
echo build >"$HOME/state/phase"
fails "$main"
echo build >"$HOME/state/phase"
fails "$main"
expect is "$(queued)" failed
# The fake clock drives date, not file times.
touch -d "@$(<"$HOME/clock")" "$HOME/state/failed"
if admits; then expect false; fi

fresh 'a failed boot check reports at once and needs a boot check to pass'
printf 'version=1\nreason=boot-check-failed\nfallback=installed\nboot_id=x\ntarget=\n' >"$HOME/state/hold"
echo recovery-required >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'boot check failed: ssh' >"$HOME/state/failed-units"
fails "$A"
expect is "$(queued)" failed
expect queued_as '.class == "boot-check" and .needs == "boot boot:ssh"'
expect test ! -s "$HOME/state/failures"
rm "$HOME/state/hold"
installs "$B" trial
expect is "$(queued)" failed
installs "$B" boot ssh
expect is "$(queued)" 'failed installed'

fresh 'a boot check of a deployed system stays a proof'
printf 'version=1\nreason=boot-check-failed\nfallback=installed\nboot_id=x\ntarget=\n' >"$HOME/state/hold"
echo recovery-required >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'boot check failed: ssh' >"$HOME/state/failed-units"
fails "$A"
rm "$HOME/state/hold"
# deploy.sh staged the repair and its boot passed; no report ran then.
accepted_by_boot "$B" ssh
# The next changed install accepts its own system after its health step.
printf 'version=1\nsystem=%s\ncapabilities=ssh\nsource=hourly\nrevision=%s\ntime=%s\n' "$HOME/current" "$C" "$(<"$HOME/clock")" >"$HOME/state/accepted"
installs "$C" trial
expect is "$(queued)" 'failed installed'

fresh 'a recovery from before failure classes closes nothing'
legacy failed 'b' 1
legacy installed 'Installed' 2
touch "$HOME/online" "$HOME/stale"
install-report drain
expect test -s "$HOME/issue"
expect is "$(paste -sd ' ' "$HOME/actions")" create
expect is "$(queued)" ''

fresh 'a failure from before failure classes needs every proof'
legacy failed 'b' 1
installs "$B" build
installs "$B" trial
expect is "$(queued)" failed
installs "$C" boot
expect is "$(queued)" 'failed installed'

fresh 'a boot check failure from before failure classes needs a boot check'
legacy failed '| Failed step | switch (health) |
boot check failed: ssh' 1
installs "$B" trial
expect is "$(queued)" failed
installs "$B" boot
expect is "$(queued)" 'failed installed'

fresh 'a failure from before failure classes counts after incidents exist'
: >"$HOME/state/incidents"
legacy failed '| Failed step | switch (health) |
boot check failed: ssh' 1
installs "$B" trial
expect is "$(queued)" failed
installs "$B" boot
expect is "$(queued)" 'failed installed'

fresh 'a failed boot check needs that check to pass at a later boot'
printf 'version=1\nreason=boot-check-failed\nfallback=installed\nboot_id=x\ntarget=\n' >"$HOME/state/hold"
echo recovery-required >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo "boot check failed: $HOME/current: gpu" >"$HOME/state/failed-units"
fails "$A"
rm "$HOME/state/hold"
expect queued_as '.needs == "boot boot:gpu"'
# An integrated-mode boot skips the GPU check, so it records no GPU pass.
installs "$B" boot 'ssh tailscaled.service'
expect is "$(queued)" failed
installs "$C" boot 'ssh gpu'
expect is "$(queued)" 'failed installed'

fresh 'an offline host proves the network only by a trial that checked it'
export OFFLINE_BOOTS=true
echo rolled-back >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'These required checks, or checks the accepted system passed, fail now: network' >"$HOME/journal"
fails "$A"
fails "$A"
expect queued_as '.needs == "cap:network health"'
mkdir "$HOME/state/baseline"
touch "$HOME/state/baseline/network"
: >"$HOME/state/baseline/session"
# A trial without a route skipped the network check.
installs "$B" trial ssh
expect is "$(queued)" failed
installs "$C" trial 'ssh network'
expect is "$(queued)" 'failed installed'
unset OFFLINE_BOOTS

fresh 'a failure that comes back keeps every check it still needs'
echo rolled-back >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
: >"$HOME/journal"
mkdir "$HOME/state/baseline"
touch "$HOME/state/baseline/keyring"
: >"$HOME/state/baseline/session"
fails "$A"
fails "$A"
# The keyring is no baseline check once the user logs out.
rm "$HOME/state/baseline/keyring"
fails "$B"
fails "$B"
expect grep -q 'cap:keyring' "$HOME/state/incidents"
installs "$C" trial
expect is "$(queued | awk '{ print $NF }')" failed
touch "$HOME/state/baseline/keyring"
installs "$D" trial
expect is "$(queued | awk '{ print $NF }')" installed

fresh 'the proofs a report names are filtered too'
echo rolled-back >"$HOME/state/phase"
echo health >"$HOME/state/failed-phase"
echo 'These session services broke after the switch: private-unit.service' >"$HOME/journal"
fails "$A"
fails "$A"
expect is "$(queued)" failed
expect test -z "$(jq -r .body "$HOME"/state/outbox/*.json | grep private-unit)"

fresh 'the first delivery keeps a failure from before failure classes'
legacy failed 'b' 1
installs "$B" build
touch "$HOME/online" "$HOME/stale"
install-report drain
expect test -s "$HOME/issue"
expect is "$(cut -f1 "$HOME/state/incidents" 2>/dev/null)" legacy-failed
installs "$C" build
expect is "$(queued)" ''

fresh 'a new issue drops the failures of an issue closed by hand'
echo 999 >"$HOME/state/reported"
echo build >"$HOME/state/phase"
echo "$step" >"$HOME/journal"
fails "$A"
fails "$A"
touch "$HOME/online" "$HOME/stale"
install-report drain
expect test -s "$HOME/issue"
expect is "$(cut -f3 "$HOME/state/incidents" 2>/dev/null)" build
installs "$B" build
expect is "$(queued)" installed

# An episode of deferred runs that spans a day opens one issue, which closes
# once a run finishes an install.
cat >"$HOME/gh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ -e $HOME/online ]] || exit 1
echo "$*" >>"$HOME/calls"
case "$1 $2" in
  'api --paginate')
    case $3 in
      *'/comments') cat "$HOME/comments" ;;
      *'issues?state=all&labels=install-postponed'*)
        if [[ -e $HOME/title ]]; then printf '77\t%s\n' "$(<"$HOME/title")"; fi
        # A later page: a reader that stops at the match would break the pipe.
        sleep 0.2
        printf '78\tanother host: hourly install postponed\n' ;;
      *) exit 2 ;;
    esac ;;
  'api repos/'*'/issues/77') printf 'HTTP/2.0 200 OK\r\n\r\n'; if [[ -f $HOME/issue ]]; then echo open; else echo closed; fi ;;
  'label create') ;;
  'issue create')
    printf '%s\n' "$@" >"$HOME/issue"
    echo create >>"$HOME/actions"
    while (($#)); do
      if [[ $1 == --title ]]; then echo "$2" >"$HOME/title"; fi
      shift
    done
    if [[ -e $HOME/lose-reply ]]; then rm "$HOME/lose-reply"; exit 1; fi
    echo https://github.com/OmerFarukOruc/nixos-config/issues/77 ;;
  'issue comment') printf '%s\n' "$@" >>"$HOME/comments"; echo comment >>"$HOME/actions" ;;
  'issue close') echo close >>"$HOME/actions"; mv "$HOME/issue" "$HOME/closed" ;;
  *) exit 2 ;;
esac
EOF
postponed_case() {
  fresh "$1"
  rm -f "$HOME"/{title,calls,lose-reply}
  touch "$HOME/online" "$HOME/state/postponing"
  echo "$A" >"$HOME/state/candidate"
  echo "Activation postponed by the new system's Core check. hc-serve-1: drain before changing Core builds" >"$HOME/journal"
}
# An hourly run, $2 seconds after the last, records the phases from $1 on.
run() {
  local phase
  tick "${2:-3600}"
  for phase in $1; do echo "$(<"$HOME/clock") $A $phase hourly-$RANDOM" >>"$HOME/state/events"; done
}
# Deferred runs every hour for a day from now.
defers_for_a_day() {
  for _ in $(seq 24); do run 'evaluation build preflight deferred'; done
}
actions() {
  paste -sd ' ' "$HOME/actions"
}

postponed_case 'deferred runs that span a day open one issue, which closes once an install finishes'
run 'evaluation build preflight deferred'
first=$(<"$HOME/clock")
for _ in $(seq 23); do run 'evaluation build preflight deferred'; done
run deferred 3540
install-report postponed
expect is "$(actions)" ''
expect test ! -e "$HOME/calls"
expect test -e "$HOME/state/postponing"
run deferred 60
install-report postponed
expect is "$(actions)" create
expect grep -Fxq "test: hourly install postponed since $(date -u -d "@$first" '+%F %H:%M UTC')" "$HOME/issue"
expect grep -Fxq install-postponed "$HOME/issue"
expect grep -Fq 'drain before changing Core builds' "$HOME/issue"
expect grep -Fq "Waiting to install: \`$A\`" "$HOME/issue"
expect is "$(<"$HOME/state/postponed")" "$first 77"
run deferred
install-report postponed
expect is "$(actions)" create
# A trial that rolls back is no finished install.
run 'activation health rollback rolled-back'
install-report postponed
expect is "$(actions)" create
run 'activation health boot healthy'
install-report postponed
expect is "$(actions)" 'create comment close'
expect grep -Fq "healthy, \`${A:0:12}\`" "$HOME/comments"
expect grep -Fxq "<!-- install-postponed $first -->" "$HOME/comments"
expect test ! -e "$HOME/state/postponed"
expect test -e "$HOME/state/postponing"
install-report postponed
expect test ! -e "$HOME/state/postponing"
expect is "$(actions)" 'create comment close'

postponed_case 'one deferral followed by a day without one opens nothing'
run deferred
run build 50000
run skipped-power 50000
install-report postponed
expect is "$(actions)" ''
expect test ! -e "$HOME/calls"

postponed_case 'deferred runs that end before a day open nothing'
run deferred
run unchanged 86000
run deferred 1000
install-report postponed
expect is "$(actions)" ''
expect test -e "$HOME/state/postponing"

postponed_case 'a staged boot that passes its check ends the episode'
run deferred
defers_for_a_day
install-report postponed
accepted_by_boot "$A" ''
install-report postponed
expect is "$(actions)" 'create comment close'

postponed_case 'a lost reply to the create finds the issue by its title'
touch "$HOME/lose-reply"
run deferred
first=$(<"$HOME/clock")
defers_for_a_day
if install-report postponed 2>/dev/null; then expect false; fi
expect is "$(<"$HOME/state/postponed")" "$first new"
install-report postponed
expect is "$(actions)" create
expect is "$(<"$HOME/state/postponed")" "$first 77"

postponed_case 'an episode that ends before a lost reply is retried still closes its issue'
touch "$HOME/lose-reply"
run deferred
defers_for_a_day
if install-report postponed 2>/dev/null; then expect false; fi
run unchanged
install-report postponed
expect is "$(actions)" 'create comment close'
expect test ! -e "$HOME/state/postponed"

postponed_case 'a new episode opens its own issue'
run deferred
first=$(<"$HOME/clock")
defers_for_a_day
install-report postponed
run awaiting-reboot
run deferred
second=$(<"$HOME/clock")
install-report postponed
expect is "$(actions)" 'create comment close'
rm "$HOME/title"
defers_for_a_day
install-report postponed
expect is "$(actions)" 'create comment close create'
expect is "$(<"$HOME/state/postponed")" "$second 77"

postponed_case 'an issue closed by hand gets no comment when the install moves on'
run deferred
defers_for_a_day
install-report postponed
mv "$HOME/issue" "$HOME/closed"
run unchanged
install-report postponed
expect is "$(actions)" create
expect test ! -e "$HOME/state/postponed"

postponed_case 'a reason that names a private value is left out'
echo 'Activation postponed by the work probe or maintenance hold. private-unit' >"$HOME/journal"
run deferred
defers_for_a_day
install-report postponed
expect test -z "$(grep private-unit "$HOME/issue")"
expect grep -Fq 'left out: it names a private value' "$HOME/issue"

postponed_case 'a malformed receipt is removed'
printf 'garbage' >"$HOME/state/postponed"
install-report postponed 2>/dev/null
expect test ! -e "$HOME/state/postponed"
: >"$HOME/state/postponed"
install-report postponed 2>/dev/null
expect test ! -e "$HOME/state/postponed"
printf 'garbage' >"$HOME/state/postponed"
run deferred
first=$(<"$HOME/clock")
defers_for_a_day
install-report postponed 2>/dev/null
expect is "$(actions)" create
expect is "$(<"$HOME/state/postponed")" "$first 77"

postponed_case 'a stuck report in the outbox does not hold the postponed issue back'
run deferred
defers_for_a_day
legacy failed 'b' 1
if install-report drain 2>/dev/null; then expect false; fi
install-report postponed
expect is "$(actions)" create

((failures == 0))
