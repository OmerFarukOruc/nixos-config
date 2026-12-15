#!/usr/bin/env bash
# usage: secrets-toolchain-interop [--expect PREFIX] [FIXTURE...]
#
# Proves that the age, age-keygen, age-inspect, sops and secretspec this PATH
# reaches make hybrid post-quantum keys, and that sops and secretspec work with
# them. It runs in a new temporary folder with its own HOME, makes every key it
# uses there, and deletes the folder on exit, so it never reads a real key.
# With --expect, each tool must be the one in PREFIX/bin. Each FIXTURE is a
# plaintext .yaml, .yml, .json or .env file that must come back unchanged from
# a sops round trip.
#
# Exit status: 0 when every check passes, nonzero at the first failure. A
# failed check prints "secrets-toolchain-interop: " and its cause; a tool that
# fails where no check expects it stops the script with that tool's own status
# and message. A usage error, such as an unknown option or a missing or
# unsupported FIXTURE, exits 2 before any check runs.
set -euo pipefail
shopt -s inherit_errexit

usage() {
  [[ -z ${1:-} ]] || echo "secrets-toolchain-interop: $1" >&2
  echo "usage: secrets-toolchain-interop [--expect PREFIX] [FIXTURE...]" >&2
  exit 2
}
expect=
fixtures=()
while (($#)); do
  case $1 in
    --expect)
      (($# >= 2)) || usage "--expect needs a PREFIX"
      expect=$2
      shift 2
      ;;
    -*) usage "unknown option $1" ;;
    *.yaml | *.yml | *.json | *.env)
      [[ -f $1 ]] || usage "$1 is not a file"
      fixtures+=("$(realpath -- "$1")")
      shift
      ;;
    *) usage "$1 is not a .yaml, .yml, .json or .env file" ;;
  esac
done

die() {
  echo "secrets-toolchain-interop: $*" >&2
  exit 1
}
ok() { echo "ok: $*"; }

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
umask 077
# A key from the caller's home or environment would let a decryption pass that
# the keys made here should fail.
export HOME=$work/home
export XDG_CONFIG_HOME=$HOME/.config XDG_DATA_HOME=$HOME/.local/share XDG_CACHE_HOME=$HOME/.cache XDG_STATE_HOME=$HOME/.local/state
mkdir -p "$HOME"
for name in "${!SOPS_@}" "${!SECRETSPEC_@}" "${!AGE_@}"; do
  unset "$name"
done

for tool in age age-keygen age-inspect sops secretspec; do
  path=$(command -v "$tool") || die "$tool is not on PATH"
  if [[ -n $expect && $(readlink -f -- "$path") != "$(readlink -f -- "$expect/bin/$tool")" ]]; then
    die "$tool resolves to $path, not to the one in $expect/bin"
  fi
done
ok "tools: age $(age --version), sops $(sops --version --disable-version-check | grep -o '[0-9][0-9.]*' | head -n 1), $(secretspec --version)"

# The helpers below return 1 at the first step that fails or yields nothing,
# so a caller never compares the result of a failed command. Call them in a
# plain assignment, where errexit stops the script on that status.

# stanzas AGE_FILE: "<postquantum> <stanza types>" of an age file, such as
# "yes mlkem768x25519".
stanzas() {
  local out
  out=$(age-inspect --json "$1" | jq -er '"\(.postquantum) \(.stanza_types | join(","))"') || return 1
  [[ $out =~ ^(yes|no)\ [^[:space:]]+$ ]] || return 1
  echo "$out"
}

# key_type RECIPIENT: the stanzas of a file age encrypts to RECIPIENT. It reads
# the stanza, not the key's length, and an error never counts as "not hybrid".
key_type() {
  printf probe | age -r "$1" -o probe.age 2>/dev/null || return 1
  stanzas probe.age
}

