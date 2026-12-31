#!/usr/bin/env bash
# usage: scripts/update-release-tags.sh [--except] [INPUT...]
# Moves flake inputs pinned to a GitHub release tag (github:owner/repo/v1.2.3)
# to that repository's newest release and locks them: every such input, only
# the INPUTs named, or with --except all but those. A tag is a v and digits
# separated by dots; an input pinned to a tag of another form, such as 1.2.3 or
# v1.2.3-rc1, stays where it is.
# Prints "input: old -> new" for each input it moved. An input whose release
# lookup or lock fails stays where it is.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap '[[ ! -e $work/flake.nix ]] || cp -- "$work/flake.nix" flake.nix; rm -rf -- "$work"' EXIT

except=false
if [[ ${1:-} == --except ]]; then
  except=true
  shift
fi
named=" $* "

version='^v[0-9]+(\.[0-9]+)*$'
pinned=$(jq -r --arg version "$version" '.nodes as $n | $n.root.inputs | to_entries[]
  | select(.value | type == "string") | $n[.value].original as $o
  | select($o.type == "github" and (($o.ref // "") | test($version)))
  | "\(.key) \($o.owner)/\($o.repo) \($o.ref)"' flake.lock)
[[ -n $pinned ]] || exit 0

# latest_release REPO: gh needs a login, which the agent of update-fixer lacks.
latest_release() {
  local tag
  if tag=$(gh api "repos/$1/releases/latest" --jq .tag_name 2>/dev/null); then
    echo "$tag"
  else
    curl -fsS --max-time 30 "https://api.github.com/repos/$1/releases/latest" | jq -er .tag_name
  fi
}

while read -r input repo tag; do
  if (($#)); then
    [[ $named == *" $input "* ]] && listed=true || listed=false
    [[ $listed != "$except" ]] || continue
  fi
  latest=$(latest_release "$repo") || continue
  # releases/latest can be a backport older than the pin, or an unversioned tag.
  [[ $latest =~ $version && $latest != "$tag" ]] || continue
  [[ $(printf '%s\n' "$tag" "$latest" | sort -V | tail -n 1) == "$latest" ]] || continue
  old="\"github:$repo/$tag\"" new="\"github:$repo/$latest\""
  grep -qF "$old" flake.nix || continue
  cp flake.nix "$work/flake.nix"
  sed -i "s|${old//./\\.}|$new|" flake.nix
  if nix flake update "$input"; then
    echo "$input: $tag -> $latest"
  else
    cp "$work/flake.nix" flake.nix
  fi
  rm -f "$work/flake.nix"
done <<<"$pinned"
