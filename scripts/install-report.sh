#!/usr/bin/env bash
# usage: install-report failed|installed|drain
# Producers snapshot the event locally. Only the retry timer contacts GitHub.
set -euo pipefail

mode=${1:-}
case $mode in
  failed | installed | drain) ;;
  *)
    echo "usage: install-report failed|installed|drain" >&2
    exit 2
    ;;
esac
state=/var/lib/nixos-upgrade
reported=$state/reported
queue=$state/outbox
umask 077
mkdir -p "$queue"
shopt -s nullglob
repo=OmerFarukOruc/nixos-config
host=${HOST:?}
labels=(--label install-failed --label "host:$host")
step='' what='' drv='' details=''

revision_of() {
  sed -n 's/^revision=//p' "$state/installed" 2>/dev/null || true
}

issue_state() {
  local status
  if status=$(gh api "repos/$repo/issues/$1" --include --jq .state); then
    status=${status##*$'\n'}
    [[ $status == open || $status == closed ]] || return 1
    echo "$status"
  else
    [[ $status =~ ^HTTP/[^[:space:]]+[[:space:]](404|410)[[:space:]] ]] || return 1
    echo closed
  fi
}

open_issue() {
  local number status
  # Old releases left an empty marker. A lost create reply also needs discovery.
  if [[ -s $reported ]]; then
    number=$(<"$reported") || return 1
    [[ $number =~ ^[0-9]+$ ]] || return 1
    status=$(issue_state "$number") || return 1
    if [[ $status == open ]]; then
      echo "$number"
      return 0
    fi
  fi
  number=$(gh api "repos/$repo/issues?state=open&labels=install-failed,host:$host" --jq '[.[] | select(.pull_request | not)][0].number // empty') || return 1
  [[ -n $number ]] || return 0
  # A list can still include an issue we just closed in this batch.
  status=$(issue_state "$number") || return 1
  if [[ $status == open ]]; then echo "$number"; fi
}

private_filter() {
  local patterns
  patterns=$(sed 's/\r//; s/^[[:space:]]*//; s/[[:space:]]*$//' "${VALUES_FILE:-/dev/null}" 2>/dev/null | grep -v '^$' || true)
  if [[ -n $patterns ]]; then
    grep -v -F -e "$patterns" || true
  else
    cat >/dev/null
    echo "(left out: $host has no private-values list to filter this text with, and the repository is public)"
  fi
}

public_text() {
  local text
  text=$(private_filter)
  if gitleaks stdin --no-banner --log-level error >/dev/null 2>&1 <<<"$text"; then
    printf '%s\n' "$text"
  else
    echo "(left out: gitleaks found a possible secret in this text; read it on $host)"
  fi
}

classify() {
  local log build_log
  phase=unknown
  outcome=unknown
  if [[ -s $state/phase ]]; then outcome=$(<"$state/phase"); fi
  phase=$outcome
  if [[ -s $state/failed-phase ]]; then phase=$(<"$state/failed-phase"); fi
  case $phase in
    preflight)
      step=switch
      what=preflight
      drv=
      details=$(tail -n 12 <<<"$log" | public_text)
      return
      ;;
    activation | boot | health | recovery-required)
      step=switch
      what=$phase
      drv=
      details="No failed units recorded. Check the host journal."
      if [[ -s $state/failed-units ]]; then details=$(public_text <"$state/failed-units"); fi
      return
      ;;
  esac
  log=$(journalctl -u nixos-upgrade "_SYSTEMD_INVOCATION_ID=${MONITOR_INVOCATION_ID:-}" -o cat --no-pager 2>/dev/null || true)
  drv=$(grep -o -m 1 -E "error: (builder for|Cannot build) '/nix/store/[^']*\.drv'" <<<"$log" | grep -o "/nix/store/[^']*" || true)
  [[ -z $drv || $(private_filter <<<"$drv") == "$drv" ]] || drv=''
  if [[ -n $drv ]]; then
    step=build
    what="build of $(basename "$drv" .drv | cut -d- -f2-)"
    build_log=$(nix log --offline "$drv" 2>/dev/null | tail -n 40 || true)
    [[ -n $build_log ]] || build_log=$(tail -n 40 <<<"$log")
    details=$(public_text <<<"$build_log")
  elif grep -Fq 'Failed to start transient service unit: Unit nixos-rebuild-switch-to-configuration.service' <<<"$log"; then
    step=switch
    what="switch service could not start"
    details="systemd could not start nixos-rebuild-switch-to-configuration.service."
  elif grep -Fq 'switching to system configuration' <<<"$log"; then
    step=switch
    what=switch
    details=$(systemctl --failed --no-legend --plain 2>/dev/null | awk '$1 != "nixos-upgrade.service" {print $1}' | public_text || echo 'Could not list failed units.')
  else
    step=build
    what="evaluation or build"
    details=$(tail -n 40 <<<"$log" | public_text)
  fi
}

