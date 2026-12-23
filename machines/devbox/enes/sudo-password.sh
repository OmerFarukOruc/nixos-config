#!/usr/bin/env bash
# usage: sudo-password ACCOUNT HASH_FILE
# Asks for ACCOUNT's new sudo password twice and stores only its hash, which
# every activation sets again from HASH_FILE.
account=${1:?usage: sudo-password ACCOUNT HASH_FILE}
file=${2:?usage: sudo-password ACCOUNT HASH_FILE}
if ((EUID != 0)); then
  echo "Run this as root." >&2
  exit 1
fi

IFS= read -rsp "New sudo password for $account: " password
echo
IFS= read -rsp "The same password again: " again
echo
if [[ -z $password || $password != "$again" ]]; then
  echo "The two entries differ or are empty; nothing changed." >&2
  exit 1
fi

umask 077
mkdir -p "${file%/*}"
mkpasswd --method=yescrypt --stdin <<<"$password" >"$file.new"
mv "$file.new" "$file"
printf '%s:%s\n' "$account" "$(<"$file")" | chpasswd --encrypted
echo "The sudo password of $account is set."
