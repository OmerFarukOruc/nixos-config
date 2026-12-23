#!/usr/bin/env bash
# usage: ci/update.sh [move STATE | publish STATE]
# move moves the apps and inputs, checks each move, and writes the commits that
# pass and what the run found to STATE, a new folder outside the checkout. It
# runs the code of the moved inputs, so it gets no token that can write and no
# API key. publish runs in a checkout of the commit move started from, pushes
# the commits of STATE to main and updates the issues; it runs no code of the
# moved inputs. Without an argument, both run in turn in this checkout, which
# is for a scratch clone only, because move then runs with the same git and gh
# login as publish.
set -euo pipefail
if [[ -v ANTHROPIC_API_KEY ]]; then
  exec env -u ANTHROPIC_API_KEY UPDATE_TRIAGE_KEY_FD=3 "$0" "$@" 3<<<"$ANTHROPIC_API_KEY"
fi
triage_key=
if [[ ${UPDATE_TRIAGE_KEY_FD:-} == 3 ]]; then
  IFS= read -r -u 3 triage_key || true
  exec 3<&-
  unset UPDATE_TRIAGE_KEY_FD
fi
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/build-error.sh

action=${1:-both}
case $action in
  move | publish) logs=${2:?usage: $0 [move STATE | publish STATE]} ;;
  both) logs=$(mktemp -d)/state ;;
  *)
    echo "usage: $0 [move STATE | publish STATE]" >&2
    exit 2
    ;;
esac
[[ $action != move ]] || mkdir "$logs"
if [[ $action == move && -n $triage_key ]]; then
  echo "::error::move runs the code of the moved inputs, so it takes no ANTHROPIC_API_KEY."
  exit 2
fi
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
run_url=${GITHUB_RUN_ID:+${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-}/actions/runs/$GITHUB_RUN_ID}
base=$(git rev-parse HEAD)
head=$base
failed=()
reasons=()
stalled=false
pushed=false
owner=

# drop STEP COMMIT LOG: undoes the move back to COMMIT and records STEP with
# the error line of LOG.
drop() {
  failed+=("$1")
  reasons+=("$(build_error "$3")")
  echo "::error::$1 failed; nothing of it is pushed."
  echo "$1 failed; nothing of it is pushed." >>"$summary"
  git reset --quiet --hard "$2"
  git clean -fdq
}

report_warnings() {
  local kind item text
  while IFS=$'\t' read -r kind item text; do
    echo "::warning::$text"
    echo "- $text" >>"$summary"
    [[ $kind != stalled ]] || stalled=true
  done <"$1"
}

commit() {
  local subject=$1 changes=$2 others
  shift 2
  nix fmt --no-update-lock-file && git add -u -- "$@" || return
  others=$(git status --porcelain --untracked-files=no | grep -v '^[MADR]  ' || true)
  if [[ -n $others ]]; then
    printf 'The move changed files outside %s:\n%s\n' "$*" "$others" >&2
    return 1
  fi
  printf '%s\n\n' "$subject" | cat - "$changes" | git commit --quiet -F -
}

move() {
  local mode=$1 subject=$2 before changes=$logs/$1.changes
  shift 2
  before=$(git rev-parse HEAD)
  echo "::group::Move the $mode"
  if ! scripts/prepare-update.sh "$mode" nixos-rog "$changes" "$logs/$mode.warnings" 2>&1 | tee "$logs/$mode.log"; then
    echo "::endgroup::"
    drop "$mode" "$before" "$logs/$mode.log"
    return 0
  fi
  report_warnings "$logs/$mode.warnings"
  if [[ ! -s $changes ]]; then
    echo "No $mode moved."
    echo "::endgroup::"
    return 0
  fi
  if ! commit "$subject" "$changes" "$@" 2>&1 | tee "$logs/$mode.log"; then
    echo "::endgroup::"
    drop "$mode" "$before" "$logs/$mode.log"
    return 0
  fi
  echo "::endgroup::"
  echo "::group::Check the $mode"
  if ! ci/gate.sh --no-private-scan 2>&1 | tee "$logs/$mode-checks.log"; then
    echo "::endgroup::"
    drop "$mode-checks" "$before" "$logs/$mode-checks.log"
    return 0
  fi
  echo "::endgroup::"
  {
    echo "Moved $mode:"
    cat "$changes"
  } >>"$summary"
  cat "$changes" >>"$logs/moved"
}

