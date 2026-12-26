#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage="usage: prepare-update.sh apps|inputs HOST CHANGES [WARNINGS]"
mode=${1:?$usage}
host=${2:?$usage}
out=${3:?$usage}
warnings=${4:-/dev/null}
[[ $mode == apps || $mode == inputs ]] || {
  echo "$usage" >&2
  exit 2
}
: >"$out"
: >"$warnings"
[[ $warnings == /dev/null ]] || rm -rf -- "${warnings:?}.d"

# warn KIND ITEM TEXT: prints TEXT and records "KIND<tab>ITEM<tab>TEXT" in the
# warnings file. KIND is held (ITEM stays where it is), patch (a patch of this
# repository no longer applies to the new ITEM, which stays where it is), eval
# (a host does not evaluate with the new ITEM, which stays where it is), wait
# (ITEM waits for something that clears by itself) or stalled (no input moves).
warn() {
  echo "warning: $3" >&2
  printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$warnings"
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
# shellcheck source=/dev/null
. scripts/lib/build-error.sh
# shellcheck source=/dev/null
. scripts/lib/parallel-each.sh
# shellcheck source=/dev/null
. scripts/lib/host-systems.sh
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
secrets_fixtures "$PWD"

app_files_with_npm_wrapper_dir() {
  local app
  app=$(basename "$1" .nix)
  echo "$1"
  if grep -q '^  passthru.npmPackage = ' "$1" && [[ -d pkgs/$app ]]; then
    echo "pkgs/$app"
  fi
}

# move_apps [FILE...]: moves each app, or every app in pkgs/ without an
# argument, with update-app.sh and keeps each move only when the app builds on
# its own. Appends "- APP: VERSION" lines to $apps.
apps=
move_apps() {
  local file app version reason restore files=("$@")
  ((${#files[@]})) || files=(pkgs/*.nix)
  for file in "${files[@]}"; do
    app=$(basename "$file" .nix)
    if ! version=$(scripts/update-app.sh "$app" 2>"$work/app.err"); then
      cat "$work/app.err" >&2
      warn held "$app" "$app stays where it is: $(tail -n 1 "$work/app.err")"
      continue
    fi
    [[ -n $version ]] || continue
    if nix build --no-link --impure --expr \
      "(builtins.getFlake \"git+file://$PWD\").nixosConfigurations.$host.pkgs.callPackage ./$file { }" \
      </dev/null 2>"$work/build.log"; then
      cat "$work/build.log" >&2
      apps+=$'\n'"- $app: $version"
      continue
    fi
    cat "$work/build.log" >&2
    mapfile -t restore < <(app_files_with_npm_wrapper_dir "$file")
    git checkout -- "${restore[@]}"
    reason=$(build_error "$work/build.log")
    warn held "$app" "$app $version does not build: ${reason:-no error line}. It stays where it is."
  done
}

if [[ $mode == apps ]]; then
  move_apps
  printf '%s\n' "${apps#$'\n'}" | sed '/^$/d' >"$out"
  exit 0
fi

git show HEAD:flake.nix >"$work/base.nix"
git show HEAD:flake.lock >"$work/base.lock"
git show HEAD:devenv.lock >"$work/base-devenv.lock"
cp flake.nix flake.lock "$work/"

# The nixpkgs input is at cdaea04, whose devenv does not compile
# (https://github.com/NixOS/nixpkgs/issues/606560), so this takes devenv 2.4.0
# from the revision before it, which cache.nixos.org has. Use the input again
# (--inputs-from . nixpkgs#devenv) once overlays/devenv.nix is gone.
cached_devenv=$(nix build --no-link --print-out-paths github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6#devenv)/bin/devenv

eval_host() {
  local rc=0
  nix eval --raw "${SECRETS_INPUT[@]}" ".#nixosConfigurations.$1.config.system.build.toplevel.drvPath" \
    >/dev/null 2>"$work/eval-$1.log" || rc=$?
  echo "$rc" >"$work/eval-$1.status"
  return "$rc"
}
fetch_failure='the flake inputs could not be fetched'
# eval_error: prints why the flake does not fetch or a host does not evaluate,
# and nothing when every host evaluates. The log of the failure goes to
# $work/failed.log.
eval_error() {
  local names h hosts
  fetch_inputs . 2>"$work/fetch.log" >&2 || {
    eval_failure "$work/fetch.log" "$fetch_failure"
    return
  }
  names=$(host_names . 2>"$work/eval.log") || {
    eval_failure "$work/eval.log" 'the flake does not evaluate'
    return
  }
  mapfile -t hosts <<<"$names"
  parallel_each eval_host "${hosts[@]}" && return
  for h in "${hosts[@]}"; do
    [[ $(cat "$work/eval-$h.status" 2>/dev/null) == 0 ]] && continue
    eval_failure "$work/eval-$h.log" "$h does not evaluate"
    return
  done
}
eval_failure() {
  cat "$1" >&2
  cp "$1" "$work/failed.log"
  printf '%s: %s\n' "$2" "$(eval_line "$1")"
}
# eval_line LOG: the line of a failed evaluation that names the cause: the
# first failed assertion of a NixOS module, which Nix lists as "- MESSAGE", or
# else the Nix error message.
eval_line() {
  local line
  line=$(sed -n 's/^[[:space:]]*- //p' "$1" | head -n 1)
  [[ -n $line ]] || line=$(nix_error_line "$1")
  line=${line%.}
  printf '%s\n' "${line:0:200}"
}

# is_held INPUT: whether held names INPUT.
is_held() { [[ " ${held[*]} " == *" $1 "* ]]; }
# move_all_but_held: moves every input of main's flake.nix and flake.lock except
# the inputs in held, and sets tags.
move_all_but_held() {
  local input movable=()
  cp "$work/base.nix" flake.nix
  cp "$work/base.lock" flake.lock
  tags=
  while read -r input; do
    is_held "$input" || movable+=("$input")
  done < <(jq -r '.nodes.root.inputs | keys[]' flake.lock)
  ((${#movable[@]} == 0)) || tags=$(scripts/move-inputs.sh "${movable[@]}")
}
keep_start() {
  cp "$work/flake.nix" "$work/flake.lock" .
  tags=
}
# stall CAUSE: keeps every input where it is, except llm-agents, which the step
# after this one moves by its own check.
stall() {
  warn stalled inputs "$1; every input except llm-agents stays where it is."
  keep_start
}
# broken_patches: prints "INPUT<tab>SOURCE<tab>ERROR<tab>DRV" for each source in the
# patches check whose patch or patch-phase edit no longer applies, once per
# moved input it holds against: the moved input that holds the source, or else
# each moved input whose return to main's lock changes the source's fingerprint,
# such as nix-cachyos-kernel for the NVIDIA driver that its own nixpkgs builds.
broken_patches() {
  local drv src line source owners owner text
  local -a moved=() failing=()
  nix build --no-link --keep-going .#checks.x86_64-linux.patches >"$work/patches.log" 2>&1 && return 0
  cat "$work/patches.log" >&2
  nix eval --json --impure --expr \
    "builtins.mapAttrs (_: input: input.outPath) (builtins.getFlake \"git+file://$PWD\").inputs" \
    >"$work/inputs.json" || return
  text=$(moved_inputs) || return
  [[ -z $text ]] || mapfile -t moved <<<"$text"
  text=$(sed -n "s/.*Cannot build '\([^']*\.drv\)'.*/\1/p" "$work/patches.log" | sort -u) || return
  [[ -z $text ]] || mapfile -t failing <<<"$text"
  rm -rf -- "${work:?}/without"
  for drv in "${failing[@]}"; do
    nix log "$drv" >"$work/drv.log" 2>&1 || continue
    line=$(patch_failure_lines "$work/drv.log") || continue
    line=${line%%$'\n'*}
    src=$(nix derivation show "$drv" | jq -r '.derivations // . | first(.[]) | (.structuredAttrs // .env).src // ""') || return
    owners=$(jq -r --arg src "$src" '
      [to_entries[] | select(.value as $p | $src == $p or ($src | startswith($p + "/"))) | .key] | .[0] // empty' \
      "$work/inputs.json") || return
    if [[ -z $owners || " ${moved[*]} " != *" $owners "* ]]; then
      [[ -d $work/without ]] || fingerprint_returns "${moved[@]}" || return
      owners=$(inputs_changing "$drv") || return
    fi
    source=${drv#/nix/store/*-}
    while read -r owner; do
      [[ -z $owner ]] || printf '%s\t%s\t%s\t%s\n' "$owner" "${source%.drv}" "$line" "$drv"
    done <<<"$owners"
  done
}
# The fingerprint of a package of the patches check holds the attributes that
# ci/patches.nix unpacks and patches with. Store paths in the source and the
# patches name their content; other store paths, such as a tool in postPatch,
# change with every nixpkgs move, so only those of flake inputs stay whole.
# shellcheck disable=SC2016 # jq variables, not shell ones
fingerprint='def scrub($keep): if type == "string" then
    gsub("/nix/store/(?<h>[a-z0-9]{32})-"; "/nix/store/\(.h as $h | if any($keep[]; contains($h)) then $h else "" end)-")
  else . end;
.derivations // . | to_entries[] | (.value.structuredAttrs // .value.env) as $a
| {drv: (.key | ltrimstr("/nix/store/")),
   f: ([$attrs[] | . as $k | $a[$k] | if ($k | IN("src", "srcs", "patches")) then . else scrub($keep) end] | tojson)}'
# patch_fingerprints LOCK: prints {"drv": DRV, "f": FINGERPRINT} for each
# package of the patches check with the inputs that LOCK locks, and fails when
# Nix would lock an input otherwise.
patch_fingerprints() {
  local check text
  local -a drvs
  check=$(nix eval --raw --no-write-lock-file --reference-lock-file "$1" .#checks.x86_64-linux.patches.drvPath 2>"$1.err") || {
    cat "$1.err" >&2
    return 1
  }
  if grep -q 'Updated input' "$1.err"; then
    echo "error: Nix locks an input otherwise than $1: $(grep -m 1 'Updated input' "$1.err")" >&2
    return 1
  fi
  text=$(nix derivation show "$check" | jq -r '
    .derivations // . | first(.[]) | (.inputDrvs // .inputs.drvs) | keys[]
    | if startswith("/") then . else "/nix/store/" + . end') || return
  mapfile -t drvs <<<"$text"
  nix derivation show "${drvs[@]}" |
    jq -c --argjson attrs "$patch_attrs" --argjson keep "$(jq -c '[.[]]' "$work/inputs.json")" "$fingerprint"
}
# without(INPUT; OLD): the lock with INPUT and the nodes it reaches put back as
# OLD locks them, under a node name prefix that the lock does not use yet.
# INPUT keeps its original from the lock, which flake.nix decides, so Nix does
# not lock it again after a release tag moved.
# shellcheck disable=SC2016 # jq variables, not shell ones
without='def reach($nodes): . as $name
  | [$name] + ([($nodes[$name].inputs // {})[] | strings | reach($nodes)] | add // []);
def without($input; $old):
  . as $lock
  | ($old.root.inputs[$input]
    | if type == "string" then . else error("\($input) has no node of its own in the old lock") end) as $top
  | first(range(1; 100) | "was\(.)-" | select(. as $p | $lock.nodes | keys | any(.[]; startswith($p)) | not)) as $prefix
  | ($top | reach($old) | unique) as $names
  | .nodes += ($names | map({key: "\($prefix)\(.)", value: ($old[.]
      | if has("inputs") then .inputs |= map_values(if type == "string" then "\($prefix)\(.)" else . end) else . end)})
      | from_entries)
  | .nodes["\($prefix)\($top)"].original = $lock.nodes[$lock.nodes.root.inputs[$input]].original
  | .nodes.root.inputs[$input] = "\($prefix)\($top)";'
fingerprint_without() {
  local out=$work/without/$1 reason
  if jq --arg i "$1" --slurpfile old "$work/base.lock" "$without"' without($i; $old[0].nodes)' flake.lock \
    >"$out.lock" 2>"$out.log" && patch_fingerprints "$out.lock" >"$out.fp" 2>>"$out.log"; then
    return 0
  fi
  rm -f -- "$out.fp"
  reason=$(eval_line "$out.log")
  [[ -n $reason ]] || reason=$(tail -n 1 "$out.log")
  printf '%s\n' "$reason" >"$out.failed"
}
# fingerprint_returns INPUT...: writes the fingerprints of the patches check
# with flake.lock to $work/without/current.fp, and with each INPUT back at
# main's lock to $work/without/INPUT.fp. An INPUT whose evaluation fails gets
# a warning and no fingerprint, so it is not found as a cause.
fingerprint_returns() {
  local input
  mkdir "$work/without"
  patch_attrs=$(nix eval --json --file ci/patch-attrs.nix) || return
  cp flake.lock "$work/without/current.lock"
  patch_fingerprints "$work/without/current.lock" >"$work/without/current.fp" || return
  (($#)) || return 0
  parallel_each fingerprint_without "$@" >&2 || return
  for input; do
    [[ ! -e $work/without/$input.failed ]] ||
      echo "warning: $input is not checked as a cause of a broken patch: $(<"$work/without/$input.failed")" >&2
  done
}
# inputs_changing DRV: prints each input whose fingerprint file holds no package
# with DRV's fingerprint.
inputs_changing() {
  local fingerprint fp rc
  fingerprint=$(jq -r --arg drv "${1#/nix/store/}" 'select(.drv == $drv) | .f' "$work/without/current.fp") || return
  [[ -n $fingerprint ]] || return 0
  for fp in "$work"/without/*.fp; do
    [[ $fp != */current.fp ]] || continue
    rc=0
    jq -e -n --arg f "$fingerprint" 'any(inputs; .f == $f)' "$fp" >/dev/null || rc=$?
    case $rc in
      0) ;;
      1) basename "$fp" .fp ;;
      *) return "$rc" ;;
    esac
  done
}
nixpkgs_rev() { jq -r '.nodes[.nodes.root.inputs.nixpkgs].locked.rev' "$1"; }
# locked(NODES; INPUT): the locked source of a root input, or null for an input
# that the lock does not have or that follows another input.
# shellcheck disable=SC2016 # jq variables, not shell ones
lock_of='def locked($nodes; $input):
  $nodes.root.inputs[$input] | if type == "string" then $nodes[.].locked else null end;'
input_rev() { jq -r --arg i "$2" "$lock_of"' locked(.nodes; $i) | .rev // .narHash // "none" | .[0:12]' "$1"; }
# held_details INPUT TITLE LOG: appends the upstream change of INPUT between
# main's lock and flake.lock, and the end of LOG under the heading "Log of
# TITLE", to WARNINGS.d/INPUT.md, which ci/update.sh puts in the input's issue.
held_details() {
  [[ $warnings != /dev/null ]] || return 0
  mkdir -p "$warnings.d"
  {
    jq -r --arg i "$1" --slurpfile old "$work/base.lock" "$lock_of"'
      def source: if . == null then "none"
        elif .type == "github" then "github:\(.owner)/\(.repo)/\(.rev)"
        else "\(.url // .path // .type) (\(.narHash))" end;
      locked(.nodes; $i) as $new | locked($old[0].nodes; $i) as $was
      | if $new.type == "github" and $was.type == "github" then
          "Upstream change: https://github.com/\($new.owner)/\($new.repo)/compare/\($was.rev)...\($new.rev)\n"
        else
          "Upstream change: \($was | source) -> \($new | source)\n"
        end' flake.lock
    printf 'Log of %s:\n\n```\n' "$2"
    tail -n 40 "$3"
    printf '```\n\n'
  } >>"$warnings.d/$1.md"
}
# moved_inputs: prints each root input that flake.lock locks elsewhere than
# main's lock.
moved_inputs() {
  jq -r --slurpfile old "$work/base.lock" "$lock_of"'
    .nodes as $new | $old[0].nodes as $was
    | .nodes.root.inputs | keys[] | select(locked($new; .) != locked($was; .))' flake.lock
}
# moves_break_evaluation INPUT...: moves only the INPUTs from main's lock, and
# succeeds when the move fails, the flake inputs do not fetch or a host does
# not evaluate, with the cause in $breaking, the step that failed, move or
# evaluation, in $breaking_step, and its log in $work/failed.log.
moves_break_evaluation() {
  cp "$work/base.nix" flake.nix
  cp "$work/base.lock" flake.lock
  if ! scripts/move-inputs.sh "$@" >/dev/null 2>"$work/move.log"; then
    cat "$work/move.log" >&2
    cp "$work/move.log" "$work/failed.log"
    breaking_step=move
    breaking="the move failed: $(eval_line "$work/move.log")"
    return 0
  fi
  cat "$work/move.log" >&2
  breaking_step=evaluation
  breaking=$(eval_error)
  [[ -n $breaking ]]
}
# hold_inputs_that_break_evaluation INPUT...: holds back each INPUT for which
# moves_break_evaluation succeeds. It halves the INPUTs and searches each half
# whose move breaks, so one such input among N costs about 2 log2(N)
# evaluations.
hold_inputs_that_break_evaluation() {
  case $# in
    0) return 0 ;;
    1) moves_break_evaluation "$1" || return 0 ;;
  esac
  hold_within "$@"
}
# hold_within INPUT...: the search of hold_inputs_that_break_evaluation among
# INPUTs whose move breaks; for one INPUT, the working tree, $breaking and
# $work/failed.log hold its move.
hold_within() {
  local half=$(($# / 2))
  if (($# == 1)); then
    hold_breaking "$1"
    return
  fi
  if moves_break_evaluation "${@:1:half}"; then
    hold_within "${@:1:half}"
  fi
  if moves_break_evaluation "${@:half+1}"; then
    hold_within "${@:half+1}"
  fi
}
# hold_breaking INPUT: records the hold of INPUT, whose move alone breaks.
hold_breaking() {
  local kind='eval'
  if [[ $1 == nixpkgs || $breaking_step == move || $breaking == "$fetch_failure:"* ]]; then
    kind=held
  fi
  warn "$kind" "$1" "With the new $1 ($(input_rev "$work/base.lock" "$1") -> $(input_rev flake.lock "$1")), $breaking; $1 stays where it is."
  held_details "$1" "the $breaking_step" "$work/failed.log"
  held+=("$1")
}

held=()
tags=$(scripts/move-inputs.sh)
failed=
if ! cmp -s flake.nix "$work/flake.nix" || ! cmp -s flake.lock "$work/flake.lock"; then
  failed=$(eval_error)
fi
if [[ -n $failed ]]; then
  mapfile -t moved < <(moved_inputs)
  if [[ $(nixpkgs_rev flake.lock) != "$(nixpkgs_rev "$work/base.lock")" ]]; then
    held=(nixpkgs)
    move_all_but_held
  fi
  if is_held nixpkgs && again=$(eval_error) && [[ -z $again ]]; then
    warn held nixpkgs "With the new nixpkgs, $failed; nixpkgs stays where it is."
  else
    held=()
    hold_inputs_that_break_evaluation "${moved[@]}"
    if ((${#held[@]} == 0)); then
      stall "With the new inputs, $failed"
    else
      move_all_but_held
      again=$(eval_error)
      [[ -z $again ]] || stall "With the inputs that stay out, $again"
    fi
  fi
fi
patch_held=false
while ! cmp -s flake.lock "$work/flake.lock"; do
  broken=$(broken_patches)
  declare -A new=()
  while IFS=$'\t' read -r input source line drv; do
    if [[ -z $input ]] || is_held "$input"; then
      continue
    fi
    warn patch "$input" "The patch of $source no longer applies to $input $(input_rev "$work/base.lock" "$input") -> $(input_rev flake.lock "$input") ($line); $input stays where it is."
    nix log "$drv" 2>&1 | grep -v -e '^@nix ' -e '^got build log' >"$work/drv.log" || true
    held_details "$input" "$(basename "$drv")" "$work/drv.log"
    new[$input]=1
  done <<<"$broken"
  ((${#new[@]})) || break
  held+=("${!new[@]}")
  unset new
  patch_held=true
  move_all_but_held
done
if $patch_held && ! cmp -s flake.lock "$work/flake.lock"; then
  failed=$(eval_error)
  [[ -z $failed ]] || stall "With the inputs that stay out, $failed"
fi
# Prints the coding agents that HOST's system would compile because
# cache.numtide.com does not hold their new build yet, or "unknown" when it
# cannot tell.
uncached_agents() {
  local agents plan matches
  agents=$(nix eval --impure --raw --expr "
    let pkgs = (builtins.getFlake \"git+file://$PWD\").inputs.llm-agents.packages.\${builtins.currentSystem};
        drv = p: let r = builtins.tryEval p.drvPath; in if r.success then [ r.value ] else [ ];
    in builtins.concatStringsSep \"\\n\" (builtins.concatMap drv (builtins.attrValues pkgs))") ||
    {
      echo unknown
      return
    }
  plan=$(nix build --dry-run "${SECRETS_INPUT[@]}" ".#nixosConfigurations.$host.config.system.build.toplevel" 2>"$work/plan.log") ||
    {
      cat "$work/plan.log" >&2
      echo "unknown, because $host does not evaluate: $(eval_line "$work/plan.log")"
      return
    }
  plan+=$(cat "$work/plan.log")
  matches=$(grep -Fo -f <(echo "$agents") <<<"$plan" | sort -u || true)
  [[ -z $matches ]] || substitutable <<<"$matches" || echo unknown
}
# A derivation with allowSubstitutes = false, such as the buildFHSEnv wrapper
# of claude-desktop, always builds locally, so no cache ever holds it.
substitutable() {
  local drvs
  mapfile -t drvs
  ((${#drvs[@]})) || return 0
  nix derivation show "${drvs[@]}" | jq -r '
    .derivations // . | to_entries[]
    | select((.value.structuredAttrs // .value.env).allowSubstitutes | . != false and . != "")
    | .key | if startswith("/") then . else "/nix/store/" + . end'
}

mkdir "$work/agents-base"
cp flake.nix flake.lock "$work/agents-base/"
nix flake update llm-agents
if ! cmp -s flake.lock "$work/agents-base/flake.lock"; then
  uncached=$(uncached_agents)
  if [[ -n $uncached ]]; then
    warn wait llm-agents "cache.numtide.com lacks: ${uncached//$'\n'/ }. llm-agents stays where it is."
    cp "$work/agents-base/flake.nix" "$work/agents-base/flake.lock" .
  fi
fi

mapfile -t follow < <(grep -l '^  passthru.depsBun = ' pkgs/*.nix || true)
((${#follow[@]} == 0)) || move_apps "${follow[@]}"

# cachix/devenv moves about 4 times a day (29 commits on main from 2026-10-16
# to 2026-10-23), so it moves only with another move.
git diff --quiet && exit 0
if ! { "$cached_devenv" update && "$cached_devenv" build shell; } >"$work/devenv.log" 2>&1; then
  tail -n 20 "$work/devenv.log" >&2
  git checkout -- devenv.lock
  warn held devenv.lock "devenv update or devenv build shell failed; devenv.lock stays where it is."
fi

# Inputs that moved to a new release tag are listed by version instead.
changes=$(jq -rn --slurpfile old "$work/base.lock" --slurpfile new flake.lock \
  --arg tagged "$(cut -d: -f1 <<<"$tags")" '
  def release: .locked | {
    key: (.rev // "\(.url // .path) \(.narHash)"),
    name: (.rev[0:7] // .path // (.url // "" | sub(".*/"; "") | sub("\\.tar\\.[a-z0-9]+$"; ""))),
    hash: (.narHash // "" | ltrimstr("sha256-") | .[0:7])
  };
  ($tagged | split("\n")) as $skip
  | $new[0].nodes | to_entries[] | select(.value.locked) | .key as $name
  | select($skip | index($name) | not)
  | ($old[0].nodes[$name] // null | if . then release else {key: "none", name: "none"} end) as $from
  | (.value | release) as $to
  | select($from.key != $to.key)
  | if $from.name == $to.name
    then "- \($name): \($from.name) \($from.hash) -> \($to.name) \($to.hash)"
    else "- \($name): \($from.name) -> \($to.name)"
    end')
[[ -n $tags ]] && changes+=$'\n'"- ${tags//$'\n'/$'\n'- }"
devenv_changes=$(jq -rn --slurpfile old "$work/base-devenv.lock" --slurpfile new devenv.lock '
  $new[0].nodes | to_entries[] | select(.value.locked.rev) | .key as $name
  | ($old[0].nodes[$name].locked.rev // "none") as $from | .value.locked.rev as $to
  | select($from != $to) | "- devenv.lock \($name): \($from[0:7]) -> \($to[0:7])"')
[[ -n $devenv_changes ]] && changes+=$'\n'"$devenv_changes"
changes+=$apps
# A leading newline comes from an empty first part.
printf '%s\n' "${changes#$'\n'}" >"$out"
