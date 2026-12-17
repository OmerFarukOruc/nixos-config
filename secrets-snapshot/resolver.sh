#!/usr/bin/env bash
# secrets-snapshot: per-host bundles of private ciphertext, and their staging on
# a host. A staged snapshot gets its final name only by a rename after it was
# verified; the step that makes it read-only and durable follows the rename and
# is repeated by every later run that uses it. See README.md for the contract
# and exit codes.
#
#   secrets-snapshot bundle [--kind live|fixture] POLICY STORE OUT
#   secrets-snapshot stage LOCK HOST INBOX STATE
#   secrets-snapshot verify DIR HOST DIGEST KIND
#
# SECRETS_SNAPSHOT_SCHEMA is the one schema this program reads and writes. The
# wrapper that default.nix builds sets it from schema.nix whatever the caller's
# environment says; this file run on its own takes it from the environment.
export LC_ALL=C
umask 022

schema=${SECRETS_SNAPSHOT_SCHEMA:?SECRETS_SNAPSHOT_SCHEMA is unset}
name_re='^[A-Za-z0-9][A-Za-z0-9._-]*$'
host_re='^[a-z0-9][a-z0-9-]*$'
digest_re='^[0-9a-f]{64}$'

fail() {
  local code=$1
  shift
  printf 'secrets-snapshot: %s\n' "$*" >&2
  exit "$code"
}

usage() {
  fail 2 "usage: secrets-snapshot bundle [--kind live|fixture] POLICY STORE OUT | stage LOCK HOST INBOX STATE | verify DIR HOST DIGEST KIND"
}

# Test hooks. crash_point kills this process with SIGKILL at a named point, the
# way an interrupted run stops; the page cache survives, so it is not a power
# cut. pause_point waits at a named point until the test lets it go.
crash_point() {
  if [[ ${SECRETS_SNAPSHOT_CRASH_AT:-} == "$1" ]]; then kill -9 $$; fi
}
pause_point() {
  [[ ${SECRETS_SNAPSHOT_PAUSE_AT:-} == "$1" ]] || return 0
  local dir=${SECRETS_SNAPSHOT_PAUSE_DIR:?} _
  touch "$dir/reached"
  for _ in $(seq 600); do
    [[ -e $dir/go ]] && return 0
    sleep 0.1
  done
  fail 2 "the test did not release the pause at $1"
}

sha256() {
  local sum
  sum=$(sha256sum -- "$1") || return 1
  printf '%s\n' "${sum%% *}"
}

# The syntax of a sops ENC token of the given types: canonical base64 data, a
# 32-byte IV and a 16-byte tag. Canonical means whole groups of four, and the
# character before = or == leaves its unused bits zero.
enc_token() {
  local c='[A-Za-z0-9+/]' c2='[AEIMQUYcgkosw048]' c4='[AQgw]'
  printf 'ENC\\[AES256_GCM,data:(%s{4})*(%s%s==|%s{2}%s=)?,iv:%s{42}%s=,tag:%s{21}%s==,type:(%s)\\]' \
    "$c" "$c" "$c4" "$c" "$c2" "$c" "$c2" "$c" "$c4" "$1"
}
# For jq: \A and \z anchor the whole string, where $ would also match before a
# final newline.
value_re="\\A$(enc_token 'str|int|float|bool|bytes')\\z"
comment_re="\\A$(enc_token comment)\\z"
# sops leaves a bare # as it is, since it holds no text.
comment_line_re="^[[:space:]]*#($(enc_token comment))?[[:space:]]*\$"