save_state() {
  local i
  echo "$base" >"$logs/base"
  touch "$logs/apps.warnings" "$logs/inputs.warnings"
  if [[ $(git rev-parse HEAD) != "$base" ]]; then
    git bundle create --quiet "$logs/moves.bundle" "$base..HEAD"
  fi
  for i in "${!failed[@]}"; do
    printf '%s\t%s\n' "${failed[$i]}" "${reasons[$i]:-}"
  done >"$logs/failed"
}

load_state() {
  local step reason file
  for file in base failed moved apps.warnings inputs.warnings; do
    [[ -f $logs/$file && ! -L $logs/$file ]] || {
      echo "::error::$logs lacks the file $file that move writes."
      return 1
    }
  done
  base=$(<"$logs/base")
  [[ $base =~ ^[0-9a-f]{40}$ ]] || {
    echo "::error::$logs/base holds no commit id."
    return 1
  }
  head=$base
  while IFS=$'\t' read -r step reason; do
    [[ $step =~ ^(apps|inputs)(-checks)?$ ]] || {
      echo "::error::$logs/failed names an unknown step."
      return 1
    }
    failed+=("$step")
    reasons+=("$reason")
  done <"$logs/failed"
  if awk -F '\t' '$1 == "stalled" { found = 1 } END { exit !found }' "$logs/apps.warnings" "$logs/inputs.warnings"; then
    stalled=true
  fi
}

