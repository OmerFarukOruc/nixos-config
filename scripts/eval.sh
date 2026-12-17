#!/usr/bin/env bash
# usage: scripts/eval.sh [--json] [--abort-on-warn] ATTRIBUTE
# Evaluates ATTRIBUTE in a copy of this checkout on this host
# (scripts/lib/work-copy.sh) and prints it. Without '#', ATTRIBUTE is a path
# under nixosConfigurations.nixos-rog.config, such as
# 'systemd.services."oruc-cpu-limits".script'; with '#' it is a flake
# attribute, such as .#nixosConfigurations.nixos-latitude.config.networking.hostName.
# A string prints raw; any other value needs --json. --abort-on-warn stops at
# the first evaluation warning and prints its stack trace. Once the secrets are
# a snapshot, another host's system evaluates with the public fixtures
# (secrets_input_for in scripts/lib/secrets-input.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

usage="usage: $0 [--json] [--abort-on-warn] ATTRIBUTE"
format=--raw
options=()
while [[ ${1:-} == --* ]]; do
  case $1 in
    --json) format=--json ;;
    --abort-on-warn) options=(--option abort-on-warn true --show-trace) ;;
    *)
      echo "$usage" >&2
      exit 2
      ;;
  esac
  shift
done
if (($# != 1)); then
  echo "$usage" >&2
  exit 2
fi
attr=$1
[[ $attr == *#* ]] || attr=.#nixosConfigurations.nixos-rog.config.$attr

# shellcheck source=/dev/null
. scripts/lib/work-copy.sh
copy_open
copy_run "$format" "$attr" "${options[@]}" <<'REMOTE'
set -e
cd "$1"
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
secrets_input_for "$3"
nix eval "$2" --no-write-lock-file "${SECRETS_INPUT[@]}" "${@:4}" "$3" </dev/null
REMOTE