# ciphertext_recipients FILE: prints the age recipients of a sops YAML or JSON
# file, one per line, sorted. Fails unless the file is one document, every
# value outside the sops metadata, false and null included, and the mac field
# each have exactly the ENC token syntax, every YAML comment is exactly a
# comment token or a bare #, and the metadata names age recipients and no other
# kind of key. Keys stay readable, as in every sops file. The checks are syntax
# only: without a key nothing here verifies the MAC or decrypts a token.
ciphertext_recipients() {
  local file=$1 format json
  case $file in
    *.yaml | *.yml) format=yaml ;;
    *.json) format=json ;;
    *) return 1 ;;
  esac
  json=$(yq -p "$format" -o json '.' "$file" 2>/dev/null) || return 1
  # Slurped, so a second document cannot hide behind the result of the first.
  jq -se --arg value "$value_re" 'length == 1 and (.[0] |
    (.sops | type == "object")
    and (.sops.mac | type == "string" and test($value))
    and ([.sops.pgp, .sops.kms, .sops.gcp_kms, .sops.azure_kv, .sops.hc_vault, .sops.key_groups]
      | all(. == null or . == []))
    and (.sops.age | type == "array" and length > 0 and all(.recipient | type == "string"))
    and (del(.sops) | [.. | select(type != "object" and type != "array")]
      | all(type == "string" and test($value))))
  ' <<<"$json" >/dev/null || return 1
  if [[ $format == yaml ]]; then
    # Comment lines by text, since yq does not reach a comment at the end of
    # the document, and comments after a value through yq. Plain bash, so a
    # missing tool cannot make the check pass.
    local line
    while IFS= read -r line || [[ -n $line ]]; do
      [[ $line =~ ^[[:space:]]*# ]] || continue
      [[ $line =~ $comment_line_re ]] || return 1
    done <"$file"
    local comments
    comments=$(yq -p yaml -o json '[.. | (head_comment, line_comment, foot_comment) | select(. != "")]' "$file" 2>/dev/null) ||
      return 1
    jq -e --arg comment "$comment_re" \
      '[.[] | split("\n")[] | sub("^\\s*#?\\s*"; "") | sub("\\s*$"; "") | select(. != "")] | all(test($comment))' \
      <<<"$comments" >/dev/null || return 1
  fi
  jq -sr '.[0].sops.age[].recipient' <<<"$json" | sort -u
}

cmd_bundle() {
  local kind=live
  if [[ ${1:-} == --kind ]]; then
    (($# >= 2)) || usage
    kind=$2
    shift 2
  fi
  (($# == 3)) || usage
  local source_policy=$1 store=$2 out=$3 policy file host want have digest tmp
  [[ $kind == live || $kind == fixture ]] || fail 2 "--kind is live or fixture"
  [[ ! -e $out && ! -L $out ]] || fail 40 "$out exists; bundle writes a new directory"
  [[ -d $store ]] || fail 40 "the store $store is not a directory"

  tmp=$(mktemp -d "$(dirname -- "$out")/.bundle.XXXXXX") || fail 40 "cannot create a directory beside $out"
  # The trap runs after this function's locals are gone, so it holds the path itself.
  # shellcheck disable=SC2064
  trap "rm -rf -- $(printf %q "$tmp")" EXIT

  # tmp/work holds the copies and each host's files while its bundle is built;
  # tmp/out becomes OUT, so no host name can collide with either one's entries.
  # The policy and every file are read once, into tmp/work, and checked there;
  # every later step reads only those copies, so a change to the originals
  # during the run cannot reach one bundle and miss another.
  local work=$tmp/work build=$tmp/work/hosts
  mkdir "$work" "$build" "$tmp/out"
  policy=$work/policy.json
  cp -- "$source_policy" "$policy" 2>/dev/null || fail 40 "cannot read $source_policy"
  jq -e --argjson s "$schema" '
    .schema == $s
    and (.admins | type == "array" and length > 0 and all(type == "string"))
    and (.hosts | type == "object" and length > 0
      and all(.[]; ([.] | flatten(1) | all(type == "string" and . != ""))
        and (type == "string" or (length == 2 and .[0] != .[1]))))
    and (.files | type == "object" and all(.[]; type == "array" and all(type == "string")))
  ' "$policy" >/dev/null 2>&1 || fail 40 "$source_policy is not a policy of schema $schema"

  local -a hosts files
  mapfile -t hosts < <(jq -r '.hosts | keys[]' "$policy")
  mapfile -t files < <(jq -r '.files | keys[]' "$policy")
  for host in "${hosts[@]}"; do
    [[ $host =~ $host_re ]] || fail 40 "the host name $host is not allowed"
  done
  if [[ -n $(jq -r '[.admins[], .hosts[]] | flatten | group_by(.) | map(select(length > 1)) | .[][0]' "$policy") ]]; then
    fail 40 "two hosts or an administrator share a recipient; every reader needs its own identity"
  fi
  while IFS= read -r -d '' file; do
    jq -e --arg f "${file##*/}" '.files | has($f)' "$policy" >/dev/null ||
      fail 40 "${file##*/} is in the store but not in the policy"
  done < <(find "$store" -mindepth 1 -maxdepth 1 -print0)
  mkdir "$work/capture"
  for file in "${files[@]}"; do
    [[ $file =~ $name_re ]] || fail 40 "the file name $file is not allowed"
    [[ -f $store/$file && ! -L $store/$file ]] || fail 40 "$file is in the policy but not a regular file in the store"
    cp -- "$store/$file" "$work/capture/$file" || fail 40 "cannot read $file"
    while IFS= read -r host; do
      jq -e --arg h "$host" '.hosts | has($h)' "$policy" >/dev/null || fail 40 "$file names $host, which the policy does not list"
    done < <(jq -r --arg f "$file" '.files[$f][]' "$policy")
    want=$(jq -r --arg f "$file" '[.admins[], (.files[$f][] as $h | .hosts[$h])] | flatten | unique[]' "$policy")
    have=$(ciphertext_recipients "$work/capture/$file") ||
      fail 40 "$file is not sops ciphertext with every value encrypted for age recipients alone"
    [[ $have == "$want" ]] || fail 40 "$file has recipients other than the administrators and its readers"
  done

  printf '{}' >"$work/hosts.json"
  for host in "${hosts[@]}"; do
    mkdir -p "$build/$host/files"
    chmod 755 "$build/$host" "$build/$host/files"
    printf '{}' >"$build/$host/hashes.json"
    while IFS= read -r file; do
      [[ -n $file ]] || continue
      cp -- "$work/capture/$file" "$build/$host/files/$file"
      chmod 644 "$build/$host/files/$file"
      digest=$(sha256 "$build/$host/files/$file")
      jq -c --arg f "$file" --arg d "$digest" '.[$f] = $d' "$build/$host/hashes.json" >"$build/$host/hashes.new"
      mv -- "$build/$host/hashes.new" "$build/$host/hashes.json"
    done < <(jq -r --arg h "$host" '.files | to_entries[] | select(.value | index($h)) | .key' "$policy")
    jq -cjS --argjson s "$schema" --arg k "$kind" --arg h "$host" \
      '{schema: $s, kind: $k, host: $h, files: .}' "$build/$host/hashes.json" >"$build/$host/manifest.json"
    chmod 644 "$build/$host/manifest.json"
    rm -- "$build/$host/hashes.json"
    digest=$(sha256 "$build/$host/manifest.json")
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu \
      -C "$build/$host" -cf "$tmp/out/$host-$digest.tar" manifest.json files
    rm -rf -- "${build:?}/$host"
    jq -c --arg h "$host" --arg d "$digest" '.[$h] = $d' "$work/hosts.json" >"$work/hosts.new"
    mv -- "$work/hosts.new" "$work/hosts.json"
    pause_point after-first-host
    SECRETS_SNAPSHOT_PAUSE_AT=
  done
  jq -S --argjson s "$schema" --arg k "$kind" '{schema: $s, kind: $k, hosts: .}' "$work/hosts.json" >"$tmp/out/lock.json"
  chmod 755 "$tmp/out"
  mv -T -- "$tmp/out" "$out"
}

# verify_integrity DIR DIGEST: DIR holds exactly manifest.json, whose sha256 is
# DIGEST, and files/ with exactly the regular files it lists, at its hashes.
verify_integrity() {
  local dir=$1 digest=$2 name hash sum present listed
  [[ -d $dir && ! -L $dir && -f $dir/manifest.json && ! -L $dir/manifest.json && -d $dir/files && ! -L $dir/files ]] || return 1
  present=$(find "$dir" -mindepth 1 -maxdepth 1 -printf '%P\n' | sort) || return 1
  [[ $present == $'files\nmanifest.json' ]] || return 1
  sum=$(sha256 "$dir/manifest.json") || return 1
  [[ $sum == "$digest" ]] || return 1
  present=$(find "$dir/files" -mindepth 1 -printf '%P\n' | sort) || return 1
  listed=$(jq -r '.files | keys[]' "$dir/manifest.json") || return 1
  [[ $present == "$listed" ]] || return 1
  while IFS=' ' read -r name hash; do
    [[ -n $name ]] || continue
    [[ $name =~ $name_re && -f $dir/files/$name && ! -L $dir/files/$name ]] || return 1
    sum=$(sha256 "$dir/files/$name") || return 1
    [[ $sum == "$hash" ]] || return 1
  done < <(jq -r '.files | to_entries[] | "\(.key) \(.value)"' "$dir/manifest.json")
}

# compatible DIR HOST SCHEMA KIND: the manifest was made for this host, schema
# and kind.
compatible() {
  jq -e --arg h "$2" --argjson s "$3" --arg k "$4" '.host == $h and .schema == $s and .kind == $k' "$1/manifest.json" >/dev/null 2>&1
}

# finalize DIR: makes a verified snapshot read-only, syncs it and the directory
# that names it, and checks that nothing in it is writable. Every path that
# prints a snapshot runs it, a reuse included, so a run stopped after the
# rename is completed by the next one, online or offline.
finalize() {
  local dir=$1
  find "$dir/files" -mindepth 1 -exec chmod 444 -- {} + || return 1
  chmod 444 "$dir/manifest.json" || return 1
  chmod 555 "$dir/files" "$dir" || return 1
  find "$dir" -type f -exec sync -- {} + || return 1
  sync -- "$dir/files" "$dir" "$(dirname -- "$dir")" || return 1
  [[ -z $(find "$dir" -perm /222 -print -quit) ]] || return 1
}

cmd_verify() {
  (($# == 4)) || usage
  verify_integrity "$1" "$3" || fail 44 "$1 does not match the digest $3"
  compatible "$1" "$2" "$schema" "$4" || fail 41 "$1 was not made for host $2, schema $schema and kind $4"
}

# A bundle holds manifest.json, the directory files/ and regular files directly
# in it, nothing else.
safe_listing() {
  local type rest name listing
  listing=$(tar -tvf "$1" 2>/dev/null) || return 1
  while read -r type rest; do
    name=${rest##* }
    case $type in
      -*) [[ $name == manifest.json || ($name == files/* && ${name#files/} =~ $name_re) ]] || return 1 ;;
      d*) [[ $name == files/ ]] || return 1 ;;
      *) return 1 ;;
    esac
  done <<<"$listing"
}

cmd_stage() {
  (($# == 4)) || usage
  local lock=$1 host=$2 inbox=$3 state=$4 kind digest final bundle lockfd bundlefd tmp
  # -ef compares device and inode, so // and /. count as / too.
  [[ $state == /* && -d $state && ! -L $state && ! $state -ef / ]] ||
    fail 46 "STATE must be an existing directory given by an absolute path other than /"
  [[ $host =~ $host_re ]] || fail 2 "the host name $host is not allowed"
  mkdir -p "$state/snapshots" "$state/quarantine" || fail 46 "cannot create the directories in $state"

  exec {lockfd}>>"$state/lock" || fail 46 "cannot open $state/lock"
  flock -w "${SECRETS_SNAPSHOT_LOCK_SECONDS:-300}" "$lockfd" || fail 45 "another run holds $state/lock"

  jq -e --argjson s "$schema" '.schema == $s' "$lock" >/dev/null 2>&1 ||
    fail 41 "$lock is unreadable or has a schema other than $schema, the one this resolver reads"
  kind=$(jq -er '.kind | select(. == "live" or . == "fixture")' "$lock") || fail 41 "$lock names no kind"
  digest=$(jq -er --arg h "$host" '.hosts[$h] | strings' "$lock") || fail 41 "$lock names no snapshot for $host"
  [[ $digest =~ $digest_re ]] || fail 41 "$lock names a malformed digest for $host"

  # A .partial-* directory is what a stopped run left. Stopped before its
  # rename, it may hold part or all of the copied bundle and a verified copy;
  # stopped after it, only the copied bundle, since the snapshot already has
  # its final name. Nothing in it ever had a final name, so no run printed it.
  for tmp in "$state/snapshots"/.partial-*; do
    [[ -e $tmp ]] || continue
    { chmod -R u+w -- "$tmp" && rm -rf -- "$tmp"; } || fail 47 "cannot clear the leftover $tmp"
  done

  final=$state/snapshots/$digest
  if [[ -e $final || -L $final ]]; then
    if verify_integrity "$final" "$digest"; then
      compatible "$final" "$host" "$schema" "$kind" ||
        fail 41 "the staged snapshot $digest was not made for host $host and kind $kind; it stays in place"
      finalize "$final" || fail 47 "cannot make the staged snapshot $final read-only and durable"
      printf '%s\n' "$final"
      return 0
    fi
    # Kept for inspection; nothing here deletes a snapshot.
    chmod u+w -- "$final" 2>/dev/null || true
    mv -T -- "$final" "$state/quarantine/$digest.$(date -u +%Y%m%dT%H%M%SZ).$$" ||
      fail 47 "cannot move the damaged snapshot $final aside"
    sync -- "$state/snapshots" "$state/quarantine" || fail 47 "cannot sync $state"
    printf 'secrets-snapshot: the staged copy of %s did not match its digest; it is in %s/quarantine\n' "$digest" "$state" >&2
  fi

  [[ -d $inbox && -r $inbox && -x $inbox ]] || fail 43 "the inbox $inbox cannot be read"
  bundle=$inbox/$host-$digest.tar
  [[ -e $bundle || -L $bundle ]] || fail 42 "the snapshot $digest for $host has not been delivered to $inbox"
  [[ -f $bundle ]] || fail 43 "$bundle is not a regular file"
  exec {bundlefd}<"$bundle" || fail 43 "$bundle cannot be read"

  tmp=$(mktemp -d "$state/snapshots/.partial-$digest.XXXXXX") || fail 47 "cannot create a directory in $state/snapshots"
  # The trap runs after this function's locals are gone, so it holds the path itself.
  # shellcheck disable=SC2064
  trap "chmod -R u+w -- $(printf %q "$tmp") 2>/dev/null; rm -rf -- $(printf %q "$tmp")" EXIT
  if ! cat <&"$bundlefd" >"$tmp/bundle.tar" 2>/dev/null; then
    if cat -- "$bundle" >/dev/null 2>&1; then fail 47 "cannot copy $bundle into $state"; fi
    fail 43 "$bundle cannot be read"
  fi
  exec {bundlefd}<&-
  crash_point after-copy
  safe_listing "$tmp/bundle.tar" || fail 44 "$bundle is truncated or holds entries other than manifest.json and files/"
  mkdir "$tmp/snapshot" || fail 47 "cannot create $tmp/snapshot"
  tar --no-same-owner --no-same-permissions -C "$tmp/snapshot" -xf "$tmp/bundle.tar" 2>/dev/null ||
    fail 44 "$bundle could not be unpacked"
  verify_integrity "$tmp/snapshot" "$digest" || fail 44 "$bundle does not match the digest $digest that $lock names"
  compatible "$tmp/snapshot" "$host" "$schema" "$kind" || fail 44 "$bundle was not made for host $host and kind $kind"
  crash_point after-verify
  # The copy stays writable until the rename, because moving a directory to
  # another parent rewrites its '..'; finalize makes it read-only right after.
  mv -T -- "$tmp/snapshot" "$final" || fail 47 "cannot move the snapshot to $final"
  crash_point after-rename
  finalize "$final" || fail 47 "cannot make the staged snapshot $final read-only and durable"
  printf '%s\n' "$final"
}

case ${1:-} in
  bundle)
    shift
    cmd_bundle "$@"
    ;;
  stage)
    shift
    cmd_stage "$@"
    ;;
  verify)
    shift
    cmd_verify "$@"
    ;;
  *) usage ;;
esac
