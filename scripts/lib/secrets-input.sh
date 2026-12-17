# shellcheck shell=bash disable=SC2034 # the sourcing script reads SECRETS_INPUT
# How a script gives Nix the flake input `secrets` (secrets-snapshot/README.md).
# Each function sets SECRETS_INPUT to the arguments for a nix command, such as
# nix eval "${SECRETS_INPUT[@]}" ..., and leaves it empty when it fails.
SECRETS_LOCK=secrets-snapshot/lock.json
SECRETS_FIXTURES=ci/secrets-fixtures
SECRETS_INPUT=()
# The digest of the snapshot that secrets_input gave, for check_candidate in
# deploy-target.sh. Empty for a revision without a lock.
SECRETS_DIGEST=

# has_secrets_lock [REVISION]: whether the source that Nix evaluates has a lock:
# the commit REVISION, or else this checkout, whose untracked files Nix ignores.
has_secrets_lock() {
  if [[ -n ${1:-} ]]; then
    git cat-file -e "$1:$SECRETS_LOCK" 2>/dev/null
  else
    [[ -e $SECRETS_LOCK ]] && git ls-files --error-unmatch -- "$SECRETS_LOCK" >/dev/null 2>&1
  fi
}

# secrets_snapshot ARG...: runs the snapshot program, SECRETS_SNAPSHOT_PROGRAM
# where a package sets it, or else the one of this checkout.
secrets_snapshot() {
  local dir=${BASH_SOURCE[0]%/*}/../../secrets-snapshot schema
  if [[ -n ${SECRETS_SNAPSHOT_PROGRAM:-} ]]; then
    "$SECRETS_SNAPSHOT_PROGRAM" "$@"
    return
  fi
  schema=$(nix eval --json --file "$dir/schema.nix") || return
  SECRETS_SNAPSHOT_SCHEMA=$schema bash -euo pipefail "$dir/resolver.sh" "$@"
}

# secrets_program FLAKE HOST: makes the functions here use the snapshot program
# that FLAKE builds for HOST, which needs no tool on PATH and reads the schema
# of the lock beside it. It evaluates no secret.
secrets_program() {
  local built
  built=$(nix build --no-link --print-out-paths --no-write-lock-file \
    "$1#nixosConfigurations.$2.config.oruc.secretsSnapshotProgram") || return
  SECRETS_SNAPSHOT_PROGRAM=$built/bin/secrets-snapshot
}

# secrets_input LOCK HOST STATE: the verified snapshot that LOCK names for HOST,
# staged in STATE from SECRETS_SNAPSHOT_INBOX. Gives no argument when LOCK does
# not exist, which is right for a revision that tracks its secrets: one that has
# a lock refuses to evaluate without the input. Returns the exit code of
# `stage`, or 47 when the input cannot be written. An installer calls it once
# per run and passes the same arguments to everything that run evaluates or
# builds.
#
# Nix gets a store path, which nobody can change between an evaluation, its
# build and the activation. The root in STATE keeps garbage collection away
# from it in between.
secrets_input() {
  local lock=$1 host=$2 state=$3 staged folder input
  SECRETS_INPUT=() SECRETS_DIGEST=
  [[ -e $lock ]] || return 0
  staged=$(secrets_snapshot stage "$lock" "$host" "${SECRETS_SNAPSHOT_INBOX:-/var/lib/secrets-snapshot/inbox}" "$state") || return
  folder=$(mktemp -d) || return 47
  if ! { cp -r --no-preserve=mode,ownership -- "$staged" "$folder/$host" &&
    input=$(nix store add --name secrets-input "$folder") &&
    mkdir -p "$state/roots" &&
    nix-store --realise "$input" --add-root "$state/roots/${staged##*/}" >/dev/null; }; then
    rm -rf -- "$folder"
    return 47
  fi
  rm -rf -- "$folder"
  SECRETS_INPUT=(--override-input secrets "path:$input")
  SECRETS_DIGEST=${staged##*/}
}

# secrets_failure STATUS: says in one line what the exit code of secrets_input
# means for the host. A public report quotes it, so it holds fixed text only.
secrets_failure() {
  case $1 in
    41) echo "this host's snapshot program cannot use the lock of this revision" ;;
    42) echo "the bundle that this revision names has not been delivered" ;;
    43) echo "the inbox or the delivered bundle cannot be read" ;;
    44) echo "the delivered bundle is damaged or was made for another host or revision" ;;
    45) echo "another run was staging a bundle" ;;
    *) echo "the bundle could not be staged" ;;
  esac
}

# secrets_redelivery STATUS: whether a new delivery of the bundle is the way out.
secrets_redelivery() {
  [[ $1 == 42 || $1 == 44 ]]
}

# secrets_fixtures ROOT: the public fixtures of the checkout ROOT, with which
# every host evaluates and none can be activated.
secrets_fixtures() {
  SECRETS_INPUT=(--override-input secrets "path:$1/$SECRETS_FIXTURES")
}

# secrets_fixtures_key ROOT: names the fixtures of ROOT in a cache key.
secrets_fixtures_key() {
  local sum
  sum=$(sha256sum -- "$1/$SECRETS_FIXTURES/lock.json") || return
  printf 'fixture-%s\n' "${sum%% *}"
}

# secrets_input_for ATTRIBUTE: what a developer command at the root of a
# checkout passes to evaluate ATTRIBUTE: this host's own snapshot for an
# attribute of this host, and the fixtures for every other one, since no host
# holds another's snapshot. Gives no argument in a checkout without a lock.
# When this host's snapshot is missing it says so: the host's system then
# refuses to evaluate, and its other options still do.
secrets_input_for() {
  local host state=${SECRETS_SNAPSHOT_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/secrets-snapshot}
  host=$(</proc/sys/kernel/hostname)
  SECRETS_INPUT=()
  [[ -e $SECRETS_LOCK ]] || return 0
  if [[ $1. == *"#nixosConfigurations.$host."* ]]; then
    mkdir -p "$state"
    secrets_input "$SECRETS_LOCK" "$host" "$state" ||
      echo "The secrets snapshot of $host is not available (exit $?), so its system does not evaluate." >&2
  else
    echo "Evaluating $1 with the public fixtures instead of real secrets." >&2
    secrets_fixtures "$PWD"
  fi
}
