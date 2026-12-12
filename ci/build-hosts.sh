#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

nix=(nix)
if command -v heavy >/dev/null; then nix=(heavy nix); fi
if (($# == 0)); then
  names=$("${nix[@]}" eval --json .#nixosConfigurations --apply builtins.attrNames | jq -er '.[]')
  mapfile -t hosts <<<"$names"
else
  hosts=("$@")
fi
for host in "${hosts[@]}"; do
  echo "== $host"
  "${nix[@]}" build --no-link --print-out-paths ".#nixosConfigurations.$host.config.system.build.toplevel"
done
