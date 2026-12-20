#!/usr/bin/env bash
# usage: install-report failed|installed|drain|postponed
# Producers snapshot the event locally. Only the retry timer contacts GitHub:
# drain delivers the queued events, and postponed reports a day of deferred
# installs.
set -euo pipefail

mode=${1:-}
case $mode in
  failed | installed | drain | postponed) ;;
  *)
    echo "usage: install-report failed|installed|drain|postponed" >&2
    exit 2
    ;;
esac
state=/var/lib/nixos-upgrade
reported=$state/reported
queue=$state/outbox
incidents=$state/incidents
umask 077
mkdir -p "$queue"
shopt -s nullglob
repo=OmerFarukOruc/nixos-config
host=${HOST:?}
labels=(--label install-failed --label "host:$host")
step='' what='' drv='' details='' class='' check='' needs='' code='' digest=''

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

# nixos-upgrade-failed names the class and the failed check of this candidate
# in failure; without that record the class is unknown.
classify() {
  local log build_log
  outcome=unknown
  if [[ -s $state/phase ]]; then outcome=$(<"$state/phase"); fi
  phase=$outcome
  if [[ -s $state/failed-phase ]]; then phase=$(<"$state/failed-phase"); fi
  if [[ -s $state/failure && $(field failure candidate) == "$candidate" ]]; then
    class=$(field failure class)
    check=$(field failure check)
  fi
  [[ -n $class ]] || class=unknown
  check=${check:-$phase}
  check=${check//$'\t'/ }
  if [[ $phase == snapshot ]]; then
    # No journal line, which can name a private file.
    step=snapshot
    what='secrets snapshot'
    code=$(field failure code)
    digest=$(field failure digest)
    [[ $check == 'secrets snapshot: '* ]] || check='secrets snapshot: unknown'
    details=$(printf 'Host: %s\nSnapshot: %s\nReason: %s' "$host" "${digest:-unknown}" "${check#secrets snapshot: }")
    return
  fi
  log=$(journalctl -u nixos-upgrade "_SYSTEMD_INVOCATION_ID=${MONITOR_INVOCATION_ID:-}" -o cat --no-pager 2>/dev/null || true)
  if [[ $class == build ]]; then
    step=build
    if [[ $check == 'build '* ]]; then drv=${check#build }; fi
    [[ -z $drv || $(private_filter <<<"$drv") == "$drv" ]] || drv=''
    if [[ $check == 'secrets check: '* ]]; then
      # No journal line, which can name a private file.
      step=secrets
      what='secrets check'
      details=$(printf 'Host: %s\nReason: %s' "$host" "${check#secrets check: }")
    elif [[ $check == preflight ]]; then
      step=switch
      what=preflight
      details=$(tail -n 12 <<<"$log" | public_text)
    elif [[ -n $drv ]]; then
      what="build of $(basename "$drv" .drv | cut -d- -f2-)"
      build_log=$(nix log --offline "$drv" 2>/dev/null | tail -n 40 || true)
      [[ -n $build_log ]] || build_log=$(tail -n 40 <<<"$log")
      details=$(public_text <<<"$build_log")
    else
      what="evaluation or build"
      details=$(tail -n 40 <<<"$log" | public_text)
    fi
    return
  fi
  step=switch
  what=${class/-/ }
  if [[ -s $state/failed-units ]]; then
    details=$(public_text <"$state/failed-units")
  elif [[ $class == unknown && -n $log ]]; then
    details=$(tail -n 40 <<<"$log" | public_text)
  else
    details="No failed units recorded. Check the host journal."
  fi
}

field() {
  [[ -e $state/$1 ]] || return 0
  sed -n "s/^$2=//p" "$state/$1" | head -n 1
}

# A check is named by a token: build, activation, health, boot, unit:NAME,
# session:NAME and cap:NAME for one check of the health step, or boot:NAME for
# one check of a boot. The health step of an install checks the access units,
# and the probes and session services its baseline recorded.
baseline_checks() {
  local file name
  for file in "$state"/baseline/*; do
    name=${file##*/}
    case $name in
      session) sed '/^$/d; s/^/session:/' "$file" ;;
      *.service) echo "unit:$name" ;;
      *) echo "cap:$name" ;;
    esac
  done
  # The trial checks the NVIDIA CDI generator wherever it is installed.
  if [[ -f /etc/systemd/system/nvidia-container-toolkit-cdi-generator.service ]]; then echo cap:cdi; fi
  for name in ${RECOVERY_UNITS:-}; do echo "unit:$name"; done
}

