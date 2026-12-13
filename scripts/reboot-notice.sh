#!/usr/bin/env bash
set -euo pipefail
state=/var/lib/nixos-upgrade
repo=OmerFarukOruc/nixos-config
host=${HOST:?}
episode=$(<"$state/reboot-episode")
title="$host: pending reboot after two busy nights ($episode)"
export GH_TOKEN
GH_TOKEN=$(gh-token generate --app-id "$(<"$APP_ID_FILE")" --key "$KEY_FILE" --token-only)
receipt=$state/reboot-issue
if [[ ! -s $receipt ]]; then
  existing=$(gh issue list -R "$repo" --state all --search "in:title $episode" --json title,url \
    --jq ".[] | select(.title == \"$title\") | .url")
  if [[ -z $existing ]]; then
    existing=$(gh issue create -R "$repo" --title "$title" --assignee "${repo%%/*}" \
      --body "The system has an update ready to boot. Automatic checks continue in the night window. Working and blocked sessions stay protected.")
  fi
  [[ $existing != *$'\n'* && $existing == "https://github.com/$repo/issues/"* && ${existing##*/} =~ ^[0-9]+$ ]]
  printf '%s\n' "${existing##*/}" >"$receipt.new"
  mv "$receipt.new" "$receipt"
fi
issue=$(<"$receipt")
[[ $issue =~ ^[0-9]+$ ]]
actual=$(gh issue view "$issue" -R "$repo" --json title --jq .title)
[[ $actual == "$title" ]]
