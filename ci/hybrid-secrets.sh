#!/usr/bin/env bash
# Runs in the Nix build sandbox as the flake check hybrid-secrets
# (ci/hybrid-secrets.nix). Every key it uses is a throwaway one made here.
#
# 1. The sops-install-secrets the hosts run at activation installs files
#    encrypted to hybrid post-quantum age keys, alone and next to an SSH host
#    key, and a refused install leaves the installed generation as it was.
# 2. ci/private-scan.sh, with this repository's .gitleaks.toml, refuses a push
#    that adds a hybrid identity, and passes recipients, sops ciphertext and
#    prose that only names the format.
# 3. The same scan refuses a private value, in any letter case, in an added
#    line, a commit message or the name of a new file, and never prints it.
set -euo pipefail
shopt -s inherit_errexit

work=$PWD/work
export HOME=$work/home XDG_RUNTIME_DIR=$work/run
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$work/keys"
for name in "${!SOPS_@}" "${!AGE_@}" "${!SECRETSPEC_@}" "${!GIT_@}"; do
  unset "$name"
done
# No git config but the one each command passes.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
umask 077

fail() {
  echo "hybrid-secrets: $*" >&2
  exit 1
}

# Each tool must be the one under test: age and sops from the toolchain,
# sops-install-secrets from the hosts' sops.package.
for tool in age age-keygen age-inspect sops; do
  path=$(command -v "$tool") || fail "$tool is not on PATH"
  [[ $(readlink -f -- "$path") == "$(readlink -f -- "${TOOLCHAIN:?}/bin/$tool")" ]] || fail "$tool resolves to $path, not to the toolchain's"
done
path=$(command -v sops-install-secrets) || fail "sops-install-secrets is not on PATH"
[[ $(readlink -f -- "$path") == "$(readlink -f -- "${INSTALLER:?}/bin/sops-install-secrets")" ]] ||
  fail "sops-install-secrets resolves to $path, not to the hosts' one"

age-keygen -o "$work/keys/hybrid" 2>/dev/null
age-keygen -o "$work/keys/stranger" 2>/dev/null
age-keygen -pq=false -o "$work/keys/classic" 2>/dev/null
ssh-keygen -q -t ed25519 -N '' -C hybrid-secrets -f "$work/keys/ssh"
hybrid=$(age-keygen -y "$work/keys/hybrid")
# The hosts' recipient today: the X25519 key ssh-to-age derives from the SSH
# host key, which sops-install-secrets derives again from ageSshKeyPaths.
ssh=$(ssh-to-age <"$work/keys/ssh.pub")

# encrypt NAME VALUE RECIPIENT...: NAME.yaml with TOKEN = VALUE and a
# multiline IDENTITY, encrypted to the recipients.
encrypt() {
  local name=$1 value=$2
  shift 2
  jq -n --arg value "$value" '{TOKEN: $value, IDENTITY: "line one\nline two\n"}' |
    sops encrypt --age "$(IFS=, && echo "$*")" --filename-override host.yaml --input-type json --output-type yaml >"$work/$name.yaml"
}