# recipients FILE: each age recipient of an encrypted sops .yaml or .json
# file with the stanzas of its copy of the data key, one per line, sorted.
recipients() {
  local format=${1##*.} count i recipient types lines=()
  count=$(yq -p "$format" -o yaml '.sops.age | length' "$1") || return 1
  [[ $count =~ ^[1-9][0-9]*$ ]] || return 1
  for ((i = 0; i < count; i++)); do
    recipient=$(yq -p "$format" -o yaml ".sops.age[$i].recipient" "$1") || return 1
    yq -p "$format" -o yaml ".sops.age[$i].enc" "$1" >stanza.age || return 1
    types=$(stanzas stanza.age) || return 1
    [[ -n $recipient && $recipient != null ]] || return 1
    lines+=("$recipient $types")
  done
  printf '%s\n' "${lines[@]}" | sort
}

# data_key FILE: the SHA-256 of the 32-byte data key in FILE, read through the
# hybrid key.
data_key() {
  local format=${1##*.} digest
  yq -p "$format" -o yaml ".sops.age[] | select(.recipient == \"$hybrid\") | .enc" "$1" >stanza.age || return 1
  [[ -s stanza.age ]] || return 1
  age -d -i "$work/hybrid.key" -o data.key stanza.age || return 1
  [[ $(wc -c <data.key) -eq 32 ]] || return 1
  digest=$(sha256sum data.key) || return 1
  rm -f data.key
  echo "${digest%% *}"
}

# as_data FILE: a YAML or JSON file's data as compact JSON with sorted keys.
as_data() {
  local out
  case $1 in
    *.yaml | *.yml) out=$(yq -p yaml -o json -I 0 'sort_keys(..)' "$1") || return 1 ;;
    *.json) out=$(jq -cS . "$1") || return 1 ;;
    *) return 1 ;;
  esac
  [[ -n $out && $out != null ]] || return 1
  echo "$out"
}

# same PLAIN COPY: whether COPY holds what PLAIN holds. YAML and JSON compare
# as data, because sops writes them in its own layout; any other file compares
# byte for byte.
same() {
  local plain copy
  case $1 in
    *.yaml | *.yml | *.json)
      plain=$(as_data "$1") || return 1
      copy=$(as_data "$2") || return 1
      [[ $plain == "$copy" ]]
      ;;
    *) [[ -s $1 ]] && cmp -s -- "$1" "$2" ;;
  esac
}

# refused REASON COMMAND...: succeeds when COMMAND fails and its stderr holds
# REASON, so a failure for another cause never passes as the refusal checked.
# refused.err then holds the cause for the caller's message.
refused() {
  local reason=$1
  shift
  if "$@" >/dev/null 2>refused.err; then
    echo "it succeeded" >refused.err
    return 1
  fi
  grep -qF -- "$reason" refused.err
}

# Keys. The classic X25519 key is the legacy generation the hybrid check must
# reject; each type is read from a file that age wrote and age-inspect read.
age-keygen -o hybrid.key 2>/dev/null
age-keygen -o unrelated.key 2>/dev/null
age-keygen -pq=false -o classic.key 2>/dev/null
ssh-keygen -q -t ed25519 -N '' -C interop -f ssh.key
hybrid=$(age-keygen -y hybrid.key)
classic=$(age-keygen -y classic.key)
unrelated=$(age-keygen -y unrelated.key)
ssh=$(<ssh.key.pub)
type=$(key_type "$hybrid") || die "age or age-inspect failed on the key age-keygen made"
[[ $type == "yes mlkem768x25519" ]] || die "age-keygen made a key whose stanza is not hybrid post-quantum: $type"
type=$(key_type "$classic") || die "age or age-inspect failed on a classic key"
[[ $type == "no X25519" ]] || die "a classic X25519 key reads as \"$type\", not as a classic key"
type=$(key_type "$ssh") || die "age or age-inspect failed on an SSH key"
[[ $type == "no ssh-ed25519" ]] || die "an SSH key reads as \"$type\", not as an SSH key"
ok "age-keygen makes a hybrid key by default; a classic and an SSH key read as their own classic types"

printf 'synthetic payload\n' >payload.txt
age -r "$hybrid" -o payload.age payload.txt
age -d -i hybrid.key payload.age | cmp -s - payload.txt || die "age does not give back what it encrypted to a hybrid key"
# The unrelated key works: it reads a file encrypted to it, and it reads a file
# encrypted to it and the hybrid key together, as does the hybrid key.
printf 'unrelated payload\n' >unrelated.txt
age -r "$unrelated" -o unrelated.age unrelated.txt
age -d -i unrelated.key unrelated.age | cmp -s - unrelated.txt || die "the unrelated key does not read a file encrypted to it"
age -r "$hybrid" -r "$unrelated" -o both.age payload.txt
for key in hybrid.key unrelated.key; do
  age -d -i "$key" both.age | cmp -s - payload.txt || die "$key does not read a file encrypted to two hybrid recipients"
