#!/usr/bin/env bash
# Cleans up what devenv leaves in project folders. devenv and direnv pin each
# shell and each machine plan with a symlink into /nix/store, and nothing removes
# those links, so the daily nix-gc cannot reclaim the paths. devenv also leaves
# shell scripts behind and keeps using a corrupt evaluation cache.
#
#   1. A machine plan under .devenv/machine-plans goes when it is at least
#      PLAN_DAYS old and, for each machine it holds, a newer plan exists.
#   2. A project whose files, git index and HEAD have not changed for IDLE_DAYS,
#      and that no running process works in, loses its store links under
#      .devenv (except .devenv/state) and .direnv. The next shell entry
#      evaluates again, which can rebuild or download.
#   3. A .devenv/shell-<hash>.sh older than SHELL_MINUTES goes, in active projects
#      too. Each `devenv shell -- COMMAND` writes one under a new name and never
#      reads an old one.
#   4. A corrupt .devenv/nix-eval-cache.db goes, in active projects too. devenv
#      2.4.0 replaces only a database that it cannot open or migrate, so with
#      other damage every shell start evaluates from scratch and saves nothing.
#
# Anything the script cannot read counts as unknown, and unknown keeps the
# project or plan: a failed check never leads to a deletion. Pass --dry-run to
# list what would go. It removes nothing, but SQLite can create an empty -wal and
# a -shm file beside a database it reads.
set -euo pipefail
unset CDPATH # with it set, cd can print the folder into captured output

workspace=${WORKSPACE:-$HOME/Desktop/workspace}
plan_days=${PLAN_DAYS:-7}
idle_days=${IDLE_DAYS:-30}
shell_minutes=${SHELL_MINUTES:-60}
cache_wait=${CACHE_WAIT:-30} # seconds to wait for a cache that is in use
report_dir=${REPORT_DIR:-/tmp/agents/devenv-roots-sweep}
draft=$report_dir/.report.draft
dry_run=0
[[ ${1:-} == --dry-run ]] && dry_run=1
now=$(date +%s)
removed_plans=0
cleared_projects=0
removed_scripts=0
removed_caches=0
failed=0
declare -A seen=()

note() { printf -- '- %s\n' "$*"; }

# Newest modification time of what a person or tool wrote in the project. Fails
# when a folder cannot be read, because the answer would be too old.
last_change() {
  local dir=$1 newest t name path
  newest=$(find "$dir" -mindepth 1 \( -name .devenv -o -name .direnv -o -name .git -o -name node_modules \
    -o -name target -o -name .venv -o -name dist -o -name build -o -name __pycache__ \) -prune \
    -o -type f -printf '%T@\n' | sort -n | tail -n 1) || return 1
  newest=${newest%.*}
  newest=${newest:-0}
  if [[ -e $dir/.git ]]; then
    for name in index HEAD; do
      path=$(git -C "$dir" rev-parse --path-format=absolute --git-path "$name") || return 1
      t=$(stat -c %Y "$path") || return 1
      if ((t > newest)); then newest=$t; fi
    done
  fi
  echo "$newest"
}

