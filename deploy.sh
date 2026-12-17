#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: ./deploy.sh [--allow-dirty] [--replace] [--recover] HOST [switch|test|boot|prune]

switch is the default action. Use --allow-dirty only for an intentional deploy
of tracked modifications and non-ignored untracked files. Use --replace only
after the owner of a running release agrees that this deploy may drop its files.
Use --recover only after reading the hold that the deploy refused with exit 83
(docs/recovery.md); it ends the hold.
EOF
}

allow_dirty=false
replace=false
recover=false
while [[ ${1:-} == --* ]]; do
  case $1 in
    --allow-dirty) allow_dirty=true ;;
    --replace) replace=true ;;
    --recover) recover=true ;;
    *)
      usage
      exit 64
      ;;
  esac
  shift
done

if (($# < 1 || $# > 2)); then
  usage
  exit 64
fi

host=$1
action=${2:-switch}
repo_dir=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
. "$repo_dir/scripts/lib/deploy-target.sh"
ssh_opts=(-o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3)
deployer=$(</proc/sys/kernel/hostname)
local_target=false
[[ $host == "$deployer" ]] && local_target=true

# Runs the script on stdin with bash on the target, with the arguments given.
# The arguments travel as a quoted "set --" line ahead of the script, because
# ssh joins its own arguments into one string for the remote login shell.
on_target() {
  if (($#)); then
    {
      printf 'set -- %s\n' "$(printf '%q ' "$@")"
      cat
    } | on_target
  elif $local_target; then
    (cd && bash -s)
  else
    ssh "${ssh_opts[@]}" "$target" bash -s
  fi
}

if [[ ! $host =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
  printf 'Invalid host name: %s\n' "$host" >&2
  exit 64
fi

case "$action" in
  switch | test | boot | prune) ;;
  *)
    printf 'Invalid action: %s (expected switch, test, boot, or prune)\n' "$action" >&2
    exit 64
    ;;
esac

target=$host
if ! $local_target; then
  eval_nix=(nix)
  if command -v heavy >/dev/null; then eval_nix=(heavy nix); fi
  if ! login=$("${eval_nix[@]}" eval --raw --no-write-lock-file \
    "$repo_dir#nixosConfigurations.$host.config.oruc.machine.deployLogin" \
    --apply 'login: if login == null then "" else login'); then
    printf 'Could not read deployLogin of %s from the machine records.\n' "$host" >&2
    exit 1
  fi
  target=${login:+$login@}$host
fi

if [[ $action == prune ]]; then
  on_target <<'REMOTE'
set -euo pipefail

state_dir=$HOME/.local/state/nixos-config-deploy
releases_dir=$state_dir/releases
current=
if [[ -L $state_dir/current ]]; then
  current=$(readlink -f -- "$state_dir/current")
fi
live=()
for link in /run/current-system /nix/var/nix/profiles/system; do
  system=$(readlink -f -- "$link" || true)
  [[ -n $system ]] && live+=(-e "system=$system")
done

mapfile -t releases < <(
  find "$releases_dir" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null |
    LC_ALL=C sort -rn |
    cut -d' ' -f2-
)

delete=()
for ((index = 5; index < ${#releases[@]}; index++)); do
  release=${releases[index]}
  if (( ${#live[@]} )) && grep -qxF "${live[@]}" -- "$release.source" 2>/dev/null; then
    continue
  fi
  if [[ $release != "$current" && $release == "$releases_dir/"* && ! -L $release ]]; then
    delete+=("$release")
    for record in "$release.source" "$release.blobs"; do
      [[ -e $record ]] && delete+=("$record")
    done
  fi
done

if (( ${#delete[@]} == 0 )); then
  printf '%s\n' 'No deploy releases are eligible for pruning.'
  exit 0
fi

printf '%s\n' 'Deploy releases scheduled for deletion:'
printf '  %s\n' "${delete[@]}"
printf '%s\n' \
  'The current release and the releases that run or boot are protected. Deleted candidates can be recreated by redeploying their Git revisions.'
rm -r -- "${delete[@]}"
REMOTE
  exit
fi

dirty=false
tree_status=$(git -C "$repo_dir" status --porcelain=v1 --untracked-files=normal)
[[ -n $tree_status ]] && dirty=true
if [[ $dirty == true && $allow_dirty == false ]]; then
  printf '%s\n' \
    'Refusing to deploy a dirty source tree.' \
    'Commit or stash the changes, or rerun with --allow-dirty after reviewing them.' >&2
  exit 65
fi

deploy_state_dir=$(mktemp -d)
trap 'rm -rf -- "$deploy_state_dir"' EXIT
manifest="$deploy_state_dir/manifest"

git -C "$repo_dir" ls-files -co --exclude-standard -z |
  while IFS= read -r -d '' path; do
    if [[ -f "$repo_dir/$path" || -L "$repo_dir/$path" ]]; then
      printf '%s\0' "$path"
    fi
  done |
  LC_ALL=C sort -zu >"$manifest"

blobs="$deploy_state_dir/blobs"
GIT_INDEX_FILE="$deploy_state_dir/index" git -C "$repo_dir" update-index --add --info-only -z --stdin <"$manifest"
GIT_INDEX_FILE="$deploy_state_dir/index" git -C "$repo_dir" -c core.quotepath=off \
  ls-files --format='%(objectname)%x09%(path)' >"$blobs"

revision=$(git -C "$repo_dir" rev-parse HEAD)
release_id="$(date -u +%Y%m%dT%H%M%SZ)-${revision:0:12}-$$"
release_relative=".local/state/nixos-config-deploy/releases/$release_id"
release_target=$target:$release_relative
$local_target && release_target=$HOME/$release_relative
rsync_cmd=(rsync -az -e "ssh ${ssh_opts[*]}")

branch=$(git -C "$repo_dir" branch --show-current)
record="deployer=$deployer
source=$repo_dir
branch=${branch:-detached}
revision=$revision
dirty=$dirty
action=$action
claude_config_dir=${CLAUDE_CONFIG_DIR:-}
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)"

lock_owner="$deployer:$repo_dir (${branch:-detached}, pid $$)"
lock_free=252
own_lock_seconds=50
lock_end_seconds=40

acquire_lock() {
  local lock_in lock_out state holder deadline=$((SECONDS + own_lock_seconds))
  while true; do
    state='' holder=unknown
    coproc DEPLOY_LOCK { on_target; }
    if [[ -n ${DEPLOY_LOCK[0]:-} ]]; then
      exec {lock_in}>&"${DEPLOY_LOCK[1]}" {lock_out}<&"${DEPLOY_LOCK[0]}"
      trap '' PIPE
      {
        printf 'owner=%q release=%q recover=%q\n' "$lock_owner" "$release_id" "$recover"
        declare -f upgrade_hold record_valid
        cat <<'REMOTE'
set -euo pipefail
state_dir=$HOME/.local/state/nixos-config-deploy
mkdir -p -- "$state_dir"
command -v flock >/dev/null || { echo no-flock; exit 0; }
exec 9>>"$state_dir/deploy.lock"
if ! flock -n 9; then
  echo busy
  cat -- "$state_dir/deploy.owner" 2>/dev/null || true
  exit 0
fi
if [[ -e /run/systemd/shutdown/scheduled ]]; then
  echo busy
  echo "a scheduled shutdown"
  exit 0
fi
# A unit is idle only when systemd says so; a state it cannot read is busy.
idle() {
  local state
  state=$(systemctl show -p ActiveState --value "$1") || return 1
  [[ $state == inactive || $state == failed || (-n ${2:-} && $state == "$2") ]]
}
if ! idle nixos-upgrade.service; then
  echo busy
  echo "nixos-upgrade.service, which installs main"
  exit 0
fi
# A deploy whose connection dropped keeps its activation and boot entry
# install running; --recover waits for them too. Only the units this release
# started, which carry its release as an argument, do not count.
for unit in deploy-activate.service deploy-boot.service; do
  idle "$unit" && continue
  started=$(systemctl show -p ExecStart --value "$unit") || started=''
  [[ $started != *" $release "* ]] || continue
  echo busy
  echo "$unit of an earlier deploy"
  exit 0
done
# The boot check may be writing the fallback's boot entries; --recover waits
# too. The check is a oneshot, so active only follows its exit.
if ! idle nixos-upgrade-accept.service active; then
  echo busy
  echo "nixos-upgrade-accept.service, which checks this boot"
  exit 0
fi
if held=$(upgrade_hold "deploy:$release"); then
  if [[ $recover != true ]]; then
    echo held
    echo "$held"
    exit 0
  fi
  printf '%s since %s\n' "$owner" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$state_dir/deploy.owner"
  echo locked-held
  echo "$held"
  exec cat >/dev/null
fi
printf '%s since %s\n' "$owner" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$state_dir/deploy.owner"
echo locked
exec cat >/dev/null
REMOTE
      } >&"$lock_in" || true
      trap - PIPE
      exec {lock_in}>&-
      IFS= read -r -t 60 -u "$lock_out" state || state=
      if [[ $state == busy || $state == held || $state == locked-held ]]; then
        IFS= read -r -t 5 -u "$lock_out" holder || holder=unknown
      fi
      exec {lock_out}<&-
    fi
    case $state in
      locked) return 0 ;;
      locked-held)
        printf 'Overriding the hold on %s with --recover: %s\n' "$host" "$holder" >&2
        return 0
        ;;
      held)
        printf 'The installers of %s hold: %s\n' "$host" "$holder" >&2
        printf '%s\n' 'Nothing on the target changed. Read the hold and docs/recovery.md, then rerun with --recover to end it.' >&2
        return 83
        ;;
      busy)
        if [[ $holder == "$lock_owner since "* ]] && ((SECONDS < deadline)); then
          sleep 5
          continue
        fi
        printf 'Another deploy to %s is running: %s\n' "$host" "$holder" >&2
        return 77
        ;;
      no-flock)
        printf 'flock is missing on %s, so the deploy cannot take its lock.\n' "$host" >&2
        return 1
        ;;
      *)
        printf 'Could not take the deploy lock on %s.\n' "$host" >&2
        return 1
        ;;
    esac
  done
}

target_system() {
  on_target <<'REMOTE'
set -euo pipefail
if systemctl is-active --quiet deploy-rollback.timer; then
  printf '%s\n' 'A rollback timer from an earlier deploy is still pending.' \
    'Wait for it to fire, or stop deploy-rollback.timer after checking the target.' >&2
  exit 70
fi
readlink -f /run/current-system
REMOTE
}

lock_held() {
  local pid=${DEPLOY_LOCK_PID:-}
  [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null
}

await_lock_end() {
  local deadline=$((SECONDS + lock_end_seconds))
  while lock_held && ((SECONDS < deadline)); do
    sleep 1
  done
  ! lock_held
}

retake_lock() {
  printf 'The deploy lock on %s dropped with its connection. Taking it again.\n' "$host" >&2
  acquire_lock
}

ensure_lock() {
  lock_held && return 0
  retake_lock || return $?
  if [[ $replace == false ]]; then
    check_live_releases || return $?
  fi
  previous_system=$(target_system) || return $?
}

dropped_paths() {
  local history="$deploy_state_dir/history" mismatches="$deploy_state_dir/mismatches"
  awk -F '\t' '
    FILENAME == ARGV[1] { candidate[$2] = $1; next }
    candidate[$2] != $1 { print }
  ' "$blobs" "$1" >"$mismatches" || return $?
  [[ -s $mismatches ]] || return 0
  if [[ ! -f $history ]]; then
    git -C "$repo_dir" rev-list --objects HEAD | awk '{ print $1 }' >"$history.next" || return $?
    mv -- "$history.next" "$history" || return $?
  fi
  awk -F '\t' '
    FILENAME == ARGV[1] { known[$1] = 1; next }
    !($1 in known) { print $2 }
  ' "$history" "$mismatches"
}

merged_pr_of_release() {
  local revision pr merge
  grep -qx 'dirty=false' -- "$1" || return 1
  revision=$(sed -n 's/^revision=//p' -- "$1")
  [[ $revision =~ ^[0-9a-f]{40}$ ]] || return 1
  while read -r pr merge; do
    if [[ -n $merge ]] && git -C "$repo_dir" merge-base --is-ancestor "$merge" HEAD 2>/dev/null; then
      printf '%s\n' "$pr"
      return 0
    fi
  done < <(cd "$repo_dir" && timeout 30 gh api "repos/{owner}/{repo}/commits/$revision/pulls" \
    --jq '.[] | select(.merged_at) | "\(.number) \(.merge_commit_sha // "")"' 2>/dev/null)
  return 1
}

checkout_hint() {
  local behind
  if ! git -C "$repo_dir" rev-parse -q --verify refs/remotes/origin/main >/dev/null; then
    :
  elif ! git -C "$repo_dir" merge-base HEAD origin/main >/dev/null; then
    printf '%s\n' 'This checkout shares no history with origin/main, likely because the' \
      "repository's history was rewritten. If it holds no work of its own, run" \
      'git fetch origin && git reset --hard origin/main, then deploy again.' >&2
    return 0
  elif git -C "$repo_dir" merge-base --is-ancestor HEAD origin/main; then
    behind=$(git -C "$repo_dir" rev-list --count HEAD..origin/main)
    if ((behind > 0)); then
      printf 'This checkout is behind origin/main by %d commit(s). Run git pull, then deploy again.\n' "$behind" >&2
      return 0
    fi
  fi
  printf '%s\n' 'Merge that work into this checkout, or rerun with --replace after its owner agrees.' >&2
}

check_live_releases() {
  local live role id from_host from_dir record_file dropped pr
  local -A seen=()
  live=$(
    on_target <<'REMOTE'
set -euo pipefail
shopt -s nullglob
records=("$HOME"/.local/state/nixos-config-deploy/releases/*.source)
for pair in running:/run/current-system boot:/nix/var/nix/profiles/system; do
  role=${pair%%:*}
  system=$(readlink -f "${pair#*:}" || true)
  [[ -n $system ]] || continue
  match=
  if (( ${#records[@]} )); then
    match=$(grep -lxF "system=$system" -- "${records[@]}" | LC_ALL=C sort | tail -n 1 || true)
  fi
  if [[ -z $match ]]; then
    printf '%s\n' "$role"
    continue
  fi
  id=${match##*/}
  printf '%s %s %s %s\n' "$role" "${id%.source}" \
    "$(sed -n 's/^deployer=//p' "$match")" "$(sed -n 's/^source=//p' "$match")"
done
REMOTE
  ) || return $?
  while read -r role id from_host from_dir; do
    if [[ -z $id ]]; then
      printf 'The %s system on %s has no release record, so this deploy cannot check it.\n' "$role" "$host" >&2
      continue
    fi
    [[ -n ${seen[$id]:-} || ($from_host == "$deployer" && $from_dir == "$repo_dir") ]] && continue
    seen[$id]=1
    record_file="$deploy_state_dir/$id.source"
    "${rsync_cmd[@]}" "${release_target%/*}/$id.source" "${release_target%/*}/$id.blobs" "$deploy_state_dir/" ||
      return $?
    if grep -q $'^\t' -- "$deploy_state_dir/$id.blobs"; then
      printf 'The %s system on %s comes from release %s, whose blob list lacks hashes, so this deploy cannot check it.\n' \
        "$role" "$host" "$id" >&2
      continue
    fi
    dropped=$(dropped_paths "$deploy_state_dir/$id.blobs") || return $?
    [[ -z $dropped ]] && continue
    if pr=$(merged_pr_of_release "$record_file"); then
      printf 'The %s system on %s comes from release %s, a commit of PR #%s, which merged into this checkout.\n' \
        "$role" "$host" "$id" "$pr" >&2
      continue
    fi
    printf 'The %s system on %s comes from release %s:\n' "$role" "$host" "$id" >&2
    sed 's/^/  /' "$record_file" >&2
    printf '%s\n' 'This checkout lacks its version of these files, so this deploy would drop them:' >&2
    # Indents every line, which a parameter expansion would not do for the first.
    # shellcheck disable=SC2001
    sed 's/^/  /' <<<"$dropped" >&2
    checkout_hint
    return 78
  done <<<"$live"
}

acquire_lock || exit $?
if [[ $replace == false ]]; then
  check_live_releases || exit $?
fi

printf 'Uploading %s to release %s on %s.\n' "$repo_dir" "$release_id" "$host"
on_target "$release_relative" "$record" <<'REMOTE'
set -euo pipefail
release_dir=$HOME/$1
mkdir -p -- "$(dirname "$release_dir")"
mkdir -- "$release_dir"
printf '%s\n' "$2" >"$release_dir.source"
REMOTE

"${rsync_cmd[@]}" --from0 --files-from="$manifest" "$repo_dir/" "$release_target/"

# switch and test activate a system the deployer cannot check beforehand. A
# rollback timer on the target restores the previous system unless a fresh SSH
# login confirms the new one, so a bad activation cannot strand the box. The
# timer starts before activation and must outlast the activation with its wait
# after a dropped connection (180 s, plus 20 s for the last poll), the confirm
# loop (up to 6 x 20 s when SSH lags) and the session check (15 s to connect,
# 20 s sleep): 355 s at worst.
rollback_seconds=420
activation_seconds=180
install_seconds=300
unit_running=254
unit_lost=253

fresh_login() {
  if $local_target; then
    on_target
  else
    ssh "${ssh_opts[@]}" -o BatchMode=yes -o ControlPath=none "$target" bash -s
  fi
}

confirm_target() {
  local _
  for _ in 1 2 3 4 5 6; do
    if fresh_login <<'REMOTE'
set -e
for unit in sshd tailscaled; do
  systemctl is-active --quiet "$unit"
done
REMOTE
    then
      return 0
    fi
    sleep 5
  done
  return 1
}

session_services() {
  {
    declare -f snapshot_session
    printf '%s\n' 'snapshot_session "$@"'
  } | on_target
}

check_session() {
  (($#)) || return 0
  {
    declare -f verify_session
    printf '%s\n' 'verify_session "$@"'
  } | on_target "$@"
}

new_system=
previous_system=
removed_packages=
release_record=
lifecycle=

# The installer of the candidate keeps the records that deploy.sh and the
# hourly install share (docs/deploy.md, What the deploy does).
target_lifecycle() {
  on_target "$new_system" <<'REMOTE'
program=$1/etc/nixos-config-deploy/upgrade-lifecycle
if [[ -x $program ]]; then printf '%s\n' "$program"; fi
REMOTE
}

as_root() {
  on_target "$@" <<'REMOTE'
sudo "$@"
REMOTE
}

abort_intent() {
  [[ -z $lifecycle ]] || as_root "$lifecycle" deploy-abort "$release_id" ||
    printf '%s\n' 'Could not clear the record of this deploy; the hourly install holds until it is gone.' >&2
}

build_candidate() {
  previous_system=$(target_system) || return $?
  local output
  output=$(
    {
      declare -f check_candidate check_esp_space check_secrets_layout check_secrets_open check_core
      cat <<'REMOTE'
set -euo pipefail

host=$1
release_dir=$HOME/$2
action=$3

nix=(nix)
if command -v heavy >/dev/null; then nix=(heavy nix); fi
# A release without a lock tracks its secrets and needs no snapshot.
SECRETS_INPUT=() SECRETS_DIGEST=
lock=$release_dir/secrets-snapshot/lock.json
if [[ -e $lock ]]; then
  # shellcheck source=/dev/null
  . "$release_dir/scripts/lib/secrets-input.sh"
  secrets_program "$release_dir" "$host"
  secrets_state=$HOME/.local/state/secrets-snapshot
  mkdir -p -- "$secrets_state"
  snapshot_status=0
  secrets_input "$lock" "$host" "$secrets_state" || snapshot_status=$?
  if ((snapshot_status != 0)); then
    printf 'Secrets snapshot: %s (exit %s). Nothing on the target changed.\n' "$(secrets_failure "$snapshot_status")" "$snapshot_status" >&2
    if secrets_redelivery "$snapshot_status"; then
      printf '%s\n' 'Deliver the bundle with scripts/deliver-secrets.sh, then deploy again.' >&2
    fi
    exit 88
  fi
fi
new=$("${nix[@]}" build --no-link --print-out-paths "${SECRETS_INPUT[@]}" \
  "$release_dir#nixosConfigurations.$host.config.system.build.toplevel")

if command -v dix >/dev/null; then
  if diff=$(dix --color never diff "$(readlink -f /run/current-system)" "$new" 2>&1); then
    printf '%s\n' "$diff" >&2
    removed=$(awk '/^REMOVED( \(|$)/ { r = 1; next } r && /^\[R/ { print $2; next } { r = 0 }' <<<"$diff" |
      paste -sd ' ') || removed=
    [[ -z $removed ]] || printf 'removed=%s\n' "$removed"
  else
    printf '%s\n' "$diff" 'dix could not compare the running and the new system.' >&2
  fi
fi

check_candidate "$new" "$action" "$host" "$SECRETS_DIGEST"
if [[ $action != boot ]] && ! core=$(check_core "$new"); then
  printf '%s\n' "$core" "The Core check on $host refused activation. Nothing on the target changed. Resolve the cause above before retrying." >&2
  exit 87
fi
printf 'record=%s\n' "$release_dir.source"
printf '%s\n' "$new"
REMOTE
    } | on_target "$host" "$release_relative" "$action"
  ) || return $?
  new_system=${output##*$'\n'}
  removed_packages=$(sed -n 's/^removed=//p' <<<"$output")
  release_record=$(sed -n 's/^record=//p' <<<"$output")
}

poll_target() {
  local deadline=$1 script result
  script=$(cat)
  while :; do
    result=$(fresh_login <<<"$script") || result=running
    [[ $result == running ]] || break
    ((SECONDS < deadline)) || break
    sleep 5
  done
  printf '%s\n' "$result"
}

unit_ended() {
  case $(systemctl is-active "$1") in
    inactive | failed) return 0 ;;
  esac
  return 1
}

target_state() {
  {
    declare -f recorded_status unit_ended
    printf 'release=%q\n' "$release_id"
    cat <<'REMOTE'
timer=$(systemctl is-active deploy-rollback.timer)
if ! unit_ended deploy-rollback.service || [[ $timer != active && $timer != inactive ]]; then
  echo running
else
  ran=$(recorded_status "$release" deploy-rollback)
  printf '%s %s %s\n' "$(readlink -f /run/current-system)" "$timer" "${ran:-none}"
fi
REMOTE
  } | poll_target "$((SECONDS + activation_seconds))"
}

roll_back_now() {
  local result state
  on_target <<'REMOTE' || true
sudo systemctl start deploy-rollback.service
REMOTE
  result=$(wait_unit deploy-rollback "$((SECONDS + activation_seconds))")
  if [[ $result == 0 ]]; then
    on_target <<'REMOTE' || true
sudo systemctl stop deploy-rollback.timer
REMOTE
    state=$(target_state)
    case $state in
      "$previous_system inactive "*) ;;
      "$previous_system active "* | running)
        printf '%s\n' 'deploy-rollback.service recorded status 0, so the previous system is back, but the rollback timer still reads active, or its state could not be read. Stop deploy-rollback.timer on the target.' >&2
        ;;
      *)
        printf 'deploy-rollback.service recorded status 0, but the target runs %s. A reboot restores the previous system, because the deploy never made the candidate the boot default.\n' "${state%% *}" >&2
        ;;
    esac
    return 0
  fi
  printf '%s\n' \
    "THE ROLLBACK FAILED (deploy-rollback.service result: $result). The target may still run the candidate system." \
    'The boot default is unchanged, because the deploy never made the candidate the boot default.' \
    'A reboot restores the previous system. The rollback timer stays armed and repeats the restore at its deadline.' >&2
}

recorded_status() {
  sed -n "s/^$1 \([0-9]\{1,3\}\)$/\1/p" "/run/$2.status" 2>/dev/null
}

wait_unit() {
  local unit=$1 deadline=$2 result
  result=$({
    declare -f recorded_status unit_ended
    printf 'release=%q unit=%q\n' "$release_id" "$unit"
    cat <<'REMOTE'
status=$(recorded_status "$release" "$unit")
if [[ -z $status ]] && ! unit_ended "$unit.service"; then
  echo running
  exit 0
fi
[[ -n $status ]] || status=$(recorded_status "$release" "$unit")
echo "${status:-lost}"
REMOTE
  } | poll_target "$deadline")
  [[ $result =~ ^([0-9]+|running|lost)$ ]] || result=lost
  printf '%s\n' "$result"
}

recorded_unit() {
  local unit=$1 release=$2 script=$3
  local -a options=()
  shift 3
  while (($#)) && [[ $1 != -- ]]; do
    options+=("$1")
    shift
  done
  shift || return 64
  sudo systemd-run --quiet --no-ask-password --collect --unit="$unit" --expand-environment=no "${options[@]}" \
    "$BASH" -c "$script"'
status=$?
printf "%s %s\n" "$0" "$status" >/run/'"$unit"'.status
exit "$status"' "$release" "$@"
}

run_in_unit() {
  local unit=$1 release=$2 script=$3 started recorded
  shift 3
  started=$(date +%s)
  recorded_unit "$unit" "$release" "$script" --service-type=exec --wait -- "$@"
  sudo journalctl --no-pager -o cat _SYSTEMD_UNIT="$unit.service" --since "@$started" | tail -n 30 >&2
  recorded=$(recorded_status "$release" "$unit")
  [[ -n $recorded ]] || return 1
  printf 'deploy-unit-result %s %s end\n' "$release" "$recorded"
}

# Activates the candidate in its unit on the target and, once that succeeded
# and the candidate runs, adds it to the release record as its system= line,
# so the hourly install finds a dirty or test deploy by it even when the
# connection drops before the promotion. A build or a failed activation names
# nothing, and a record that is missing, incomplete or cannot be written fails
# the activation, which rolls it back. The candidate's lifecycle names it with
# its number in the host's sequence (name_release); the boot entry install
# names it in the target's transaction.
activate_named() {
  local new=$1 record=$2 lifecycle=${3:-} release=${4:-} PATH=$PATH:/run/current-system/sw/bin
  activate "$new" && [[ /run/current-system -ef $new ]] || return
  if [[ -n $lifecycle ]]; then
    "$lifecycle" deploy-name "$release" "$new" "$record"
    return
  fi
  if ! release_complete "$record" ||
    ! { grep -qxF "system=$new" "$record" ||
      printf 'boot_id=%s\nsystem=%s\n' "$(</proc/sys/kernel/random/boot_id)" "$new" >>"$record"; } ||
    ! sync "$record"; then
    printf 'Could not name %s in %s.\n' "$new" "$record" >&2
    return 1
  fi
}

# A Tailscale SSH session that a tailscaled restart hangs up can end with exit
# status 1, so the transport's exit code cannot tell a failed unit from a
# dropped connection; only the status the unit recorded can.
# https://github.com/tailscale/tailscale/blob/v1.104.6/ssh/tailssh/tailssh.go (sshSession.run)
run_unit() {
  local unit=$1 deadline=$((SECONDS + $2)) script=$3 output result
  shift 3
  output=$({
    declare -f recorded_status recorded_unit run_in_unit
    printf '%s\n' 'run_in_unit "$@"'
  } | on_target "$unit" "$release_id" "$script" "$@") || true
  result=$(awk -v release="$release_id" \
    '$1 == "deploy-unit-result" && $2 == release && $3 ~ /^[0-9]+$/ && $4 == "end" && NF == 4 { print $3 }' \
    <<<"$output")
  if [[ -z $result ]]; then
    printf '%s gave no result over the connection. Waiting for the status it records.\n' "$unit" >&2
    result=$(wait_unit "$unit" "$deadline")
    case $result in
      running) return "$unit_running" ;;
      lost)
        printf '%s recorded no status.\n' "$unit" >&2
        return "$unit_lost"
        ;;
    esac
    printf '%s recorded status %s.\n' "$unit" "$result" >&2
  fi
  return "$result"
}

rollback_deadline() {
  printf 'The rollback timer starts the restore of the previous system at most %d seconds after the deploy armed it. journalctl -u deploy-rollback.service and /run/deploy-rollback.status on %s show the result.\n' \
    "$rollback_seconds" "$host" >&2
}

activate_with_rollback() {
  local activate_status=0 session_list
  local -a session=()

  session_list=$(session_services) || {
    printf '%s\n' 'Could not list the session services before activation. Nothing on the target changed.' >&2
    abort_intent
    return 1
  }
  [[ -z $session_list ]] || mapfile -t session <<<"$session_list"
  # AccuracySec defaults to one minute, which would delay the rollback.
  # shellcheck disable=SC2016 # expanded on the target
  {
    declare -f recorded_unit
    cat <<'REMOTE'
recorded_unit deploy-rollback "$1" "$2" --on-active="$3" --timer-property=AccuracySec=1s -- "$4" "$5" "$6"
REMOTE
  } | on_target "$release_id" "$(declare -f activate)"'; activate "$1" && { [[ -z $2 ]] || "$2" deploy-abort "$0" "$3" "$1"; }' \
    "$rollback_seconds" "$previous_system" "$lifecycle" "$release_record" || {
      printf '%s\n' 'The rollback timer could not be armed, so nothing was activated.' >&2
      abort_intent
      return 71
    }

  run_unit deploy-activate "$activation_seconds" "$(declare -f activate activate_named release_complete); activate_named \"\$@\"" \
    "$new_system" "$release_record" "$lifecycle" "$release_id" ||
    activate_status=$?
  case $activate_status in
    "$unit_running")
      printf '%s\n' 'The activation reported no result in time.' >&2
      rollback_deadline
      return 1
      ;;
    "$unit_lost")
      printf '%s\n' 'The activation ended without a result.' >&2
      activate_status=1
      ;;
  esac
  if ((activate_status != 0)); then
    printf 'Activation failed (exit %d). Restoring the previous system now.\n' "$activate_status" >&2
    roll_back_now
    return "$activate_status"
  fi

  if ! confirm_target; then
    printf '%s\n' 'The target did not answer a fresh login.' >&2
    rollback_deadline
    return 1
  fi

  if ! check_session "${session[@]}"; then
    printf '%s\n' 'The desktop session broke. Restoring the previous system now.' >&2
    roll_back_now
    return 75
  fi

  if [[ -n $lifecycle ]] && ! as_root "$lifecycle" deploy-check "$release_id"; then
    printf '%s\n' 'A required check, or one the accepted system passed, fails on the candidate. Restoring the previous system now.' >&2
    roll_back_now
    return 84
  fi
}

stop_rollback_timer() {
  local stop_status=0
  {
    declare -f recorded_status unit_ended
    cat <<'REMOTE'
set -euo pipefail

new=$1 release=$2 owner=$3 lock_free=$4
state_dir=$HOME/.local/state/nixos-config-deploy

exec 8>>"$state_dir/deploy.lock"
if flock -n 8; then
  exit "$lock_free"
fi
exec 8>&-
IFS= read -r holder <"$state_dir/deploy.owner" || holder=
if [[ $holder != "$owner since "* ]]; then
  printf 'Another deploy holds the lock on this host: %s\n' "${holder:-unknown}" >&2
  exit 77
fi

running_candidate() {
  [[ $(readlink -f /run/current-system) == "$new" ]] && unit_ended deploy-rollback.service &&
    [[ -z $(recorded_status "$release" deploy-rollback) ]]
}

running_candidate || { printf '%s\n' 'The rollback already ran. The target is not on the candidate.' >&2; exit 72; }
sudo systemctl stop deploy-rollback.timer
running_candidate || { printf '%s\n' 'The rollback ran during confirmation.' >&2; exit 72; }
REMOTE
  } | on_target "$new_system" "$release_id" "$lock_owner" "$lock_free" || stop_status=$?
  case $stop_status in
    0 | 72 | "$lock_free") return "$stop_status" ;;
    77)
      printf '%s\n' 'This deploy no longer holds the lock, so it leaves the rollback timer armed and the candidate running.' >&2
      rollback_deadline
      return 77
      ;;
  esac
  case $(target_state) in
    "$new_system inactive none") return 0 ;;
    "$new_system active none")
      printf '%s\n' 'The rollback timer could not be stopped, so it stays armed and the candidate keeps running.' >&2
      rollback_deadline
      return "$stop_status"
      ;;
    running)
      printf '%s\n' 'The state of the rollback timer could not be read, so it may still be armed. The candidate does not become the boot default.' >&2
      return "$stop_status"
      ;;
    *)
      printf '%s\n' 'The rollback ran during confirmation.' >&2
      return 72
      ;;
  esac
}

