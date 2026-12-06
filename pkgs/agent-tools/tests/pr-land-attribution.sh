#!/usr/bin/env bash
# Runs the real pr-land against a throwaway checkout, a throwaway bare remote and a stand-in gh first on PATH, and checks
# the receipt line pr-land prints after it confirms MERGED:
#   pr-land: merged-by-this-run <number> <merge commit>   only when this run's own request merged the PR
#   pr-land: merged-elsewhere <number>                     for every other merge
# The stand-in gh answers in the shapes GitHub returned for a real merged PR (gh pr view with only the --json fields asked
# for, and the issue events API in pages, served only with --paginate --slurp), and prints gh 2.105.0's already-merged
# notice verbatim. No real PR or remote is touched, because the cleanup after MERGED deletes local and remote branches.
#   pr-land-attribution.sh [SCRIPT]   SCRIPT defaults to ../bin/pr-land next to this folder. Give the source file or a
#                                     store path's bin/.pr-land-wrapped: the bin/pr-land wrapper puts nixpkgs' gh first
#                                     on PATH, ahead of the stand-in.
# Passes when it prints PASS for each case and exits 0. The run folder is kept on failure.
set -euo pipefail
script="$(readlink -f "${1:-$(dirname "$0")/../bin/pr-land}")"
dir=$(mktemp -d /tmp/pr-land-attribution.XXXXXX)
ok=0
cleanup() { if ((ok)); then rm -rf "${dir:?}"; else echo "kept $dir"; fi; }
trap cleanup EXIT
fail() {
  echo "FAIL: $*"
  exit 1
}

me='factory-runner'
controller='OmerFarukOruc'
other='other-founder'
merge_commit=67369cbddf3bbca27f71ec3366a6922e0dac2bc3
notice='! Pull request acme/widgets#7 was already merged'

export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$dir/gitconfig" PR_LAND_WAIT=600
git config --file "$GIT_CONFIG_GLOBAL" user.name test
git config --file "$GIT_CONFIG_GLOBAL" user.email test@example.invalid
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
git config --file "$GIT_CONFIG_GLOBAL" advice.detachedHead false

mkdir "$dir/bin"
cat >"$dir/bin/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat >"$dir/bin/wt" <<'EOF'
#!/usr/bin/env bash
printf 'wt %s\n' "$*" >>"$FAKE_STATE/unexpected"
exit 1
EOF
cat >"$dir/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
s=$FAKE_STATE
unexpected() {
  printf 'gh %s\n' "$*" >>"$s/unexpected"
  echo "stand-in gh: unexpected call: gh $*" >&2
  exit 97
}
writes() { [[ ! -f "$s/readonly" ]] || unexpected "$@"; }
json_fields() {
  local prev= a
  for a in "$@"; do
    [[ "$prev" != --json ]] || { echo "$a"; return; }
    prev=$a
  done
}
add_event() {
  jq -c --arg e "$1" --arg actor "$2" '.[-1] += [{event: $e, actor: {login: $actor}, created_at: "2026-11-02T03:45:58Z"}
    + (if $e == "labeled" then {label: {name: "automerge", color: "0e8a16"}} else {} end)]' "$s/events.json" >"$s/events.new"
  mv "$s/events.new" "$s/events.json"
}
merge_now() {
  cp "$1" "$s/pr.json"
  if [[ -f "$s/flip_events" ]]; then cp "$s/flip_events" "$s/events.json"; else add_event merged "$(jq -r .mergedBy.login "$s/pr.json")"; fi
}
pr_view() {
  local reads
  reads=$(($(cat "$s/reads") + 1))
  echo "$reads" >"$s/reads"
  if [[ -f "$s/flip_after" ]] && ((reads > $(cat "$s/flip_after"))); then
    rm "$s/flip_after"
    merge_now "$s/flip_to"
  fi
  jq --arg f "$(json_fields "$@")" '($f | split(",")) as $k | with_entries(select(.key as $x | $k | index($x)))' "$s/pr.json"
}
case "$1 ${2:-}" in
  "repo view") printf '{"nameWithOwner":"acme/widgets","defaultBranchRef":{"name":"main"}}\n' ;;
  "pr view") pr_view "$@" ;;
  "pr merge")
    writes "$@"
    [[ ! -f "$s/merge_err" ]] || cat "$s/merge_err" >&2
    merge_now "$s/merge_to"
    ;;
  "pr checks")
    writes "$@"
    printf '[{"name":"gate","bucket":"pass"}]\n'
    ;;
  "pr list")
    writes "$@"
    echo 0
    ;;
  "issue list") writes "$@" ;;
  "api user") cat "$s/login" ;;
  "api -X")
    writes "$@"
    [[ "$*" == "api -X POST repos/acme/widgets/issues/7/labels --input -" ]] || unexpected "$@"
    cat >/dev/null
    add_event labeled "$(cat "$s/login")"
    cp "$s/label_to" "$s/pr.json"
    printf '{}\n'
    ;;
  "api repos/acme/widgets/contents/.github/workflows/merge-controller.yml")
    case "$(cat "$s/mode")" in
      controller) echo merge-controller.yml ;;
      direct)
        echo 'gh: Not Found (HTTP 404)' >&2
        exit 1
        ;;
      lookup-failed)
        echo 'gh: HTTP 502: Bad Gateway' >&2
        exit 1
        ;;
    esac
    ;;
  "api repos/acme/widgets/branches/main/protection/required_status_checks" | "api repos/acme/widgets/rules/branches/main")
    echo 'gh: Not Found (HTTP 404)' >&2
    exit 1
    ;;
  "api repos/acme/widgets/issues/7/events")
    [[ " $* " == *" --paginate "* && " $* " == *" --slurp "* ]] || unexpected "$@"
    cat "$s/events.json"
    ;;
  *) unexpected "$@" ;;