# A process of this user whose working directory is inside the project.
has_process() {
  local cwd target
  for cwd in /proc/[0-9]*/cwd; do
    while IFS= read -r -d '' target; do
      case $target in
        "$1" | "$1"/*) return 0 ;;
      esac
    done < <(readlink -z "$cwd" 2>/dev/null || true)
  done
  return 1
}

# The folders of a project that hold store links: real folders only, so a
# symlinked .devenv is never followed.
link_folders() {
  local folder
  for folder in .devenv .direnv; do
    if [[ -d $1/$folder && ! -L $1/$folder ]]; then echo "$folder"; fi
  done
}

# Store links of a project, NUL-separated and relative to it, or removed with
# `remove`; paths are literal because find runs inside the project.
store_links() {
  local project=$1 action=$2 folders
  mapfile -t folders < <(link_folders "$project")
  ((${#folders[@]})) || return 0
  cd -- "$project" || return 1
  if [[ $action == remove ]]; then
    find "${folders[@]}" \( -path .devenv/state -o -name .git -o -name node_modules \) -prune \
      -o -type l -lname '/nix/store/*' -exec rm -f -- {} +
  else
    find "${folders[@]}" \( -path .devenv/state -o -name .git -o -name node_modules \) -prune \
      -o -type l -lname '/nix/store/*' -print0
  fi
}

# The machines of a plan: its *-N-system symlinks, without the -system suffix.
plan_machines() {
  local entry machine
  for entry in "$1"/*-system; do
    [[ -L $entry ]] || continue
    machine=${entry##*/}
    machine=${machine%-system}
    if [[ $machine =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then echo "$machine"; fi
  done
}

sweep_plans() {
  local plans=$1 plan machine mtime keep
  local -A newest=()
  for plan in "$plans"/plan-*/; do
    plan=${plan%/}
    [[ -d $plan && ! -L $plan ]] || continue
    mtime=$(stat -c %Y "$plan") || return 1
    while IFS= read -r machine; do
      if ((mtime > ${newest[$machine]:-0})); then newest[$machine]=$mtime; fi
    done < <(plan_machines "$plan")
  done
  for plan in "$plans"/plan-*/; do
    plan=${plan%/}
    [[ -d $plan && ! -L $plan ]] || continue
    mtime=$(stat -c %Y "$plan") || return 1
    ((now - mtime >= plan_days * 86400)) || continue
    keep=1
    while IFS= read -r machine; do
      keep=0
      if ((mtime >= newest[$machine])); then
        keep=1
        break
      fi
    done < <(plan_machines "$plan")
    if ((keep)); then continue; fi
    if ((dry_run)); then
      note "would remove machine plan ${plan#"$workspace"/} ($(((now - mtime) / 86400)) days old)"
    else
      rm -rf -- "$plan" || return 1
      note "removed machine plan ${plan#"$workspace"/} ($(((now - mtime) / 86400)) days old)"
    fi
    removed_plans=$((removed_plans + 1))
  done
}

sweep_project() {
  local project=$1 changed links label=${1#"$workspace"/}
  if ! changed=$(last_change "$project"); then
    note "kept $label: some of its files could not be read"
    return 1
  fi
  if ((now - changed < idle_days * 86400)); then return 0; fi
  if has_process "$project"; then
    note "kept $label: a running process works there"
    return 0
  fi
  if ! links=$(store_links "$project" list | tr -cd '\0' | wc -c); then
    note "kept $label: its store links could not be listed"
    return 1
  fi
  ((links > 0)) || return 0
  if ((dry_run)); then
    note "would clear $links store links in $label (no change for $(((now - changed) / 86400)) days)"
  else
    if ! store_links "$project" remove; then
      note "could not remove every store link in $label"
      return 1
    fi
    note "cleared $links store links in $label (no change for $(((now - changed) / 86400)) days)"
  fi
  cleared_projects=$((cleared_projects + 1))
}

# Old shell scripts directly inside a .devenv folder.
sweep_shell_scripts() {
  local dotfile=$1 label=$2 count action=(-delete) verb=removed
  if ((dry_run)); then action=() verb='would remove'; fi
  if ! count=$(cd -- "$dotfile" && find . -maxdepth 1 -type f -regextype posix-extended \
    -regex '\./shell-[0-9a-f]{16}\.sh' -mmin "+$shell_minutes" "${action[@]}" -printf x | wc -c); then
    note "could not remove every old shell script in $label"
    return 1
  fi
  ((count > 0)) || return 0
  note "$verb $count old shell script$( ((count == 1)) || echo s) in $label"
  removed_scripts=$((removed_scripts + count))
}

# Prints ok, corrupt or unknown for the cache in a .devenv folder. Only SQLite's
# own verdict counts as corrupt; a locked or unreadable database is unknown.
# SQLite quotes the path in some errors, so it gets the bare file name.
cache_state() {
  local out
  if out=$(cd -- "$1" && sqlite3 -init /dev/null -readonly -cmd ".timeout $((cache_wait * 1000))" \
    nix-eval-cache.db 'pragma quick_check(1)' 2>&1 </dev/null); then
    if [[ $out == ok ]]; then echo ok; else echo corrupt; fi
  elif [[ $out == *'database disk image is malformed'* || $out == *'file is not a database'* ]]; then
    echo corrupt
  else
    echo unknown
  fi
}

# Removes a corrupt cache under the lock devenv takes to open one. The lock does
# not cover a devenv that already has the cache open, and removing the files
# under it can corrupt the next database, so any open file handle keeps it.
# Returns 2 when the cache is in use.
remove_corrupt_cache() {
  local dotfile=$1 db=$1/nix-eval-cache.db file files=() users rc=0
  (
    flock -n 9 || exit 2
    [[ $(cache_state "$dotfile") == corrupt ]] || exit 1
    for file in "$db" "$db-wal" "$db-shm"; do
      if [[ -e $file ]]; then files+=("$file"); fi
    done
    # Exit 1 without output means that fuser found no process with the files
    # open. An error exits 1 too, but prints a message.
    users=$(fuser "${files[@]}" 2>&1) || rc=$?
    if ((rc != 1)) || [[ -n $users ]]; then exit 2; fi
    rm -f -- "${files[@]}" || exit 1
  ) 9>>"$db.init.lock"
}

sweep_cache() {
  local db=$1/nix-eval-cache.db label=$2 deadline rc
  [[ -f $db && ! -L $db ]] || return 0
  case $(cache_state "$1") in
    ok) return 0 ;;
    unknown)
      note "could not check the evaluation cache in $label: it is locked or unreadable"
      return 1
      ;;
  esac
  if ((dry_run)); then
    note "would remove the corrupt evaluation cache in $label, unless a process uses it"
  else
    deadline=$((SECONDS + cache_wait))
    while :; do
      rc=0
      remove_corrupt_cache "$1" || rc=$?
      if ((rc != 2 || SECONDS >= deadline)); then break; fi
      sleep 0.5
    done
    if ((rc == 2)); then
      note "kept the corrupt evaluation cache in $label: a process uses it"
      return 1
    elif ((rc)); then
      note "could not remove the corrupt evaluation cache in $label"
      return 1
    fi
    note "removed the corrupt evaluation cache in $label"
  fi
  removed_caches=$((removed_caches + 1))
}