done
refused 'no identity matched any of the recipients' age -d -i unrelated.key payload.age ||
  die "the unrelated key is not refused on a file encrypted to another hybrid key: $(head -n 2 refused.err)"
refused "incompatible recipients: can't mix post-quantum and classic recipients" age -r "$hybrid" -r "$classic" -o mixed.age payload.txt ||
  die "age does not refuse a hybrid plus classic recipient list as a mix that a quantum computer could open: $(head -n 2 refused.err)"
ok "age round trip with one and two hybrid recipients; an unrelated identity and a hybrid plus classic recipient list are refused for that cause"

# Each round trip gets a folder of its own, so a given fixture never shares a
# path with a built-in one.
mkdir builtin
printf 'token: synthetic-token\nnested:\n  key: "quoted: value"\nidentity: |\n  # comment\n  line two\n' >builtin/fixture.yaml
printf '{"token": "synthetic-token", "nested": {"key": "x\\ny"}}\n' >builtin/fixture.json
printf 'TOKEN=synthetic-token\nSPACED=two words\n' >builtin/fixture.env
head -c 4096 /dev/urandom >builtin/fixture.bin
cases=("$work/builtin/fixture.yaml" "$work/builtin/fixture.json" "$work/builtin/fixture.env" "${fixtures[@]}")
for i in "${!cases[@]}"; do
  plain=${cases[i]}
  case_dir=$work/roundtrip/$i
  mkdir -p "$case_dir"
  sops encrypt --age "$hybrid" "$plain" >"$case_dir/enc.${plain##*.}"
  SOPS_AGE_KEY_FILE=hybrid.key sops decrypt "$case_dir/enc.${plain##*.}" >"$case_dir/dec.${plain##*.}"
  same "$plain" "$case_dir/dec.${plain##*.}" || die "${plain##*/} changes in a sops round trip with a hybrid key"
  refused 'Failed to get the data key' env SOPS_AGE_KEY_FILE=unrelated.key sops decrypt "$case_dir/enc.${plain##*.}" ||
    die "sops does not refuse an unrelated identity on ${plain##*/} for want of the data key: $(head -n 2 refused.err)"
done
sops encrypt --age "$hybrid" --input-type binary --output-type json builtin/fixture.bin >enc-bin.json
SOPS_AGE_KEY_FILE=hybrid.key sops decrypt --output-type binary enc-bin.json >dec.bin
same builtin/fixture.bin dec.bin || die "a binary file changes in a sops round trip with a hybrid key"
got=$(recipients "$work/roundtrip/0/enc.yaml") || die "cannot read the recipients of the encrypted YAML file"
[[ $got == "$hybrid yes mlkem768x25519" ]] || die "sops wrapped the data key for a hybrid recipient as \"${got#* }\", not in a hybrid stanza alone"
env_fixture=$work/roundtrip/2/enc.env
ok "sops round trip of YAML, JSON, dotenv and binary files and ${#fixtures[@]} given fixtures; an unrelated identity is refused"

# An SSH recipient moves to a hybrid one: both read the mixed file, then a
# rotation that removes the SSH key leaves a new data key the SSH key cannot read.
sops encrypt --age "$ssh,$hybrid" builtin/fixture.yaml >ssh.yaml
SOPS_AGE_SSH_PRIVATE_KEY_FILE=ssh.key sops decrypt ssh.yaml >dec-ssh.yaml
same builtin/fixture.yaml dec-ssh.yaml || die "the SSH key does not read a file encrypted to it and a hybrid key"
SOPS_AGE_KEY_FILE=hybrid.key sops decrypt ssh.yaml >dec-ssh.yaml
same builtin/fixture.yaml dec-ssh.yaml || die "the hybrid key does not read a file encrypted to it and an SSH key"
before=$(data_key ssh.yaml) || die "cannot read the data key of the SSH plus hybrid file"
SOPS_AGE_KEY_FILE=hybrid.key sops rotate -i --rm-age "$ssh" ssh.yaml
got=$(recipients ssh.yaml) || die "cannot read the recipients of the rotated file"
[[ $got == "$hybrid yes mlkem768x25519" ]] || die "the rotation left a recipient other than the hybrid key"
after=$(data_key ssh.yaml) || die "cannot read the data key of the rotated file"
[[ $after != "$before" ]] || die "sops rotate kept the data key"
refused 'Failed to get the data key' env SOPS_AGE_SSH_PRIVATE_KEY_FILE=ssh.key sops decrypt ssh.yaml ||
  die "sops does not refuse the removed SSH key on the rotated file for want of the data key: $(head -n 2 refused.err)"
