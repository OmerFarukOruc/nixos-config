#!/usr/bin/env bash
# usage: scripts/affected-hosts.sh [--running] [REV | OLD..REV]
# Prints one line per host: HOST<TAB>STATUS<TAB>DETAIL.
# Without --running it compares each host's system at REV with the system at
# OLD, or at REV^ without OLD. A push of several commits needs OLD, the main
# the push landed on. STATUS is affected, which means the host needs a deploy
# of REV, or unchanged.
# With --running it compares the system each host runs with REV's system.
# STATUS is skips (the host runs a test deploy, a deploy from a dirty tree, or
# a commit origin/main lacks, so its hourly install skips while it does;
# install_skip_cause in scripts/lib/running-revision.sh holds the rule the
# install applies, and DETAIL names the deploy), current, behind (the
# release the host runs is an ancestor of REV; DETAIL lists the subjects of the
# commits it lacks, so the reader can tell whose merges they are), other (the
# host runs a release that is not an ancestor of REV, or one with no release
# record), unreachable, or unmanaged (a host without a machine record, such as
# gastrodili-web, which installs validated main by itself and which this script does not
# reach).
# REV defaults to origin/main and must be pushed, because this host evaluates
# it from GitHub. This host keeps each commit's systems in
# ${XDG_CACHE_HOME:-~/.cache}/nixos-config/affected-hosts, one file per commit
# and Nix version, so a later call for the same commit on this host skips its
# evaluation; delete the file to evaluate again. A commit whose secrets are a
# snapshot (secrets-snapshot/lock.json) is evaluated with its public fixtures,
# because no host holds another's snapshot, and its systems are kept apart by
# the fixtures' digest. A host is then affected when that system or the digest
# the lock names for it differs, and --running compares the revision and the
# digest the host runs instead of the store path. OLD and REV must be 3941e78 or
# later, whose machine records define deployLogin, and --running needs a REV
# whose machine records define deployUser. Exits 1 when an evaluation or a Git
# lookup fails, in a shallow checkout, and 2 for a usage error.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/host-systems.sh
# shellcheck source=/dev/null
. scripts/lib/parallel-each.sh
# shellcheck source=/dev/null
. scripts/lib/running-revision.sh
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
# shellcheck source=/dev/null
. scripts/lib/ssh.sh

usage="usage: $0 [--running] [REV | OLD..REV]"
running=false
if [[ ${1:-} == --running ]]; then
  running=true
  shift