[[ -d $workspace ]] || exit 0
mkdir -p "$report_dir"
found=$(mktemp)
trap 'rm -f -- "$found"' EXIT
suffix=''
((dry_run)) && suffix=' (dry run)'
printf '# devenv roots sweep on %s at %s%s\n\n' "$(uname -n)" "$(date -u +%FT%TZ)" "$suffix" >"$draft"

{
  if ! find "$workspace" -maxdepth 7 \( -name .git -o -name node_modules -o -path '*/.devenv/state' \) -prune \
    -o \( -type d -path '*/.devenv/machine-plans' -print0 -prune \) >"$found"; then
    failed=1
    note "some folders under the workspace could not be read, so the sweep may have missed plans"
  fi
  while IFS= read -r -d '' plans; do
    sweep_plans "$plans" || {
      failed=1
      note "sweep failed in ${plans#"$workspace"/}"
    }
  done <"$found"

  if ! find "$workspace" -maxdepth 7 \( -name .git -o -name node_modules -o -path '*/.devenv/state' \) -prune \
    -o \( -type d \( -name .devenv -o -name .direnv \) -print0 -prune \) >"$found"; then
    failed=1
    note "some folders under the workspace could not be read, so the sweep may have missed projects"
  fi
  while IFS= read -r -d '' dir; do
    project=${dir%/*}
    if [[ ${dir##*/} == .devenv ]]; then
      sweep_shell_scripts "$dir" "${project#"$workspace"/}" || failed=1
      sweep_cache "$dir" "${project#"$workspace"/}" || failed=1
    fi
    if [[ -n ${seen[$project]:-} ]]; then continue; fi
    seen[$project]=1
    sweep_project "$project" || failed=1
  done <"$found"

  printf '\n%s machine plans and %s projects %s.\n' "$removed_plans" "$cleared_projects" \
    "$( ((dry_run)) && echo 'would change' || echo 'changed')"
  printf '%s shell scripts and %s evaluation caches %s.\n' "$removed_scripts" "$removed_caches" \
    "$( ((dry_run)) && echo 'would go' || echo 'removed')"
} >>"$draft"

mv "$draft" "$report_dir/report.md"
cat "$report_dir/report.md"
if ((failed)); then
  echo "devenv roots sweep could not check everything, see the report" >&2
  exit 1
fi