# The tokens a failure needs before it closes: the same check passing again,
# or for a build, a later build. A health failure that names no check needs
# every check its run made. Any other failure needs an install whose
# activation and health pass and a staged system that passes its boot check.
needs_of() {
  local line=${2#health} name
  local -a names
  case $1 in
    build) echo build ;;
    activation) echo activation ;;
    boot-check)
      echo boot
      # A failed boot check names the checks that failed after its last colon.
      line=${2#boot check: }
      read -ra names <<<"${line##*: }"
      if ((${#names[@]})) && ! printf '%s\n' "${names[@]}" | grep -Evqx '[A-Za-z0-9@_.:-]+[.]service|ssh|network|render|gpu|cdi'; then
        printf 'boot:%s\n' "${names[@]}"
      fi
      ;;
    health)
      echo health
      line=${line#: }
      case $line in
        'These session services broke after the switch: '* | 'These required checks, '*)
          read -ra names <<<"${line##*: }"
          for name in "${names[@]}"; do
            if [[ $line == 'These session'* ]]; then
              echo "session:$name"
            elif [[ $name == *.service ]]; then
              echo "unit:$name"
            else
              echo "cap:$name"
            fi
          done
          ;;
        'Inactive '*) echo "unit:${line#Inactive }" ;;
        'NVIDIA CDI generator'*) echo cap:cdi ;;
        *) baseline_checks ;;
      esac
      ;;
    *) printf '%s\n' activation boot health ;;
  esac | tr -d '\t' | sort -u | paste -sd ' '
}

closes_when() {
  local token phrase text=''
  for token in $1; do
    case $token in
      build) phrase="a later install of main" ;;
      activation) phrase="a later install whose activation passes" ;;
      health) phrase="a later install whose health checks pass" ;;
      boot) phrase="a later staged system that passes its boot check" ;;
      boot:*) phrase="${token#boot:} passing a later boot check" ;;
      *) phrase="$token passing in a later install" ;;
    esac
    text+=${text:+; }$phrase
  done
  echo "$text"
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
  if [[ $step == snapshot && ($code == 42 || $code == 44) ]]; then
    echo "No build failed: $host has no usable secrets bundle for this revision. Omer delivers it with \`scripts/deliver-secrets.sh\` from the PC that holds the private folder, and the next hourly run on $host then installs \`main\` by itself. Change code only when a bundle was delivered and is still refused."
  elif [[ $step == snapshot ]]; then
    echo "No build failed: $host could not stage the secrets bundle for this revision. Read the cause on $host: \`ssh $SSH_LOGIN\`, then \`journalctl -u nixos-upgrade\`. It can name private files, so keep it out of this issue. \`secrets-snapshot/README.md\` lists the exit codes."
  elif [[ $step == secrets ]]; then
    echo "No build failed, and no code change helps: $host kept its running system, because its own keys would not install the secrets of this revision. Omer reads the cause on $host: \`ssh $SSH_LOGIN\`, then \`journalctl -u nixos-upgrade\`. It names private files, so keep it out of this issue. Either the files name the wrong recipient, or the host lost or damaged a key. Do not make a new key on the host before he decides."
  elif [[ $step == switch ]]; then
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
  echo "   This failure closes on $(closes_when "$needs" | public_text)."
}