check_moves() {
  local commits commit parent rest previous=$base count=0 meta path old_mode new_mode status
  commits=$(git rev-list --reverse --parents "$base..$head") || return 1
  while read -r commit parent rest; do
    count=$((count + 1))
    if [[ -n $rest || $parent != "$previous" ]] || ((count > 2)); then
      echo "::error::The bundle does not hold at most two commits in a line on top of $base."
      return 1
    fi
    git diff-tree -r --no-renames --raw -z "$parent" "$commit" >"$logs/diff" || return 1
    while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
      read -r old_mode new_mode _ _ status <<<"${meta#:}"
      case $status:$old_mode:$new_mode in
        M:100644:100644 | M:100755:100755 | D:100644:000000 | D:100755:000000) ;;
        *)
          echo "::error::The bundle changes $path ($status $old_mode $new_mode), which move does not change."
          return 1
          ;;
      esac
      [[ $path == pkgs/* || $path == flake.nix || $path == flake.lock || $path == devenv.lock ]] || {
        echo "::error::The bundle changes $path, which move does not change."
        return 1
      }
    done <"$logs/diff"
    previous=$commit
  done <<<"$commits"
  [[ $previous == "$head" ]] || {
    echo "::error::The bundle does not end at its own head."
    return 1
  }
}

git_auth() {
  if [[ -z ${GH_TOKEN:-} ]]; then
    "$@"
    return
  fi
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.https://github.com/.extraheader \
    GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 -w0)" "$@"
}

push_moves() {
  git fetch --quiet origin main || exit
  if [[ $(git rev-parse origin/main) != "$base" ]]; then
    return 1
  fi
  [[ $(git rev-parse HEAD) == "$base" ]] || {
    echo "::error::publish runs in a checkout of $base, the commit move started from."
    exit 1
  }
  if [[ -e $logs/moves.bundle ]]; then
    if [[ -L $logs/moves.bundle ]] || (($(stat -c %s "$logs/moves.bundle") > 50 * 1024 * 1024)) ||
      ! git bundle verify --quiet "$logs/moves.bundle" >/dev/null ||
      ! git fetch --quiet "$logs/moves.bundle" "+HEAD:refs/update/moves" ||
      ! head=$(git rev-parse --verify --quiet "refs/update/moves^{commit}"); then
      echo "::error::The bundle of the moves could not be read."
      exit 1
    fi
    check_moves || exit 1
  fi
  if [[ $head == "$base" ]]; then
    echo "Nothing to push." | tee -a "$summary"
  elif git_auth git push --quiet origin "$head:refs/heads/main"; then
    echo "Pushed $head." | tee -a "$summary"
  else
    git fetch --quiet origin main || exit
    if [[ $(git rev-parse origin/main) == "$base" ]]; then
      echo "::error::The push failed while main stayed at $base."
      exit 1
    fi
    return 1
  fi
}

open_issue() {
  gh issue list --state open --label "$1" --limit 100 --json number,title |
    jq -r --arg title "$2" 'map(select(.title == $title)) | .[0].number // empty'
}

# mark_of TAG TEXT: the first line of each body this run posts. A later run
# comments only when its mark differs from the last one on the issue.
mark_of() {
  printf '<!-- %s %s -->' "$1" "$(sed -E 's|/nix/store/[a-z0-9]{32}-|/nix/store/…-|g' <<<"$2" | sha256sum | cut -c1-16)"
}

# last_post NUMBER: the first two lines, the mark and the warning, of the newest
# post with a mark on issue NUMBER that this workflow or the owner wrote.
last_post() {
  gh issue view "$1" --json author,body,comments | jq -r --arg owner "$owner" '
    def trusted: . == "app/github-actions" or . == "github-actions" or . == $owner;
    [(select(.author.login | trusted) | .body), (.comments[] | select(.author.login | trusted) | .body)]
    | map(select(startswith("<!-- update-"))) | last // "" | split("\n")[:2][]'
}

# post_issue LABEL TITLE MARK BODY [COMMAND...]: opens the issue TITLE with
# LABEL, assigned to the repository's owner, with BODY and what COMMAND prints
# with BODY on its stdin, or comments BODY on the open one when its last mark
# is not MARK.
post_issue() {
  local label=$1 title=$2 mark=$3 body=$4 number seen
  shift 4
  number=$(open_issue "$label" "$title") || return
  if [[ -z $number ]]; then
    if (($#)) && "$@" <<<"$body" >"$logs/addition"; then
      body+=$(<"$logs/addition")
    fi
    gh label create "$label" --color FBCA04 --force >/dev/null || return
    gh issue create --title "$title" --label "$label" --assignee "$owner" --body "$body" >/dev/null || return
    return
  fi
  seen=$(last_post "$number") || return
  [[ ${seen%%$'\n'*} == "$mark" ]] || gh issue comment "$number" --body "$body" >/dev/null
}

triage_runs=0
triage() {
  if ((triage_runs >= 2)); then
    echo "::notice::The triage of $2 did not run: this run has used its 2 triages." >&2
    return 1
  fi
  triage_runs=$((triage_runs + 1))
  env -u GH_TOKEN ci/triage.sh "$1" "$2" "$head" 3<<<"$triage_key"
}

is_input() { jq -e --arg item "$1" '.nodes.root.inputs | has($item)' flake.lock >/dev/null; }

# held_items: prints "ITEM<tab>KIND<tab>TEXT" for each app or input that this run
# holds back, one TEXT line per warning, without an app that the inputs move
# moved after the apps move held it.
item_known() {
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || return 1
  [[ -e pkgs/$1.nix || $1 == devenv.lock ]] || is_input "$1"
}

held_items() {
  local kind item text name
  local -A kinds=() texts=()
  while IFS=$'\t' read -r kind item text; do
    [[ $kind == held || $kind == patch || $kind == eval ]] || continue
    if ! item_known "$item"; then
      echo "::warning::A warning names an item that is no app or input; it gets no issue." >&2
      continue
    fi
    if [[ -z ${kinds[$item]:-} ]] && ((${#kinds[@]} >= 20)); then
      echo "::warning::The run holds more than 20 items; $item gets no issue." >&2
      continue
    fi
    text=${text//$'\x1f'/ }
    [[ $text != '<!--'* ]] || text=
    [[ ${kinds[$item]:-} == patch ]] || kinds[$item]=$kind
    texts[$item]+="${texts[$item]:+$'\n'}${text:0:2000}"
  done < <(cat "$logs/apps.warnings" "$logs/inputs.warnings")
  while read -r name; do
    [[ $name =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ && -e pkgs/$name.nix ]] || continue
    unset "kinds[$name]" "texts[$name]"
  done < <(sed -n 's/^- \([^: ]*\):.*/\1/p' "$logs/moved")
  for item in "${!kinds[@]}"; do
    printf '%s\t%s\t%s\n' "$item" "${kinds[$item]}" "${texts[$item]//$'\n'/$'\x1f'}"
  done
}

# item_version ITEM COMMIT: the version of ITEM at COMMIT: the start of an
# input's revision (or hash), as prepare-update.sh prints it, the start of
# devenv.lock's blob ID, or what update-app.sh moves in an app's file. Prints
# nothing for an app without a version.
item_version() {
  local blob text name
  if is_input "$1"; then
    git show "$2:flake.lock" | jq -r --arg item "$1" '
      .nodes as $nodes | $nodes.root.inputs[$item]
      | if type == "string" then $nodes[.].locked | (.rev // .narHash // "")[0:12] else "" end'
  elif [[ $1 == devenv.lock ]]; then
    blob=$(git rev-parse "$2:devenv.lock") || return
    echo "${blob:0:12}"
  else
    text=$(git show "$2:pkgs/$1.nix") || return
    for name in version buildId 'passthru\.depsBun'; do
      sed -nE "s/^  $name = \"([A-Za-z0-9._+~-]+)\";$/\1/p" <<<"$text"
    done | paste -sd,
  fi
}

# stuck_version ITEM POST: the version of ITEM that main held when the run wrote
# POST: at= in its mark, or else, for a post without at=, the old version in
# the warning's "ITEM OLD -> NEW" or "ITEM (OLD -> NEW)". Prints nothing when
# POST names none.
stuck_version() {
  local mark=${2%%$'\n'*} warning=${2#*$'\n'}
  local at='^<!-- update-held .* at=([^ ]+) -->$'
  local move=' \(?([A-Za-z0-9+/=-]{1,12}) -> '
  if [[ $mark =~ $at ]]; then
    echo "${BASH_REMATCH[1]}"
  elif [[ " $warning" =~ \ "$1"$move ]]; then
    echo "${BASH_REMATCH[1]}"
  fi
}

# reported ITEM: whether this run warned about ITEM. A run whose inputs stall
# stops before it checks the patches, so it counts as a warning about each input
# that the stall keeps where it is.
reported() {
  local stall=false
  if [[ $1 != llm-agents ]] && is_input "$1"; then stall=true; fi
  awk -F '\t' -v item="$1" -v stall="$stall" '
    $2 == item || ($1 == "stalled" && stall == "true") { found = 1 }
    END { exit !found }' "$logs/apps.warnings" "$logs/inputs.warnings"
}

held_issues() {
  local item kind text mark body number title version before post stuck comment list rc
  local -a addition
  local -A held=()
  while IFS=$'\t' read -r item kind text; do
    held[$item]=1
    text=${text//$'\x1f'/$'\n'}
    version=$(item_version "$item" "$head") || return
    mark=$(mark_of "update-held $kind $item" "$text")
    [[ -z $version ]] || mark="${mark% -->} at=$version -->"
    body=$(
      printf '%s\n%s\n\n' "$mark" "$text"
      [[ -z $run_url ]] || printf 'Run: %s\n\n' "$run_url"
      [[ -L $logs/inputs.warnings.d/$item.md ]] || grep -v '^<!--' "$logs/inputs.warnings.d/$item.md" 2>/dev/null | head -c 8000 || true
      printf 'This issue closes when a run pushes a move of %s, or when main has moved it off this version and a run reports no problem with it.\n' "$item"
    )
    addition=()
    [[ $kind != patch && $kind != eval ]] || addition=(triage "$kind" "$item")
    post_issue update-held "update: $item stays where it is" "$mark" "$body" "${addition[@]}" || return
  done < <(held_items)
  list=$(gh issue list --state open --label update-held --limit 100 --json number,title --jq '.[] | "\(.number)\t\(.title)"') || return
  while IFS=$'\t' read -r number title; do
    item=${title#update: }
    item=${item% stays where it is}
    [[ $title == "update: $item stays where it is" ]] || continue
    item_known "$item" || continue
    [[ -z ${held[$item]:-} ]] || continue
    before=$(item_version "$item" "$base") && version=$(item_version "$item" "$head") || return
    if [[ $before != "$version" ]]; then
      comment="\`$item\` moved in $(git rev-parse --short "$head")."
    else
      rc=0
      reported "$item" || rc=$?
      ((rc != 0)) || continue
      ((rc == 1)) || return "$rc"
      post=$(last_post "$number") || return
      stuck=$(stuck_version "$item" "$post")
      [[ -n $stuck && -n $version && $stuck != "$version" ]] || continue
      comment="\`main\` moved \`$item\` from $stuck to $version, and the run reports no problem with it."
    fi
    gh issue close "$number" --comment "$comment" >/dev/null || return
  done <<<"$list"
}

stalled_issue() {
  local title='update: a move stays out of main' lines mark body number i
  if ((${#failed[@]} == 0)) && ! $stalled; then
    number=$(open_issue update-stalled "$title") || return
    [[ -z $number ]] || gh issue close "$number" --comment "Every move passed its checks${run_url:+ in $run_url}." >/dev/null
    return
  fi
  lines=$(
    for i in "${!failed[@]}"; do
      echo "- ${failed[$i]} failed: ${reasons[$i]:0:2000}"
    done
    awk -F '\t' '$1 == "stalled" && n++ < 20 { print "- " substr($3, 1, 2000) }' "$logs/apps.warnings" "$logs/inputs.warnings"
  )
  mark=$(mark_of update-stalled "$lines")
  body=$(
    printf '%s\n%s\n\n' "$mark" "$lines"
    [[ -z $run_url ]] || printf 'Run: %s\n\n' "$run_url"
    printf 'This issue closes after a run in which every move passes its checks.\n'
  )
  post_issue update-stalled "$title" "$mark" "$body"
}

# report_issues: keeps one update-held issue open per app or input that the run
# holds back and one update-stalled issue while a move stays out of main, each
# assigned to the repository's owner, because GitHub notifies an assignee even
# when the owner does not watch the repository. A held issue closes with a
# run that pushed a move of the item, or once main holds the item at another
# version than when it was held, as after a fix that update-fixer pushed, and
# the run does not warn about the item. A run whose apps or inputs could not be
# prepared leaves the update-held issues alone, and a run whose push lost to a
# moving main leaves every issue alone.
report_issues() {
  local step prepared=true
  $pushed || return 0
  for step in "${failed[@]}"; do
    [[ $step == *-checks ]] || prepared=false
  done
  owner=$(gh repo view --json owner --jq .owner.login) || return
  if $prepared; then
    held_issues || return
  fi
  stalled_issue
}

move_all() {
  : >"$logs/moved"
  move apps 'chore(pkgs): update apps to their newest releases' pkgs
  move inputs 'chore(flake): update inputs to their newest releases' flake.nix flake.lock devenv.lock pkgs
  save_state
}

publish() {
  load_state || exit 1
  if push_moves; then
    pushed=true
  else
    echo "main moved during the run; the next run moves the apps and inputs again from there." | tee -a "$summary"
  fi
  issues=true
  if ! report_issues; then
    echo "::error::The run could not update its issues on GitHub."
    issues=false
  fi
  ((${#failed[@]} == 0)) && ! $stalled && $issues
}

case $action in
  move) move_all ;;
  publish) publish ;;
  both)
    "$PWD/ci/update.sh" move "$logs" || exit
    git reset --quiet --hard "$base"
    git clean -fdq
    exec env UPDATE_TRIAGE_KEY_FD=3 "$PWD/ci/update.sh" publish "$logs" 3<<<"$triage_key"
    ;;
esac
