#!/bin/sh
# Opens the encrypted files of this recovery kit on any x86_64 Linux that has a shell. README.txt explains it.
# The secret key stays in memory, in a file of /dev/shm that loses its name at once and that only this script and the
# tools it starts hold open. It is never in an argument or an exported variable. The script does not start while this
# computer can swap memory to a disk, and it turns core dumps off.

# shellcheck disable=SC3045 # dash, bash and busybox have it.
ulimit -c 0
# A variable that the caller exported would stay exported when the key is put into it, and so would every new one after
# "set -a". Tracing would show the key.
set +axv
unset -v key line check row work name disks status failed untested foreign folder from_page command here
set -eu
umask 077
export LC_ALL=C

usage() {
  cat >&2 <<'EOF'
usage: sh restore.sh [--page] COMMAND
  check [KIT...]      open every file of this kit and show only names; the files of every other KIT must stay closed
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

failed_copy="RESULT: FAILED. Do not rely on this copy."

cleanup() {
  typing echo
  rm -rf -- "$work"
}

# zram keeps swapped memory in memory.
refuse_disk_swap() {
  disks=$(sed -e 1d -e '/^\/dev\/zram/d' -e 's/[[:space:]].*//' /proc/swaps) ||
    die "Cannot see whether this computer swaps memory to a disk. Use a Linux live system."
  [ -z "$disks" ] ||
    die "This computer can write the key from memory to a disk, through $disks. Turn that off, then try again:
  sudo swapoff -a"
}

# files.txt, the files and their checksums must name the same files, or a file that got lost would go unnoticed.
# The list goes to the file $2, for the caller to read.
inventory() {
  [ -s "$1/files.txt" ] && [ -f "$1/SHA256SUMS" ] && [ -d "$1/files" ] || return 1
  sort "$1/files.txt" >"$2"
  [ -z "$(uniq -d "$2")" ] || return 1
  [ -z "$(find "$1/files" ! -type d ! -type f)" ] || return 1
  (cd "$1/files" && find . -type f) | sed 's|^\./||' | sort | cmp -s - "$2" || return 1
  sed -n 's|^[0-9a-f]\{64\}  files/||p' "$1/SHA256SUMS" | sort | cmp -s - "$2" || return 1
  (cd "$1" && grep '  files/' SHA256SUMS | sha256sum -c >/dev/null 2>&1)
}

prepare() {
  refuse_disk_swap
  [ -f "$here/SHA256SUMS" ] || die "This kit is not complete: SHA256SUMS is missing. Use the other copy."
  (cd "$here" && sha256sum -c SHA256SUMS >/dev/null 2>&1) ||
    die "This kit is damaged: a file does not match SHA256SUMS. Use the other copy."
  work=$(mktemp -d)
  trap cleanup EXIT
  trap 'exit 130' HUP INT TERM
  inventory "$here" "$work/files.txt" ||
    die "FAILED      files.txt, the files and SHA256SUMS of this kit do not name the same files
$failed_copy"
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
      line=$(printf %s "$line" | tr -d ' \t-' | tr '[:lower:]' '[:upper:]')
      check=${line#"${line%????}"}
      line=${line%????}
      [ -z "$line" ] || [ "$check" != "$(row_check "$line")" ] || break
      echo "Row $row does not match its check number. Type it again." >&2
    done
    key=$key$line
  done
  typing echo
  printf '%s\n' "$key" >&3
  unset -v key line check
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

# Whether the kit itself says that its key is not in this file yet. The page has no such list.
expected_shut() {
  [ ! -f "$here/recipient.txt" ] || grep -qxF "  $1" "$here/NOT-READY.txt" 2>/dev/null
}

# 0 when the file opens, 128 when none of the keys that sops has is for it, anything else when it is damaged.
opening() {
  status=0
  with_key decrypt "$1" >/dev/null 2>&1 || status=$?
}

check() {
  failed=0 untested=0 foreign=0
  round_trip || die "FAILED      the key does not open a new test file"
  echo "opens       a new test file"
  while IFS= read -r name; do
    opening "$here/files/$name"
    if [ "$status" -eq 0 ]; then
      echo "opens       $name"
    elif [ "$status" -eq 128 ] && expected_shut "$name"; then
      echo "NOT YET     $name is not encrypted to this key"
      untested=$((untested + 1))
    else
      echo "FAILED      $name does not open"
      failed=$((failed + 1))
    fi
  done <"$work/files.txt"
  for folder in "$@"; do
    if ! inventory "$folder" "$work/foreign.txt"; then
      echo "FAILED      files.txt, the files and SHA256SUMS of $folder do not name the same files, so it proves nothing"
      failed=$((failed + 1))
      continue
    fi
    while IFS= read -r name; do
      foreign=$((foreign + 1))
      opening "$folder/files/$name"
      case $status in
        128) echo "stays shut  $folder $name" ;;
        0)
          echo "FAILED      $folder $name belongs to another domain, but this kit opens it"
          failed=$((failed + 1))
          ;;
        *)
          echo "FAILED      $folder $name belongs to another domain and is damaged, so it proves nothing"
          failed=$((failed + 1))
          ;;
      esac
    done <"$work/foreign.txt"
  done
  if [ "$failed" -gt 0 ]; then
    echo "$failed_copy"
    return 1
  elif [ "$untested" -gt 0 ]; then
    echo "RESULT: NOT READY. Files not encrypted to this key yet: $untested. The kit cannot open them."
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
  done <"$work/files.txt"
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
