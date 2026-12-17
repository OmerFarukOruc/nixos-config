#!/usr/bin/env bash
# The flake check public-ciphertext (ci/public-ciphertext.nix): ci/public-ciphertext.py
# on real throwaway repositories. Every key and file here is made for this run.
# It proves each refused kind (sops files, age files and keys, secrets-snapshot
# manifests and bundles), the ways around the check (a file added and removed in
# one push, a removed file coming back, a rename, a merge, a disguised name) and
# each allowed case (a listed file, a fixture, public look-alikes).
#
# Environment: GUARD (ci/public-ciphertext.py), RESOLVER (the secrets-snapshot
# program) and SCHEMA. age, age-keygen, sops, git, jq, tar, gzip, xz, zip and
# python3 come from PATH.
set -euo pipefail
shopt -s inherit_errexit
: "${GUARD:?}" "${RESOLVER:?}" "${SCHEMA:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/public-ciphertext-test.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
export HOME=$work/home
mkdir -p "$HOME" "$work/keys" "$work/samples"
for name in "${!SOPS_@}" "${!AGE_@}" "${!GIT_@}"; do
  unset "$name"
done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
umask 077

checks=0
fail() {
  echo "public-ciphertext: $*" >&2
  exit 1
}
ok() {
  checks=$((checks + 1))
  echo "ok $checks - $1"
}

# --- Synthetic material -----------------------------------------------------
keys=$work/keys samples=$work/samples
for name in pq classic admin host idle; do
  if [[ $name == classic ]]; then age-keygen -pq=false -o "$keys/$name" 2>/dev/null; else age-keygen -o "$keys/$name" 2>/dev/null; fi
done
pq=$(age-keygen -y "$keys/pq")
classic=$(age-keygen -y "$keys/classic")
[[ $pq == age1pq1* ]] || fail "age-keygen did not make a hybrid key"
grep -q '^AGE-SECRET-KEY-1' "$keys/classic" || fail "the classic key file holds no AGE-SECRET-KEY-1 line"

# enc TYPE OUT [OUTTYPE]: sops-encrypts a small plaintext of TYPE to the hybrid key.
enc() {
  local type=$1 out=$2 outtype=${3:-$1} plain=$samples/plain.$1
  case $type in
    yaml) printf 'token: synthetic\nnested:\n  count: 1\n' >"$plain" ;;
    json) printf '{"token": "synthetic", "count": 1}\n' >"$plain" ;;
    dotenv) printf 'TOKEN=synthetic\nCOUNT=1\n' >"$plain" ;;
    ini) printf '[section]\ntoken = synthetic\n' >"$plain" ;;
    binary) printf 'synthetic bytes\n' >"$plain" ;;
  esac
  sops --config /dev/null encrypt --age "$pq" --input-type "$type" --output-type "$outtype" "$plain" >"$out"
}
enc yaml "$samples/sops.yaml"
enc json "$samples/sops.json"
enc dotenv "$samples/sops.env"
enc ini "$samples/sops.ini"
enc binary "$samples/sops-binary.json" json
enc binary "$samples/sops-binary.yaml" yaml
age -r "$pq" -a -o "$samples/age.armor" "$samples/plain.binary" 2>/dev/null
age -r "$pq" -o "$samples/age.pq" "$samples/plain.binary" 2>/dev/null
age -r "$classic" -o "$samples/age.classic" "$samples/plain.binary"
grep -q '^AGE-SECRET-KEY-PQ-1' "$keys/pq" || fail "the hybrid key file holds no AGE-SECRET-KEY-PQ-1 line"
base64 "$samples/age.pq" >"$samples/age.pq.b64"
ssh-keygen -q -t ed25519 -N '' -C test -f "$samples/key.ssh"
ssh-keygen -q -m PEM -t ecdsa -N '' -C test -f "$samples/key.pem"
rm "$samples/key.ssh.pub" "$samples/key.pem.pub"