# install FILE KEY [CHECK_MODE]: runs sops-install-secrets in user mode on
# FILE.yaml with KEY, which is "ssh" for the SSH host key path the hosts use
# today or the name of an age key file. The manifest has the fields the
# sops-nix module writes. TOKEN reads the key KEY_NAME, by default TOKEN.
root=$work/installed
installed=$root/current
install() {
  local file=$work/$1.yaml key=$2 mode=${3:-off} age_file='' ssh_paths='[]'
  if [[ $key == ssh ]]; then
    ssh_paths=$(jq -cn --arg path "$work/keys/ssh" '[$path]') || fail "cannot write the SSH key list for $1.yaml"
  else
    age_file=$work/keys/$key
  fi
  jq -n --arg file "$file" --arg root "$root" --arg ageFile "$age_file" --argjson sshPaths "$ssh_paths" \
    --arg tokenKey "${KEY_NAME:-TOKEN}" '{
    secrets: [
      {name: "TOKEN", key: $tokenKey, path: "\($root)/current/TOKEN", sopsFile: $file, format: "yaml", mode: "0400", restartUnits: [], reloadUnits: []},
      {name: "IDENTITY", key: "IDENTITY", path: "\($root)/current/IDENTITY", sopsFile: $file, format: "yaml", mode: "0440", restartUnits: [], reloadUnits: []}
    ],
    templates: [{name: "unit.env", content: "TOKEN=@token@\n", path: "\($root)/current/rendered/unit.env", mode: "0400", restartUnits: [], reloadUnits: []}],
    placeholderBySecretName: {TOKEN: "@token@", IDENTITY: "@identity@"},
    secretsMountPoint: "\($root)/generations",
    symlinkPath: "\($root)/current",
    keepGenerations: 2,
    sshKeyPaths: [],
    gnupgHome: "",
    ageKeyFile: $ageFile,
    ageSshKeyFile: "",
    ageSshKeyCmd: "",
    ageSshKeyPaths: $sshPaths,
    useTmpfs: false,
    userMode: true,
    logging: {keyImport: false, secretChanges: false}
  }' >"$work/manifest.json" || fail "cannot write the manifest for $1.yaml"
  # The installer's own status goes to install_status, so the caller checks it
  # outside any condition. The mode of a written secret passes through the
  # umask, and activation runs with 022.
  install_status=0
  (umask 022 && sops-install-secrets -ignore-passwd -check-mode="$mode" "$work/manifest.json") >"$work/install.log" 2>&1 ||
    install_status=$?
}

# holds VALUE MOMENT: the installed files hold VALUE byte for byte, with their
# modes.
holds() {
  local value=$1 moment=$2
  printf %s "$value" | cmp -s - "$installed/TOKEN" || fail "TOKEN holds other bytes after $moment"
  printf 'line one\nline two\n' | cmp -s - "$installed/IDENTITY" || fail "the multiline IDENTITY holds other bytes after $moment"
  printf 'TOKEN=%s\n' "$value" | cmp -s - "$installed/rendered/unit.env" || fail "the rendered unit.env holds other bytes after $moment"
  [[ $(stat -L -c %a "$installed/TOKEN") == 400 ]] || fail "TOKEN lost mode 0400 after $moment"
  [[ $(stat -L -c %a "$installed/IDENTITY") == 440 ]] || fail "IDENTITY lost mode 0440 after $moment"
  [[ $(stat -L -c %a "$installed/rendered/unit.env") == 400 ]] || fail "unit.env lost mode 0400 after $moment"
}

# installs FILE KEY VALUE: a new generation holds VALUE.
installs() {
  local previous
  previous=$(readlink "$installed" || true)
  install "$1" "$2"
  ((install_status == 0)) || fail "the $2 key does not install $1.yaml: $(<"$work/install.log")"
  [[ $previous != "$(readlink "$installed")" ]] || fail "the $2 key made no new generation from $1.yaml"
  holds "$3" "the $2 key installed $1.yaml"
}

# refuses FILE KEY VALUE: the install fails for want of the data key, and the
# current generation still holds VALUE.
refuses() {
  local previous
  previous=$(readlink "$installed")
  install "$1" "$2"
  ((install_status != 0)) || fail "the $2 key installs $1.yaml"
  grep -qF 'Error getting data key' "$work/install.log" ||
    fail "the $2 key fails on $1.yaml for another cause: $(<"$work/install.log")"
  [[ $previous == "$(readlink "$installed")" ]] || fail "a refused install of $1.yaml with the $2 key moved the current generation"
  holds "$3" "the $2 key was refused on $1.yaml"
}

# stanzas FILE: the age-inspect stanza type and post-quantum flag of each
# copy of the data key in FILE.yaml, one per line, sorted.
stanzas() {
  local count i lines=() out
  count=$(yq -p yaml -o yaml '.sops.age | length' "$work/$1.yaml") || fail "cannot read the recipients of $1.yaml"
  [[ $count =~ ^[1-9][0-9]*$ ]] || fail "$1.yaml has no age recipient"
  for ((i = 0; i < count; i++)); do
    yq -p yaml -o yaml ".sops.age[$i].enc" "$work/$1.yaml" >"$work/stanza.age" || fail "cannot read stanza $i of $1.yaml"
    out=$(age-inspect --json "$work/stanza.age" | jq -er '"\(.stanza_types | join(",")) \(.postquantum)"') ||
      fail "age-inspect cannot read stanza $i of $1.yaml"
    lines+=("$out")
  done
  printf '%s\n' "${lines[@]}" | LC_ALL=C sort
}

