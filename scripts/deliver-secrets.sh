#!/usr/bin/env bash
# usage: scripts/deliver-secrets.sh [--offline-ok HOST]... [--installer HOST=LOGIN@ADDRESS]... FOLDER
# Gives each host the encrypted secrets that the next secrets lock names for it,
# and writes that lock (secrets-snapshot/README.md, Delivery). Run it from a PC
# that deploys, on a checkout of the main you will commit the lock to.
#
# FOLDER holds policy.json and the sops files in secrets/. It is committed in a
# private Git repository, and the script reads the commit, so it refuses a
# FOLDER with uncommitted changes. It builds one bundle per host in a private
# temporary folder and sends each host only its own one, over the connection
# deploy.sh uses, into /var/lib/secrets-snapshot/inbox. No host reaches the
# private repository, and this checkout gets only the lock, which holds host
# names and digests.
#
# It prints one line per host: HOST<TAB>STATUS, where STATUS is delivered,
# already there, unreachable or failed. It writes secrets-snapshot/lock.json
# only after every host has its bundle, so a lock that can be committed names
# delivered bundles. --offline-ok HOST writes it although HOST lacks its
# bundle: HOST then keeps its system until a later run of the same command
# delivers it. A run with the same FOLDER commit builds the same bundles.
#
# --installer HOST=LOGIN@ADDRESS sends the bundle of HOST to a NixOS installer
# with the new disk mounted at /mnt instead (docs/install-nixos-desktop.md).
#
# Exits 0 when the lock is written or unchanged, 1 when FOLDER or the bundles
# are refused, 2 for a usage error and 3 when a host lacks its bundle, which
# leaves the lock as it was.
set -euo pipefail
# With CDPATH set, cd can print the folder it picks.
unset CDPATH

usage() {
  sed -n 's/^# usage: /usage: /p' "$0" >&2
  exit 2
}

declare -A offline_ok=() installer=()
while [[ ${1:-} == --* ]]; do
  (($# >= 2)) || usage
  case $1 in
    --offline-ok) offline_ok[$2]=1 ;;
    --installer)
      [[ $2 == ?*=?* ]] || usage
      installer[${2%%=*}]=${2#*=}
      ;;
    *) usage ;;
  esac
  shift 2
done
(($# == 1)) && [[ -d $1 ]] || usage
folder=$(cd "$1" && pwd -P)

cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
# shellcheck source=/dev/null
. scripts/lib/ssh.sh
this_host=$(</proc/sys/kernel/hostname)

refuse() {
  printf '%s\n' "$@" >&2
  exit 1
}

common_dir() {
  local dir
  dir=$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && readlink -e "$dir"
}
private_git=$(common_dir "$folder") || refuse "$folder is not in a Git repository."
[[ $private_git != "$(common_dir .)" ]] || refuse "$folder is in this public repository."
changes=$(git -C "$folder" status --porcelain --untracked-files=all -- .) || exit 1
[[ -z $changes ]] ||
  refuse "$folder has uncommitted changes. Commit them first, so the bundles come from a commit."

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/private"
git -C "$folder" archive --format=tar HEAD -- policy.json secrets | tar -x -C "$work/private" ||
  refuse "$folder must hold policy.json and the sops files in secrets/."

nix=(nix)
if command -v heavy >/dev/null; then nix=(heavy nix); fi
# The deploy login of each host that takes secrets. Only a NixOS system whose
# options have neither oruc.secretFiles nor sops is left out; the hosts of a
# test flake carry no options and stay in.
secret_hosts='c: builtins.mapAttrs (_: h: h.config.oruc.machine.deployLogin) (builtins.removeAttrs c (builtins.filter
  (n: let h = builtins.getAttr n c; in h ? options && !((h.options.oruc or { }) ? secretFiles || h.options ? sops))
  (builtins.attrNames c)))'