# Real snapshot bundles, live and fixture, from the program that makes them.
mkdir -p "$work/store"
sops --config /dev/null encrypt --age "$(age-keygen -y "$keys/admin"),$(age-keygen -y "$keys/host")" \
  --input-type yaml --output-type yaml "$samples/plain.yaml" >"$work/store/host.yaml"
jq -n --argjson schema "$SCHEMA" --arg admin "$(age-keygen -y "$keys/admin")" --arg host "$(age-keygen -y "$keys/host")" --arg idle "$(age-keygen -y "$keys/idle")" \
  '{schema: $schema, admins: [$admin], hosts: {box: $host, idle: $idle}, files: {"host.yaml": ["box"]}}' >"$work/policy.json"
for kind in live fixture; do
  "$RESOLVER" bundle --kind "$kind" "$work/policy.json" "$work/store" "$work/$kind" >/dev/null
  cp "$work/$kind"/box-*.tar "$samples/bundle-$kind.tar"
  gzip -k "$samples/bundle-$kind.tar"
  tar -xOf "$samples/bundle-$kind.tar" manifest.json >"$samples/manifest-$kind.json"
done
# A host that reads no file still gets a snapshot, whose manifest lists none.
tar -xOf "$work/live"/idle-*.tar manifest.json >"$samples/manifest-live-empty.json"
jq -e '.kind == "live" and .files == {}' "$samples/manifest-live-empty.json" >/dev/null || fail "the program made no live manifest without files"
cp "$work/live/lock.json" "$samples/lock.json"
jq -e '.kind == "live"' "$samples/manifest-live.json" >/dev/null || fail "the live bundle holds no live manifest"
jq -e '.kind == "fixture"' "$samples/manifest-fixture.json" >/dev/null || fail "the fixture bundle holds no fixture manifest"

# --- A repository that holds the guard and a list ---------------------------
repo=$work/repo
mkdir -p "$repo/ci" "$repo/secrets" "$repo/docs"
cp "$GUARD" "$repo/ci/public-ciphertext.py"
cat >"$repo/ci/public-ciphertext-allow.txt" <<'EOF'
# test list
existing secrets/kept.yaml
fixture ci/fixtures/
EOF
cp "$samples/sops.yaml" "$repo/secrets/kept.yaml"
printf '# Notes\nA sops file holds ENC[AES256_GCM,data:...] values. age armor starts with\n-----BEGIN AGE ENCRYPTED FILE-----\nand a key with AGE-SECRET-KEY-1 and more characters.\n' >"$repo/docs/prose.md"
g() { command git -C "$repo" -c user.name=check -c user.email=check@example.invalid -c commit.gpgsign=false "$@"; }
g init -q -b main
g add -A
g commit -q -m base
base=$(g rev-parse HEAD)

commit() {
  g add -A
  g commit -q -m "$1"
}
reset() {
  g checkout -q -f main
  g reset -q --hard "$base"
  g clean -q -f -d
  local branch
  for branch in side rootless; do
    if g rev-parse -q --verify "refs/heads/$branch" >/dev/null; then g branch -q -D "$branch"; fi
  done
}
# guard ARG...: runs the repository's copy of the guard; its status is in
# status and its output in $work/out.
guard() {
  status=0
  (cd "$repo" && python3 -I ci/public-ciphertext.py "$@") >"$work/out" 2>&1 || status=$?
}
# refused WHAT TEXT...: the guard exits 1 on base..HEAD and names each TEXT.
refused() {
  local what=$1 text
  shift
  guard --base "$base" HEAD
  ((status == 1)) || fail "$what: the guard exits $status, not 1: $(<"$work/out")"
  for text in "$@"; do
    grep -qF -- "$text" "$work/out" || fail "$what: the guard output lacks '$text': $(<"$work/out")"
  done
}
passed() {
  guard --base "$base" HEAD
  ((status == 0)) || fail "$1: the guard exits $status, not 0: $(<"$work/out")"
}