esac
EOF
chmod +x "$dir/bin/sleep" "$dir/bin/wt" "$dir/bin/gh"

pr_state() {
  jq -n --arg state "$2" --arg by "$3" --arg labeled "$4" --arg head "${5:-$head}" --arg commit "$merge_commit" '{
    state: $state, headRefName: "feat", headRefOid: $head, isCrossRepository: false, baseRefName: "main", isDraft: false,
    labels: (if $labeled == "yes" then [{id: "LA_1", name: "automerge", description: "", color: "0e8a16"}] else [] end),
    statusCheckRollup: [],
    mergedBy: (if $by == "" then null else {id: "U_1", is_bot: false, login: $by, name: $by} end),
    mergeCommit: (if $state == "MERGED" then {oid: $commit} else null end),
    mergedAt: (if $state == "MERGED" then "2026-11-02T03:45:58Z" else null end)}' >"$1"
}

labeled_by() {
  jq -nc --arg actor "$1" '{event: "labeled", label: {name: "automerge", color: "0e8a16"}, actor: {login: $actor},
    created_at: "2026-11-02T03:45:58Z"}'
}

new_case() {
  case_dir="$dir/$1"
  s="$case_dir/state"
  mkdir -p "$s"
  git init --quiet --bare "$case_dir/remote.git"
  git init --quiet "$case_dir/work"
  git -C "$case_dir/work" commit --quiet --allow-empty -m base
  git -C "$case_dir/work" remote add origin "$case_dir/remote.git"
  git -C "$case_dir/work" push --quiet origin main
  git -C "$case_dir/work" checkout --quiet -b feat
  git -C "$case_dir/work" commit --quiet --allow-empty -m change
  git -C "$case_dir/work" push --quiet origin feat feat:refs/pull/7/head
  git -C "$case_dir/work" checkout --quiet main
  head=$(git -C "$case_dir/work" rev-parse feat)
  echo "$2" >"$s/mode"
  echo "$me" >"$s/login"
  echo 0 >"$s/reads"
  echo '[[]]' >"$s/events.json"
  pr_state "$s/pr.json" OPEN "" no
}

run() {
  local name=$1
  shift
  rc=0
  (cd "$case_dir/work" && PATH="$dir/bin:$PATH" FAKE_STATE="$s" "$script" "$@" >"$case_dir/out" 2>"$case_dir/err") || rc=$?
  out=$(cat "$case_dir/out")
  [[ ! -f "$s/unexpected" ]] || fail "$name: pr-land made calls the stand-ins do not answer: $(cat "$s/unexpected")"
}

expect() {
  local name=$1 code=$2 line=$3 receipts
  [[ "$rc" == "$code" ]] || fail "$name: exit $rc, want $code; stdout: $out; stderr: $(cat "$case_dir/err")"
  receipts=$(grep -E '^pr-land: merged-(by-this-run|elsewhere) ' <<<"$out" || true)
  [[ "$receipts" == "$line" ]] || fail "$name: receipt lines '$receipts', want '$line'"
  echo "PASS $name"
}

controller_merge_by() {
  pr_state "$s/label_to" OPEN "" yes
  pr_state "$s/flip_to" MERGED "$1" yes "${2:-$head}"
  echo 1 >"$s/flip_after"
}

snapshot() {
  git -C "$case_dir/work" for-each-ref --format='%(refname) %(objectname)'
  git -C "$case_dir/work" ls-remote origin
  git -C "$case_dir/work" worktree list --porcelain
}

new_case direct-uncontested direct
pr_state "$s/merge_to" MERGED "$me" no
run direct-uncontested 7
expect direct-uncontested 0 "pr-land: merged-by-this-run 7 $merge_commit"
grep -qx 'deleted remote feat (was .*)' <<<"$out" || fail "direct-uncontested: no remote cleanup in: $out"
[[ "$(grep -n 'merged-by-this-run' <<<"$out" | cut -d: -f1)" -lt "$(grep -n 'deleted local feat' <<<"$out" | cut -d: -f1)" ]] ||
  fail "direct-uncontested: the receipt came after the cleanup: $out"