logins=$("${nix[@]}" eval --json --no-write-lock-file .#nixosConfigurations --apply "$secret_hosts")
mapfile -t hosts < <(jq -r 'keys[]' <<<"$logins")
for host in "${!offline_ok[@]}" "${!installer[@]}"; do
  jq -e --arg h "$host" 'has($h)' <<<"$logins" >/dev/null || refuse "$host is no host of this flake."
done

secrets_program . "${hosts[0]}"
secrets_snapshot bundle "$work/private/policy.json" "$work/private/secrets" "$work/bundles" || exit 1
lock=$work/bundles/lock.json
[[ $(jq -c '.hosts | keys' "$lock") == "$(jq -c keys <<<"$logins")" ]] ||
  refuse "policy.json must name exactly the hosts of this flake that import the secrets module: ${hosts[*]}"

# on_host HOST: runs the script on stdin with bash on HOST, as deploy.sh does.
on_host() {
  local login
  if [[ -n ${installer[$1]:-} ]]; then
    # An installer has no key of ours, so ssh may ask for its password.
    ssh -o ConnectTimeout=15 "${installer[$1]}" bash -s
  elif [[ $1 == "$this_host" ]]; then
    (cd && bash -s)
  else
    login=$(jq -r --arg h "$1" '.[$h] // empty' <<<"$logins")
    ssh "${SSH_OPTS[@]}" "${login:+$login@}$1" bash -s
  fi
}

# deliver HOST: prints its status. The rename makes the bundle appear whole, and
# a bundle that is there with other bytes is replaced.
deliver() {
  local host=$1 bundle root='' rc=0 out
  bundle=$work/bundles/$host-$(jq -r --arg h "$host" '.hosts[$h]' "$lock").tar
  [[ -z ${installer[$host]:-} ]] || root=/mnt
  # From a file: the script can end before it reads the bundle, which would
  # break a pipe.
  {
    printf 'root=%q name=%q sum=%q\n' "$root" "${bundle##*/}" "$(sha256sum <"$bundle")"
    cat <<'REMOTE'
set -euo pipefail
if [[ -n $root ]] && ! mountpoint -q "$root"; then
  echo "$root is not mounted, so the bundle would not reach the new disk." >&2
  exit 1
fi
inbox=$root/var/lib/secrets-snapshot/inbox
if [[ -f $inbox/$name && $(sha256sum <"$inbox/$name") == "$sum" ]]; then
  echo present
  exit 0
fi
sudo install -d -m 0755 "$root/var/lib/secrets-snapshot" "$inbox"
part=$(sudo mktemp "$inbox/.part.XXXXXX")
trap 'sudo rm -f -- "$part"' EXIT
base64 -d <<'BUNDLE' | sudo tee "$part" >/dev/null
REMOTE
    base64 "$bundle"
    cat <<'REMOTE'
BUNDLE
if [[ $(sudo sha256sum "$part") != "${sum%% *} "* ]]; then
  echo "The bundle arrived damaged." >&2
  exit 1
fi
sudo chmod 0644 "$part"
sudo sync "$part"
sudo mv -T -- "$part" "$inbox/$name"
sudo sync "$inbox"
echo delivered
REMOTE
  } >"$work/script"
  out=$(on_host "$host" <"$work/script") || rc=$?
  case $rc:$out in
    0:delivered) echo delivered ;;
    0:present) echo 'already there' ;;
    255:*) echo unreachable ;;
    *) echo failed ;;
  esac
}

missing=() blocking=()
for host in "${hosts[@]}"; do
  status=$(deliver "$host")
  printf '%s\t%s\n' "$host" "$status"
  [[ $status == delivered || $status == 'already there' ]] && continue
  missing+=("$host")
  [[ -n ${offline_ok[$host]:-} ]] || blocking+=("$host")
done

if ((${#blocking[@]})); then
  echo "The lock is not written, because these hosts lack their bundle: ${blocking[*]}. Run the same command again when they answer, or name each with --offline-ok." >&2
  exit 3
fi
jq -S . "$lock" >"$work/lock.json"
if cmp -s "$work/lock.json" "$SECRETS_LOCK"; then
  echo "$SECRETS_LOCK already names these bundles."
else
  cp -- "$work/lock.json" "$SECRETS_LOCK.new"
  mv -T -- "$SECRETS_LOCK.new" "$SECRETS_LOCK"
  echo "Wrote $SECRETS_LOCK. Commit it and push it to main."
fi
if ((${#missing[@]})); then
  echo "These hosts keep their system until this command delivers their bundle: ${missing[*]}."
fi