passed "the base repository"
ok "the base repository passes: a listed sops file and prose that names the formats"

# --- Each refused kind, under a name that says nothing ----------------------
n=0
for case in \
  "sops YAML|sops.yaml|sops file" \
  "sops JSON|sops.json|sops file" \
  "sops dotenv|sops.env|sops file" \
  "sops INI|sops.ini|sops file" \
  "sops binary envelope as JSON|sops-binary.json|sops file" \
  "sops binary envelope as YAML|sops-binary.yaml|sops file" \
  "age armor|age.armor|age armor" \
  "binary age file, hybrid|age.pq|age file" \
  "binary age file, classic|age.classic|age file" \
  "hybrid age private key|../keys/pq|age private key" \
  "classic age private key|../keys/classic|age private key" \
  "OpenSSH private key|key.ssh|private key" \
  "PEM private key|key.pem|private key" \
  "base64 text of a binary age file|age.pq.b64|age file" \
  "live manifest of a host without files|manifest-live-empty.json|secrets-snapshot live manifest" \
  "live snapshot manifest|manifest-live.json|secrets-snapshot live manifest" \
  "fixture snapshot manifest outside ci/|manifest-fixture.json|secrets-snapshot fixture manifest" \
  "live snapshot bundle|bundle-live.tar|secrets-snapshot live bundle" \
  "fixture snapshot bundle outside ci/|bundle-fixture.tar|secrets-snapshot fixture bundle" \
  "gzip of a live snapshot bundle|bundle-live.tar.gz|secrets-snapshot live bundle"; do
  IFS='|' read -r what source label <<<"$case"
  n=$((n + 1))
  cp "$samples/$source" "$repo/docs/notes-$n.txt"
  commit "add $what"
  refused "$what" "docs/notes-$n.txt" "$label" "added by $(g rev-parse HEAD | cut -c1-12)"
  reset
  ok "refused: $what"
done

xz -k -c "$samples/bundle-live.tar" >"$repo/docs/notes.xz"
commit "xz bundle"
refused "xz of a live snapshot bundle" "secrets-snapshot live bundle"
reset
ok "refused: xz of a live snapshot bundle"

cp "$samples/sops.yaml" "$work/a.yaml"
(cd "$work" && zip -q "$repo/docs/notes.zip" a.yaml)
commit "zip of a sops file"
refused "zip of a sops file" "sops file"
reset
ok "refused: zip of a sops file"

# --- The ways around the check ----------------------------------------------
cp "$samples/sops.yaml" "$repo/secrets/new.yaml"
commit "a sops file in secrets/"
refused "a new file in secrets/" "secrets/new.yaml"
reset
ok "refused: a new sops file in secrets/, which the list does not name"

g mv secrets/kept.yaml secrets/moved.yaml
commit "rename a listed file"
refused "a rename of a listed file" "secrets/moved.yaml"
reset
ok "refused: a listed file renamed to another path"

cp "$samples/sops.yaml" "$repo/docs/once.txt"
commit "add"
added=$(g rev-parse HEAD)
g rm -q docs/once.txt
commit "remove"
refused "a file added in one commit and deleted in the next" "docs/once.txt" "added by ${added:0:12}"
guard --base "$added" HEAD
((status == 0)) || fail "a file that an earlier push already carried is refused again: $(<"$work/out")"
reset
ok "refused: a file added by one pushed commit and deleted by a later one; not refused once the first commit is the base"

g checkout -q -b side
cp "$samples/sops.yaml" "$repo/docs/side.txt"
commit "side"
g checkout -q main
printf 'x\n' >"$repo/docs/other.txt"
commit "other"
g merge -q --no-ff -m merge side
refused "a merge" "docs/side.txt"
reset
ok "refused: a file that arrives with a merge"