# fixture NAME EXPECTED: the data key of NAME.yaml is wrapped in exactly the
# stanzas EXPECTED lists, so an installer that reads it reads that kind.
fixture() {
  local got
  got=$(stanzas "$1")
  [[ $got == "$2" ]] || fail "$1.yaml wraps its data key as \"$got\", not as \"$2\""
}

encrypt mixed mixed-value "$ssh" "$hybrid"
encrypt final final-value "$hybrid"
fixture mixed $'X25519 no\nmlkem768x25519 yes'
fixture final 'mlkem768x25519 yes'
installs mixed ssh mixed-value
installs mixed hybrid mixed-value
refuses mixed stranger mixed-value
installs final hybrid final-value
installs final hybrid final-value
refuses final ssh final-value
refuses final classic final-value
# sops rotate --rm-age is how a host key leaves a shared file.
cp "$work/mixed.yaml" "$work/rotated.yaml"
SOPS_AGE_KEY_FILE=$work/keys/hybrid sops rotate -i --rm-age "$ssh" "$work/rotated.yaml"
fixture rotated 'mlkem768x25519 yes'
installs rotated hybrid mixed-value
refuses rotated ssh mixed-value
echo "hybrid-secrets: sops-install-secrets installs hybrid and SSH plus hybrid files and keeps the installed generation when a key is refused"

# The build-time validation of sops-nix (validateSopsFiles) reads a hybrid
# file and still fails on a key the file lacks.
install final stranger sopsfile
((install_status == 0)) || fail "check-mode sopsfile refuses a hybrid file: $(<"$work/install.log")"
KEY_NAME=MISSING install final stranger sopsfile
((install_status != 0)) || fail "check-mode sopsfile passes a key the file lacks"
grep -qF 'MISSING' "$work/install.log" || fail "check-mode sopsfile fails for another cause: $(<"$work/install.log")"
echo "hybrid-secrets: check-mode sopsfile reads a hybrid file and still names a missing key"

# A throwaway repository that holds ci/private-scan.sh and .gitleaks.toml where
# this one does, so the scan finds the config the way a push does. Each step
# fails on its own: none runs where a caller's condition would turn off
# errexit.
repo=$work/repo
mkdir -p "$repo/ci"
cp "${PRIVATE_SCAN:?}" "$repo/ci/private-scan.sh"
cp "${GITLEAKS_CONFIG_FILE:?}" "$repo/.gitleaks.toml"
printf 'a file for the rename case\n' >"$repo/rename-me.txt"
printf '%s\n' synthetic-private-value-in-no-commit 'synthetic\quoted' >"$work/private-values"
export AGENTS_PRIVATE_VALUES=$work/private-values
git() { command git -C "$repo" -c user.name=check -c user.email=check@example.invalid -c commit.gpgsign=false "$@"; }
git init -q -b main || fail "cannot create the throwaway repository"
git add -A || fail "cannot stage the throwaway repository's base"
git commit -q -m base || fail "cannot commit the throwaway repository's base"
base=$(git rev-parse HEAD) || fail "cannot read the throwaway repository's base"

identity() {
  grep '^AGE-SECRET-KEY-' "$work/keys/$1" || fail "the $1 key file holds no identity"
}
id_hybrid=$(identity hybrid)
id_stranger=$(identity stranger)
id_classic=$(identity classic)

# commit WHAT: commits every file added since base.
commit() {
  git add -A || fail "cannot stage $1"
  git commit -q -m "$1" || fail "cannot commit $1"
}

