#!/usr/bin/env bash
# Runs ci/update.sh publish in a small repository with a stand-in for gh, and
# checks which update-held issues a run opens, comments on, closes and leaves.
set -euo pipefail
cd "$(dirname "$0")/.."
source=$PWD
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export WORK=$work GIT_CONFIG_GLOBAL=$work/gitconfig GIT_CONFIG_NOSYSTEM=1
unset GH_TOKEN ANTHROPIC_API_KEY GITHUB_RUN_ID GITHUB_STEP_SUMMARY GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main
export PATH="$work/bin:$PATH"
mkdir "$work/bin"
failures=0

old=663469c9ff54bcda1b8c3c224ca3cb15cb8b5e43
new=92b76283a2768817c680720501ef5785892506e9
newer=1111111111111111111111111111111111111111

# gh keeps the issues in $WORK/issues.json, as "gh issue view --json" shows them.
cat >"$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
issues=$WORK/issues.json
command="$1 $2"
shift 2
number=
if [[ $command == issue\ @(view|comment|close) ]]; then
  number=$1
  shift
fi
declare -A opt=()
while (($#)); do
  if [[ $1 == --force ]]; then shift; continue; fi
  [[ $1 != --* ]] || { opt[$1]=$2; shift; }
  shift
done
change() { jq "$@" "$issues" >"$issues.new" && mv "$issues.new" "$issues"; }
bot='{login: "github-actions"}'
case $command in
  'repo view') echo owner ;;
  'label create') ;;
  'issue list')
    [[ ! -e $WORK/list-fails || ${opt[--label]} != update-held ]] || exit 1
    jq --arg label "${opt[--label]}" 'map(select(.state == "open" and .label == $label))' "$issues" | jq -r "${opt[--jq]:-.}" ;;
  'issue view') jq -e --argjson n "$number" '.[] | select(.number == $n)' "$issues" ;;
  'issue create')
    change --arg label "${opt[--label]}" --arg title "${opt[--title]}" --arg body "${opt[--body]}" \
      ". + [{number: (length + 1), state: \"open\", label: \$label, title: \$title, author: $bot, body: \$body, comments: []}]" ;;
  'issue comment')
    change --argjson n "$number" --arg body "${opt[--body]}" "map(if .number == \$n then .comments += [{author: $bot, body: \$body}] else . end)" ;;
  'issue close')
    change --argjson n "$number" --arg body "${opt[--comment]}" \
      "map(if .number == \$n then .state = \"closed\" | .comments += [{author: $bot, body: \$body}] else . end)" ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$work/bin/gh"

lock() {
  jq -n --arg canary "$1" --arg nixpkgs "$2" '{nodes: {
    root: {inputs: {"update-canary": "update-canary", nixpkgs: "nixpkgs_4"}},
    "update-canary": {locked: {rev: $canary}}, nixpkgs_4: {locked: {rev: $nixpkgs}},
    nixpkgs: {locked: {rev: "2222222222222222222222222222222222222222"}}}}' >flake.lock
}

# start: a repository whose main holds the old version of each item, without issues.
start() {
  rm -rf -- "${work:?}/repo" "${work:?}/origin.git"
  echo '[]' >"$work/issues.json"
  git init -q --bare "$work/origin.git"
  git init -q "$work/repo"
  cd "$work/repo"
  mkdir -p ci scripts/lib pkgs
  cp "$source/ci/update.sh" ci/
  cp "$source/scripts/lib/build-error.sh" scripts/lib/
  printf '#!/usr/bin/env bash\nexit 1\n' >ci/triage.sh
  chmod +x ci/triage.sh
  lock "$old" "$old"
  echo '{"nodes": {}}' >devenv.lock
  printf '{\n  version = "1.0";\n  buildId = "7";\n}\n' >pkgs/app.nix
  printf '{\n  version = "1.0";\n  passthru.depsBun = "1.4.5";\n}\n' >pkgs/bun-app.nix
  git remote add origin "$work/origin.git"
  land "first"
}

land() {
  git add -A
  git commit -q --allow-empty -m "$1"
  git push -q origin HEAD:main
}

# state: a new state folder as move writes it, for a run that found nothing.
state() {
  s=$work/state
  rm -rf -- "${s:?}"
  mkdir "$s"
  git rev-parse HEAD >"$s/base"
  touch "$s"/{failed,moved,apps.warnings,inputs.warnings}
}

warning() { printf '%s\t%s\t%s\n' "$2" "$3" "$4" >>"$s/$1.warnings"; }
canary_warning() {
  warning inputs patch update-canary "The patch of update-canary-source no longer applies to update-canary ${1:0:12} -> ${2:0:12} (1 out of 1 hunk FAILED); update-canary stays where it is."
}

