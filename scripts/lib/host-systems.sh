# shellcheck shell=bash disable=SC2034 # ci/checks.sh and scripts/affected-hosts.sh read these
NIX_OPTS=(--option allow-import-from-derivation false)
HOST_SYSTEM_EXPR='h: {
  drv = h.config.system.build.toplevel.drvPath;
  out = h.config.system.build.toplevel.outPath;
  deployLogin = h.config.oruc.machine.deployLogin or null;
  deployUser = h.config.oruc.machine.deployUser or null;
  snapshot = h.config.environment.etc.secrets-snapshot.text or null;
  secrets = (h.options.oruc or { }) ? secretFiles || h.options ? sops;
}'

fetch_inputs() {
  local flake=$1
  shift
  nix flake prefetch-inputs "$@" --quiet "$flake" || {
    echo "The inputs of $flake could not be fetched." >&2
    return 1
  }
}

host_names() {
  local flake=$1 names
  shift
  names=$(nix eval "$@" --json --no-write-lock-file "$flake#nixosConfigurations" --apply builtins.attrNames |
    jq -r '.[]') || return 1
  [[ -n $names ]] || {
    echo "The flake defines no host." >&2
    return 1
  }
  printf '%s\n' "$names"
}

# host_systems_file COMMIT [FIXTURES]: the file that keeps COMMIT's systems.
# FIXTURES is the key of the public fixtures they were evaluated with
# (secrets_fixtures_key), and empty for systems with the secrets that COMMIT
# tracks, so neither is ever read as the other.
host_systems_file() {
  local version
  version=$(nix --version)
  printf '%s/nixos-config/affected-hosts/%s-nix-%s%s.json\n' \
    "${XDG_CACHE_HOME:-$HOME/.cache}" "$1" "${version##* }" "${2:+-$2}"
}

# valid_host_systems [FIXTURES]: whether standard input holds one JSON object
# with systems that were all evaluated the way the key FIXTURES says, by the
# marker each one carries. A host that imports no secrets module (secrets is
# false; systems stored before that field lack it) carries no snapshot.
valid_host_systems() {
  jq -se --arg fixtures "${1:-}" 'length == 1 and (.[0] | type == "object" and length > 0)
    and all(.[0][]; (.drv | type) == "string" and (.out | type) == "string" and has("deployUser")
      and if .secrets == false then .snapshot == null
        else (.snapshot // "" | startswith("kind=fixture\n")) == ($fixtures != "") end)' \
    >/dev/null 2>&1
}

stored_host_systems() {
  local file
  file=$(host_systems_file "$1" "${2:-}")
  [[ -s $file ]] && valid_host_systems "${2:-}" <"$file" && cat "$file"
}

store_host_systems() {
  local file tmp
  file=$(host_systems_file "$1" "${3:-}")
  valid_host_systems "${3:-}" <<<"$2" || return 1
  mkdir -p "${file%/*}" && tmp=$(mktemp "${file%/*}/.$1.XXXXXX") || return 1
  { printf '%s\n' "$2" >"$tmp" && mv -f "$tmp" "$file"; } || {
    rm -f "$tmp"
    return 1
  }
}

# store_checked_systems ROOT RECORDS REVISION HOST...: stores the systems that
# ci/checks.sh evaluated from the checkout ROOT with its public fixtures,
# RECORDS/fixture/HOST.json.
store_checked_systems() {
  local root=$1 records=$2 revision=$3 key
  shift 3
  key=$(secrets_fixtures_key "$root") || return 1
  store_records "$records/fixture" "$revision" "$key" "$@"
}

# store_records FOLDER REVISION KEY HOST...
store_records() {
  local folder=$1 revision=$2 key=$3 systems
  shift 3
  systems=$(cd "$folder" && jq -c -s add "${@/%/.json}") || return 1
  store_host_systems "$revision" "$systems" "$key"
}
