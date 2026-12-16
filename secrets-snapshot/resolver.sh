#!/usr/bin/env bash
# secrets-snapshot: per-host bundles of private ciphertext, and their verified,
# atomic staging on a host. See README.md for the contract and exit codes.
#
#   secrets-snapshot bundle [--kind live|fixture] POLICY STORE OUT
#   secrets-snapshot stage LOCK HOST INBOX STATE
#   secrets-snapshot verify DIR HOST DIGEST SCHEMA KIND
#
# SECRETS_SNAPSHOT_SCHEMA, which the wrapper from default.nix sets whatever the
# caller's environment says, is the one schema this build reads and writes.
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
  fail 2 "usage: secrets-snapshot bundle [--kind live|fixture] POLICY STORE OUT | stage LOCK HOST INBOX STATE | verify DIR HOST DIGEST SCHEMA KIND"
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

# ciphertext_recipients FILE: prints the age recipients of a sops YAML or JSON
# file, one per line, sorted. Fails unless every value outside the sops
# metadata is an ENC[AES256_GCM,...] string, every YAML comment is encrypted,
# and the metadata names age recipients and no other kind of key.
# Keys stay readable, as in every sops file. Without a key it cannot check the
# MAC, so it proves the form of the file, not that its ciphertext decrypts.
ciphertext_recipients() {
  local file=$1 format json
  case $file in
    *.yaml | *.yml) format=yaml ;;
    *.json) format=json ;;
    *) return 1 ;;
  esac
  json=$(yq -p "$format" -o json '.' "$file" 2>/dev/null) || return 1
  jq -e '
    (.sops | type == "object")
    and (.sops.mac | type == "string" and startswith("ENC[AES256_GCM,"))
    and ([.sops.pgp, .sops.kms, .sops.gcp_kms, .sops.azure_kv, .sops.hc_vault, .sops.key_groups]
      | all(. == null or . == []))
    and (.sops.age | type == "array" and length > 0 and all(.recipient | type == "string"))
    and (del(.sops) | [paths(scalars) as $p | getpath($p)]
      | all(type == "string" and test("^ENC\\[AES256_GCM,data:[^\\]]*\\]$")))
  ' <<<"$json" >/dev/null || return 1
  if [[ $format == yaml ]]; then
    # Comment lines by text, since yq does not reach a comment at the end of
    # the document, and comments after a value through yq.
    if grep -E '^[[:space:]]*#' "$file" | grep -Evq '^[[:space:]]*#ENC\[AES256_GCM,'; then
      return 1
    fi
    local comments
    comments=$(yq -p yaml -o json '[.. | (head_comment, line_comment, foot_comment) | select(. != "")]' "$file" 2>/dev/null) ||
      return 1
    jq -e '[.[] | split("\n")[] | sub("^[#\\s]*"; "") | select(. != "")] | all(startswith("ENC[AES256_GCM,"))' \
      <<<"$comments" >/dev/null || return 1
  fi
  jq -r '.sops.age[].recipient' <<<"$json" | sort -u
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

  # The policy and every file are read once, into tmp, and checked there; every
  # later step reads only those copies, so a change to the originals during the
  # run cannot reach one bundle and miss another.
  policy=$tmp/policy.json
  cp -- "$source_policy" "$policy" 2>/dev/null || fail 40 "cannot read $source_policy"
  jq -e --argjson s "$schema" '
    .schema == $s
    and (.admins | type == "array" and length > 0 and all(type == "string"))
    and (.hosts | type == "object" and length > 0 and all(.[]; type == "string"))
    and (.files | type == "object" and all(.[]; type == "array" and all(type == "string")))
  ' "$policy" >/dev/null 2>&1 || fail 40 "$source_policy is not a policy of schema $schema"

  local -a hosts files
  mapfile -t hosts < <(jq -r '.hosts | keys[]' "$policy")
  mapfile -t files < <(jq -r '.files | keys[]' "$policy")
  for host in "${hosts[@]}"; do
    [[ $host =~ $host_re ]] || fail 40 "the host name $host is not allowed"
  done
  if [[ -n $(jq -r '[.admins[], .hosts[]] | group_by(.) | map(select(length > 1)) | .[][0]' "$policy") ]]; then
    fail 40 "two hosts or an administrator share a recipient; every reader needs its own identity"
  fi
  while IFS= read -r -d '' file; do
    jq -e --arg f "${file##*/}" '.files | has($f)' "$policy" >/dev/null ||
      fail 40 "${file##*/} is in the store but not in the policy"
  done < <(find "$store" -mindepth 1 -maxdepth 1 -print0)
  mkdir "$tmp/capture"
  for file in "${files[@]}"; do
    [[ $file =~ $name_re ]] || fail 40 "the file name $file is not allowed"
    [[ -f $store/$file && ! -L $store/$file ]] || fail 40 "$file is in the policy but not a regular file in the store"
    cp -- "$store/$file" "$tmp/capture/$file" || fail 40 "cannot read $file"
    while IFS= read -r host; do
      jq -e --arg h "$host" '.hosts | has($h)' "$policy" >/dev/null || fail 40 "$file names $host, which the policy does not list"
    done < <(jq -r --arg f "$file" '.files[$f][]' "$policy")
    want=$(jq -r --arg f "$file" '[.admins[], (.files[$f][] as $h | .hosts[$h])] | unique[]' "$policy")
    have=$(ciphertext_recipients "$tmp/capture/$file") ||
      fail 40 "$file is not sops ciphertext with every value encrypted for age recipients alone"
    [[ $have == "$want" ]] || fail 40 "$file has recipients other than the administrators and its readers"
  done

  printf '{}' >"$tmp/hosts.json"
  for host in "${hosts[@]}"; do
    mkdir -p "$tmp/$host/files"
    chmod 755 "$tmp/$host" "$tmp/$host/files"
    printf '{}' >"$tmp/$host/hashes.json"
    while IFS= read -r file; do
      [[ -n $file ]] || continue
      cp -- "$tmp/capture/$file" "$tmp/$host/files/$file"
      chmod 644 "$tmp/$host/files/$file"
      digest=$(sha256 "$tmp/$host/files/$file")
      jq -c --arg f "$file" --arg d "$digest" '.[$f] = $d' "$tmp/$host/hashes.json" >"$tmp/$host/hashes.new"
      mv -- "$tmp/$host/hashes.new" "$tmp/$host/hashes.json"
    done < <(jq -r --arg h "$host" '.files | to_entries[] | select(.value | index($h)) | .key' "$policy")
    jq -cjS --argjson s "$schema" --arg k "$kind" --arg h "$host" \
      '{schema: $s, kind: $k, host: $h, files: .}' "$tmp/$host/hashes.json" >"$tmp/$host/manifest.json"
    chmod 644 "$tmp/$host/manifest.json"
    rm -- "$tmp/$host/hashes.json"
    digest=$(sha256 "$tmp/$host/manifest.json")
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --format=gnu \
      -C "$tmp/$host" -cf "$tmp/$host-$digest.tar" manifest.json files
    rm -rf -- "${tmp:?}/$host"
    jq -c --arg h "$host" --arg d "$digest" '.[$h] = $d' "$tmp/hosts.json" >"$tmp/hosts.new"
    mv -- "$tmp/hosts.new" "$tmp/hosts.json"
    pause_point after-first-host
    SECRETS_SNAPSHOT_PAUSE_AT=
  done
  jq -S --argjson s "$schema" --arg k "$kind" '{schema: $s, kind: $k, hosts: .}' "$tmp/hosts.json" >"$tmp/lock.json"
  rm -rf -- "$tmp/hosts.json" "$tmp/policy.json" "$tmp/capture"
  chmod 755 "$tmp"
  mv -T -- "$tmp" "$out"
  trap - EXIT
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
  (($# == 5)) || usage
  verify_integrity "$1" "$3" || fail 44 "$1 does not match the digest $3"
  compatible "$1" "$2" "$4" "$5" || fail 41 "$1 was not made for host $2, schema $4 and kind $5"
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
  [[ $state == /* && $state != / && -d $state && ! -L $state ]] ||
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

  # A .partial-* directory is what a run stopped before its rename left. It
  # never had a final name, so nothing ever read it as a snapshot.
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
  # A renamed directory's '..' changes, so it stays writable until it is in place.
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