# report WHAT: a new gitleaks report on base..HEAD with the repository's
# config in report.json. A report left from an earlier case never counts.
report=$work/report.json
gitleaks_report() {
  local status=0
  rm -f -- "$report"
  gitleaks git --no-banner --redact --log-level error --exit-code 0 --config "$repo/.gitleaks.toml" \
    --log-opts="$base..HEAD" --report-format json --report-path "$report" "$repo" || status=$?
  ((status == 0)) || fail "gitleaks cannot scan $1 (exit $status)"
  [[ -s $report ]] || fail "gitleaks wrote no report for $1"
  jq -e 'type == "array"' "$report" >/dev/null || fail "the gitleaks report for $1 is not a JSON array"
}

# scan WHAT: commits, reports and runs ci/private-scan.sh on base..HEAD. Then
# rules lists the gitleaks rules that fire, one per line, and scan_status holds
# the scan's exit status.
scan() {
  commit "$1"
  gitleaks_report "$1"
  rules=$(jq -r '[.[].RuleID] | unique | .[]' "$report") || fail "cannot read the rules in the report for $1"
  scan_status=0
  (cd "$repo" && bash ci/private-scan.sh "$base" HEAD) >"$work/scan.log" 2>&1 || scan_status=$?
}

reset() {
  git reset -q --hard "$base" || fail "cannot reset the throwaway repository"
  git clean -q -f -d || fail "cannot clean the throwaway repository"
  [[ $(git rev-parse HEAD) == "$base" ]] || fail "the throwaway repository did not return to its base"
}

# refused RULE WHAT: the scan refuses the new files because gitleaks found a
# token, and RULE fires. Another rule may fire too: generic-api-key flags the
# "# public key:" line of a whole age-keygen output.
refused() {
  scan "$2"
  ((scan_status == 1)) || fail "private-scan exits $scan_status on $2, not 1: $(<"$work/scan.log")"
  grep -qF 'gitleaks found a token' "$work/scan.log" || fail "private-scan refuses $2 for another cause: $(<"$work/scan.log")"
  grep -qxF -- "$1" <<<"$rules" || fail "gitleaks flags $2 with the rules \"$rules\", not $1"
  reset
}
# passed WHAT: the scan passes the new files, and no rule fires.
passed() {
  scan "$1"
  ((scan_status == 0)) || fail "private-scan exits $scan_status on $1: $(<"$work/scan.log")"
  [[ -z $rules ]] || fail "gitleaks flags $1 with $rules"
  reset
}

mkdir -p "$repo/notes"
printf '%s\n' "$id_hybrid" >"$repo/notes/backup.txt"
refused age-hybrid-secret-key "a hybrid identity in a file whose name hides it"

cp "$work/keys/hybrid" "$repo/keys.txt"
refused age-hybrid-secret-key "the whole output of age-keygen"

printf 'service:\n  identity: %s\n  key: |\n    # created: 2026-01-01\n    %s\n' "$id_hybrid" "$id_stranger" >"$repo/config.yaml"
refused age-hybrid-secret-key "hybrid identities as YAML values"
both=$(jq '[.[] | select(.RuleID == "age-hybrid-secret-key" and .File == "config.yaml")] | length' "$report") ||
  fail "cannot read the report of the YAML values"
[[ $both == 2 ]] || fail "age-hybrid-secret-key flags $both of the 2 identities in config.yaml"

mkdir -p "$repo/notes"
for i in $(seq 1 16); do
  age-keygen -o "$work/keys/many-$i" 2>/dev/null
  id_many=$(identity "many-$i")
  printf '%s\n' "$id_many" >"$repo/notes/key-$i.txt"
done
refused age-hybrid-secret-key "16 hybrid identities"
# reset left the report of that case in place; read it, not a new one.
found=$(jq -r '[.[] | select(.RuleID == "age-hybrid-secret-key") | .File] | unique | join(" ")' "$report") ||
  fail "cannot read the files in the report of 16 hybrid identities"
expected=$(for i in $(seq 1 16); do printf 'notes/key-%s.txt\n' "$i"; done | LC_ALL=C sort | paste -sd ' ')
[[ $found == "$expected" ]] || fail "age-hybrid-secret-key flags \"$found\", not each of the 16 files"

printf '%s\n' "$id_classic" >"$repo/classic.txt"
refused age-secret-key "a classic identity, which the default rules catch"