g rm -q secrets/kept.yaml
sed -i '/^existing /d' "$repo/ci/public-ciphertext-allow.txt"
commit "drop the listed file and its entry"
passed "dropping the file and its entry"
gone=$(g rev-parse HEAD)
mkdir -p "$repo/secrets"
cp "$samples/sops.yaml" "$repo/secrets/kept.yaml"
printf 'existing secrets/kept.yaml\n' >>"$repo/ci/public-ciphertext-allow.txt"
commit "bring it back"
guard --base "$gone" HEAD
((status == 1)) || fail "a removed listed file came back and the guard exits $status: $(<"$work/out")"
grep -qF 'secrets/kept.yaml' "$work/out" || fail "the re-added file is not named: $(<"$work/out")"
reset
ok "allowed: a file and its entry dropped together"
ok "refused: a removed listed file that returns with its entry restored"

# An entry whose file is gone.
g rm -q secrets/kept.yaml
commit "drop the file, keep the entry"
refused "a stale entry" "lists secrets/kept.yaml"
reset
ok "refused: an entry whose file is gone"

# Both leave in one commit and return in the next, within one push.
g rm -q secrets/kept.yaml
sed -i '/^existing /d' "$repo/ci/public-ciphertext-allow.txt"
commit "drop both"
mkdir -p "$repo/secrets"
cp "$samples/sops.yaml" "$repo/secrets/kept.yaml"
printf 'existing secrets/kept.yaml\n' >>"$repo/ci/public-ciphertext-allow.txt"
commit "restore both"
refused "a path that leaves and returns in one push" "secrets/kept.yaml" "added by $(g rev-parse HEAD | cut -c1-12)"
reset
ok "refused: a listed file and its entry that leave and return within one push"

# A listed path excuses sops ciphertext only.
cp "$samples/age.armor" "$repo/secrets/kept.yaml"
commit "a lone age armor file in a listed file"
refused "a listed file that holds no sops token" "secrets/kept.yaml" "age armor"
reset
cp "$keys/pq" "$repo/secrets/kept.yaml"
commit "an age key in a listed file"
refused "a listed file that holds an age key" "secrets/kept.yaml" "age private key"
reset
cp "$samples/sops.yaml" "$repo/docs/prose.md"
printf 'existing docs/prose.md\n' >>"$repo/ci/public-ciphertext-allow.txt"
commit "ciphertext in a tracked file with a new entry"
refused "a tracked file that gains ciphertext and its own entry" "docs/prose.md"
reset
ok "refused: a listed file that holds anything but sops ciphertext, and an entry added together with its ciphertext"

# The first push of the list: its parent has none, so the commit's own list counts.
g rm -q ci/public-ciphertext-allow.txt
commit "no list"
nolist=$(g rev-parse HEAD)
g checkout -q "$base" -- ci/public-ciphertext-allow.txt
commit "the list arrives"
guard --base "$nolist" HEAD
((status == 0)) || fail "the first push of the list is refused: $(<"$work/out")"
cp "$samples/sops.yaml" "$repo/secrets/new.yaml"
commit "a new file"
guard --base "$nolist" HEAD
((status == 1)) || fail "a new file after the list arrived is not refused: $(<"$work/out")"
reset
ok "allowed: the commit that introduces the list excuses the files it names; refused: a new file after it"

# A history with its own root commit, merged: the files of the root commit count.
g checkout -q --orphan rootless
g rm -rf -q --cached . >/dev/null
find "$repo" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
mkdir -p "$repo/docs"
cp "$samples/sops.yaml" "$repo/docs/orphan.txt"
commit "root"
root=$(g rev-parse HEAD)
g rm -q docs/orphan.txt
commit "remove"
g checkout -q main
g merge -q --allow-unrelated-histories --no-ff -m merge rootless
refused "an unrelated root history that adds and removes a file" "docs/orphan.txt" "added by ${root:0:12}"
reset
ok "refused: a file that a merged root commit adds and a later commit removes"