commits_since() {
  local good=$1 candidate=$2
  if [[ -n $good ]] && git -C "$state/repo.git" cat-file -e "$good^{commit}" 2>/dev/null; then
    git -C "$state/repo.git" log -n 30 --format='%n%h %s' --name-only "$good..$candidate" | sed '/^$/d'
  else
    echo "(unknown: $host has no record of its last installed revision)"
  fi
}

reproduce() {
  local candidate=$1
  if [[ $step == switch ]]; then
    echo "Read the failed units on $host: \`ssh $SSH_LOGIN\`, then \`journalctl -u nixos-upgrade -b\` and \`systemctl --failed\`."
  else
    echo "Reproduce the build on the host you work on, never over SSH: in a worktree at $candidate, run \`scripts/build.sh\` on the failed package's attribute, such as \`.#nixosConfigurations.$host.pkgs.<name>\`, and on \`.#nixosConfigurations.$host.config.system.build.toplevel\` only when the package has no attribute of its own."
  fi
}

proof() {
  echo "After the fix lands, run \`upgrade\` on $host (\`ssh $SSH_LOGIN upgrade\`); \`cat $state/installed\` then shows the new revision. Check the booted kernel and the affected service before declaring recovery."
  if [[ ${REBOOTS:-false} == true ]]; then
    echo "   A fix that changes the kernel, the initrd or the kernel modules installs at $host's night reboot, so \`installed\` and this issue change at the first hourly run after it."
  fi
}

