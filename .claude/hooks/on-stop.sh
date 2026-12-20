#!/usr/bin/env bash
# Stop hook: before Claude ends a turn, run this repository's quick checks on the files changed in each checkout
# the session worked in, and send Claude back to work while one fails.
#
# A failure exits 2 with the check output on stderr and "Checks failed" on stdout. Anything that is not a check
# failure (unreadable input, a missing program, the time limit, an internal error) lets Claude stop with a
# systemMessage and records no pass. State is one record per repository, session and checkout under
# $XDG_RUNTIME_DIR.
set -Euo pipefail

# --- Repository-specific part: where the check programs live and which checks run on which files. ---

# The main checkout is shared by sessions that edit agents/ there, so in it only the files that this session's
# Edit and Write calls name are checked.
shared_main_checkout=true

# Prints the folder that holds a checkout's check programs: its devenv profile, which direnv builds.
tools_dir() { printf '%s/.devenv/profile/bin\n' "$1"; }

missing_tools_hint='its devenv shell is not built; run direnv allow <checkout> and direnv exec <checkout> true'

# Prints the programs that the checks of the given files need, one per line.
programs_for() {
  local file
  for file; do
    case $file in
      *.sh) echo shellcheck ;;
      *.py) echo ruff ;;
      *.json) echo jq ;;
      *.toml) echo python3 ;;
      *.nix) echo nixfmt ;;
    esac
  done | sort -u
}