# Inspection that cannot finish is a finding, not a pass.
cp "$samples/sops.yaml" "$work/layer"
for depth in 1 2 3 4 5; do
  gzip -c "$work/layer" >"$work/layer.gz"
  mv "$work/layer.gz" "$work/layer"
  cp "$work/layer" "$work/nested-$depth.gz"
done
cp "$work/nested-4.gz" "$repo/docs/four.gz"
commit "four layers"
refused "four nested layers" "docs/four.gz" "sops file"
reset
cp "$work/nested-5.gz" "$repo/docs/five.gz"
commit "five layers"
refused "five nested layers" "docs/five.gz" "uninspectable archive"
reset
mkdir -p "$repo/ci/fixtures"
cp "$work/nested-5.gz" "$repo/ci/fixtures/five.gz"
commit "five layers in a fixture folder"
refused "five nested layers in a fixture folder" "ci/fixtures/five.gz" "uninspectable archive"
reset
ok "refused: archives nested too deep to read, also in a fixture folder; four layers are read"

# The unpacking limit, tried with a small one in the guard's own reader: an
# archive member or stream of exactly the limit is read, one byte more is not.
python3 -I - "$GUARD" <<'PY' || fail "the unpacking limit is off"
import gzip, importlib.util, io, sys, tarfile, zipfile

spec = importlib.util.spec_from_file_location("guard", sys.argv[1])
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)
guard.LIMIT = 64


def zipped(size):
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("m", b"x" * size)
    return out.getvalue()


def tarred(size):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w") as archive:
        info = tarfile.TarInfo("m")
        info.size = size
        archive.addfile(info, io.BytesIO(b"x" * size))
    return out.getvalue()


for name, make in (("zip", zipped), ("tar", tarred), ("gzip", lambda n: gzip.compress(b"x" * n))):
    assert not guard.classify(make(64)), name + " at the limit"
    assert any(l.startswith("uninspectable") for l in guard.classify(make(65))), name + " over the limit"
PY
ok "a zip, tar and gzip member of exactly the limit is read; one byte more is refused"

# A symlink is stored as a blob that holds its target text.
# Built in two parts, so that this file holds no whole token for the guard to find.
token='ENC[AES256_GCM,data:abcd,'
token+='iv:abcd,tag:abcd,type:str]'
ln -s "$token" "$repo/docs/link"
commit "a link whose target text is a sops token"
refused "a symlink that holds ciphertext" "docs/link" "sops file"
reset
ok "refused: a symlink blob that holds ciphertext"

cp "$samples/sops.yaml" "$repo/docs/tree.txt"
commit "tree only"
guard HEAD
((status == 1)) || fail "without a base the guard exits $status on a tree that holds a sops file: $(<"$work/out")"
reset
guard HEAD
((status == 0)) || fail "without a base the guard refuses the clean tree: $(<"$work/out")"
ok "without a base the guard reads the pushed tree"

guard --base 0000000000000000000000000000000000000001 HEAD
((status == 2)) || fail "a base that does not exist exits $status, not 2: $(<"$work/out")"
ok "a base that cannot be found is an error, not a tree-only check"

# A working copy without commits, as scripts/check.sh makes: the staged tree.
copy=$work/copy
mkdir -p "$copy"
(cd "$repo" && git ls-files -z | xargs -0 cp --parents -t "$copy")
command git -C "$copy" init -q
command git -C "$copy" add -A
(cd "$copy" && python3 -I ci/public-ciphertext.py "$(command git write-tree)") >"$work/out" 2>&1 || fail "a clean copy without commits is refused: $(<"$work/out")"
cp "$samples/sops.yaml" "$copy/docs/staged.txt"
command git -C "$copy" add -A
status=0
(cd "$copy" && python3 -I ci/public-ciphertext.py "$(command git write-tree)") >"$work/out" 2>&1 || status=$?
((status == 1)) || fail "a staged sops file in a copy without commits exits $status: $(<"$work/out")"
grep -qF docs/staged.txt "$work/out" || fail "the staged sops file is not named: $(<"$work/out")"
rm -rf "$copy"
ok "a working copy without commits is checked by its staged tree"

