#!/usr/bin/env bash
# usage: secrets-readable [--generates-key] [MANIFEST...]
# Whether the keys this host has now open every sops file that a system installs.
# nixosModules/secrets-readable.nix builds it into each system with the manifests
# that sops-nix made for that system, so it also checks the files of a revision
# without a secrets lock. check_secrets_open in scripts/lib/deploy-target.sh runs
# it as root before an installer activates the system.
#
# It takes the keys from where sops-nix takes them: sops.age.sshKeyPaths, where
# sops-nix passes over a key it cannot use, and sops.age.keyFile. When that file
# exists, it must be a regular file of root that only root can read, with exactly
# one post-quantum key, as scripts/host-identity.sh asks too. When it does not
# exist, --generates-key says that the activation makes one; a new key opens
# nothing yet, so the other keys must open the files.
#
# It changes nothing and prints file names and fixed reasons only. Exits 1 when a
# file does not open or the key file cannot be used.
set -euo pipefail

# sops runs this to get the age keys of the SSH keys.
if [[ ${1:-} == --ssh-identities ]]; then
  shift
  for key; do
    [[ ! -f $key ]] || ssh-to-age -private-key -i "$key" 2>/dev/null || true
  done
  exit
fi

generates_key=false
if [[ ${1:-} == --generates-key ]]; then
  generates_key=true
  shift
fi
(($#)) || exit 0
refused=false
refuse() {
  echo "$*" >&2
  refused=true
}

keys=$(jq -rs '[.[].ageKeyFile // empty] | unique[]' "$@")
ssh_keys=$(jq -rs '[.[].ageSshKeyPaths[]?] | unique[]' "$@")
files=$(jq -rs '[.[].secrets[] | [.sopsFile, .format]] | unique[] | @tsv' "$@")

sources=()
while IFS= read -r key; do
  if [[ -z $key ]]; then
    continue
  elif [[ ! -e $key && ! -L $key ]]; then
    $generates_key || refuse "The age key file $key is missing, and without it sops-nix installs no secret."
  elif [[ -L $key || ! -f $key ]]; then
    refuse "The age key file $key is not a regular file."
  elif [[ $(stat -c %u -- "$key") != 0 ]] || ((8#$(stat -c %a -- "$key") & 8#077)); then
    refuse "The age key file $key is open to other users than root."
  elif ! recipients=$(age-keygen -y "$key" 2>/dev/null); then
    refuse "The age key file $key holds no key that age can read."
  elif [[ $recipients != age1pq1* || $recipients == *$'\n'* ]]; then
    refuse "The age key file $key does not hold exactly one post-quantum key."
  else
    sources+=("SOPS_AGE_KEY_FILE=$key")
  fi
done <<<"$keys"
! $refused || exit 1

if [[ -n $ssh_keys ]]; then
  printf -v command '%q ' "$(readlink -e -- "$0")" --ssh-identities
  while IFS= read -r key; do printf -v command '%s%q ' "$command" "$key"; done <<<"$ssh_keys"
  sources+=("SOPS_AGE_KEY_CMD=$command")
fi
sops=$(type -P sops)
while IFS=$'\t' read -r file format; do
  [[ -n $file ]] || continue
  name=${file##*/}
  [[ ! $name =~ ^[0-9a-z]{32}-(.+)$ ]] || name=${BASH_REMATCH[1]}
  status=0
  env -i PATH="$PATH" HOME=/var/empty "${sources[@]}" "$sops" decrypt --input-type "$format" --output-type "$format" "$file" \
    &>/dev/null || status=$?
  case $status in
    0) ;;
    128) refuse "No key of this host opens the secret file $name." ;;
    *) refuse "The secret file $name cannot be decrypted (sops exits $status)." ;;
  esac
done <<<"$files"
! $refused