fi
if (($# > 1)) || [[ ${1:-} == -* ]]; then
  echo "$usage" >&2
  exit 2
fi

rev=${1:-origin/main}
old_rev=
if [[ $rev == *..* ]]; then
  if $running; then
    echo "$usage" >&2
    exit 2
  fi
  old_rev=${rev%%..*}
  rev=${rev#*..}
  if [[ -z $old_rev || -z $rev || $rev == .* ]]; then
    echo "$usage" >&2
    exit 2
  fi
fi

if ! command -v nix >/dev/null; then
  echo "$0 evaluates the systems on this host, and nix is not on PATH." >&2
  exit 1
fi
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
  echo "This checkout is shallow, so it cannot tell which commits main holds; run git fetch --unshallow origin first." >&2
  exit 1
fi
git fetch -q origin
if ! sha=$(git rev-parse --verify -q "$rev^{commit}"); then
  echo "$rev names no commit here." >&2
  exit 1
fi
if [[ -n $old_rev ]] && ! parent=$(git rev-parse --verify -q "$old_rev^{commit}"); then
  echo "$old_rev names no commit here." >&2
  exit 1
fi
for commit in "$sha" ${old_rev:+"$parent"}; do
  if [[ -z $(git branch -r --contains "$commit") ]]; then
    echo "$commit is on no branch of origin; push it first." >&2
    exit 1
  fi
done
url=$(git remote get-url origin)
if [[ ! $url =~ github\.com[:/]([^/]+/[^/]+)$ ]]; then
  echo "origin is not a GitHub repository: $url" >&2
  exit 1
fi
repo=${BASH_REMATCH[1]%.git}
this_host=$(</proc/sys/kernel/hostname)

deploy_login() {
  jq -r --arg h "$1" '.[$h].deployLogin // empty' <<<"${new:-null}"
}

deploy_user() {
  jq -r --arg h "$1" '.[$h].deployUser' <<<"$new"
}

reads_as_other_login() {
  [[ $1 == "$this_host" && -n ${new:-} && $(deploy_user "$1") != "$(id -un)" ]]
}

on_host() {
  local host=$1 login
  shift
  login=$(deploy_login "$host")
  if reads_as_other_login "$host"; then
    sudo -n -u "$(deploy_user "$host")" -H bash -c 'cd && bash -s -- "$@"' bash "$@"
  elif [[ $host == "$this_host" ]]; then
    (cd && bash -s -- "$@")
  elif (($#)); then
    # shellcheck disable=SC2029 # printf %q quotes the arguments for the remote shell
    ssh "${SSH_OPTS[@]}" "${login:+$login@}$host" "bash -s -- $(printf '%q ' "$@")"
  else
    ssh "${SSH_OPTS[@]}" "${login:+$login@}$host" 'bash -s'
  fi
}

# tree_of COMMIT: the folder with the lock and the fixtures of a COMMIT that has
# a lock; fails for one that tracks its secrets.
tree_of() {
  [[ -d $systems_dir/tree-$1 ]] && printf '%s\n' "$systems_dir/tree-$1"
}

fixtures_key() {
  local tree
  if tree=$(tree_of "$1"); then secrets_fixtures_key "$tree"; fi
}

systems() {
  local tree
  SECRETS_INPUT=()
  if tree=$(tree_of "$1"); then secrets_fixtures "$tree"; fi
  on_host "$this_host" "github:$repo/$1" "$HOST_SYSTEM_EXPR" "${SECRETS_INPUT[@]}" <<'REMOTE'
set -eo pipefail
nix=(nix)
if command -v heavy >/dev/null; then nix=(heavy nix); fi
hosts=$("${nix[@]}" eval --raw --no-update-lock-file "$1#nixosConfigurations" \
  --apply 'c: builtins.concatStringsSep " " (builtins.attrNames c)' </dev/null)
for host in $hosts; do
  "${nix[@]}" eval --json --no-update-lock-file "${@:3}" "$1#nixosConfigurations.$host" --apply "$2" </dev/null |
    jq -c --arg host "$host" '{($host): .}'
done | jq -s add
REMOTE
}

# evaluated_systems COMMIT KEY: evaluates COMMIT and stores its systems under KEY.
evaluated_systems() {
  local json
  json=$(systems "$1") || {
    git merge-base --is-ancestor 3941e78 "$1" 2>/dev/null ||
      echo "$1 is older than 3941e78, the first commit whose machine records define deployLogin, so this script cannot evaluate it." >&2
    return 1
  }
  if ! valid_host_systems "$2" <<<"$json"; then
    echo "The evaluation of $1 printed no valid systems." >&2
    return 1
  fi
  store_host_systems "$1" "$json" "$2" || true
  printf '%s\n' "$json"
}

if ! $running && [[ -z $old_rev ]] && ! parent=$(git rev-parse --verify -q "$sha^"); then
  echo "$sha has no parent to compare with." >&2
  exit 1
fi
systems_dir=$(mktemp -d)
trap 'rm -rf -- "$systems_dir"' EXIT
# The key of each loaded commit's fixtures; empty for one that tracks its secrets.
declare -A keys=()
systems_of() {
  local file lock key=${keys[$1]}
  # Each parallel worker holds one commit lock until its cache write finishes.
  # Another checkout may have filled this entry while we were fetching inputs.
  file=$(host_systems_file "$1" "$key")
  if command -v flock >/dev/null && mkdir -p "${file%/*}" && exec {lock}>>"$file.lock"; then
    flock "$lock" || return 1
    if stored_host_systems "$1" "$key" >"$systems_dir/$1"; then return 0; fi
  fi
  evaluated_systems "$1" "$key" >"$systems_dir/$1"
}
# load_systems COMMIT...: writes the systems of each COMMIT to its file in
# systems_dir.
load_systems() {
  local commit tree pending=()
  for commit; do
    [[ ! -s $systems_dir/$commit ]] || continue
    if has_secrets_lock "$commit"; then
      tree=$systems_dir/tree-$commit
      mkdir -p "$tree" || return 1
      git archive "$commit" "$SECRETS_LOCK" "$SECRETS_FIXTURES" | tar -x -C "$tree" || return 1
      # on_host may evaluate as another user of this host.
      chmod -R a+rX "$systems_dir" || return 1
    fi
    keys[$commit]=$(fixtures_key "$commit") || return 1
    if ! stored_host_systems "$commit" "${keys[$commit]}" >"$systems_dir/$commit"; then
      fetch_inputs "github:$repo/$commit" --no-update-lock-file || return 1
      pending+=("$commit")
    fi
  done
  # Its output is the log of the evaluations.
  parallel_each systems_of "${pending[@]}" >&2
}

# secrets_digest COMMIT HOST: the snapshot that COMMIT's lock names for HOST,
# or nothing for a COMMIT without a lock.
secrets_digest() {
  local tree
  if tree=$(tree_of "$1"); then
    jq -r --arg h "$2" '.hosts[$h] // "none"' "$tree/$SECRETS_LOCK"
  fi
}

# system_of COMMIT HOST: what HOST would build from COMMIT: its derivation, and
# its snapshot when the derivation holds only fixtures.
system_of() {
  local digest
  digest=$(secrets_digest "$1" "$2")
  jq -r --arg h "$2" --arg secrets "${digest:+ with secrets $digest}" \
    '(.[$h].drv // "none") + $secrets' "$systems_dir/$1"
}

# shown SYSTEM: what system_of printed, with a short digest.
shown() {
  sed -E 's/( with secrets .{12}).*/\1/' <<<"$1"
}

commits=("$sha")
if ! $running && [[ $parent != "$sha" ]]; then
  commits+=("$parent")
fi
load_systems "${commits[@]}"
new=$(<"$systems_dir/$sha")
mapfile -t hosts < <(jq -r 'keys[]' <<<"$new")

if ! $running; then
  for host in "${hosts[@]}"; do
    before=$(system_of "$parent" "$host")
    after=$(system_of "$sha" "$host")
    if [[ $before == "$after" ]]; then
      printf '%s\tunchanged\t%s\n' "$host" "$(shown "$after")"
    else
      printf '%s\taffected\t%s -> %s\n' "$host" "$(shown "$before")" "$(shown "$after")"
    fi
  done
  exit 0
fi

if [[ -n $(jq -r 'to_entries[] | select(.value.deployUser == null and .value.secrets != false) | .key' <<<"$new") ]]; then
  echo "$sha predates the deployUser field of the machine records, so --running cannot tell whose deploy records the hourly install reads; pass a later commit." >&2
  exit 1
fi

# runs_new HOST SYSTEM DIGEST REVISION: whether the SYSTEM that HOST runs, with
# the snapshot DIGEST, is what it would build from sha. This host cannot
# evaluate another host's snapshot, so for a commit with a lock it compares
# what went into both systems.
runs_new() {
  if ! tree_of "$sha" >/dev/null; then
    [[ $2 == "$(jq -r --arg h "$1" '.[$h].out' <<<"$new")" ]]
    return
  fi
  [[ -n $4 && $3 == "$(secrets_digest "$sha" "$1")" ]] || return 1
  load_systems "$4" || exit 1
  [[ $(system_of "$4" "$1") == "$(system_of "$sha" "$1")" ]]
}

# The host lines print last, also when the script stops early, so that a caller's tail keeps them.
table=$systems_dir/table
exec 3>&1
print_table() {
  local status=$?
  cat -- "$table" >&3 || status=$((status ? status : 1))
  ((status == 0)) || echo "$0 stopped early (exit $status); host lines are missing." >&2
  rm -rf -- "$systems_dir"
  exit "$status"
}
trap print_table EXIT
for host in "${hosts[@]}"; do
  if [[ $(jq -r --arg h "$host" '.[$h] | .deployUser == null and .secrets == false' <<<"$new") == true ]]; then
    printf '%s\tunmanaged\tno machine record; it installs validated main by itself\n' "$host"
    continue
  fi
  if ! state=$(
    {
      cat scripts/lib/running-revision.sh
      cat <<'REMOTE'
echo "$(readlink -f /run/current-system) $(sed -n 's/^digest=//p' /run/current-system/etc/secrets-snapshot 2>/dev/null)"
running_revision
REMOTE
    } | on_host "$host"
  ); then
    if reads_as_other_login "$host"; then
      printf '%s\tunreachable\tsudo -n -u %s failed here, and the hourly install reads the deploy records of %s; run this from another host\n' \
        "$host" "$(deploy_user "$host")" "$(deploy_user "$host")"
    else
      printf '%s\tunreachable\tSSH to %s failed\n' "$host" "$host"
    fi
    continue
  fi
  read -r system digest <<<"$(sed -n 1p <<<"$state")"
  read -r revision dirty action branch <<<"$(sed -n 2p <<<"$state")" || true
  if cause=$(install_skip_cause . origin/main "$revision" "$dirty" "$action" "$branch"); then
    printf '%s\tskips\truns %s; its hourly install skips while it does\n' "$host" "$cause"
  elif runs_new "$host" "$system" "$digest" "$revision"; then
    printf '%s\tcurrent\t%s\n' "$host" "$system"
  elif [[ -n $revision ]] && git merge-base --is-ancestor "$revision" "$sha" 2>/dev/null; then
    mapfile -t lacks < <(git log --format=%s "$revision..$sha")
    detail=$(printf '%s; ' "${lacks[@]:0:5}")
    detail=${detail%; }
    ((${#lacks[@]} <= 5)) || detail+=" and $((${#lacks[@]} - 5)) more"
    printf '%s\tbehind\truns %s; lacks %d commit(s): %s\n' "$host" "${revision:0:12}" "${#lacks[@]}" "$detail"
  else
    printf '%s\tother\truns %s from %s\n' "$host" "$system" "${revision:-no release record}"
  fi
done >"$table"
