#!/usr/bin/env bash
# usage: scripts/check-secrets.sh [FILE]
# Proves that this host decrypts its sops files with its own keys, and that each
# file's keys are the secrets the configuration declares. Run it on the host after
# an edit of one of its files. sops gets the SSH host key and the age identity
# (nixosModules/host-identity.nix) together, as on the host, so one that opens a
# file is enough. scripts/host-identity.sh shows what each of them opens alone.
#
# It reads the files the host's configuration names: those in secrets/, or once
# secrets-snapshot/lock.json exists those of the staged snapshot. It exits 1
# when decryption fails, when a declared secret has no key in the file, or when
# the file holds a key no secret declares (a retired secret left behind). Only
# key names are printed, never a value. It exits 2 on a host without a
# <host>.yaml, because each host key lives on its own host.
#
# With FILE, it checks FILE instead of <host>.yaml, against the secrets that
# declare that file, and skips any other sops file.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh

(($# <= 1)) || {
  echo "usage: $0 [FILE]" >&2
  exit 2
}
host=$(</proc/sys/kernel/hostname)
main_file=$host.yaml
override=${1:-}

nix=(nix)
if command -v heavy >/dev/null; then nix=(heavy nix); fi

attr=.#nixosConfigurations.$host.config.sops.secrets
secrets_input_for "$attr"
# "${s.sopsFile}" copies a tracked file to the store; a snapshot's is there.
# shellcheck disable=SC2016 # Nix expands it
declared=$(
  "${nix[@]}" eval --json --no-write-lock-file "${SECRETS_INPUT[@]}" \
    "$attr" \
    --apply 'builtins.mapAttrs (_: s: { inherit (s) key; name = baseNameOf s.sopsFile; file = "${s.sopsFile}"; })' |
    jq -c '[.[]]
      | group_by(.name)
      | map({name: .[0].name, file: .[0].file, keys: (map(.key) | unique)})
      | .[]'
)
jq -se --arg name "$main_file" 'any(.name == $name)' <<<"$declared" >/dev/null || {
  echo "$0 runs on a host that reads a $main_file, because it decrypts with that host's key, and $host reads none." >&2
  exit 2
}

sops=$("${nix[@]}" build --no-link --print-out-paths nixpkgs#sops)/bin/sops
s2a=$("${nix[@]}" build --no-link --print-out-paths nixpkgs#ssh-to-age)/bin/ssh-to-age

keys=("SOPS_AGE_KEY_CMD=$s2a -private-key -i /etc/ssh/ssh_host_ed25519_key")
identity=/var/lib/sops-nix/key.txt
if sudo -n test -e "$identity"; then keys+=("SOPS_AGE_KEY_FILE=$identity"); fi

status=0
while IFS= read -r entry; do
  file=$(jq -r .file <<<"$entry")
  want=$(jq -c .keys <<<"$entry")
  name=$(jq -r .name <<<"$entry")
  path=$file
  if [[ -n $override ]]; then
    [[ $name == "$main_file" ]] || continue
    path=$override name=$override
  fi

  err=$(mktemp)
  if ! have=$(
    sudo -n env "${keys[@]}" \
      "$sops" decrypt --input-type yaml --output-type json "$path" 2>"$err" |
      jq -c 'keys - ["sops"]'
  ) || [[ -z $have ]]; then
    echo "$name: decryption with the host's keys failed:" >&2
    head -n 5 "$err" >&2
    rm -f "$err"
    status=1
    continue
  fi
  rm -f "$err"

  echo "$name declared: $want"
  echo "$name in file:  $have"
  missing=$(jq -cn --argjson w "$want" --argjson h "$have" '$w - $h')
  extra=$(jq -cn --argjson w "$want" --argjson h "$have" '$h - $w')
  if [[ $missing != '[]' ]]; then
    echo "$name: declared but missing from the file: $missing" >&2
    status=1
  fi
  if [[ $extra != '[]' ]]; then
    echo "$name: in the file but declared by no secret: $extra" >&2
    status=1
  fi
done <<<"$declared"
exit "$status"