# Runs the checks on the given files, relative to the checkout, which is the working directory. Each check goes
# through run_check LABEL PROGRAM ARGUMENTS...; $tools is the checkout's program folder. The invocations match
# ci/agents-checks.sh and the formatter in tooling.nix, whose ruff entry gives its Python files the claude-tools
# rules.
run_checks() {
  local file
  local -a shell=() python=() python_tools=() json=() toml=() nix=()
  for file; do
    case $file in
      *.sh) shell+=("$file") ;;
      pkgs/claude-tools/src/*.py | pkgs/recovery-kit/src/*.py | ci/recovery-kit/entry.py | ci/recovery-kit/test.py | ci/recovery-kit/terminal.py)
        python_tools+=("$file")
        ;;
      *.py) python+=("$file") ;;
      *.json) json+=("$file") ;;
      *.toml) toml+=("$file") ;;
      *.nix) nix+=("$file") ;;
    esac
  done
  if ((${#shell[@]})); then
    run_check shellcheck "$tools/shellcheck" --format=gcc -- "${shell[@]}"
  fi
  if ((${#python[@]})); then
    run_check ruff "$tools/ruff" check --no-cache --quiet --output-format=concise -- "${python[@]}"
  fi
  if ((${#python_tools[@]})); then
    run_check ruff "$tools/ruff" check --no-cache --quiet --output-format=concise \
      --config pkgs/claude-tools/ruff.toml -- "${python_tools[@]}"
  fi
  for file in "${json[@]}"; do
    run_check "jq empty $file" "$tools/jq" empty -- "$file"
  done
  if ((${#toml[@]})); then
    run_check "TOML parse" "$tools/python3" -c '
import sys, tomllib
failed = False
for path in sys.argv[1:]:
    try:
        with open(path, "rb") as f:
            tomllib.load(f)
    except Exception as e:
        print(f"{path} is not valid TOML: {e}")
        failed = True
sys.exit(failed)
' "${toml[@]}"
  fi
  if ((${#nix[@]})); then
    run_check "nixfmt --check" "$tools/nixfmt" --check -- "${nix[@]}"
  fi
}

# --- Generic part: the same in every repository. ---

deadline_seconds=55
max_blocks=3
output_lines=60

json_message() {
  if command -v jq >/dev/null; then
    jq -cn --arg m "$1" '{systemMessage: $m}'
  else
    printf '{"systemMessage": "Stop checks: jq is missing, so nothing was checked."}\n'
  fi
}

# Lets Claude stop with a notice; records nothing.
release() {
  json_message "Stop checks: $1"
  exit 0
}

# shellcheck disable=SC2329 # invoked by the ERR trap
internal_error() {
  # In a subshell, fail so that the main shell's trap reports it.
  if [[ $BASHPID != "$$" ]]; then exit 70; fi
  trap - ERR
  release "internal error at line $1 of $0; letting Claude stop. No pass recorded."
}
trap 'internal_error $LINENO' ERR

for program in jq git timeout sha256sum; do
  command -v "$program" >/dev/null || release "$program is not on PATH; nothing was checked."
done

input=$(cat) || release "could not read the hook input; letting Claude stop."
session=$(jq -er '.session_id | strings | select(length > 0)' <<<"$input" 2>/dev/null) ||
  release "could not read session_id from the hook input; letting Claude stop."
transcript=$(jq -er '.transcript_path | strings | select(length > 0)' <<<"$input" 2>/dev/null) ||
  release "could not read transcript_path from the hook input; letting Claude stop."
cwd=$(jq -er '.cwd | strings | select(length > 0)' <<<"$input" 2>/dev/null) ||
  release "could not read cwd from the hook input; letting Claude stop."
[[ -r $transcript ]] || release "could not read the transcript $transcript; letting Claude stop."

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
repo_common=$(git -C "$script_dir" rev-parse --path-format=absolute --git-common-dir)
default_ref=$(git -C "$script_dir" symbolic-ref --quiet refs/remotes/origin/HEAD) ||
  release "internal error: the default branch is unknown because refs/remotes/origin/HEAD is not set (git remote set-head origin --auto); letting Claude stop."

[[ -n ${XDG_RUNTIME_DIR:-} && -d $XDG_RUNTIME_DIR && -w $XDG_RUNTIME_DIR ]] ||
  release "no state folder (XDG_RUNTIME_DIR is unset or not writable); letting Claude stop."
state_dir=$XDG_RUNTIME_DIR/claude-stop-checks
mkdir -p -- "$state_dir"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

# Prints the top of the checkout of this repository that holds PATH, or fails.
checkout_of() {
  local path=$1 dir top common
  # shellcheck disable=SC2088 # matches a literal ~ from the transcript
  case $path in
    '~') path=$HOME ;;
    '~/'*) path=$HOME/${path#'~/'} ;;
  esac
  [[ $path == /* ]] || path=$cwd/$path
  dir=$path
  while [[ ! -d $dir ]]; do
    [[ $dir == / || -z $dir ]] && return 1
    dir=$(dirname -- "$dir")
  done
  top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 1
  common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  [[ $common == "$repo_common" ]] || return 1
  printf '%s\n' "$top"
}

unquote() {
  local value=$1
  case $value in
    \'*\') value=${value:1:-1} ;;
    \"*\") value=${value:1:-1} ;;
  esac
  printf '%s\n' "$value"
}

# Checkouts named by the hook input's cwd or by the inputs of this session's own tool calls; never by tool output.
declare -A checkouts=() named_files=() seen=()
if top=$(checkout_of "$cwd"); then checkouts[$top]=1; fi
while IFS=$'\t' read -r kind value; do
  key=$kind$'\t'$value
  [[ -n $value && -z ${seen[$key]:-} ]] || continue
  seen[$key]=1
  value=$(unquote "$value")
  top=$(checkout_of "$value") || continue
  checkouts[$top]=1
  if [[ $kind == file ]]; then
    [[ $value == /* ]] || value=$cwd/$value
    if [[ $value == "$top"/* ]]; then named_files[$top]+="${value#"$top"/}"$'\n'; fi
  fi
done < <(
  { grep -F tool_use -- "$transcript" || [[ $? == 1 ]]; } | jq -rR '
    fromjson? | select(.type == "assistant") | .message.content[]? | select(.type? == "tool_use") |
    if .name == "Edit" or .name == "Write" or .name == "MultiEdit" then "file\t\(.input.file_path // "")"
    elif .name == "NotebookEdit" then "file\t\(.input.notebook_path // "")"
    elif .name == "Bash" then
      (.input.command // "" | strings) as $c |
      (($c | capture("^\\s*cd\\s+(?<p>\u0027[^\u0027]*\u0027|\"[^\"]*\"|[^\\s;&|()]+)") | "dir\t\(.p)"),
       ($c | scan("(?:^|[\\s;&|(])git\\s+-C\\s+(\u0027[^\u0027]*\u0027|\"[^\"]*\"|[^\\s;&|()]+)") | "dir\t\(.[0])"))
    else empty end'
)

is_shared_main() {
  [[ $shared_main_checkout == true ]] || return 1
  [[ $(git -C "$1" rev-parse --path-format=absolute --git-dir) == "$repo_common" ]]
}

display() { printf '%s\n' "${1/#"$HOME"/\~}"; }

# Sets files and fingerprint for one checkout.
inspect_checkout() {
  local top=$1 base file
  files=()
  if is_shared_main "$top"; then
    while IFS= read -r file; do
      [[ -n $file && -f $top/$file ]] || continue
      if git -C "$top" check-ignore -q -- "$file"; then continue; fi
      files+=("$file")
    done < <(printf '%s' "${named_files[$top]:-}" | sort -u)
    fingerprint=$(for file in "${files[@]}"; do
      printf '%s\0' "$file"
      sha256sum <"$top/$file"
    done | sha256sum)
  else
    base=$(git -C "$top" merge-base HEAD "$default_ref") || return 1
    while IFS= read -r -d '' file; do files+=("$file"); done < <(
      git -C "$top" diff --name-only --diff-filter=d -z "$base"
      git -C "$top" ls-files --others --exclude-standard -z
    )
    fingerprint=$({
      printf '%s %s\n' "$base" "$(git -C "$top" rev-parse HEAD)"
      git -C "$top" diff --binary HEAD
      while IFS= read -r -d '' file; do
        printf '%s\0' "$file"
        if [[ -f $top/$file ]]; then sha256sum <"$top/$file"; fi
      done < <(git -C "$top" ls-files --others --exclude-standard -z)
    } | sha256sum)
  fi
  fingerprint=${fingerprint%% *}
}

run_check() {
  local label=$1 status=0 remaining
  shift
  remaining=$((deadline - SECONDS))
  if ((remaining <= 0)); then
    unfinished+=("$label")
    return 0
  fi
  timeout -k 5 "$remaining" "$@" >"$scratch/output" 2>&1 </dev/null || status=$?
  if ((status == 124 || status == 137)); then
    unfinished+=("$label")
  elif ((status != 0)); then
    failed=true
    {
      printf '== %s: %s failed (exit %d)\n' "$(display "$top")" "$label" "$status"
      cat "$scratch/output"
    } >>"$scratch/failures"
  fi
}

state_file() {
  local key
  key=$(printf '%s\0%s\0%s' "$repo_common" "$session" "$1" | sha256sum)
  printf '%s/%s\n' "$state_dir" "${key%% *}"
}

deadline=$((SECONDS + deadline_seconds))
notices=()
blocked=()
declare -A new_state=()
: >"$scratch/failures"

for top in "${!checkouts[@]}"; do
  name=$(display "$top")
  if ! inspect_checkout "$top"; then
    notices+=("could not compare $name with $default_ref (no merge base); it was not checked.")
    continue
  fi
  if is_shared_main "$top" && ((${#files[@]} == 0)); then continue; fi

  record=$(state_file "$top")
  pass_fp='' blocked_fp='' blocks=0
  if [[ -f $record ]]; then
    { read -r pass_fp && read -r blocked_fp && read -r blocks; } <"$record" || true
  fi
  [[ $blocks =~ ^[0-9]+$ ]] || blocks=0

  if [[ $fingerprint == "$pass_fp" ]]; then continue; fi
  if [[ $fingerprint == "$blocked_fp" ]]; then
    notices+=("$name still fails and no file changed since the last block; letting Claude stop.")
    new_state[$top]="$pass_fp"$'\n'"$blocked_fp"$'\n0'
    continue
  fi

  needed=()
  if ((${#files[@]})); then mapfile -t needed < <(programs_for "${files[@]}"); fi
  tools=$(tools_dir "$top")
  missing=()
  for program in "${needed[@]}"; do
    [[ -x $tools/$program ]] || missing+=("$program")
  done
  if ((${#missing[@]})); then
    notices+=("$name was not checked: ${missing[*]} missing ($missing_tools_hint). No pass recorded.")
    continue
  fi

  failed=false
  unfinished=()
  if ! cd -- "$top"; then
    notices+=("could not enter $name; it was not checked.")
    continue
  fi
  if ((${#needed[@]})); then run_checks "${files[@]}"; fi
  if ((${#unfinished[@]})); then
    notices+=("the ${deadline_seconds} s limit ran out before ${unfinished[*]} finished in $name. No pass recorded.")
  elif ! $failed; then
    new_state[$top]="$fingerprint"$'\n\n0'
  elif ((blocks >= max_blocks)); then
    notices+=("$name failed its checks $((blocks + 1)) stops in a row; letting Claude stop.")
    new_state[$top]="$pass_fp"$'\n'"$fingerprint"$'\n0'
  else
    blocked+=("$name")
    new_state[$top]="$pass_fp"$'\n'"$fingerprint"$'\n'"$((blocks + 1))"
  fi
done

for top in "${!new_state[@]}"; do
  record=$(state_file "$top")
  printf '%s\n' "${new_state[$top]}" >"$record.tmp"
  mv -f -- "$record.tmp" "$record"
done

if ((${#blocked[@]})); then
  {
    echo "Stop checks failed in ${blocked[*]}. Fix these before you end the turn:"
    tail -n "$output_lines" "$scratch/failures"
    for notice in "${notices[@]}"; do echo "Also: $notice"; done
  } >&2
  # A blocking Stop hook with empty stdout and "No such file" in its stderr reads as a missing script.
  echo "Checks failed"
  exit 2
fi
if ((${#notices[@]})); then
  json_message "$(printf 'Stop checks: %s\n' "${notices[@]}")"
fi
exit 0
