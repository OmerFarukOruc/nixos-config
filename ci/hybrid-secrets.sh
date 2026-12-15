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
set -euo pipefail
shopt -s inherit_errexit

work=$PWD/work
export HOME=$work/home XDG_RUNTIME_DIR=$work/run
mkdir -p "$HOME" "$XDG_RUNTIME_DIR" "$work/keys"
for name in "${!SOPS_@}" "${!AGE_@}"; do
  unset "$name"
done
umask 077

fail() {
  echo "hybrid-secrets: $*" >&2
  exit 1
}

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
    ssh_paths=$(jq -cn --arg path "$work/keys/ssh" '[$path]')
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
  }' >"$work/manifest.json"
  # The mode of a written secret passes through the umask, and activation runs
  # with 022.
  (umask 022 && sops-install-secrets -ignore-passwd -check-mode="$mode" "$work/manifest.json") >"$work/install.log" 2>&1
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
  install "$1" "$2" || fail "the $2 key does not install $1.yaml: $(<"$work/install.log")"
  [[ $previous != "$(readlink "$installed")" ]] || fail "the $2 key made no new generation from $1.yaml"
  holds "$3" "the $2 key installed $1.yaml"
}

# refuses FILE KEY VALUE: the install fails for want of the data key, and the
# current generation still holds VALUE.
refuses() {
  local previous
  previous=$(readlink "$installed")
  if install "$1" "$2"; then fail "the $2 key installs $1.yaml"; fi
  grep -qF 'Error getting data key: 0 successful groups required, got 0' "$work/install.log" ||
    fail "the $2 key fails on $1.yaml for another cause: $(<"$work/install.log")"
  [[ $previous == "$(readlink "$installed")" ]] || fail "a refused install of $1.yaml with the $2 key moved the current generation"
  holds "$3" "the $2 key was refused on $1.yaml"
}

encrypt mixed mixed-value "$ssh" "$hybrid"
encrypt final final-value "$hybrid"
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
installs rotated hybrid mixed-value
refuses rotated ssh mixed-value
echo "hybrid-secrets: sops-install-secrets installs hybrid and SSH plus hybrid files and keeps the installed generation when a key is refused"

# The build-time validation of sops-nix (validateSopsFiles) reads a hybrid
# file and still fails on a key the file lacks.
install final stranger sopsfile || fail "check-mode sopsfile refuses a hybrid file: $(<"$work/install.log")"
if KEY_NAME=MISSING install final stranger sopsfile; then fail "check-mode sopsfile passes a key the file lacks"; fi
grep -qF 'MISSING' "$work/install.log" || fail "check-mode sopsfile fails for another cause: $(<"$work/install.log")"
echo "hybrid-secrets: check-mode sopsfile reads a hybrid file and still names a missing key"

# A throwaway repository that holds ci/private-scan.sh and .gitleaks.toml where
# this one does, so the scan finds the config the way a push does.
repo=$work/repo
mkdir -p "$repo/ci"
cp "${PRIVATE_SCAN:?}" "$repo/ci/private-scan.sh"
cp "${GITLEAKS_CONFIG_FILE:?}" "$repo/.gitleaks.toml"
printf 'synthetic-private-value-in-no-commit\n' >"$work/private-values"
export AGENTS_PRIVATE_VALUES=$work/private-values
git() { command git -C "$repo" -c user.name=check -c user.email=check@example.invalid -c commit.gpgsign=false "$@"; }
git init -q -b main
git add -A
git commit -q -m base
base=$(git rev-parse HEAD)

identity() { grep '^AGE-SECRET-KEY-' "$work/keys/$1"; }

# findings JQ: JQ applied to the gitleaks report on base..HEAD.
findings() {
  gitleaks git --no-banner --redact --log-level error --exit-code 0 --config "$repo/.gitleaks.toml" \
    --log-opts="$base..HEAD" --report-format json --report-path "$work/report.json" "$repo"
  jq -r "$1" "$work/report.json"
}

# scan WHAT: commits what is staged and runs ci/private-scan.sh on base..HEAD.
# rules then lists the gitleaks rules that fire, one per line.
scan() {
  git commit -q -m "$1"
  rules=$(findings '[.[].RuleID] | unique | .[]')
  (cd "$repo" && bash ci/private-scan.sh "$base" HEAD) >"$work/scan.log" 2>&1
}
reset() { git reset -q --hard "$base"; }

# refused RULE WHAT: the scan refuses the staged files, and RULE fires. Another
# rule may fire too: generic-api-key flags the "# public key:" line of a whole
# age-keygen output.
refused() {
  if scan "$2"; then fail "private-scan passes $2"; fi
  grep -qF 'gitleaks found a token' "$work/scan.log" || fail "private-scan refuses $2 for another cause: $(<"$work/scan.log")"
  grep -qxF -- "$1" <<<"$rules" || fail "gitleaks flags $2 with the rules \"$rules\", not $1"
  reset
}
# passed WHAT: the scan passes the staged files, and no rule fires.
passed() {
  scan "$1" || fail "private-scan refuses $1: $(<"$work/scan.log")"
  [[ -z $rules ]] || fail "gitleaks flags $1 with $rules"
  reset
}

mkdir -p "$repo/notes"
identity hybrid >"$repo/notes/backup.txt"
git add -A
refused age-hybrid-secret-key "a hybrid identity in a renamed file"

cp "$work/keys/hybrid" "$repo/keys.txt"
git add -A
refused age-hybrid-secret-key "the whole output of age-keygen"

printf 'service:\n  identity: %s\n  key: |\n    # created: 2026-01-01\n    %s\n' "$(identity hybrid)" "$(identity stranger)" >"$repo/config.yaml"
git add -A
refused age-hybrid-secret-key "hybrid identities as YAML values"

mkdir -p "$repo/notes"
for i in $(seq 1 16); do age-keygen 2>/dev/null | grep '^AGE-SECRET-KEY-PQ-1' >"$repo/notes/key-$i.txt"; done
git add -A
if scan "16 hybrid identities"; then fail "private-scan passes 16 hybrid identities"; fi
found=$(findings '[.[].File] | unique | length')
[[ $found == 16 ]] || fail "gitleaks finds $found of 16 hybrid identities"
reset

identity classic >"$repo/classic.txt"
git add -A
refused age-secret-key "a classic identity, which the default rules catch"

printf 'creation_rules:\n  - path_regex: secrets/.*\\.yaml$\n    key_groups:\n      - age:\n          - %s\n' "$hybrid" >"$repo/.sops.yaml"
git add -A
passed "a hybrid recipient in .sops.yaml"

mkdir -p "$repo/secrets"
jq -n --arg key "$(identity hybrid)" '{IDENTITY: $key}' |
  sops encrypt --age "$hybrid" --filename-override s.yaml --input-type json --output-type yaml >"$repo/secrets/s.yaml"
git add -A
passed "a sops file that holds a hybrid identity"

printf 'A hybrid identity starts with AGE-SECRET-KEY-PQ-1 and holds 58 more characters.\n' >"$repo/README.md"
git add -A
passed "prose that names the identity format"
echo "hybrid-secrets: private-scan refuses hybrid and classic identities and passes recipients, sops files and prose"

touch "${out:?}"
