#!/usr/bin/env bash
# The flake check secrets-snapshot (ci/secrets-snapshot.nix): secrets-snapshot
# bundle and stage, and verify.nix in a flake evaluation, on synthetic keys and
# ciphertext made for this run. Every failure path must leave the host on what
# it had: no snapshot staged in part, none deleted, and no evaluation without
# the snapshot the lock names.
#
# Environment: RESOLVER (the secrets-snapshot program), SNAPSHOT (the
# secrets-snapshot directory, whose default.nix the synthetic flake imports),
# SCHEMA (the schema they read), INPUT_LIB (scripts/lib/secrets-input.sh),
# RESOLVER_OWN_PATH=1 when RESOLVER is the built
# wrapper that sets its own PATH. The test itself runs age, age-keygen, sops,
# jq, flock, tar and nix from PATH; the program brings its own tools.
set -euo pipefail
export LC_ALL=C
: "${RESOLVER:?}" "${SNAPSHOT:?}" "${SCHEMA:?}" "${INPUT_LIB:?}"

T=$(mktemp -d "${TMPDIR:-/tmp}/secrets-snapshot-test.XXXXXX")
export HOME=$T/home XDG_CONFIG_HOME=$T/home/.config XDG_CACHE_HOME=$T/home/.cache
mkdir -p "$HOME"
unset SOPS_AGE_KEY_FILE SOPS_AGE_KEY SOPS_AGE_SSH_PRIVATE_KEY_FILE
export NIX_CONFIG='experimental-features = nix-command flakes
use-registries = false
flake-registry =
warn-dirty = false'
store="local?root=$T/nix"
# Background processes this test starts and has not reaped yet. Each carries
# SECRETS_SNAPSHOT_TEST_RUN, so cleanup signals only a process of this run,
# never one that reused a PID.
export SECRETS_SNAPSHOT_TEST_RUN=$T
bg=()
forget() {
  local -a keep=()
  local pid
  for pid in "${bg[@]}"; do [[ $pid == "$1" ]] || keep+=("$pid"); done
  bg=("${keep[@]}")
}
owned() {
  [[ -r /proc/$1/environ ]] && grep -qzxF "SECRETS_SNAPSHOT_TEST_RUN=$T" "/proc/$1/environ"
}
cleanup() {
  local pid
  for pid in "${bg[@]}"; do
    if owned "$pid"; then kill "$pid" 2>/dev/null || true; fi
  done
  wait 2>/dev/null || true
  chmod -R u+w -- "$T" 2>/dev/null || true
  rm -rf -- "$T"
}
trap cleanup EXIT

checks=0
ok() {
  checks=$((checks + 1))
  printf 'ok %d - %s\n' "$checks" "$1"
}
die() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
# run CODE COMMAND...: the command must exit CODE; its output is in $T/out and $T/err.
run() {
  local want=$1 rc
  shift
  set +e
  "$@" >"$T/out" 2>"$T/err"
  rc=$?
  set -e
  if [[ $rc != "$want" ]]; then
    cat "$T/err" >&2
    die "expected exit $want, got $rc: $*"
  fi
}
# err_has TEXT: the last run's error output contains TEXT.
err_has() {
  grep -qF -- "$1" "$T/err" || {
    cat "$T/err" >&2
    die "the error output lacks: $1"
  }
}
# listing DIR: every path below DIR with its type and content hash. Modes are
# checked on their own, since a staged snapshot is read-only.
listing() {
  (cd "$1" && find . -printf '%p %y\n' | sort && find . -type f -exec sha256sum {} + | sort)
}
same() {
  cmp -s <(listing "$1") <(listing "$2")
}

echo "== synthetic keys and ciphertext"
K=$T/keys STORE=$T/store
mkdir -p "$K" "$STORE"
for name in admin host-a host-b server laptop outsider; do
  age-keygen -o "$K/$name.key" 2>/dev/null
  age-keygen -y "$K/$name.key" >"$K/$name.pub"
  [[ $(cat "$K/$name.pub") == age1pq1* ]] || die "age-keygen made a key that is not hybrid"
done
recipient() { cat "$K/$1.pub"; }
# Which host reads which file. laptop reads only the shared file.
cat >"$T/readers.json" <<'EOF'
{
  "host-a.yaml": ["host-a"],
  "host-b.yaml": ["host-b"],
  "server.yaml": ["server"],
  "server.json": ["server"],
  "workstations.yaml": ["host-a", "host-b"],
  "shared.yaml": ["host-a", "host-b", "server", "laptop"]
}
EOF
jq -n --argjson s "$SCHEMA" --slurpfile r "$T/readers.json" \
  --arg admin "$(recipient admin)" --arg a "$(recipient host-a)" --arg b "$(recipient host-b)" \
  --arg server "$(recipient server)" --arg laptop "$(recipient laptop)" \
  '{schema: $s, admins: [$admin], hosts: {"host-a": $a, "host-b": $b, server: $server, laptop: $laptop}, files: $r[0]}' \
  >"$T/policy.json"
