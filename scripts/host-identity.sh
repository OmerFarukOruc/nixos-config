#!/usr/bin/env bash
# usage: scripts/host-identity.sh [--expect ssh|both|identity] [DESTINATION]
# Prints the age recipient of a host's own identity (nixosModules/host-identity.nix)
# and, for each sops file of its running system, whether the SSH host key and that
# identity each open it alone. DESTINATION is an SSH destination whose account has
# sudo without a password, such as root@devbox; without one it checks this host.
#
# --expect fails unless every file opens with exactly the named keys. It prints
# file names and public keys only, never a value. It exits 1 when a check fails
# and 2 for a usage error.
set -euo pipefail

identity=/var/lib/sops-nix/key.txt
ssh_key=/etc/ssh/ssh_host_ed25519_key

fail() {
  echo "host-identity: $*" >&2
  exit 1
}

# tool COMMAND PACKAGE: its path, from nixpkgs when root's PATH lacks it.
tool() {
  local path
  command -v "$1" && return
  while IFS= read -r path; do
    [[ ! -x $path/bin/$1 ]] || {
      echo "$path/bin/$1"
      return
    }
  done < <(nix build --no-link --print-out-paths "nixpkgs#$2")
  fail "$1 is not available"
}

# opens KEY RECIPIENT FILE FORMAT SOURCE: prints yes or no. SOURCE is the one
# variable that gives sops a key, since sops tries every key it can find. A key
# that the file names and that does not open it, or the reverse, is a failure.
opens() {
  local key=$1 recipient=$2 file=$3 format=$4 source=$5 rc=0 named=no opened=no
  if [[ -n $recipient ]]; then
    if grep -qF -- "$recipient" "$file"; then named=yes; fi
    env -i HOME=/var/empty "$source" "$sops" decrypt --input-type "$format" --output-type "$format" "$file" \
      >/dev/null 2>"$work/err" || rc=$?
    # sops exits 128 when it gets no data key with the keys of SOURCE. That is
    # also its answer to a key it cannot read, so on_host first shows that the
    # key is readable and belongs to RECIPIENT. Only then does 128 mean that this
    # key does not open the file.
    case $rc in
      0) opened=yes ;;
      128) ;;
      *) fail "sops exits $rc on ${file##*/}: $(head -n 3 "$work/err")" ;;
    esac
    [[ $named == "$opened" ]] || fail "${file##*/} names the $key key: $named, but it opens the file: $opened"
  fi
  echo "$opened"
}

on_host() {
  local expect=$1 own='' ssh_recipient='' derived file format name by_ssh by_identity status=0
  local jq sops age_keygen ssh_to_age
  jq=$(tool jq jq)
  sops=$(tool sops sops)
  age_keygen=$(tool age-keygen age)
  ssh_to_age=$(tool ssh-to-age ssh-to-age)
  work=$(mktemp -d)
  trap 'rm -rf -- "$work"' EXIT

  if [[ -e $identity ]]; then
    [[ $(stat -c '%a %u' "$identity") == '600 0' ]] || fail "$identity is not readable by root alone"
    own=$("$age_keygen" -y "$identity") || fail "$identity holds no identity"
    [[ $own == age1pq1* && $own != *$'\n'* ]] || fail "$identity is not one post-quantum identity"
  fi
  ssh_recipient=$("$ssh_to_age" -i "$ssh_key.pub") || fail "cannot read $ssh_key.pub"
  derived=$("$ssh_to_age" -private-key -i "$ssh_key" 2>/dev/null | "$age_keygen" -y 2>/dev/null) ||
    fail "$ssh_key is missing or cannot be used, so nothing shows what it opens"
  [[ $derived == "$ssh_recipient" ]] || fail "$ssh_key and $ssh_key.pub are not one key pair"
  printf '%s\t%s\n' host "$(</proc/sys/kernel/hostname)" identity "${own:-none}" ssh "$ssh_recipient"

  local -a manifests
  mapfile -t manifests < <(grep -ho '/nix/store/[^ "]*-manifest[^ "/]*\.json' /run/current-system/activate | sort -u)
  ((${#manifests[@]})) || fail "the running system installs no secrets"
  printf 'reads with\t%s\n' \
    "$("$jq" -rs '[.[] | .ageKeyFile // empty, .ageSshKeyPaths[]] | unique | join(" ")' "${manifests[@]}")"
  "$jq" -rs '[.[].secrets[] | [.sopsFile, .format]] | unique[] | @tsv' "${manifests[@]}" >"$work/files"
  [[ -s $work/files ]] || fail "the running system names no sops file"
  while IFS=$'\t' read -r file format; do
    name=${file##*/}
    [[ ! $name =~ ^[0-9a-z]{32}-(.+)$ ]] || name=${BASH_REMATCH[1]}
    by_ssh=$(opens SSH "$ssh_recipient" "$file" "$format" "SOPS_AGE_KEY_CMD=$ssh_to_age -private-key -i $ssh_key")
    by_identity=$(opens identity "$own" "$file" "$format" "SOPS_AGE_KEY_FILE=$identity")
    printf 'file\t%s\tssh=%s\tidentity=%s\n' "$name" "$by_ssh" "$by_identity"
    case $expect:$by_ssh:$by_identity in
      any:* | ssh:yes:no | both:yes:yes | identity:no:yes) ;;
      *) status=1 ;;
    esac
  done <"$work/files"
  ((status == 0)) || fail "not every file opens with exactly: $expect"
}

if [[ ${1:-} == --on-host ]]; then
  # One compound command, so bash reads nothing after it when the script is on stdin.
  {
    on_host "$2" </dev/null
    exit
  }
fi

usage() {
  sed -n 's/^# usage: /usage: /p' "$0" >&2
  exit 2
}
expect=any
if [[ ${1:-} == --expect ]]; then
  [[ ${2:-} =~ ^(ssh|both|identity)$ ]] || usage
  expect=$2
  shift 2
fi
(($# <= 1)) && [[ ${1:-} != -* ]] || usage
script=$(readlink -e "$0")
if (($#)); then
  # shellcheck source=/dev/null
  . "${script%/*}/lib/ssh.sh"
  # shellcheck disable=SC2029 # expect is one of four fixed words
  ssh "${SSH_OPTS[@]}" "$1" "sudo -n bash -s -- --on-host $expect" <"$script"
else
  sudo -n bash "$script" --on-host "$expect"
fi