new_case merged-before-first-read direct
pr_state "$s/pr.json" MERGED "$me" no
run merged-before-first-read 7
expect merged-before-first-read 0 "pr-land: merged-elsewhere 7"

new_case controller-wait-other-login controller
controller_merge_by "$other"
run controller-wait-other-login 7
expect controller-wait-other-login 0 "pr-land: merged-elsewhere 7"

new_case direct-gap-other-login direct
printf '%s\n' "$notice" >"$s/merge_err"
pr_state "$s/merge_to" MERGED "$other" no
run direct-gap-other-login 7
expect direct-gap-other-login 0 "pr-land: merged-elsewhere 7"

new_case direct-gap-same-login direct
printf '%s\n' "$notice" >"$s/merge_err"
pr_state "$s/merge_to" MERGED "$me" no
run direct-gap-same-login 007
expect direct-gap-same-login 0 "pr-land: merged-elsewhere 7"

new_case direct-auto-flag direct
pr_state "$s/merge_to" MERGED "$me" no
run direct-auto-flag 7 --auto
expect direct-auto-flag 0 "pr-land: merged-elsewhere 7"

new_case controller-this-run controller
controller_merge_by "$controller"
run controller-this-run 7
expect controller-this-run 0 "pr-land: merged-by-this-run 7 $merge_commit"

new_case controller-labelled-by-other controller
pr_state "$s/pr.json" OPEN "" yes
printf '[[%s]]\n' "$(labeled_by "$other")" >"$s/events.json"
controller_merge_by "$controller"
run controller-labelled-by-other 7
expect controller-labelled-by-other 0 "pr-land: merged-elsewhere 7"

new_case controller-relabelled-on-page-two controller
printf '[[%s],[]]\n' "$(labeled_by "$other")" >"$s/events.json"
controller_merge_by "$controller"
run controller-relabelled-on-page-two 7
expect controller-relabelled-on-page-two 0 "pr-land: merged-by-this-run 7 $merge_commit"

new_case controller-label-after-merge controller
controller_merge_by "$controller"
printf '[[%s,%s,%s]]\n' "$(labeled_by "$other")" \
  "$(jq -nc --arg actor "$controller" '{event: "merged", actor: {login: $actor}, created_at: "2026-11-02T03:45:58Z"}')" \
  "$(labeled_by "$me")" >"$s/flip_events"
run controller-label-after-merge 7
expect controller-label-after-merge 0 "pr-land: merged-elsewhere 7"

new_case controller-updated-head controller
git -C "$case_dir/work" checkout --quiet feat
git -C "$case_dir/work" commit --quiet --allow-empty -m update
git -C "$case_dir/work" push --quiet origin feat:refs/pull/7/head
git -C "$case_dir/work" checkout --quiet main
controller_merge_by "$controller" "$(git -C "$case_dir/remote.git" rev-parse refs/pull/7/head)"
run controller-updated-head 7
expect controller-updated-head 0 "pr-land: merged-elsewhere 7"

new_case kept-worktree direct
git -C "$case_dir/work" worktree add --quiet "$case_dir/feat-wt" feat
echo draft >"$case_dir/feat-wt/draft.txt"
pr_state "$s/merge_to" MERGED "$me" no
run kept-worktree 7
expect kept-worktree 3 "pr-land: merged-by-this-run 7 $merge_commit"
grep -qx "kept worktree $case_dir/feat-wt: uncommitted changes" <<<"$out" || fail "kept-worktree: no kept line in: $out"

new_case who-merged direct
pr_state "$s/pr.json" MERGED "$me" no
printf '[[%s]]\n' "$(jq -nc --arg actor "$me" '{event: "merged", actor: {login: $actor}, created_at: "2026-11-02T03:45:58Z"}')" >"$s/events.json"
touch "$s/readonly"
before=$(snapshot)
if ! grep -qE $'\trefs/heads/feat$' <<<"$before" || ! grep -q '^refs/heads/feat ' <<<"$before"; then
  fail "who-merged: no local and remote branch feat to keep: $before"
fi
run who-merged --who-merged 7 "$head"
expect who-merged 0 "pr-land: merged-by-this-run 7 $merge_commit"
[[ "$(snapshot)" == "$before" ]] || fail "who-merged: refs or worktrees changed"

new_case who-merged-lookup-failed lookup-failed
pr_state "$s/pr.json" MERGED "$controller" yes
printf '[[%s]]\n' "$(labeled_by "$me")" >"$s/events.json"
touch "$s/readonly"
run who-merged-lookup-failed --who-merged 7 "$head"
expect who-merged-lookup-failed 0 "pr-land: merged-elsewhere 7"

ok=1