# Negative controls: each holds what a scan must not mistake for an identity.
printf 'creation_rules:\n  - path_regex: secrets/.*\\.yaml$\n    key_groups:\n      - age:\n          - %s\n' "$hybrid" >"$repo/.sops.yaml"
passed "a hybrid recipient in .sops.yaml"

mkdir -p "$repo/secrets"
jq -n --arg key "$id_hybrid" '{IDENTITY: $key}' |
  sops encrypt --age "$hybrid" --filename-override s.yaml --input-type json --output-type yaml >"$repo/secrets/s.yaml" ||
  fail "cannot write the sops file of the negative control"
# The file must give the identity back exactly, so it is a real one that the
# scan has to pass, not an empty or broken file.
got=$(SOPS_AGE_KEY_FILE=$work/keys/hybrid sops decrypt --extract '["IDENTITY"]' "$repo/secrets/s.yaml") ||
  fail "the sops file of the negative control does not decrypt"
[[ $got == "$id_hybrid" ]] || fail "the sops file of the negative control does not hold the synthetic identity"
status=0
grep -qF -- "$id_hybrid" "$repo/secrets/s.yaml" || status=$?
((status == 1)) || fail "the sops file of the negative control holds its identity in the clear, or grep failed (exit $status)"
passed "a sops file that holds a hybrid identity"

printf 'A hybrid identity starts with AGE-SECRET-KEY-PQ-1 and holds 58 more characters.\n' >"$repo/README.md"
passed "prose that names the identity format"
echo "hybrid-secrets: private-scan refuses hybrid and classic identities and passes recipients, sops files and prose"

# holds_value WHERE WHAT: the scan names WHERE as the only place that holds the
# private value, and does not print the value.
holds_value() {
  scan "$2"
  ((scan_status == 1)) || fail "private-scan exits $scan_status on a private value in $1, not 1: $(<"$work/scan.log")"
  local places
  places=$(sed -n 's/^private-scan: commit [0-9a-f]* adds a private value to //p' "$work/scan.log") || fail "cannot read the scan log"
  [[ $places == "$1" ]] || fail "private-scan names \"$places\", not \"$1\""
  if grep -qi synthetic "$work/scan.log"; then fail "private-scan prints the private value"; fi
  reset
}
value=synthetic-private-value-in-no-commit
mixed=Synthetic-PRIVATE-Value-In-No-Commit
printf 'host: %s\n' "$value" >"$repo/exact.txt"
holds_value exact.txt "a value in its listed spelling"
printf 'host: %s\n' "$mixed" >"$repo/mixed.txt"
holds_value mixed.txt "a value in another letter case"
printf 'x\n' >"$repo/x.txt"
holds_value 'its message' "docs: name $mixed"
# A message line that looks like a diff header is still part of the message.
printf 'x\n' >"$repo/x.txt"
holds_value 'its message' $'docs: quote a diff\n\n+++ b/file\n@@ -1 +1 @@\n'"$mixed"
: >"$repo/$mixed.txt"
holds_value 'a file name' "an empty file with the value in its name"
git mv rename-me.txt "$mixed.txt" || fail "cannot rename a file of the throwaway repository"
holds_value 'a file name' "a rename to a name that holds the value"
printf 'host: %s\n' "$value" >"$repo/$mixed.txt"
holds_value $'a file name\na file with a private name' "a value in a file name and in its content"
# Git escapes a backslash or a double quote in a file name.
: >"$repo/"'Synthetic\Quoted.txt'
holds_value 'a file name' "a value that git escapes in a file name"

# A commit that takes a value away must pass, or nobody could remove one.
printf 'host: %s\n' "$mixed" >"$repo/$mixed.txt"
commit "add a value to remove"
clean_base=$base
base=$(git rev-parse HEAD) || fail "cannot read the commit that holds a value"
git rm -q "$mixed.txt" || fail "cannot remove the file that holds a value"
passed "the removal of a value"
base=$clean_base
reset
echo "hybrid-secrets: private-scan refuses a private value in any letter case and never prints it"

touch "${out:?}"