# publish [STATUS]: runs the publish step, which exits with STATUS, 0 without one.
publish() {
  local rc=0
  ci/update.sh publish "$s" >"$work/log" 2>&1 || rc=$?
  ((rc == ${1:-0})) || check "publish exits with ${1:-0}" "${1:-0}" "$rc"
}

# moves: turns the commit on HEAD into the bundle of the run.
moves() {
  git bundle create --quiet "$s/moves.bundle" "$(<"$s/base")..HEAD"
  git reset -q --hard "$(<"$s/base")"
}

check() {
  local name=$1 want=$2 got=$3
  if [[ $got == "$want" ]]; then
    echo "ok: $name"
    return
  fi
  printf 'FAILED: %s\n  want %s\n  got  %s\n' "$name" "$want" "$got" >&2
  sed 's/^/  /' "$work/log" >&2
  failures=$((failures + 1))
}
held() { jq -r '[.[] | select(.label == "update-held") | "\(.state)+\(.comments | length)"] | join(" ")' "$work/issues.json"; }

# opened ITEM KIND TEXT: a run that holds ITEM back opened its issue.
opened() {
  start
  state
  warning inputs "$2" "$1" "$3"
  publish
  check "$1: a hold opens an issue" open+0 "$(held)"
}

# The fix of an agent moves the input itself, so no later run records the move.
start
state
canary_warning "$old" "$new"
publish
check "a patch hold opens an issue" open+0 "$(held)"
state
canary_warning "$old" "$new"
publish
check "the same hold adds nothing" open+0 "$(held)"
state
publish
check "a missing warning alone leaves the issue open" open+0 "$(held)"
lock "$new" "$old"
land "fix that moves the input"
state
echo $'inputs\tfailed to prepare' >"$s/failed"
publish 1
check "a run whose inputs were not prepared leaves the issue" open+0 "$(held)"
state
git commit -q --allow-empty -m "main moves on"
git push -q origin HEAD:main
git reset -q --hard HEAD^
publish
check "a run that lost to a moving main leaves the issue" open+0 "$(held)"
git reset -q --hard origin/main
state
warning inputs stalled inputs "With the new inputs, a host does not evaluate; every input except llm-agents stays where it is."
publish 1
check "a stalled run leaves the issue of an input" open+0 "$(held)"
state
warning inputs wait update-canary "update-canary waits."
publish
check "any warning about the item leaves the issue" open+0 "$(held)"
state
publish
check "main moved the input off the version" closed+1 "$(held)"
check "the comment names both versions" 1 "$(jq -r '.[0].comments[0].body' "$work/issues.json" | grep -c "${old:0:12}.*${new:0:12}")"

# A hold at the next version counts from there.
start
state
canary_warning "$old" "$new"
publish
lock "$new" "$old"
land "fix that moves the input"
state
canary_warning "$new" "$newer"
publish
check "a hold at the new version comments" open+1 "$(held)"
state
publish
check "a missing warning leaves the issue at the new version" open+1 "$(held)"

# The same text at another version of main counts from the version main holds.
opened nixpkgs held "With the new nixpkgs, a host does not evaluate; nixpkgs stays where it is."
lock "$old" "$new"
land "move nixpkgs by hand"
state
warning inputs held nixpkgs "With the new nixpkgs, a host does not evaluate; nixpkgs stays where it is."
publish
check "nixpkgs: the same text at another version comments" open+1 "$(held)"
state
publish
check "nixpkgs: a missing warning leaves the issue" open+1 "$(held)"
lock "$old" "$newer"
land "move nixpkgs again"
state
publish
check "nixpkgs: main moved it, under a node of another name" closed+2 "$(held)"

opened devenv.lock held "devenv update failed; devenv.lock stays where it is."
echo '{"nodes": {"a": 1}}' >devenv.lock
land "move devenv.lock"
state
publish
check "devenv.lock: main moved it" closed+1 "$(held)"

for change in 's/"1.0"/"1.1"/' 's/"7"/"8"/'; do
  opened app held "app 1.1 does not build: error. It stays where it is."
  printf '{\n  buildId = "7";\n  version = "1.0";\n}\n' >pkgs/app.nix
  land "edit the app without a move"
  state
  publish
  check "app: an edit that moves nothing leaves the issue" open+0 "$(held)"
  sed -i "$change" pkgs/app.nix
  land "move the app"
  state
  warning inputs stalled inputs "every input except llm-agents stays where it is."
  publish 1
  check "app: main moved it ($change), also in a run whose inputs stall" closed+1 "$(held)"
done

opened bun-app held "bun-app stays where it is: error."
sed -i 's/1.4.5/1.4.6/' pkgs/bun-app.nix
land "move bun"
state
publish
check "bun-app: main moved its bun" closed+1 "$(held)"