locked_stop() {
  local lock_status=0
  if ! lock_held; then
    retake_lock || lock_status=$?
    if ((lock_status != 0)); then
      printf '%s\n' 'Without the lock, this deploy leaves the rollback timer armed and the candidate running.' >&2
      rollback_deadline
      return "$lock_status"
    fi
  fi
  stop_rollback_timer
}

stop_rollback_timer_locked() {
  local stop_status=0
  locked_stop || stop_status=$?
  if ((stop_status == lock_free)); then
    printf 'The deploy lock on %s is free although its connection still runs. Waiting up to %d seconds for that connection to end.\n' \
      "$host" "$lock_end_seconds" >&2
    if await_lock_end; then
      stop_status=0
      locked_stop || stop_status=$?
    fi
  fi
  if ((stop_status == lock_free)); then
    printf 'This deploy could not take the lock on %s again, so it leaves the rollback timer armed and the candidate running.\n' "$host" >&2
    rollback_deadline
    return 1
  fi
  return "$stop_status"
}

install_boot_entries() {
  local install_status=0
  local restore=
  if [[ $action == switch ]]; then restore=$previous_system; fi
  if [[ -n $lifecycle ]]; then
    # shellcheck disable=SC2016 # expanded by the unit
    run_unit deploy-boot "$install_seconds" '"$1" deploy-commit "$0" "$2" "$3" "$4" "$5" "$6"' \
      "$lifecycle" "$new_system" "$revision" "$restore" "$action" "$release_record" || install_status=$?
  else
    run_unit deploy-boot "$install_seconds" "$(declare -f activate install_boot install_entries); install_entries \"\$@\"" "$new_system" "$restore" ||
      install_status=$?
  fi
  case $install_status in
    0) return 0 ;;
    73 | 82) return "$install_status" ;;
    85)
      printf '%s\n' 'The boot entry install refused: this deploy no longer owns the transaction on the target, the target rebooted since the deploy began, its rollback timer is not recorded as stopped, or the host holds. Nothing on the boot loader changed.' >&2
      return 85
      ;;
    *)
      printf '%s\n' \
        'The boot entry install reported no result. The system profile and the boot default may point at the candidate or at the previous system.' \
        "Read journalctl -u deploy-boot.service and readlink /nix/var/nix/profiles/system on $host before a reboot." >&2
      ;;
  esac
  [[ $action == boot ]] ||
    printf '%s\n' 'Check /run/current-system before taking further action. No rollback timer is armed.' >&2
  return 76
}