failure_body() {
  local candidate=$1 good=$2 heading='Log (last 40 lines)'
  [[ $step != switch ]] || heading='Switch diagnostics (failed units may predate this attempt)'
  [[ $step != snapshot ]] || heading='Secrets snapshot'
  [[ $step != secrets ]] || heading='Secrets check'
  cat <<EOF
## What failed
$host could not install \`main\` at $candidate ($(date -u '+%F %H:%M UTC')). Check for a recovery hold before retrying.

| Host | $host |
| --- | --- |
| Failed step | $step ($phase) |
| Last recorded phase | $outcome |
| Failure class | $class |
| Failed check | $(public_text <<<"$check") |
| Closes when | $(closes_when "$needs" | public_text) |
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

The issue closes once each failure it records has its proof, the active and booted boot files match and the remote access units are active. Verify the affected function separately.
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

# Each open failure of the host's issue, one per line with tabs: the id of
# the event that recorded it, its time, class, key (a digest of class and
# check), the tokens it still needs, candidate and check.
write_incidents() {
  cat >"$incidents.new" && sync "$incidents.new" && mv "$incidents.new" "$incidents" && sync "$state"
}

# A release before failure classes records no incidents. Each failure it
# queued becomes one, even after incidents exists, since a host can boot such
# a release again: a failed boot check or a build when its report says so, and
# otherwise one that needs every proof. So does the open issue it reported
# before incidents existed, whose earlier failures are unknown. Runs under the
# write lock.
migrate_incidents() {
  local event id needs kind fresh=false
  [[ -e $incidents ]] || fresh=true
  {
    if ! $fresh; then cat "$incidents"; fi
    for event in "$queue"/*.json; do
      jq -e '.mode == "failed" and .version != 2' "$event" >/dev/null 2>&1 || continue
      id=$(jq -r .id "$event")
      if ! $fresh && awk -F '\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$incidents"; then continue; fi
      if jq -e '.body | contains("boot check failed: ")' "$event" >/dev/null; then
        kind=boot-check needs=boot
      elif jq -e '.body | contains("| Failed step | build (")' "$event" >/dev/null; then
        kind=build needs=build
      else
        kind=unknown needs='activation boot health'
      fi
      printf '%s\t%s\t%s\tlegacy-%s\t%s\t-\tfailure from a release before failure classes\n' \
        "$id" "$(stat -c %Y "$event")" "$kind" "$id" "$needs"
    done
    if $fresh && [[ -e $reported ]]; then
      printf -- '-\t%s\tunknown\tlegacy\tactivation boot health\t-\tfailure from a release before failure classes\n' \
        "$(stat -c %Y "$reported")"
    fi
  } | write_incidents
}

# Sets proven: each token a proof gave since the time it holds. build: the
# build of the installed revision. The health step of the install that runs
# this passes activation, health and each check it ran (baseline_checks), and
# the network only when its trial recorded it passing (trial-checks). boot:
# the last boot check that accepted a staged system, whoever staged it, and
# boot:NAME each check that passed at the last acceptance (boot-checks).
prove() {
  local time token system name
  time=$(awk -v rev="$(revision_of)" '$2 == rev && $3 == "build" { t = $1 } END { print t + 0 }' "$state/events" 2>/dev/null) || time=0
  proven[build]=${time:-0}
  if [[ -n ${INVOCATION_ID:-} ]] && [[ $INVOCATION_ID =~ ^[A-Za-z0-9_-]+$ ]]; then
    time=$(awk -v id="$INVOCATION_ID" '$4 == id && $3 == "health" { t = $1 } END { print t + 0 }' "$state/events" 2>/dev/null) || time=0
    if ((time > 0)); then
      while read -r token; do proven[$token]=$time; done < <(
        printf '%s\n' activation health
        baseline_checks | sed '/^cap:network$/d'
        if [[ $(field trial-checks invocation) == "$INVOCATION_ID" && " $(field trial-checks passed) " == *" network "* ]]; then
          echo cap:network
        fi
      )
    fi
  fi
  time=$(awk '$3 == "accepted" { t = $1 } END { print t + 0 }' "$state/events" 2>/dev/null) || time=0
  system=$(field accepted system)
  if [[ $(field accepted source) == boot && -n $system && /run/current-system -ef $system && /run/booted-system -ef $system ]] &&
    [[ $(field accepted time) =~ ^[0-9]+$ ]] && (($(field accepted time) > time)); then
    time=$(field accepted time)
  fi
  proven[boot]=${time:-0}
  time=$(field boot-checks time)
  if [[ $time =~ ^[0-9]+$ ]]; then
    for name in $(field boot-checks passed); do proven["boot:$name"]=$time; done
  fi
}

enqueue() {
  local part unit candidate good recorded body title='' id seq=0 file line open='' when key need remaining first
  local -a fields
  exec 8>"$queue/write.lock"
  flock 8
  migrate_incidents || return 1
  local pending=("$queue"/*.json)
  id=$(cat /proc/sys/kernel/random/uuid)
  if [[ $mode == installed ]]; then
    local -A proven=()
    prove
    while IFS= read -r line; do
      IFS=$'\t' read -r _ when _ _ needs _ <<<"$line"
      remaining=''
      for need in $needs; do
        if ! [[ -n ${proven[$need]:-} && ${proven[$need]} -gt 0 && ${proven[$need]} -ge $when ]]; then remaining+=" $need"; fi
      done
      if [[ -n $remaining ]]; then
        IFS=$'\t' read -ra fields <<<"$line"
        fields[4]=${remaining# }
        open+=$(
          IFS=$'\t'
          echo "${fields[*]}"
        )$'\n'
        echo "install-report: leaving the issue open until $(closes_when "${remaining# }")"
      fi
    done <"$incidents"
    printf '%s' "$open" | write_incidents || return 1
    [[ -z $open ]] || return 0
    [[ -e $reported || ${#pending[@]} != 0 ]] || return 0
    if ((${#pending[@]})) && jq -e '.mode == "installed" and .version == 2' "${pending[-1]}" >/dev/null; then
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
    body="Installed \`$(revision_of)\` at $(date -u '+%F %H:%M UTC'). Each failure this issue records has its proof, boot files match and ${units[*]} passed the local activity check."
  else
    candidate=$(field failure candidate)
    [[ -n $candidate ]] || candidate=$(<"$state/candidate")
    good=$(revision_of)
    recorded=$(sed -n 's/^system=//p' "$state/installed" 2>/dev/null || true)
    classify
    key=$(printf '%s\n%s' "$class" "$check${digest:+ $digest}" | sha256sum | cut -c1-16)
    # A snapshot that stays unusable, or keys that stay wrong, fail every few
    # hours until someone acts.
    # Its event keeps the id of the open incident, so the issue that already
    # shows it gets no second post.
    first=$(awk -F '\t' -v key="$key" '$4 == key { print $1 }' "$incidents")
    if [[ $step == snapshot || $step == secrets ]] && [[ -n $first ]]; then id=$first; fi
    # A failure that comes back keeps every proof it still needed.
    needs=$({
      needs_of "$class" "$check" | tr ' ' '\n'
      awk -F '\t' -v key="$key" '$4 == key { gsub(" ", "\n", $5); print $5 }' "$incidents"
    } | sed '/^$/d' | sort -u | paste -sd ' ')
    title="$host: hourly install fails at ${candidate:0:12} ($what)"
    title=${title:0:240}
    body=$(failure_body "$candidate" "$good")
    if ((${#body} > 60000)); then body="${body:0:60000}"$'\n[report truncated]'; fi
    # The incident goes first: an event without one could close on any install.
    {
      awk -F '\t' -v key="$key" '$4 != key' "$incidents"
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$(date +%s)" "$class" "$key" "$needs" "$candidate" "${check//$'\t'/ }"
    } | write_incidents || return 1
    if compgen -G "$queue/*-$id.json" >/dev/null; then return 0; fi
  fi
  if ((${#pending[@]})); then
    seq=${pending[-1]##*/}
    seq=$((10#${seq%%-*}))
  fi
  printf -v file '%s/%020d-%s.json' "$queue" "$((seq + 1))" "$id"
  jq -n --arg mode "$mode" --arg title "$title" --arg id "$id" --arg body "$body" --arg class "$class" --arg check "$check" \
    --arg needs "${needs:-}" \
    '{version:2, mode:$mode, title:$title, id:$id, body:$body} + if $mode == "failed" then {class:$class, check:$check, needs:$needs} else {} end' >"$queue/event.new"
  sync "$queue/event.new"
  mv "$queue/event.new" "$file"
  sync "$queue"
}

deliver() {
  local file=$1 number marker body title kind posts url previous=''
  kind=$(jq -er .mode "$file")
  marker=$(jq -er .id "$file")
  marker="<!-- install-report $marker -->"
  body=$(jq -er .body "$file")
  body+=$'\n\n'"$marker"
  if [[ -s $reported ]]; then previous=$(<"$reported"); fi
  if [[ $kind == installed ]] && ! jq -e '.version == 2' "$file" >/dev/null; then
    echo "install-report: a recovery from a release before failure classes closes nothing; the issue waits for the proof of each failure" >&2
    (
      flock 8
      rm "$file"
      sync "$queue"
    ) 8>"$queue/write.lock"
    return 0
  fi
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
    # Another issue replaces one that was reported and is closed now, such as
    # by hand, so only the failures of events not delivered yet stay open.
    if [[ $kind == failed && -n $previous && $number != "$previous" ]]; then
      awk -F '\t' 'NR == FNR { keep[$0]; next } $1 in keep' <(jq -r .id "$queue"/*.json) "$incidents" | write_incidents
    fi
    rm "$file"
    sync "$queue"
  ) 8>"$queue/write.lock"
}

# A run that defers activation keeps the running system and exits cleanly.
# One issue reports an episode of such runs that spans a day, and it closes
# once a run finishes an install, stages one or finds nothing to install.
postponed=$state/postponed
finished='^(healthy|unchanged|awaiting-reboot|accepted)$'

# The first and last deferred run since the last run that finished, if any.
episode() {
  awk -v finished="$finished" '$3 ~ finished { first = last = 0; next }
    $3 == "deferred" { if (!first) first = $1; last = $1 }
    END { if (first) print first, last }' "$state/events" 2>/dev/null || true
}

postponed_title() {
  echo "$host: hourly install postponed since $(date -u -d "@$1" '+%F %H:%M UTC')"
}

# The issue of an episode, found by its title: a lost reply to the create
# leaves an issue the receipt does not name.
find_postponed() {
  local title
  title=$(postponed_title "$1")
  gh api --paginate "repos/$repo/issues?state=all&labels=install-postponed,host:$host&per_page=100" \
    --jq '.[] | select(.pull_request | not) | [.number, .title] | @tsv' |
    awk -F '\t' -v title="$title" '$2 == title && !found { found = $1 } END { print found }'
}

postponed_body() {
  local reason candidate
  reason=$(journalctl -u nixos-upgrade.service --since "@$1" -o cat 2>/dev/null | grep '^Activation postponed' | tail -n 1) || true
  reason=$(public_text <<<"${reason:-(the journal holds no reason since then)}")
  candidate=$(cat "$state/candidate" 2>/dev/null) ||
    candidate=$(awk '$3 == "deferred" { rev = $2 } END { print rev }' "$state/events")
  cat <<EOF
Hourly installs on $host have postponed activating \`main\` since $(date -u -d "@$1" '+%F %H:%M UTC'), the latest at $(date -u -d "@$2" '+%F %H:%M UTC'). Each such run keeps the running system and reports no failure.

- Last recorded install: \`$(revision_of | grep . || echo unknown)\`
- Waiting to install: \`${candidate:-unknown}\`
- Latest reason, from \`journalctl -u nixos-upgrade\` on $host: ${reason:-(left out: it names a private value)}

What postpones an install: docs/workstations.md, Failures and notifications. This issue closes on its own once an hourly install finishes, stages a system for the next boot or finds nothing to install.
EOF
}

write_receipt() {
  printf '%s\n' "$1" >"$postponed.new" && sync "$postponed.new" && mv "$postponed.new" "$postponed" && sync "$state"
}

close_postponed() {
  local noted=$1 number=$2 status when='' rev phase text marker posts
  if [[ $number == new ]]; then number=$(find_postponed "$noted"); fi
  if [[ -n $number ]]; then
    status=$(issue_state "$number")
    if [[ $status == open ]]; then
      read -r when rev phase _ < <(awk -v finished="$finished" -v since="$noted" \
        '$1 >= since && $3 ~ finished { line = $0 } END { print line }' "$state/events" 2>/dev/null) || true
      text="No hourly install defers now."
      if [[ $when =~ ^[0-9]+$ ]]; then
        text="The hourly install moved on at $(date -u -d "@$when" '+%F %H:%M UTC'): $phase, \`${rev:0:12}\`."
      fi
      marker="<!-- install-postponed $noted -->"
      posts=$(gh api --paginate "repos/$repo/issues/$number/comments" --jq '.[].body')
      if ! grep -Fxq -- "$marker" <<<"${posts//$'\r'/}"; then
        gh issue comment "$number" -R "$repo" --body "$text"$'\n\n'"$marker" >/dev/null
      fi
      gh issue close "$number" -R "$repo" >/dev/null
    fi
  fi
  rm -f "$postponed"
  sync "$state"
}

open_postponed() {
  local first=$1 last=$2 number url
  # The receipt goes first, so an episode that ends before the reply still
  # finds its issue to close.
  write_receipt "$first new"
  number=$(find_postponed "$first")
  if [[ -z $number ]]; then
    gh label create install-postponed -R "$repo" --color FBCA04 --description "A host has postponed installing main for a day" --force >/dev/null
    gh label create "host:$host" -R "$repo" --color 5319E7 --description "Reported by $host" --force >/dev/null
    url=$(gh issue create -R "$repo" --title "$(postponed_title "$first")" --label install-postponed --label "host:$host" \
      --assignee "${repo%%/*}" --body "$(postponed_body "$first" "$last")")
    number=${url##*/}
  fi
  [[ $number =~ ^[0-9]+$ ]]
  write_receipt "$first $number"
}

report_postponed() {
  local first='' last='' noted='' number='' close=false open=false
  exec 9>"$state/postponed.lock"
  flock -n 9 || exit 0
  read -r first last < <(episode) || true
  if [[ -e $postponed ]]; then
    read -r noted number <"$postponed" || true
    if ! [[ $noted =~ ^[0-9]+$ && $number =~ ^([0-9]+|new)$ ]]; then
      echo "install-report: removing the malformed receipt $postponed" >&2
      rm -f "$postponed"
      noted='' number=''
    fi
  fi
  if [[ -z $first && -z $noted ]]; then
    rm -f "$state/postponing"
    # A run that defers after the read above sets the flag again only after
    # this removal; one that deferred before it is in this read.
    read -r first last < <(episode) || true
    if [[ -n $first ]]; then touch "$state/postponing"; fi
    exit 0
  fi
  if [[ -n $noted && $noted != "$first" ]]; then close=true; fi
  if [[ -n $first ]] && ((last - first >= 86400)) && [[ $noted != "$first" || $number == new ]]; then open=true; fi
  $close || $open || exit 0
  GH_TOKEN=$(gh-token generate --app-id "$(<"${APP_ID_FILE:?}")" --key "${KEY_FILE:?}" --token-only)
  export GH_TOKEN
  if $close; then close_postponed "$noted" "$number"; fi
  if $open; then open_postponed "$first" "$last"; fi
}

if [[ $mode == postponed ]]; then
  report_postponed
  exit 0
fi
if [[ $mode != drain ]]; then
  enqueue
  exit 0
fi
exec 9>"$queue/drain.lock"
flock -n 9 || exit 0
events=("$queue"/*.json)
((${#events[@]})) || exit 0
(
  flock 8
  migrate_incidents
) 8>"$queue/write.lock"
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
