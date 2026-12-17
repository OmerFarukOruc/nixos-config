#!/usr/bin/env bash
# usage: scripts/make-secrets-fixtures.sh
# Writes ci/secrets-fixtures, the public synthetic secrets that CI evaluates
# every host with, from ci/secrets-fixtures.json, which names each file's hosts
# and keys. Run it in the dev shell after a change to that list. Every value is
# the word "fixture", encrypted to new keys that this script throws away, so a
# run changes every file.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh

spec=ci/secrets-fixtures.json
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir "$work/store" "$work/tree"

# Classic keys, because a hybrid recipient adds 2 KB to every file it opens.
recipient() { age-keygen -pq=false 2>/dev/null | sed -n 's/^# public key: //p'; }
admin=$(recipient)
policy=$(jq --arg admin "$admin" '{schema: 1, admins: [$admin], hosts: {}, files: map_values(.hosts)}' "$spec")
for host in $(jq -r '[.[].hosts[]] | unique[]' "$spec"); do
  policy=$(jq --arg host "$host" --arg key "$(recipient)" '.hosts[$host] = $key' <<<"$policy")
done
printf '%s\n' "$policy" >"$work/policy.json"
for name in $(jq -r 'keys[]' "$spec"); do
  readers=$(jq -r --arg name "$name" '[.admins[], .hosts[.files[$name][]]] | join(",")' "$work/policy.json")
  jq --arg name "$name" '.[$name].keys | map({key: ., value: "fixture"}) | from_entries' "$spec" |
    sops --config /dev/null encrypt --age "$readers" --filename-override "$name" --input-type json --output-type yaml >"$work/store/$name"
done
secrets_snapshot bundle --kind fixture "$work/policy.json" "$work/store" "$work/bundles"
jq . "$work/bundles/lock.json" >"$work/tree/lock.json"
for bundle in "$work"/bundles/*.tar; do
  host=${bundle##*/}
  host=${host%-*.tar}
  mkdir "$work/tree/$host"
  tar -C "$work/tree/$host" -xf "$bundle"
done
rm -rf -- "$SECRETS_FIXTURES"
cp -r --no-preserve=mode -- "$work/tree" "$SECRETS_FIXTURES"