promote_release() {
  {
    declare -f release_complete
    cat <<'REMOTE'
set -euo pipefail

release_dir=$HOME/$1
new=$2
state_dir=$HOME/.local/state/nixos-config-deploy

if ! release_complete "$release_dir.source"; then
  printf 'The release record %s is missing or incomplete, so the release is not promoted.\n' "$release_dir.source" >&2
  exit 1
fi
grep -qxF "system=$new" "$release_dir.source" || printf 'system=%s\n' "$new" >>"$release_dir.source"
next_link=$state_dir/current.next.$$
trap 'rm -f -- "$next_link"' EXIT
ln -s -- "$release_dir" "$next_link"
mv -Tf -- "$next_link" "$state_dir/current"
trap - EXIT
printf 'Promoted release %s.\n' "$release_dir"
REMOTE
  } | on_target "$release_relative" "$new_system"
}

deploy() {
  build_candidate || return $?
  "${rsync_cmd[@]}" "$release_target/flake.lock" "$deploy_state_dir/flake.lock" || return $?
  local lock_blob
  lock_blob=$(git -C "$repo_dir" hash-object --path=flake.lock --stdin <"$deploy_state_dir/flake.lock") || return $?
  awk -F '\t' -v lock="$lock_blob" \
    'BEGIN { OFS = FS } $2 == "flake.lock" { $1 = lock } { print }' "$blobs" >"$blobs.final" || return $?
  "${rsync_cmd[@]}" "$blobs.final" "$release_target.blobs" || return $?
  ensure_lock || return $?
  lifecycle=$(target_lifecycle) || return $?
  if [[ $action != test && -n $lifecycle ]]; then
    as_root "$lifecycle" deploy-intent "$release_id" "$new_system" "$revision" "$recover" || return $?
  fi
  if [[ $action != boot ]]; then
    activate_with_rollback || return $?
    stop_rollback_timer_locked || return $?
    if [[ $action == switch && -n $lifecycle ]]; then
      as_root "$lifecycle" deploy-disarmed "$release_id" || {
        printf '%s\n' 'Could not record the stopped rollback timer, so the candidate keeps running without becoming the boot default. Both installers hold until --recover.' >&2
        return 1
      }
    fi
  fi
  if [[ $action != test ]]; then
    local install_status=0
    install_boot_entries || install_status=$?
    if ((install_status == 76)) && [[ -n $lifecycle ]]; then
      local outcome
      if outcome=$(as_root "$lifecycle" deploy-hold "$release_id"); then
        case $outcome in
          committed)
            printf 'The target records that the boot entry install of release %s completed.\n' "$release_id" >&2
            install_status=0
            ;;
          ended)
            printf 'The target records that the boot entry install of release %s ended without making the candidate the boot default, and restored what it changed.\n' "$release_id" >&2
            install_status=73
            ;;
          *) printf 'Both installers of %s now hold until a deploy with --recover or upgrade --recover.\n' "$host" >&2 ;;
        esac
      else
        printf 'Could not record a hold on %s; check it before anything else installs there.\n' "$host" >&2
      fi
    fi
    ((install_status == 0)) || return "$install_status"
  fi
  promote_release
}

if deploy; then
  cp -- "$deploy_state_dir/flake.lock" "$repo_dir/flake.lock"
  if [[ -n $removed_packages ]]; then
    printf 'This deploy removed: %s.\n' "${removed_packages// /, }"
  fi
  printf 'Deployment completed from release %s.\n' "$release_id"
else
  status=$?
  printf 'Deployment failed on %s (exit %d).\n' "$host" "$status" >&2
  printf 'The failed candidate remains at ~/%s for inspection.\n' "$release_relative" >&2
  printf '%s\n' 'The previous current release and local flake.lock were not changed.' >&2
  exit "$status"
fi
