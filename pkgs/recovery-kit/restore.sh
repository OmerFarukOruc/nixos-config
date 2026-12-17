#!/bin/sh
# Opens the encrypted files of this recovery kit on any x86_64 Linux that has a shell. README.txt explains it.
# The secret key stays in memory, in a file of /dev/shm that loses its name at once and that only this script and the
# tools it starts hold open. It is never in an argument, in an exported variable or on a disk.
set -eu
umask 077

usage() {
  cat >&2 <<'EOF'
usage: sh restore.sh [--page] COMMAND
  check [FOLDER...]   open every file of this kit and show only names; every file in FOLDER must stay closed
  all FOLDER          write every file, readable, into the new folder FOLDER
  sops ARGUMENT...    run this kit's sops with the key of this kit
--page takes the key you type from the printed page in place of identity.age and its passphrase.
check exits 0 when everything is proven, 1 when something failed and 3 when something is not tested yet.
EOF
  exit 2
}

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

row_check() {
  printf %s "$1" | sha256sum | tr -dc 0-9 | cut -c1-4
}

# age hides what is typed only after it has shown its prompt, so what is typed ahead would stay on the screen.
typing() {
  stty "$1" 2>/dev/null </dev/tty || :
}

cleanup() {
  typing echo
  rm -rf -- "$work"
}

prepare() {
  [ -f "$here/SHA256SUMS" ] || die "This kit is not complete: SHA256SUMS is missing. Use the other copy."
  (cd "$here" && sha256sum -c SHA256SUMS >/dev/null 2>&1) ||
    die "This kit is damaged: a file does not match SHA256SUMS. Use the other copy."
  work=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 130' HUP INT TERM
  # A stick can be mounted without the right to run programs.
  cp "$here/tools/age" "$here/tools/age-keygen" "$here/tools/sops" "$work/"
  chmod 700 "$work/age" "$work/age-keygen" "$work/sops"
  # sops also tries every other key it can find, so it must find none.
  for name in $(env | sed -n -e 's/^\(SOPS_[A-Z0-9_]*\)=.*/\1/p' -e 's/^\(AGE_[A-Z0-9_]*\)=.*/\1/p'); do
    unset "$name"
  done
  export HOME="$work" XDG_CONFIG_HOME="$work"
  [ "$(stat -f -c %T /dev/shm)" = tmpfs ] || die "/dev/shm is not in memory here. Use a Linux live system."
  # sops reads its key once for each recipient of a file, so a pipe would be empty at the second.
  name=$(mktemp /dev/shm/key.XXXXXX)
  exec 3<>"$name"
  rm -f -- "$name"
}

type_key() {
  key=AGE-SECRET-KEY-PQ-1
  typing -echo
  echo "Type each row of the key and then its check number. Nothing shows while you type." >&2
  for row in 1 2 3 4; do
    while :; do
      printf 'Row %s: ' "$row" >&2
      IFS= read -r line || die "The key is not complete."
      echo >&2
      line=$(printf %s "$line" | tr -d ' \t' | tr '[:lower:]' '[:upper:]')
      check=${line#"${line%????}"}
      line=${line%????}
      [ -z "$line" ] || [ "$check" != "$(row_check "$line")" ] || break
      echo "Row $row does not match its check number. Type it again." >&2
    done
    key=$key$line
  done
  typing echo
  printf '%s\n' "$key" >&3
}

open_key() {
  if [ -n "$from_page" ]; then
    type_key
  else
    typing -echo
    "$work/age" -d "$here/identity.age" >&3 || die "The passphrase did not open this kit."
    typing echo
  fi
  "$work/age-keygen" -y /proc/self/fd/3 >"$work/recipient" 2>/dev/null || die "That is not a valid key."
  if [ -f "$here/recipient.txt" ]; then
    cmp -s "$here/recipient.txt" "$work/recipient" || die "This key belongs to another kit."
  fi
  echo "The key is right. Its fingerprint is $(sha256sum <"$work/recipient" | cut -c1-16)." >&2
}

with_key() {
  SOPS_AGE_KEY_FILE=/proc/self/fd/3 "$work/sops" "$@"
}

round_trip() {
  echo 'test: ok' >"$work/plain.yaml"
  "$work/sops" encrypt --age "$(cat "$work/recipient")" "$work/plain.yaml" >"$work/test.yaml" 2>/dev/null &&
    with_key decrypt "$work/test.yaml" 2>/dev/null | cmp -s - "$work/plain.yaml"
}

check() {
  failed=0 untested=0
  round_trip || die "FAILED      the key does not open a new test file"
  echo "opens       a new test file"
  while IFS= read -r name; do
    if ! grep -qF -f "$work/recipient" "$here/files/$name"; then
      echo "NOT YET     $name is not encrypted to this kit's key"
      untested=$((untested + 1))
    elif with_key decrypt "$here/files/$name" >/dev/null 2>&1; then
      echo "opens       $name"
    else
      echo "FAILED      $name does not open"
      failed=$((failed + 1))
    fi
  done <"$here/files.txt"
  foreign=0
  for folder in "$@"; do
    find "$folder" -type f >"$work/foreign"
    while IFS= read -r name; do
      foreign=$((foreign + 1))
      status=0
      with_key decrypt "$name" >/dev/null 2>&1 || status=$?
      # 128 is sops's status for a file that none of its keys opens.
      case $status in
        128) echo "stays shut  $name" ;;
        0)
          echo "FAILED      $name belongs to another domain, but this kit opens it"
          failed=$((failed + 1))
          ;;
        *)
          echo "FAILED      $name belongs to another domain and is damaged, so it proves nothing"
          failed=$((failed + 1))
          ;;
      esac
    done <"$work/foreign"
  done
  if [ "$failed" -gt 0 ]; then
    echo "RESULT: FAILED. Do not rely on this copy."
    return 1
  elif [ "$untested" -gt 0 ]; then
    echo "RESULT: NOT READY. Files not encrypted to this kit's key yet: $untested. The kit cannot open them."
    return 3
  elif [ "$foreign" -eq 0 ]; then
    echo "RESULT: every file of this domain opens. NOT TESTED: that the files of another domain stay shut."
    return 3
  fi
  echo "RESULT: GOOD. This copy opens every file of its own domain and no file of the other."
}

all() {
  [ ! -e "$1" ] || die "$1 exists already. Name a new folder."
  failed=0
  while IFS= read -r name; do
    mkdir -p "$(dirname "$1/$name")"
    if with_key decrypt "$here/files/$name" >"$1/$name" 2>/dev/null; then
      echo "opened      $1/$name"
    else
      rm -f -- "$1/$name"
      echo "FAILED      $name does not open"
      failed=1
    fi
  done <"$here/files.txt"
  return "$failed"
}

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
from_page=
if [ "${1-}" = --page ]; then
  from_page=1
  shift
fi
[ $# -gt 0 ] || usage
command=$1
shift
case $command in
  check) ;;
  all) [ $# -eq 1 ] || usage ;;
  sops) [ $# -gt 0 ] || usage ;;
  *) usage ;;
esac
prepare
open_key
case $command in
  sops) with_key "$@" ;;
  *) "$command" "$@" ;;
esac