opened app held "app 1.1 does not build: error. It stays where it is."
state
echo '- app: 1.1' >"$s/moved"
publish
check "app: a recorded move that reached nothing leaves the issue" open+0 "$(held)"
touch "$work/list-fails"
publish 1
rm "$work/list-fails"
opened nixpkgs held "With the new nixpkgs, a host does not evaluate; nixpkgs stays where it is."
state
lock "$old" "$new"
git commit -qam "move nixpkgs"
echo '- nixpkgs_4: 663469c -> 92b7628' >"$s/moved"
moves
publish
check "nixpkgs: the run pushed a move of its node" closed+1 "$(held)"
opened nixpkgs held "With the new nixpkgs, a host does not evaluate; nixpkgs stays where it is."
state
sed -i 's/2222222222222222222222222222222222222222/3333333333333333333333333333333333333333/' flake.lock
git commit -qam "move the nixpkgs of another input"
echo '- nixpkgs: 2222222 -> 3333333' >"$s/moved"
moves
publish
check "nixpkgs: a move of another input's node of that name leaves the issue" open+0 "$(held)"
start
sed -i 's/"1.0"/"1.2~beta1"/' pkgs/bun-app.nix
sed -i '/depsBun/d' pkgs/bun-app.nix
land "a version with a tilde"
state
warning apps held bun-app "bun-app stays where it is: error."
publish
sed -i 's/1.2~beta1/1.2/' pkgs/bun-app.nix
land "move the app"
state
publish
check "an app at a version with a tilde: main moved it" closed+1 "$(held)"

# Issues whose mark names no version.
unmarked() {
  start
  jq -n --arg item "$1" --arg text "$2" --arg author "${3:-github-actions}" '[{number: 1, state: "open", label: "update-held",
    title: "update: \($item) stays where it is", author: {login: "github-actions"}, body: "",
    comments: [{author: {login: $author}, body: "<!-- update-held patch \($item) 00a655d5f48c8466 -->\n\($text)\n\nRun: x"}]}]' >"$work/issues.json"
}
text="The patch of update-canary-source no longer applies to update-canary ${old:0:12} -> ${new:0:12} (1 out of 1 hunk FAILED); update-canary stays where it is."
unmarked update-canary "$text"
state
publish
check "an unmarked issue stays open at the version its text names" open+1 "$(held)"
lock "$new" "$old"
land "fix that moves the input"
state
publish
check "an unmarked issue closes from the version its text names" closed+2 "$(held)"
unmarked update-canary "With the new update-canary (${old:0:12} -> ${new:0:12}), a host does not evaluate; update-canary stays where it is."
lock "$new" "$old"
land "fix that moves the input"
state
publish
check "an unmarked eval issue closes too" closed+2 "$(held)"
unmarked app "app 1.1 does not build: error. It stays where it is."
sed -i 's/"1.0"/"1.1"/' pkgs/app.nix
land "move the app"
state
publish
check "an issue without any version waits for a move that a run pushes" open+1 "$(held)"
state
sed -i 's/"1.1"/"1.2"/' pkgs/app.nix
git commit -qam "move the app"
echo '- app: 1.2' >"$s/moved"
moves
publish
check "an issue without any version closes with a move that the run pushed" closed+2 "$(held)"
unmarked update-canary "$text" stranger
lock "$new" "$old"
land "fix that moves the input"
state
publish
check "a stranger's comment names no version" open+1 "$(held)"

. scripts/lib/build-error.sh
cat >"$work/log" <<'EOF'
       >  42/127 pkg:Tests.test_first     FAIL            1.46s   exit status 1
       > Summary of Failures:
       >
       >  42/127 pkg:Tests.test_first     FAIL            1.46s   exit status 1
       > Summary of Failures:
       >
       >  1/1 pkg:Tests.test_again        FAIL            1.46s   exit status 1
       >
       > Ok:                0
       > Full log written to /build/source/build/meson-logs/testlog.txt
EOF
check "a failed meson test names itself without the run's duration" "pkg:Tests.test_again FAIL" "$(build_error "$work/log")"
cp "$work/log" "$work/later"
printf '       > %s\n' "Running phase: installPhase" "install: no such file" >>"$work/later"
check "a failure after the tests passed names no test" "install: no such file" "$(build_error "$work/later")"
sed -i '/Summary of Failures/d' "$work/log"
check "a log without a summary gives its last line" "Full log written to /build/source/build/meson-logs/testlog.txt" "$(build_error "$work/log")"

if ((failures)); then
  echo "$failures checks failed" >&2
  exit 1
fi
echo "All checks passed."