# Extra sops options for encrypt, and extra tar options for forge below.
SOPS_EXTRA=() TAR_EXTRA=()
# encrypt FILE GENERATION [READER...]: synthetic ciphertext for the administrator
# and the readers (the policy's readers when none are given).
encrypt() {
  local file=$1 generation=$2 recipients
  shift 2
  local -a readers=("$@")
  ((${#readers[@]})) || mapfile -t readers < <(jq -r --arg f "$file" '.[$f][]' "${READERS:-$T/readers.json}")
  recipients=$(for r in admin "${readers[@]}"; do recipient "$r"; done | paste -sd,)
  if [[ $file == *.json ]]; then
    printf '{"token": "synthetic-%s-%s", "port": 8080}\n' "${file%.*}" "$generation" >"$T/plain.json"
    sops --config /dev/null encrypt "${SOPS_EXTRA[@]}" --age "$recipients" --input-type json --output-type json "$T/plain.json" >"$STORE/$file"
    rm "$T/plain.json"
    return
  fi
  printf '# synthetic comment\n#\ntoken: synthetic-%s-%s\nnote: synthetic test data, not a secret\n%s' \
    "${file%.*}" "$generation" "${PLAIN_EXTRA:-}" >"$T/plain.yaml"
  sops --config /dev/null encrypt "${SOPS_EXTRA[@]}" --age "$recipients" --input-type yaml --output-type yaml "$T/plain.yaml" >"$STORE/$file"
  rm "$T/plain.yaml"
}
for file in $(jq -r 'keys[]' "$T/readers.json"); do encrypt "$file" 1; done
grep -q '^#ENC\[AES256_GCM,' "$STORE/shared.yaml" || die "sops left the comment unencrypted"
# A bare # holds no text, so sops leaves it, and bundle below must accept it.
grep -qx '#' "$STORE/shared.yaml" || die "sops changed a bare #"
ok "synthetic hybrid keys and sops files"

echo "== bundle: per-host mapping"
run 0 "$RESOLVER" bundle "$T/policy.json" "$STORE" "$T/r1"
R1=$T/r1
jq -e --argjson s "$SCHEMA" '.schema == $s and .kind == "live" and (.hosts | keys) == ["host-a", "host-b", "laptop", "server"]' "$R1/lock.json" >/dev/null ||
  die "the lock does not name the four hosts"
declare -A expect=(
  ["host-a"]=$'host-a.yaml\nshared.yaml\nworkstations.yaml'
  ["host-b"]=$'host-b.yaml\nshared.yaml\nworkstations.yaml'
  ["server"]=$'server.json\nserver.yaml\nshared.yaml'
  ["laptop"]='shared.yaml'
)
digest() { jq -r --arg h "$2" '.hosts[$h]' "$1/lock.json"; }
for host in host-a host-b server laptop; do
  d=$(digest "$R1" "$host")
  tarball=$R1/$host-$d.tar
  [[ -f $tarball ]] || die "no bundle for $host"
  mkdir "$T/x-$host"
  tar -C "$T/x-$host" -xf "$tarball"
  [[ $(sha256sum <"$T/x-$host/manifest.json" | cut -d' ' -f1) == "$d" ]] || die "the digest of $host is not its manifest's sha256"
  held=$(find "$T/x-$host/files" -mindepth 1 -printf '%P\n' | sort)
  [[ $held == "${expect[$host]}" ]] || die "the bundle of $host holds $(paste -sd' ' <<<"$held")"
  jq -e --arg h "$host" '.host == $h and .kind == "live"' "$T/x-$host/manifest.json" >/dev/null || die "the manifest of $host names another host"
  for file in "$T/x-$host"/files/*; do
    cmp -s "$file" "$STORE/${file##*/}" || die "${file##*/} in the bundle of $host differs from the store"
    SOPS_AGE_KEY_FILE=$K/$host.key sops decrypt "$file" >/dev/null 2>&1 || die "$host cannot read ${file##*/} from its bundle"
  done
done
[[ $(find "$R1" -mindepth 1 | wc -l) == 5 ]] || die "the bundle directory holds more than four bundles and the lock"
ok "each host's bundle holds exactly the files that name it, shared files byte-identical, readable with the host's key"
for host in host-a host-b server laptop; do
  for file in $(jq -r --arg h "$host" 'to_entries[] | select(.value | index($h) | not) | .key' "$T/readers.json"); do
    if SOPS_AGE_KEY_FILE=$K/$host.key sops decrypt "$STORE/$file" >/dev/null 2>&1; then die "$host can read $file"; fi
  done
done
ok "a host's key opens no file outside its bundle"

echo "== bundle: deterministic"
jq '{files: (.files | to_entries | reverse | from_entries), hosts: (.hosts | to_entries | reverse | from_entries), admins, schema}' \
  "$T/policy.json" >"$T/policy-reordered.json"
touch -d '2001-02-03 04:05:06' "$STORE"/*
(umask 077 && TZ=Pacific/Kiritimati "$RESOLVER" bundle "$T/policy-reordered.json" "$STORE" "$T/r1-again") >/dev/null
diff -r "$R1" "$T/r1-again" >/dev/null || die "a second bundle of the same inputs differs"
[[ $(cd "$R1" && find . -printf '%p %m\n' | sort) == $(cd "$T/r1-again" && find . -printf '%p %m\n' | sort) ]] ||
  die "a second bundle of the same inputs differs in mode"
ok "the same policy and store, reordered, under another umask, time zone and file times, give byte-identical bundles and lock"

# A run pauses after host-a's bundle, the first. Meanwhile the shared file gets
# other valid ciphertext and the policy drops a host. The run must still write
# what it read at its start, the same as R1.
cp -r "$STORE" "$T/store-live"
cp "$T/policy.json" "$T/policy-live.json"
mkdir "$T/pause"
SECRETS_SNAPSHOT_PAUSE_AT=after-first-host SECRETS_SNAPSHOT_PAUSE_DIR=$T/pause \
  "$RESOLVER" bundle "$T/policy-live.json" "$T/store-live" "$T/r1-during-edit" >"$T/pause/out" 2>&1 &
paused=$!
bg+=("$paused")
for _ in $(seq 300); do
  [[ -e $T/pause/reached ]] && break
  sleep 0.1
done
[[ -e $T/pause/reached ]] || die "the paused bundle never reached its pause: $(cat "$T/pause/out")"
STORE=$T/store-live encrypt shared.yaml 9
jq 'del(.hosts.laptop) | .files["shared.yaml"] -= ["laptop"]' "$T/policy.json" >"$T/policy-live.json"
touch "$T/pause/go"
wait "$paused" || die "the paused bundle failed: $(cat "$T/pause/out")"
forget "$paused"
diff -r "$R1" "$T/r1-during-edit" >/dev/null || die "a change to the store or policy during a bundle reached its output"
ok "a bundle reads the policy and every file once: edits made while it runs reach none of its bundles"

# While host-a changes its key, its files name the old and the new one.
age-keygen -pq=false -o "$K/host-a-old.key" 2>/dev/null
age-keygen -y "$K/host-a-old.key" >"$K/host-a-old.pub"
cp -r "$STORE" "$T/store-two-keys"
for file in host-a.yaml workstations.yaml shared.yaml; do
  mapfile -t readers < <(jq -r --arg f "$file" '.[$f][]' "$T/readers.json")
  STORE=$T/store-two-keys encrypt "$file" 1 host-a-old "${readers[@]}"
done
jq --arg old "$(recipient host-a-old)" '.hosts["host-a"] |= [$old, .]' "$T/policy.json" >"$T/policy-two-keys.json"
run 0 "$RESOLVER" bundle "$T/policy-two-keys.json" "$T/store-two-keys" "$T/two-keys"
mkdir "$T/x-two-keys"
tar -C "$T/x-two-keys" -xf "$T/two-keys/host-a-$(digest "$T/two-keys" host-a).tar"
for key in host-a-old host-a; do
  SOPS_AGE_KEY_FILE=$K/$key.key sops decrypt "$T/x-two-keys/files/shared.yaml" >/dev/null 2>&1 || die "$key cannot read shared.yaml"
done
ok "a host with two recipients gets files that each of its keys opens"

echo "== bundle: refusals"
refuse_bundle() {
  local why=$1 policy=$2 store=$3
  run 40 "$RESOLVER" bundle "$policy" "$store" "$T/refused"
  err_has "$why"
  [[ ! -e $T/refused ]] || die "a refused bundle left $T/refused"
  [[ -z $(find "$T" -maxdepth 1 -name '.bundle.*') ]] || die "a refused bundle left its temporary directory"
}
refuse_bundle "host-a.yaml has recipients other than" "$T/policy-two-keys.json" "$STORE"
refuse_bundle "host-a.yaml has recipients other than" "$T/policy.json" "$T/store-two-keys"
# A host has one recipient or two different ones, each a string that is not empty.
new=$(recipient host-a) old=$(recipient host-a-old)
# shellcheck disable=SC2016 # jq expands the names
for value in '[]' '[$old, [$new]]' '[$new]' '[$new, $new]' '[$old, $new, $other]' '""' '["", $new]' '[null, $new]' 'null' '{"a": $new}' '[[$old, $new]]'; do
  jq --arg new "$new" --arg old "$old" --arg other "$(recipient host-b)" ".hosts[\"host-a\"] = $value" "$T/policy.json" >"$T/policy-shape.json"
  refuse_bundle "is not a policy of schema" "$T/policy-shape.json" "$T/store-two-keys"
done
jq '.hosts["host-a"] += [.hosts["host-b"]]' "$T/policy-two-keys.json" >"$T/policy-shared-key.json"
refuse_bundle "share a recipient" "$T/policy-shared-key.json" "$T/store-two-keys"
cp -r "$STORE" "$T/store-extra-reader"
STORE=$T/store-extra-reader encrypt host-a.yaml 1 host-a host-b
refuse_bundle "host-a.yaml has recipients other than" "$T/policy.json" "$T/store-extra-reader"
cp -r "$STORE" "$T/store-missing-reader"
STORE=$T/store-missing-reader encrypt shared.yaml 1 host-a host-b server
refuse_bundle "shared.yaml has recipients other than" "$T/policy.json" "$T/store-missing-reader"
cp -r "$STORE" "$T/store-unlisted"
cp "$STORE/shared.yaml" "$T/store-unlisted/stray.yaml"
refuse_bundle "stray.yaml is in the store but not in the policy" "$T/policy.json" "$T/store-unlisted"
cp -r "$STORE" "$T/store-short"
rm "$T/store-short/server.yaml"
refuse_bundle "server.yaml is in the policy but not a regular file" "$T/policy.json" "$T/store-short"
cp -r "$STORE" "$T/store-plain"
printf 'token: plaintext\n' >"$T/store-plain/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext" "$T/policy.json" "$T/store-plain"
cp -r "$STORE" "$T/store-suffix"
STORE=$T/store-suffix PLAIN_EXTRA=$'extra_unencrypted: visible\n' encrypt host-b.yaml 1
grep -q '^extra_unencrypted: visible' "$T/store-suffix/host-b.yaml" || die "sops encrypted the _unencrypted key"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-suffix"
cp -r "$STORE" "$T/store-regex"
SOPS_EXTRA=(--encrypted-regex '^token$')
STORE=$T/store-regex encrypt host-b.yaml 1
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-regex"
cp -r "$STORE" "$T/store-json-regex"
STORE=$T/store-json-regex encrypt server.json 1
SOPS_EXTRA=()
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-json-regex"
cp -r "$STORE" "$T/store-comment"
printf '# a plaintext comment\n' >>"$T/store-comment/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-comment"
cp -r "$STORE" "$T/store-inline-comment"
sed -i 's/^\(token: ENC\[.*\]\)$/\1 # a plaintext comment/' "$T/store-inline-comment/host-b.yaml"
grep -q '# a plaintext comment$' "$T/store-inline-comment/host-b.yaml" || die "the inline comment was not added"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-inline-comment"
# Plaintext after or inside something that starts like an ENC token.
cp -r "$STORE" "$T/store-comment-tail"
sed -i '0,/^#ENC\[.*\]$/s//& visible-plaintext/' "$T/store-comment-tail/host-b.yaml"
grep -q '^#ENC\[.*\] visible-plaintext$' "$T/store-comment-tail/host-b.yaml" || die "the comment tail was not added"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-comment-tail"
# The same after the sops metadata, where yq reads no comment.
cp -r "$STORE" "$T/store-comment-tail-end"
printf '%s visible-plaintext\n' "$(grep -m1 '^#ENC\[.*\]$' "$STORE/host-b.yaml")" >>"$T/store-comment-tail-end/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-comment-tail-end"
cp -r "$STORE" "$T/store-marker-comment"
printf '#ENC[AES256_GCM,data:abc] visible-plaintext\n' >>"$T/store-marker-comment/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-marker-comment"
cp -r "$STORE" "$T/store-inline-marker"
sed -i 's/^\(token: ENC\[.*\]\)$/\1 #ENC[AES256_GCM,data:abc] visible-plaintext/' "$T/store-inline-marker/host-b.yaml"
grep -q '#ENC\[AES256_GCM,data:abc\] visible-plaintext$' "$T/store-inline-marker/host-b.yaml" || die "the inline marker was not added"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-inline-marker"
cp -r "$STORE" "$T/store-forged-value"
sed -i 's/^token: ENC\[.*\]$/token: ENC[AES256_GCM,data:abc, visible plaintext]/' "$T/store-forged-value/host-b.yaml"
grep -q '^token: ENC\[AES256_GCM,data:abc, visible plaintext\]$' "$T/store-forged-value/host-b.yaml" || die "the value was not forged"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-forged-value"
# Tokens with data not in groups of four, a short IV, and an IV or tag whose
# last character before the padding is not canonical.
n=0
for change in 's/,data:/,data:A/' 's/,iv:[A-Za-z0-9+/]/,iv:/' \
  's/[A-Za-z0-9+/]=,tag:/B=,tag:/' 's/[A-Za-z0-9+/]==,type:/B==,type:/'; do
  n=$((n + 1))
  cp -r "$STORE" "$T/store-token-$n"
  sed -i "$change" "$T/store-token-$n/host-b.yaml"
  ! cmp -s "$STORE/host-b.yaml" "$T/store-token-$n/host-b.yaml" || die "$change changed nothing"
  refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-token-$n"
done
# Data whose last character before = or == is not canonical, or not in whole
# groups of four.
n=0
for data in QUJ= QR== QUI; do
  n=$((n + 1))
  cp -r "$STORE" "$T/store-data-$n"
  jq --arg d "data:$data," '.port |= sub("data:[^,]*,"; $d)' "$STORE/server.json" >"$T/store-data-$n/server.json"
  grep -qF "data:$data," "$T/store-data-$n/server.json" || die "the data was not replaced with $data"
  refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-data-$n"
done
# A whole token followed by a newline.
cp -r "$STORE" "$T/store-json-newline"
jq '.token += "\n"' "$STORE/server.json" >"$T/store-json-newline/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-json-newline"
cp -r "$STORE" "$T/store-mac-newline"
jq '.sops.mac += "\n"' "$STORE/server.json" >"$T/store-mac-newline/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-mac-newline"
cp -r "$STORE" "$T/store-forged-mac"
jq '.sops.mac = "ENC[AES256_GCM,data:abc, visible plaintext]"' "$STORE/server.json" >"$T/store-forged-mac/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-forged-mac"
cp -r "$STORE" "$T/store-false"
{
  printf 'flag: false\nempty: null\n'
  cat "$STORE/host-b.yaml"
} >"$T/store-false/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-false"
cp -r "$STORE" "$T/store-json-false"
jq '.flag = false' "$STORE/server.json" >"$T/store-json-false/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-json-false"
cp -r "$STORE" "$T/store-json-null"
jq '.empty = null' "$STORE/server.json" >"$T/store-json-null/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-json-null"
cp -r "$STORE" "$T/store-two-docs"
{
  printf 'token: visible\n---\n'
  cat "$STORE/host-b.yaml"
} >"$T/store-two-docs/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-two-docs"
# Two documents that are each valid sops ciphertext for the right readers.
cp -r "$STORE" "$T/store-two-sops-docs"
{
  cat "$STORE/host-b.yaml"
  printf -- '---\n'
  cat "$STORE/host-b.yaml"
} >"$T/store-two-sops-docs/host-b.yaml"
refuse_bundle "host-b.yaml is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-two-sops-docs"
cp -r "$STORE" "$T/store-two-json"
{
  printf '{"token": "visible"}\n'
  cat "$STORE/server.json"
} >"$T/store-two-json/server.json"
refuse_bundle "server.json is not sops ciphertext with every value encrypted" "$T/policy.json" "$T/store-two-json"
cp -r "$STORE" "$T/store-env"
cp "$STORE/server.yaml" "$T/store-env/notes.env"
jq '.files["notes.env"] = ["server"]' "$T/policy.json" >"$T/policy-env.json"
refuse_bundle "notes.env is not sops ciphertext" "$T/policy-env.json" "$T/store-env"
jq '.files["shared.yaml"] += ["ghost"]' "$T/policy.json" >"$T/policy-ghost.json"
refuse_bundle "shared.yaml names ghost, which the policy does not list" "$T/policy-ghost.json" "$STORE"
jq '.hosts.laptop = .hosts.server' "$T/policy.json" >"$T/policy-shared-identity.json"
refuse_bundle "share a recipient" "$T/policy-shared-identity.json" "$STORE"
jq '.schema += 1' "$T/policy.json" >"$T/policy-schema.json"
refuse_bundle "is not a policy of schema $SCHEMA" "$T/policy-schema.json" "$STORE"
mkdir "$T/refused"
run 40 "$RESOLVER" bundle "$T/policy.json" "$STORE" "$T/refused"
[[ -z $(ls -A "$T/refused") ]] || die "bundle wrote into an existing directory"
rmdir "$T/refused"
ok "bundle refuses a reader set other than the policy's, a file outside the policy, a missing file, plaintext, a value left in plaintext by an _unencrypted key or an encrypted_regex in YAML or JSON, a plaintext false or null in YAML or JSON, a second YAML or JSON document, a plaintext comment on its own line or after a value, plaintext inside or after something shaped like an ENC token in a comment, a value or the mac field, a token of the wrong length, grouping or padding or with a final newline, an unsupported format, an unknown host, a shared identity, another schema and an existing output"

# The program brings every tool it runs: with an empty PATH it still bundles,
# still refuses plaintext and still stages. Only the built wrapper sets its own
# PATH, so a run of the bare script skips this.
if [[ ${RESOLVER_OWN_PATH:-} == 1 ]]; then
  run 0 env -i PATH=/var/empty "$RESOLVER" bundle "$T/policy.json" "$STORE" "$T/r1-bare-path"
  diff -r "$R1" "$T/r1-bare-path" >/dev/null || die "a bundle with an empty PATH differs"
  for refused in store-suffix store-false store-two-docs store-two-sops-docs store-comment store-inline-comment \
    store-comment-tail store-comment-tail-end store-marker-comment store-inline-marker store-forged-value \
    store-token-1 store-json-newline store-extra-reader; do
    run 40 env -i PATH=/var/empty "$RESOLVER" bundle "$T/policy.json" "$T/$refused" "$T/refused"
  done
  mkdir "$T/state-bare-path"
  run 0 env -i PATH=/var/empty "$RESOLVER" stage "$R1/lock.json" host-a "$R1" "$T/state-bare-path"
  ok "with an empty PATH the program still bundles, refuses each kind of plaintext and stages"
fi

echo "== bundle: host names that match its working entries"
# Hosts named like bundle's own working entries. Their keys are made here.
for name in capture work out; do
  age-keygen -o "$K/$name.key" 2>/dev/null
  age-keygen -y "$K/$name.key" >"$K/$name.pub"
done
mkdir "$T/store-names"
cat >"$T/readers-names.json" <<'EOF'
{ "capture.yaml": ["capture"], "both.yaml": ["work", "out"] }
EOF
for file in capture.yaml both.yaml; do
  STORE=$T/store-names READERS=$T/readers-names.json encrypt "$file" 1
done
jq -n --argjson s "$SCHEMA" --slurpfile r "$T/readers-names.json" --arg admin "$(recipient admin)" \
  --arg c "$(recipient capture)" --arg w "$(recipient work)" --arg o "$(recipient out)" \
  '{schema: $s, admins: [$admin], hosts: {capture: $c, work: $w, out: $o}, files: $r[0]}' >"$T/policy-names.json"
run 0 "$RESOLVER" bundle "$T/policy-names.json" "$T/store-names" "$T/r-names"
for host in capture work out; do
  mkdir "$T/x-names-$host"
  tar -C "$T/x-names-$host" -xf "$T/r-names/$host-$(digest "$T/r-names" "$host").tar"
  held=$(find "$T/x-names-$host/files" -mindepth 1 -printf '%P\n' | sort)
  want=$(jq -r --arg h "$host" 'to_entries[] | select(.value | index($h)) | .key' "$T/readers-names.json" | sort)
  [[ $held == "$want" ]] || die "the bundle of host $host holds $(paste -sd' ' <<<"$held")"
done
[[ $(find "$T/r-names" -mindepth 1 | wc -l) == 4 ]] || die "the bundle of hosts named like working entries holds other entries"
ok "hosts named capture, work and out get exactly their files"

echo "== stage: fresh, reuse, offline"
S=$T/state
mkdir "$S"
lock1=$R1/lock.json
inbox=$T/inbox
cp -r "$R1" "$inbox"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S"
staged=$(cat "$T/out")
d1=$(digest "$R1" host-a)
[[ $staged == "$S/snapshots/$d1" ]] || die "stage printed $staged"
same "$staged" "$T/x-host-a" || die "the staged snapshot differs from the bundle"
[[ -z $(find "$staged" -perm /222) ]] || die "the staged snapshot is writable"
run 0 "$RESOLVER" verify "$staged" host-a "$d1" live
run 2 "$RESOLVER" verify "$staged" host-a "$d1" "$SCHEMA" live
# The same files under a manifest of the next schema: verify uses its own.
cp -r "$T/x-host-a" "$T/schema-next"
jq -cjS '.schema += 1' "$T/x-host-a/manifest.json" >"$T/schema-next/manifest.json"
run 41 "$RESOLVER" verify "$T/schema-next" host-a "$(sha256sum <"$T/schema-next/manifest.json" | cut -d' ' -f1)" live
err_has "schema $SCHEMA"
ok "stage verifies, renames into STATE/snapshots/<digest> and leaves it read-only; verify checks against its own schema only"
cp -r "$staged" "$T/staged-before"
mv "$inbox" "$T/inbox-away"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S"
[[ $(cat "$T/out") == "$staged" ]] || die "a second stage printed another path"
same "$staged" "$T/staged-before" || die "a second stage changed the staged snapshot"
mv "$T/inbox-away" "$inbox"
run 0 env SECRETS_SNAPSHOT_SCHEMA=$((SCHEMA + 1)) "$RESOLVER" stage "$lock1" host-a "$inbox" "$S"
[[ $(cat "$T/out") == "$staged" ]] || die "a schema from the environment changed what stage reads"
ok "a second stage reuses the verified snapshot without the inbox, and the environment cannot change its schema"

echo "== stage: lock refusals"
before=$(listing "$S")
for case in 'schema:.schema += 1:has a schema other than' 'host:del(.hosts["host-a"]):names no snapshot for host-a' \
  'digest:.hosts["host-a"] = "abc":names a malformed digest' 'kind:del(.kind):names no kind'; do
  IFS=: read -r name filter why <<<"$case"
  jq "$filter" "$lock1" >"$T/lock-$name.json"
  run 41 "$RESOLVER" stage "$T/lock-$name.json" host-a "$inbox" "$S"
  err_has "$why"
done
printf 'not json' >"$T/lock-garbage.json"
run 41 "$RESOLVER" stage "$T/lock-garbage.json" host-a "$inbox" "$S"
run 41 "$RESOLVER" stage "$T/no-such-lock.json" host-a "$inbox" "$S"
[[ $(listing "$S") == "$before" ]] || die "a refused lock changed STATE"
ok "stage refuses a lock of another schema, without the host, with a malformed digest, without a kind, or unreadable, and changes nothing"

echo "== stage: delivery failures"
S2=$T/state2
mkdir "$S2"
run 0 "$RESOLVER" stage "$lock1" host-b "$inbox" "$S2"
keep_b=$(cat "$T/out")
cp -r "$keep_b" "$T/keep-b"
db=$(digest "$R1" host-b)
lock_other=$T/lock-other.json
# A lock that names a snapshot the inbox does not hold yet.
jq --arg d "$(printf 'x' | sha256sum | cut -d' ' -f1)" '.hosts["host-b"] = $d' "$lock1" >"$lock_other"
run 42 "$RESOLVER" stage "$lock_other" host-b "$inbox" "$S2"
err_has "has not been delivered"
run 43 "$RESOLVER" stage "$lock1" host-a "$T/no-inbox" "$S2"
mkdir "$T/locked-inbox"
cp "$inbox"/*.tar "$T/locked-inbox"
chmod 000 "$T/locked-inbox"
run 43 "$RESOLVER" stage "$lock1" host-a "$T/locked-inbox" "$S2"
chmod 700 "$T/locked-inbox"
chmod 000 "$T/locked-inbox/host-a-$(digest "$R1" host-a).tar"
run 43 "$RESOLVER" stage "$lock1" host-a "$T/locked-inbox" "$S2"
ok "a snapshot not delivered yet exits 42; an inbox or bundle the host cannot read (missing credentials) exits 43"
# bad_inbox NAME: a copy of the inbox where host-a's bundle is replaced by $T/bad.tar.
da=$(digest "$R1" host-a)
bad_inbox() {
  rm -rf "$T/inbox-$1"
  cp -r "$inbox" "$T/inbox-$1"
  cp "$T/bad.tar" "$T/inbox-$1/host-a-$da.tar"
}
expect_refused() {
  bad_inbox "$1"
  run 44 "$RESOLVER" stage "$lock1" host-a "$T/inbox-$1" "$S2"
  err_has "$2"
  [[ ! -e $S2/snapshots/$da ]] || die "the refused bundle ($1) was staged"
  [[ -z $(find "$S2/snapshots" -maxdepth 1 -name '.partial-*') ]] || die "the refused bundle ($1) left a partial directory"
  same "$keep_b" "$T/keep-b" || die "the refused bundle ($1) changed another staged snapshot"
}
head -c "$(($(stat -c %s "$inbox/host-a-$da.tar") / 2))" "$inbox/host-a-$da.tar" >"$T/bad.tar"
expect_refused truncated "is truncated"
cp "$inbox/host-b-$db.tar" "$T/bad.tar"
expect_refused other-host "does not match the digest"
# forge NAME WHY COMMAND...: host-a's bundle, unpacked into $F, changed by
# COMMAND and packed again with TAR_EXTRA, must be refused with WHY.
forge() {
  local name=$1 why=$2
  shift 2
  F=$T/forge-$name
  mkdir "$F"
  tar -C "$F" -xf "$inbox/host-a-$da.tar"
  "$@"
  tar --sort=name -C "$F" -cf "$T/bad.tar" "${TAR_EXTRA[@]}" manifest.json files
  expect_refused "$name" "$why"
}
tamper() { printf 'tampered\n' >>"$F/files/host-a.yaml"; }
add_stray() { printf 'stray\n' >"$F/files/stray.yaml"; }
add_link() { ln -s /etc/passwd "$F/files/link.yaml"; }
forge tampered-file "does not match the digest" tamper
forge extra-file "does not match the digest" add_stray
forge symlink "holds entries other than" add_link
TAR_EXTRA=(--transform 's|^files/host-a.yaml|../escape.yaml|')
forge escape "holds entries other than" true
TAR_EXTRA=()
[[ ! -e $S2/escape.yaml && ! -e $S2/snapshots/escape.yaml ]] || die "a bundle wrote outside its directory"
# A lock that wrongly names host-b's digest for host-a.
jq --arg d "$db" '.hosts["host-a"] = $d' "$lock1" >"$T/lock-crossed.json"
mkdir "$T/inbox-crossed"
cp "$inbox/host-b-$db.tar" "$T/inbox-crossed/host-a-$db.tar"
mkdir "$T/state-crossed"
run 44 "$RESOLVER" stage "$T/lock-crossed.json" host-a "$T/inbox-crossed" "$T/state-crossed"
err_has "was not made for host host-a"
[[ -z $(ls -A "$T/state-crossed/snapshots") ]] || die "the crossed bundle was staged"
# STATE already holds host-b's snapshot under that digest: it is not reused for host-a, and it stays.
run 41 "$RESOLVER" stage "$T/lock-crossed.json" host-a "$T/inbox-crossed" "$S2"
err_has "it stays in place"
same "$keep_b" "$T/keep-b" || die "the refused reuse changed host-b's snapshot"
ok "a truncated bundle, another host's bundle, a changed or extra file, a symlink and a path outside the bundle, and a lock that names another host's snapshot, exit 44, stage nothing and keep other snapshots"

echo "== stage: damaged staged copy"
S3=$T/state3
mkdir "$S3"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S3"
chmod u+w "$S3/snapshots/$da" "$S3/snapshots/$da/files" "$S3/snapshots/$da/files/shared.yaml"
printf 'flipped\n' >>"$S3/snapshots/$da/files/shared.yaml"
run 43 "$RESOLVER" stage "$lock1" host-a "$T/no-inbox" "$S3"
[[ ! -e $S3/snapshots/$da ]] || die "the damaged copy stayed in use"
[[ $(find "$S3/quarantine" -mindepth 1 -maxdepth 1 | wc -l) == 1 ]] || die "the damaged copy was not kept in quarantine"
grep -q flipped "$S3"/quarantine/*/files/shared.yaml || die "the quarantined copy is not the damaged one"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S3"
same "$S3/snapshots/$da" "$T/x-host-a" || die "the restaged snapshot differs from the bundle"
[[ -z $(find "$S3/snapshots/$da" -perm /222) ]] || die "the restaged snapshot is writable"
ok "a damaged staged copy is never used: offline it fails closed, it is kept in quarantine, and the next delivery restages it"

echo "== stage: interrupted runs"
# read_only DIR: nothing in DIR is writable.
read_only() {
  [[ -z $(find "$1" -perm /222 -print -quit) ]]
}
for point in after-copy after-verify after-rename; do
  S4=$T/state-cut-$point
  mkdir "$S4"
  run 137 env SECRETS_SNAPSHOT_CRASH_AT=$point "$RESOLVER" stage "$lock1" host-a "$inbox" "$S4"
  if [[ $point == after-rename ]]; then
    same "$S4/snapshots/$da" "$T/x-host-a" || die "the snapshot renamed before the stop is not complete"
    # The run stopped before it made the snapshot read-only, so the retry has work to do.
    ! read_only "$S4/snapshots/$da" || die "the stop after the rename came after the snapshot was made read-only"
    run 0 "$RESOLVER" stage "$lock1" host-a "$T/no-inbox" "$S4"
  else
    [[ ! -e $S4/snapshots/$da ]] || die "a stop $point left a snapshot under its final name"
    run 43 "$RESOLVER" stage "$lock1" host-a "$T/no-inbox" "$S4"
    [[ ! -e $S4/snapshots/$da ]] || die "an offline retry after a stop $point staged something"
    run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S4"
  fi
  [[ $(cat "$T/out") == "$S4/snapshots/$da" ]] || die "the retry after a stop $point printed another path"
  same "$S4/snapshots/$da" "$T/x-host-a" || die "the retry after a stop $point did not end with the verified snapshot"
  read_only "$S4/snapshots/$da" || die "the retry after a stop $point left the snapshot writable"
  [[ -z $(find "$S4/snapshots" -maxdepth 1 -name '.partial-*') ]] || die "the retry after a stop $point left a partial directory"
done
ok "a run stopped before the rename leaves no snapshot under its final name, one stopped after it a complete one; the next run, offline included, clears the partial copy and ends with a read-only snapshot"

echo "== stage: one writer at a time"
S5=$T/state5
mkdir "$S5"
(
  exec 9>>"$S5/lock"
  flock 9
  touch "$T/held"
  exec sleep 60
) &
holder=$!
bg+=("$holder")
for _ in $(seq 100); do
  [[ -e $T/held ]] && break
  sleep 0.1
done
[[ -e $T/held ]] || die "the lock holder did not start"
run 45 env SECRETS_SNAPSHOT_LOCK_SECONDS=1 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S5"
[[ -z $(ls -A "$S5/snapshots") ]] || die "a run without the lock staged something"
owned "$holder" || die "the lock holder is not this run's"
kill "$holder"
wait "$holder" 2>/dev/null || true
forget "$holder"
S6=$T/state6
mkdir "$S6"
pids=()
for i in 1 2 3 4; do
  "$RESOLVER" stage "$lock1" host-a "$inbox" "$S6" >"$T/par-$i" 2>"$T/par-$i.err" &
  pids+=($!)
  bg+=($!)
done
for i in 1 2 3 4; do
  wait "${pids[$((i - 1))]}" || die "parallel stage $i failed: $(cat "$T/par-$i.err")"
  forget "${pids[$((i - 1))]}"
  [[ $(cat "$T/par-$i") == "$S6/snapshots/$da" ]] || die "parallel stage $i printed another path"
done
same "$S6/snapshots/$da" "$T/x-host-a" || die "parallel stages left a different snapshot"
ok "a run that cannot take STATE/lock exits 45 and stages nothing; four parallel runs end with one verified snapshot"

echo "== stage: STATE"
run 46 "$RESOLVER" stage "$lock1" host-a "$inbox" relative/state
# Each names the root of the disposable test root (the build sandbox, or
# sandbox-run's private root), and must be refused before any write.
ln -s / "$T/root-link"
for root in / // /. /.. "$T/root-link/"; do
  run 46 "$RESOLVER" stage "$lock1" host-a "$inbox" "$root"
  err_has "other than /"
done
run 46 "$RESOLVER" stage "$lock1" host-a "$inbox" "$T/no-state"
ln -s "$S" "$T/state-link"
run 46 "$RESOLVER" stage "$lock1" host-a "$inbox" "$T/state-link"
mkdir "$T/state-ro"
chmod 555 "$T/state-ro"
run 46 "$RESOLVER" stage "$lock1" host-a "$inbox" "$T/state-ro"
ok "stage refuses a relative, missing, symlinked, unwritable or root STATE, the root also as //, /., /.. or a symlink to /"
S9=$T/state9
mkdir -p "$S9/snapshots"
chmod 555 "$S9/snapshots"
run 47 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S9"
err_has "cannot create a directory in"
chmod 755 "$S9/snapshots"
[[ -z $(ls -A "$S9/snapshots") ]] || die "a refused write left something in STATE/snapshots"
# A file size limit makes the local copy fail while the bundle stays readable.
run 47 bash -c 'ulimit -f 4; trap "" XFSZ; exec "$@"' _ "$RESOLVER" stage "$lock1" host-a "$inbox" "$S9"
err_has "cannot copy"
[[ -z $(ls -A "$S9/snapshots") ]] || die "a failed copy left something in STATE/snapshots"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S9"
ok "a write that fails in STATE exits 47, apart from an unreadable bundle (43), and leaves nothing behind"

echo "== evaluation through --override-input"
P=$T/public
mkdir -p "$P/snapshot-absent"
printf 'synthetic public placeholder\n' >"$P/snapshot-absent/ABSENT"
cp -r "$SNAPSHOT" "$P/secrets-snapshot"
printf 'application 1\n' >"$P/app"
jq -n '{"host-a": ["host-a.yaml", "workstations.yaml", "shared.yaml"], "host-b": ["host-b.yaml", "workstations.yaml", "shared.yaml"], server: ["server.yaml", "shared.yaml"], laptop: ["shared.yaml"]}' >"$P/needs.json"
cat >"$P/flake.nix" <<EOF
{
  inputs.secrets = {
    url = "path:./snapshot-absent";
    flake = false;
  };
  outputs =
    { secrets, ... }:
    let
      lock = builtins.fromJSON (builtins.readFile ./secrets-lock.json);
      needs = builtins.fromJSON (builtins.readFile ./needs.json);
      # The exported guard. It must need no pkgs.
      inherit (import ./secrets-snapshot { pkgs = throw "verify needs no pkgs"; }) verify;
      system =
        host:
        let
          snapshot = verify {
            inherit lock host;
            kind = "live";
            src = secrets;
            needs = needs.\${host};
          };
        in
        builtins.seq snapshot (derivation {
          name = "system-\${host}";
          system = "x86_64-linux";
          builder = "/bin/sh";
          args = [ "-c" "exit 1" ];
          inherit (snapshot) marker;
          secrets = builtins.attrValues snapshot.files;
          app = builtins.readFile ./app;
        });
    in
    {
      systems = builtins.mapAttrs (host: _: system host) needs;
      # A caller that tries to pass its own schema.
      withSchema =
        (verify {
          schema = $((SCHEMA + 1));
          inherit lock;
          host = "host-a";
          kind = "live";
          src = secrets;
        }).digest;
    };
}
EOF
# evaluate HOST [SNAPSHOT]: the drvPath of HOST's synthetic system.
evaluate() {
  local -a override=()
  [[ -z ${2:-} ]] || override=(--override-input secrets "path:$2")
  nix --store "$store" eval --raw --offline --no-write-lock-file "${override[@]}" "path:$P#systems.$1.drvPath"
}
cp "$lock1" "$P/secrets-lock.json"
run 1 evaluate host-a
err_has "no staged snapshot was supplied"
run 0 evaluate host-a "$staged"
drv1=$(cat "$T/out")
[[ $drv1 == */*-system-host-a.drv ]] || die "the evaluation printed $drv1"
run 0 nix --store "$store" derivation show "$drv1"
jq -e --arg d "$d1" '[.. | strings | select(. == "kind=live\nhost=host-a\ndigest=\($d)\n")] | length > 0' "$T/out" >/dev/null ||
  die "the system does not carry the marker with the digest"
ok "the public output refuses to evaluate without a snapshot, and with the staged one carries kind, host and digest"
run 1 nix --store "$store" eval --raw --offline --no-write-lock-file --override-input secrets "path:$staged" "path:$P#withSchema"
err_has "unexpected argument 'schema'"
run 1 evaluate host-a "$keep_b"
err_has "differs from"
mkdir -p "$T/x-host-a-extra/files"
cp -r "$T/x-host-a"/. "$T/x-host-a-extra"
printf 'stray\n' >"$T/x-host-a-extra/files/stray.yaml"
run 1 evaluate host-a "$T/x-host-a-extra"
err_has "its files differ from its manifest"
cp -r "$T/x-host-a" "$T/x-host-a-flipped"
chmod -R u+w "$T/x-host-a-flipped"
printf 'flipped\n' >>"$T/x-host-a-flipped/files/workstations.yaml"
run 1 evaluate host-a "$T/x-host-a-flipped"
err_has "files do not match their manifest hashes"
jq '.["host-a"] += ["missing.yaml"]' "$P/needs.json" >"$P/needs.new" && mv "$P/needs.new" "$P/needs.json"
run 1 evaluate host-a "$staged"
err_has "it lacks files the configuration reads"
jq '.["host-a"] -= ["missing.yaml"]' "$P/needs.json" >"$P/needs.new" && mv "$P/needs.new" "$P/needs.json"
jq '.schema += 1' "$lock1" >"$P/secrets-lock.json"
run 1 evaluate host-a "$staged"
err_has "this revision reads schema $SCHEMA"
"$RESOLVER" bundle --kind fixture "$T/policy.json" "$STORE" "$T/fixture" >/dev/null
cp "$T/fixture/lock.json" "$P/secrets-lock.json"
run 1 evaluate host-a "$staged"
err_has "the lock is of kind fixture"
S7=$T/state7
mkdir "$S7"
run 0 "$RESOLVER" stage "$T/fixture/lock.json" host-a "$T/fixture" "$S7"
fixture_snapshot=$(cat "$T/out")
jq --arg d "$(digest "$T/fixture" host-a)" '.hosts["host-a"] = $d' "$lock1" >"$P/secrets-lock.json"
run 1 evaluate host-a "$fixture_snapshot"
err_has "the snapshot is of kind fixture"
run 41 "$RESOLVER" stage "$P/secrets-lock.json" host-a "$T/fixture" "$S7"
err_has "was not made for host host-a and kind live"
mkdir "$T/state8"
run 44 "$RESOLVER" stage "$P/secrets-lock.json" host-a "$T/fixture" "$T/state8"
err_has "was not made for host host-a and kind live"
cp "$T/lock-crossed.json" "$P/secrets-lock.json"
run 1 evaluate host-a "$keep_b"
err_has "the snapshot was made for host-b"
ok "the exported verify takes no schema from its caller; evaluation refuses another host's snapshot, an extra or changed file, a missing needed file, another lock schema, a lock that names another host's snapshot and a fixture snapshot or lock"

echo "== a changed secret, the same code, then a rollback"
cp -r "$STORE" "$T/store2"
STORE=$T/store2 encrypt workstations.yaml 2
run 0 "$RESOLVER" bundle "$T/policy.json" "$T/store2" "$T/r2"
lock2=$T/r2/lock.json
d2=$(digest "$T/r2" host-a)
[[ $d2 != "$d1" && $(digest "$T/r2" host-b) != $(digest "$R1" host-b) ]] || die "a changed shared file left its readers' digests"
[[ $(digest "$T/r2" server) == $(digest "$R1" server) && $(digest "$T/r2" laptop) == $(digest "$R1" laptop) ]] ||
  die "a file server and laptop do not read changed their digests"
ok "a changed shared file changes the digests of exactly its readers"
cp "$T/r2"/*.tar "$inbox"
run 0 "$RESOLVER" stage "$lock2" host-a "$inbox" "$S"
staged2=$(cat "$T/out")
[[ $staged2 == "$S/snapshots/$d2" && $staged2 != "$staged" ]] || die "the second snapshot was staged at $staged2"
cp "$lock2" "$P/secrets-lock.json"
run 0 evaluate host-a "$staged2"
drv2=$(cat "$T/out")
[[ $drv2 != "$drv1" ]] || die "a changed secret left the system's derivation"
run 1 evaluate host-a "$staged"
err_has "differs from"
cp "$lock1" "$P/secrets-lock.json"
run 1 evaluate host-a "$staged2"
err_has "differs from"
ok "the new revision evaluates only with its own snapshot and changes the system; the old snapshot cannot pass for it, nor the new for the old"
same "$staged" "$T/staged-before" || die "staging the second snapshot touched the first"
mv "$inbox" "$T/inbox-gone"
run 0 "$RESOLVER" stage "$lock1" host-a "$inbox" "$S"
[[ $(cat "$T/out") == "$staged" ]] || die "the rollback staged another path"
run 0 evaluate host-a "$staged"
[[ $(cat "$T/out") == "$drv1" ]] || die "the rollback evaluated to another system"
run 0 "$RESOLVER" stage "$lock2" host-a "$inbox" "$S"
[[ $(cat "$T/out") == "$staged2" ]] || die "rolling forward again staged another path"
[[ $(ls "$S/snapshots") == $(printf '%s\n' "$d1" "$d2" | sort) ]] || die "STATE does not hold both snapshots"
ok "with the inbox gone, a rollback to the first revision reuses its staged snapshot and evaluates to the first system again; both snapshots stay"
mv "$T/inbox-gone" "$inbox"

echo "== scripts/lib/secrets-input.sh"
# shellcheck source=/dev/null
. "$INPUT_LIB"
# The layout of the input: one folder per host.
# shellcheck disable=SC2016 # Nix expands it
sed -i '0,/src = secrets;/s|src = secrets;|src = "${secrets}/${host}";|' "$P/flake.nix"
export SECRETS_SNAPSHOT_PROGRAM=$RESOLVER SECRETS_SNAPSHOT_INBOX=$inbox
# A store whose paths are real ones, as on a host: path:/nix/store/... of the
# store above exists only below its root.
export NIX_REMOTE=local NIX_STORE_DIR=$T/real/store NIX_STATE_DIR=$T/real/state NIX_LOG_DIR=$T/real/log
S10=$T/state10
mkdir "$S10"
SECRETS_INPUT=(stale)
secrets_input "$T/no-lock.json" host-a "$S10" || die "a revision without a lock needs no snapshot"
[[ ${#SECRETS_INPUT[@]} == 0 && -z $(ls -A "$S10") ]] || die "a revision without a lock got the arguments ${SECRETS_INPUT[*]}"
secrets_input "$lock1" host-a "$S10" || die "secrets_input failed"
run 0 nix eval --raw --offline --no-write-lock-file "${SECRETS_INPUT[@]}" "path:$P#systems.host-a.drvPath"
run 1 nix eval --raw --offline --no-write-lock-file "${SECRETS_INPUT[@]}" "path:$P#systems.host-b.drvPath"
err_has "no staged snapshot was supplied"
nix-store --gc >/dev/null 2>&1
run 0 nix eval --raw --offline --no-write-lock-file "${SECRETS_INPUT[@]}" "path:$P#systems.host-a.drvPath"
rc=0
SECRETS_SNAPSHOT_INBOX=$T/inbox-empty
mkdir "$SECRETS_SNAPSHOT_INBOX"
secrets_input "$lock2" host-a "$S10" 2>/dev/null || rc=$?
[[ $rc == 42 && ${#SECRETS_INPUT[@]} == 0 ]] || die "an undelivered snapshot returned $rc with the arguments ${SECRETS_INPUT[*]}"
ok "secrets_input gives nothing for a revision without a lock or bundle (42), and else one host's input, which survives a garbage collection"

echo "passed $checks checks"