printf 'fixture ci/\n' >>"$repo/ci/public-ciphertext-allow.txt"
commit "a fixture rule for all of ci/"
guard --base "$base" HEAD
((status == 2)) || fail "a fixture rule for the whole of ci/ exits $status, not 2"
reset
printf 'existing secrets/\n' >>"$repo/ci/public-ciphertext-allow.txt"
commit "a folder as an existing entry"
guard --base "$base" HEAD
((status == 2)) || fail "an existing entry that is a folder exits $status, not 2"
reset
ok "the list refuses a fixture rule for all of ci/ and a folder of existing files"

# --- Each allowed case ------------------------------------------------------
enc yaml "$repo/secrets/kept.yaml"
commit "edit the listed file"
passed "an edit of a listed file"
reset
ok "allowed: a listed file with new ciphertext"

mkdir -p "$repo/ci/fixtures"
cp "$samples/sops.yaml" "$repo/ci/fixtures/a.yaml"
cp "$keys/pq" "$repo/ci/fixtures/key.txt"
cp "$samples/age.armor" "$repo/ci/fixtures/b.age"
cp "$samples/bundle-fixture.tar" "$repo/ci/fixtures/bundle.tar"
cp "$samples/manifest-fixture.json" "$repo/ci/fixtures/manifest.json"
commit "fixtures"
passed "fixtures"
reset
ok "allowed: sops, age, key, fixture bundle and fixture manifest files in a listed fixture folder"

mkdir -p "$repo/ci/fixtures"
cp "$samples/manifest-live.json" "$repo/ci/fixtures/live.json"
commit "live manifest as fixture"
refused "a live manifest in a fixture folder" "ci/fixtures/live.json" "never covers a live snapshot"
reset
mkdir -p "$repo/ci/fixtures"
cp "$samples/bundle-live.tar" "$repo/ci/fixtures/live.tar"
commit "live bundle as fixture"
refused "a live bundle in a fixture folder" "ci/fixtures/live.tar" "never covers a live snapshot"
reset
mkdir -p "$repo/ci/elsewhere"
cp "$samples/sops.yaml" "$repo/ci/elsewhere/a.yaml"
commit "sops outside the fixture folder"
refused "a sops file next to the fixture folder" "ci/elsewhere/a.yaml"
reset
ok "refused: live snapshots in a fixture folder, and any other folder of ci/"

cp "$samples/lock.json" "$repo/docs/lock.json"
printf 'creation_rules:\n  - path_regex: secrets/.*\\.yaml$\n    key_groups:\n      - age:\n          - %s\n' "$pq" >"$repo/.sops.yaml"
printf 'plain: value\nsops: is a tool\n' >"$repo/docs/plain.yaml"
printf 'age-encryption.org/v1 is the header of an age file\n' >"$repo/docs/header.txt"
printf '{"files": {"a": "not a hash"}, "host": "x", "kind": "live", "schema": 1}\n' >"$repo/docs/almost.json"
printf '{"files": {}, "host": "x", "kind": "live", "schema": 1, "note": "one key too many"}\n' >"$repo/docs/generic.json"
printf 'The armor line -----BEGIN AGE ENCRYPTED FILE-----\nfollows with ordinarywordsandmoreordinarywords here.\n-----BEGIN PRIVATE KEY----- opens a PEM key.\n' >"$repo/docs/armor-prose.md"
ln -s ../README.md "$repo/docs/readme-link"
head -c 4096 /dev/urandom >"$repo/docs/random.bin"
commit "public look-alikes"
passed "public look-alikes"
reset
ok "allowed: the public lock, a recipient list, and prose, JSON and bytes that only look like ciphertext"

echo "public-ciphertext: $checks checks passed"
touch "${out:-/dev/null}"