SOPS_AGE_KEY_FILE=hybrid.key sops decrypt ssh.yaml >dec-ssh.yaml
same builtin/fixture.yaml dec-ssh.yaml || die "the rotated file lost its values"
ok "SSH plus hybrid file read by both; after rotate --rm-age only the hybrid key reads it, under a new data key"

# A classic recipient moves to a hybrid one through .sops.yaml, the way a
# repository changes its recipients: updatekeys drops the classic key but keeps
# the data key it held, and only a rotation replaces that key.
mkdir policy
cp builtin/fixture.yaml policy/secret.yaml
cd "$work/policy"
rule() {
  printf 'creation_rules:\n  - path_regex: secret\\.yaml$\n    key_groups:\n      - age:\n'
  printf '          - %s\n' "$@"
}
rule "$classic" "$hybrid" >.sops.yaml
sops encrypt -i secret.yaml
SOPS_AGE_KEY_FILE=../classic.key sops decrypt secret.yaml >plain.yaml
same ../builtin/fixture.yaml plain.yaml || die "the classic key does not read a file encrypted to it and a hybrid key"
before=$(data_key secret.yaml) || die "cannot read the data key of the classic plus hybrid file"
rule "$hybrid" >.sops.yaml
SOPS_AGE_KEY_FILE=../hybrid.key sops updatekeys -y secret.yaml >/dev/null 2>&1
got=$(recipients secret.yaml) || die "cannot read the recipients after updatekeys"
[[ $got == "$hybrid yes mlkem768x25519" ]] || die "updatekeys left a recipient other than the hybrid key"
kept=$(data_key secret.yaml) || die "cannot read the data key after updatekeys"
[[ $kept == "$before" ]] || die "updatekeys replaced the data key, so this check no longer shows why a rotation must follow"
SOPS_AGE_KEY_FILE=../hybrid.key sops rotate -i secret.yaml
after=$(data_key secret.yaml) || die "cannot read the data key after the rotation"
[[ $after != "$before" ]] || die "sops rotate kept the data key"
refused 'Failed to get the data key' env SOPS_AGE_KEY_FILE=../classic.key sops decrypt secret.yaml ||
  die "sops does not refuse the removed classic key on the rotated file for want of the data key: $(head -n 2 refused.err)"
SOPS_AGE_KEY_FILE=../hybrid.key sops decrypt secret.yaml >plain.yaml
same ../builtin/fixture.yaml plain.yaml || die "the rotated file lost its values"
cd "$work"
ok "classic to hybrid through .sops.yaml: updatekeys keeps the old data key, rotate replaces it, and the classic key is refused"

# SecretSpec with multiline age identities. Each source holds its own values,
# so a value read from the wrong source shows: the dotenv file holds
# dotenv-token and the hybrid identity, the CI environment ci-token and the
# unrelated identity, and the dotenv file from sops synthetic-token and no
# identity. Each value is compared byte for byte, trailing newline included.
mkdir spec
cd "$work/spec"
cat >secretspec.toml <<'EOF'
[project]
name = "interop"
revision = "1.0"
require_reason = true

[profiles.default]
TOKEN = { description = "synthetic token" }
IDENTITY = { description = "synthetic multiline age identity", required = false }
EOF
export SECRETSPEC_REASON="secrets-toolchain interoperability check"
# The x keeps the identity's trailing newline from command substitution.
hybrid_identity=$(
  cat ../hybrid.key
  printf x
)
hybrid_identity=${hybrid_identity%x}
unrelated_identity=$(
  cat ../unrelated.key
  printf x
)
unrelated_identity=${unrelated_identity%x}
# ci COMMAND...: runs COMMAND with the CI runner's values and no others.
ci() {
  env -u TOKEN -u IDENTITY TOKEN=ci-token IDENTITY="$unrelated_identity" "$@"
}

