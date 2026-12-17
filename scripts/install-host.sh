#!/usr/bin/env bash
# usage: scripts/install-host.sh HOST [--no-root-passwd] [--no-channel-copy] [--no-bootloader]
# Builds HOST's system on the new disk, checks which secrets it was built with
# and installs exactly that system with nixos-install. Run it on a NixOS
# installer, as root, with the new disk mounted at /mnt, from a copy of this
# repository, such as the one the install documents unpack in /mnt/etc/nixos.
# Once the repository has a secrets lock, the host's bundle must be in
# /mnt/var/lib/secrets-snapshot/inbox (scripts/deliver-secrets.sh --installer),
# and on the new disk the key that opens its files: the host's age identity
# /mnt/var/lib/sops-nix/key.txt, or its SSH host key in /mnt/etc/ssh.
#
# The options go to nixos-install. It takes no other one, since most would
# choose another system or another disk than the checked ones.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
# shellcheck source=/dev/null
. scripts/lib/deploy-target.sh

usage() {
  sed -n 's/^# usage: /usage: /p' "$0" >&2
  exit 2
}

(($#)) && [[ $1 != -* ]] || usage
host=$1
shift
for option in "$@"; do
  case $option in
    --no-root-passwd | --no-root-password | --no-channel-copy | --no-bootloader) ;;
    *) usage ;;
  esac
done
root=/mnt
if ! mountpoint -q "$root"; then
  echo "Mount the new root file system at $root first." >&2
  exit 1
fi

# On the new disk, because the installer's own file system is in memory.
work=$(mktemp -d -p "$root")
trap 'chmod -R u+w -- "$work"; rm -rf -- "$work"' EXIT
if [[ -e $SECRETS_LOCK ]]; then
  if [[ ! -s $root/var/lib/sops-nix/key.txt && ! -s $root/etc/ssh/ssh_host_ed25519_key ]]; then
    echo "$root has neither var/lib/sops-nix/key.txt nor etc/ssh/ssh_host_ed25519_key. Without the key its bundle is encrypted to, $host boots without its secrets." >&2
    exit 1
  fi
  secrets_program . "$host"
  export SECRETS_SNAPSHOT_INBOX=$root/var/lib/secrets-snapshot/inbox
  mkdir -p "$SECRETS_SNAPSHOT_INBOX" "$work/state"
  rc=0
  # The installed host stages the bundle again in its own state.
  secrets_input "$SECRETS_LOCK" "$host" "$work/state" || rc=$?
  if ((rc != 0)); then
    echo "Secrets snapshot: $(secrets_failure "$rc") (exit $rc). Nothing was installed." >&2
    exit "$rc"
  fi
fi

# As nixos-install builds a flake: in the store of the new disk, with the
# installer's own store as a cache.
system=$(TMPDIR=$work nix build --store "$root" --extra-substituters 'auto?trusted=1' \
  --no-link --print-out-paths --no-write-lock-file "${SECRETS_INPUT[@]}" \
  ".#nixosConfigurations.$host.config.system.build.toplevel")
# The links in the system name /nix/store, and the keys are those of the new
# disk, so only a process whose root is that disk can check them. Its /dev and
# /proc last as long as the check.
mkdir -p "$root/dev" "$root/proc"
# shellcheck disable=SC2016 # expanded inside
unshare --mount bash -euc 'for dir in dev proc; do mount --rbind "/$dir" "$1/$dir"; done; exec chroot "$@"' _ \
  "$root" "$system/sw/bin/bash" -c "PATH=$system/sw/bin
$(declare -f check_secrets_layout check_secrets_open)
check_secrets_layout \"\$@\" && check_secrets_open \"\$1\"" _ "$system" "$host" "$SECRETS_DIGEST"
nixos-install --root "$root" --system "$system" "$@"