failure_body() {
  local candidate=$1 good=$2 heading='Log (last 40 lines)'
  [[ $step != switch ]] || heading='Switch diagnostics (failed units may predate this attempt)'
  cat <<EOF
## What failed
$host could not install \`main\` at $candidate ($(date -u '+%F %H:%M UTC')). Check for a recovery hold before retrying.

| Host | $host |
| --- | --- |
| Failed step | $step ($phase) |
| Last recorded phase | $outcome |
| Failure group | $fingerprint |
| Failed package | ${drv:-none named} |
| Last recorded install | ${good:-unknown} |
| Failed revision | $candidate |
| Active system matches last recorded install | $(matches /run/current-system "$recorded") |
| Active system matches system profile | $(matches /run/current-system /nix/var/nix/profiles/system) |
| Active system matches booted system | $(matches /run/current-system /run/booted-system) |

These comparisons describe system paths at failure time. They do not establish service health or a successful rollback.

## $heading
\`\`\`
$details
\`\`\`

## Commits since the last recorded install
\`\`\`
$(commits_since "$good" "$candidate")
\`\`\`

## For the agent fixing this
1. Read \`AGENTS.md\`. $(reproduce "$candidate")
2. Fix the cause in a worktree and land it on \`main\` the way \`AGENTS.md\` says.
3. $(proof)

Closure requires a recorded install, matching boot files and active remote access units. Verify the affected function separately.
EOF
}

matches() {
  local left right
  if ! left=$(readlink -e "$1") || ! right=$(readlink -e "$2"); then
    echo unknown
  elif [[ $left == "$right" ]]; then
    echo yes
  else
    echo no
  fi
}

enqueue() {
  local part unit candidate good recorded body title='' id seq=0 file
  exec 8>"$queue/write.lock"
  flock 8
  local pending=("$queue"/*.json)
  if [[ $mode == installed ]]; then
    [[ -e $reported || ${#pending[@]} != 0 ]] || return 0
    if ((${#pending[@]})) && jq -e '.mode == "installed"' "${pending[-1]}" >/dev/null; then
      return 0
    fi
    for part in kernel initrd kernel-modules; do
      if [[ $(matches "/run/current-system/$part" "/run/booted-system/$part") != yes ]]; then
        echo "install-report: leaving the issue open until the active and booted $part match"
        return 0
      fi
    done
    local -a units
    read -ra units <<<"${RECOVERY_UNITS:?}"
    for unit in "${units[@]}"; do
      if ! systemctl is-active --quiet "$unit"; then
        echo "install-report: leaving the issue open until $unit is active"
        return 0
      fi
    done
    body="Installed \`$(revision_of)\` at $(date -u '+%F %H:%M UTC'). Boot files match and ${units[*]} passed the local activity check."
  else
    candidate=$(<"$state/candidate")
    good=$(revision_of)
    recorded=$(sed -n 's/^system=//p' "$state/installed" 2>/dev/null || true)
    classify
    fingerprint=$(printf '%s\n' "$phase" "${drv:-$details}" | sed -E 's|/nix/store/[a-z0-9]{32}-||g' | sha256sum | cut -c1-16)
    title="$host: hourly install fails at ${candidate:0:12} ($what)"
    title=${title:0:240}
    body=$(failure_body "$candidate" "$good")
    if ((${#body} > 60000)); then body="${body:0:60000}"$'\n[report truncated]'; fi
  fi
  id=$(cat /proc/sys/kernel/random/uuid)
  if ((${#pending[@]})); then
    seq=${pending[-1]##*/}
    seq=$((10#${seq%%-*}))
  fi
  printf -v file '%s/%020d-%s.json' "$queue" "$((seq + 1))" "$id"
  jq -n --arg mode "$mode" --arg title "$title" --arg id "$id" --arg body "$body" \
    '{mode:$mode, title:$title, id:$id, body:$body}' >"$queue/event.new"
  sync "$queue/event.new"
  mv "$queue/event.new" "$file"
  sync "$queue"
}

deliver() {
  local file=$1 number marker body title kind posts url
  kind=$(jq -er .mode "$file")
  marker=$(jq -er .id "$file")
  marker="<!-- install-report $marker -->"
  body=$(jq -er .body "$file")
  body+=$'\n\n'"$marker"
  number=$(open_issue)
  if [[ -n $number ]]; then
    posts=$(gh issue view "$number" -R "$repo" --json body --jq .body)
    posts+=$'\n'"$(gh api --paginate "repos/$repo/issues/$number/comments" --jq '.[].body')"
    if ! grep -Fxq -- "$marker" <<<"${posts//$'\r'/}"; then
      gh issue comment "$number" -R "$repo" --body "$body" >/dev/null
    fi
    if [[ $kind == installed ]]; then
      gh issue close "$number" -R "$repo" >/dev/null
    else
      gh issue edit "$number" -R "$repo" --add-assignee "${repo%%/*}" >/dev/null
    fi
  elif [[ $kind == failed ]]; then
    title=$(jq -er .title "$file")
    gh label create install-failed -R "$repo" --color B60205 --description "A host could not install main" --force >/dev/null
    gh label create "host:$host" -R "$repo" --color 5319E7 --description "Reported by $host" --force >/dev/null
    url=$(gh issue create -R "$repo" --title "$title" "${labels[@]}" --assignee "${repo%%/*}" --body "$body")
    number=${url##*/}
    [[ $number =~ ^[0-9]+$ ]]
  fi
  (
    flock 8
    if [[ $kind == installed ]]; then
      rm -f "$reported"
    else
      echo "$number" >"$reported.new"
      sync "$reported.new"
      mv "$reported.new" "$reported"
      sync "$state"
    fi
    rm "$file"
    sync "$queue"
  ) 8>"$queue/write.lock"
}

if [[ $mode != drain ]]; then
  enqueue
  exit 0
fi
exec 9>"$queue/drain.lock"
flock -n 9 || exit 0
events=("$queue"/*.json)
((${#events[@]})) || exit 0
trap 'if (( $? != 0 )); then echo "install-report: delivery failed, queued events will retry" >&2; fi' EXIT
GH_TOKEN=$(gh-token generate --app-id "$(<"${APP_ID_FILE:?}")" --key "${KEY_FILE:?}" --token-only)
export GH_TOKEN
for event in "${events[@]}"; do
  if ! jq -e '
    def nonempty: type == "string" and length > 0;
    (.id | nonempty) and (.body | nonempty) and
      ((.mode == "failed" and (.title | nonempty)) or
       (.mode == "installed" and (.title | type == "string")))
  ' "$event" >/dev/null; then
    echo "install-report: invalid event $event, keeping it for inspection" >&2
    mv "$event" "$event.rejected"
    continue
  fi
  deliver "$event"
done