secretspec set --provider dotenv://.env TOKEN dotenv-token >/dev/null 2>&1
secretspec set --provider dotenv://.env --from-file ../hybrid.key IDENTITY >/dev/null 2>&1
token=$(env -u TOKEN -u IDENTITY secretspec get --provider dotenv://.env TOKEN) || die "secretspec get does not read TOKEN from the dotenv file"
[[ $token == dotenv-token ]] || die "secretspec get reads TOKEN from the dotenv file as \"$token\""
env -u TOKEN -u IDENTITY secretspec get --provider dotenv://.env IDENTITY >get.key || die "secretspec get does not read IDENTITY from the dotenv file"
same ../hybrid.key get.key || die "secretspec get changes a multiline identity"
# shellcheck disable=SC2016 # the child shell expands the variables
env -u TOKEN -u IDENTITY secretspec run --provider dotenv://.env -- sh -c 'printf "%s" "$IDENTITY" >run.key && printf "%s" "$TOKEN" >run.token'
same ../hybrid.key run.key || die "secretspec run changes a multiline identity"
[[ $(<run.token) == dotenv-token ]] || die "secretspec run does not inject TOKEN from the dotenv file"
age -d -i run.key ../payload.age | cmp -s - ../payload.txt || die "the identity secretspec run injects no longer decrypts"
refused 'requires a reason' env -u SECRETSPEC_REASON secretspec get --provider dotenv://.env TOKEN ||
  die "secretspec does not refuse a read without a reason although require_reason is set: $(head -n 3 refused.err)"
ok "secretspec get, set and run keep a multiline identity byte for byte; require_reason refuses a read without a reason"

# With the dotenv file moved aside, no provider may find its values: the
# dotenv provider must not fall back to the environment, and the env provider
# must not fall back to a file.
mv .env dotenv.saved
refused "Secret 'TOKEN' not found" ci secretspec get --provider dotenv://.env TOKEN ||
  die "the dotenv provider resolves TOKEN without its file: $(head -n 3 refused.err)"
refused "Secret 'TOKEN' not found" env -u TOKEN -u IDENTITY secretspec get --provider env TOKEN ||
  die "the env provider resolves TOKEN without the variable: $(head -n 3 refused.err)"

# A CI runner sets the values as variables of the secretspec process, which the
# env provider reads. get prints what the provider resolved, so a child's
# inherited environment cannot stand in for it.
token=$(ci secretspec get --provider env TOKEN) || die "the env provider does not resolve TOKEN"
[[ $token == ci-token ]] || die "the env provider resolves TOKEN as \"$token\""
ci secretspec get --provider env IDENTITY >ci.key || die "the env provider does not resolve IDENTITY"
same ../unrelated.key ci.key || die "the env provider resolves IDENTITY to something other than the CI runner's identity"
ci secretspec check --provider env </dev/null >/dev/null 2>&1 || die "secretspec check fails with every value in the environment"
refused "Secret 'TOKEN' is required but not set" env -u TOKEN -u IDENTITY IDENTITY="$hybrid_identity" secretspec check --provider env </dev/null ||
  die "secretspec check does not fail for the missing TOKEN: $(tail -n 3 refused.err)"

# A dotenv file that sops decrypts serves as a provider, and the CI
# environment does not leak into it.
SOPS_AGE_KEY_FILE=../hybrid.key sops decrypt "$env_fixture" >extracted.env
exported=$(ci secretspec export --provider dotenv://extracted.env --format json) ||
  die "secretspec does not export a dotenv file from sops"
jq -e '.TOKEN == "synthetic-token" and .IDENTITY == null' <<<"$exported" >/dev/null ||
  die "secretspec export of a dotenv file from sops holds the keys $(jq -c keys <<<"$exported") or a TOKEN other than its own"
cd "$work"
ok "each provider resolves only its own source: the env provider the CI values, a dotenv file from sops its own, and neither falls back to another; check names a missing value"

echo "secrets-toolchain-interop: every check passed"
