#!/usr/bin/env bash
# usage: scripts/install-host.sh HOST [NIXOS-INSTALL-OPTION...]
# Runs nixos-install for HOST on a NixOS installer, as root, with the new disk
# mounted at /mnt. Run it from a copy of this repository, such as the one the
# install documents unpack in /mnt/etc/nixos. Once the repository has a secrets
# lock, the host's bundle must be in /mnt/var/lib/secrets-snapshot/inbox
# (scripts/deliver-secrets.sh --installer) and its SSH host key, which decrypts
# the secrets, in /mnt/etc/ssh.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh

if (($# == 0)) || [[ $1 == -* ]]; then
  echo "usage: $0 HOST [NIXOS-INSTALL-OPTION...]" >&2
  exit 2
fi
host=$1
shift
root=/mnt
if ! mountpoint -q "$root"; then
  echo "Mount the new root file system at $root first." >&2
  exit 1
fi

if [[ -e $SECRETS_LOCK ]]; then
  if [[ ! -s $root/etc/ssh/ssh_host_ed25519_key ]]; then
    echo "$root/etc/ssh/ssh_host_ed25519_key is missing. Without the key its bundle is encrypted to, $host boots without its secrets." >&2
    exit 1
  fi
  secrets_program . "$host"
  # The installer's own state; the installed host stages the bundle again.
  state=$(mktemp -d)
  trap 'chmod -R u+w -- "$state"; rm -rf -- "$state"' EXIT
  export SECRETS_SNAPSHOT_INBOX=$root/var/lib/secrets-snapshot/inbox
  mkdir -p "$SECRETS_SNAPSHOT_INBOX"
  rc=0
  secrets_input "$SECRETS_LOCK" "$host" "$state" || rc=$?
  if ((rc != 0)); then
    echo "Secrets snapshot: $(secrets_failure "$rc"). Nothing was installed." >&2
    exit "$rc"
  fi
fi
nixos-install --root "$root" --no-write-lock-file --flake ".#$host" "${SECRETS_INPUT[@]}" "$@"
