#!/usr/bin/env bash
# Frees the Nix store paths that project folders keep alive. devenv and direnv
# pin each shell and each machine plan with a symlink into /nix/store, and
# nothing removes those links, so the daily nix-gc cannot reclaim the paths.
#
#   1. A machine plan under .devenv/machine-plans goes when it is older than
#      PLAN_DAYS and a newer plan exists for each machine it holds.
#   2. A project whose files, git index and HEAD have not changed for IDLE_DAYS,
#      and that no running process works in, loses its store links under
#      .devenv and .direnv. The next shell entry evaluates again.
#
# Pass --dry-run to list what would go.
workspace=${WORKSPACE:-$HOME/Desktop/workspace}
plan_days=${PLAN_DAYS:-7}
idle_days=${IDLE_DAYS:-30}
report_dir=${REPORT_DIR:-/tmp/agents/devenv-roots-sweep}
draft=$report_dir/.report.draft
dry_run=0
[[ ${1:-} == --dry-run ]] && dry_run=1
now=$(date +%s)
removed_plans=0
declare -A seen=()
cleared_projects=0
failed=0

note() { printf -- '- %s\n' "$*"; }

# Newest modification time of what a person or tool wrote in the project.
last_change() {
  local dir=$1 newest t name path
  newest=$(find "$dir" \( -name .devenv -o -name .direnv -o -name .git -o -name node_modules \
    -o -name target -o -name .venv -o -name dist -o -name build -o -name __pycache__ \) -prune \
    -o -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 || true)
  newest=${newest%.*}
  newest=${newest:-0}
  for name in index HEAD; do
    if path=$(git -C "$dir" rev-parse --path-format=absolute --git-path "$name" 2>/dev/null) &&
      t=$(stat -c %Y "$path" 2>/dev/null) && ((t > newest)); then
      newest=$t
    fi
  done
  echo "$newest"
}

# A process of this user whose working directory is inside the project.
has_process() {
  local cwd
  for cwd in /proc/[0-9]*/cwd; do
    case $(readlink "$cwd" 2>/dev/null) in
      "$1" | "$1"/*) return 0 ;;
    esac
  done
  return 1
}

sweep_plans() {
  local plans=$1 plan machine entry mtime
  local -A newest=()
  local -A newest_time=()
  for plan in "$plans"/plan-*/; do
    plan=${plan%/}
    [[ -d $plan && ! -L $plan ]] || continue
    mtime=$(stat -c %Y "$plan")
    for entry in "$plan"/*-system; do
      [[ -e $entry || -L $entry ]] || continue
      machine=${entry##*/}
      machine=${machine%-system}
      if ((mtime > ${newest_time[$machine]:-0})); then
        newest[$machine]=$plan
        newest_time[$machine]=$mtime
      fi
    done
  done
  for plan in "$plans"/plan-*/; do
    plan=${plan%/}
    [[ -d $plan && ! -L $plan ]] || continue
    mtime=$(stat -c %Y "$plan")
    ((now - mtime >= plan_days * 86400)) || continue
    for machine in "${!newest[@]}"; do
      [[ ${newest[$machine]} == "$plan" ]] && continue 2
    done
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
  local project=$1 changed links
  changed=$(last_change "$project")
  if ((now - changed < idle_days * 86400)); then
    return 0
  fi
  if has_process "$project"; then
    note "kept ${project#"$workspace"/}: a running process works there"
    return 0
  fi
  links=$(find "$project/.devenv" "$project/.direnv" -path "$project/.devenv/state" -prune \
    -o -type l -lname '/nix/store/*' -print 2>/dev/null | wc -l || true)
  ((links > 0)) || return 0
  if ((dry_run)); then
    note "would clear $links store links in ${project#"$workspace"/} (no change for $(((now - changed) / 86400)) days)"
  else
    find "$project/.devenv" "$project/.direnv" -path "$project/.devenv/state" -prune \
      -o -type l -lname '/nix/store/*' -exec rm -f -- {} + 2>/dev/null || true
    note "cleared $links store links in ${project#"$workspace"/} (no change for $(((now - changed) / 86400)) days)"
  fi
  cleared_projects=$((cleared_projects + 1))
}

[[ -d $workspace ]] || exit 0
mkdir -p "$report_dir"
printf '# devenv roots sweep on %s at %s%s\n\n' "$(uname -n)" "$(date -u +%FT%TZ)" \
  "$( ((dry_run)) && echo ' (dry run)')" >"$draft"

{
  while IFS= read -r -d '' plans; do
    sweep_plans "$plans" || {
      failed=1
      note "sweep failed in ${plans#"$workspace"/}"
    }
  done < <(find "$workspace" -maxdepth 7 \( -name .git -o -name node_modules \) -prune \
    -o -type d -path '*/.devenv/machine-plans' -print0)

  while IFS= read -r -d '' dir; do
    project=${dir%/*}
    [[ -z ${seen[$project]:-} ]] || continue
    seen[$project]=1
    sweep_project "$project" || {
      failed=1
      note "sweep failed in ${project#"$workspace"/}"
    }
  done < <(find "$workspace" -maxdepth 7 \( -name .git -o -name node_modules \) -prune \
    -o -type d \( -name .devenv -o -name .direnv \) -print0 | sort -z)

  printf '\n%s machine plans and %s projects %s.\n' "$removed_plans" "$cleared_projects" \
    "$( ((dry_run)) && echo 'would change' || echo 'changed')"
} >>"$draft"

mv "$draft" "$report_dir/report.md"
cat "$report_dir/report.md"
if ((failed)); then
  echo "devenv roots sweep failed, see the report" >&2
  exit 1
fi
