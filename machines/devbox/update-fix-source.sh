#!/usr/bin/env bash
# usage: update-fix-source BASE TIP
# Run in a checkout of nixos-config, for a commit that update-fix-check let
# pass. Checks where each entry of flake.lock in the commit TIP comes from that
# the commit BASE does not hold, at any depth: its revision is on the branch, or
# is the release, that the input follows, and a fresh download has the content
# hash that the entry claims. Prints one line for each entry that fails and exits
# 1 when there is one, 0 when there is none, and 2 when the upstream does not
# answer. It reads only the two lock files and never the Nix code of TIP.
set -euo pipefail

usage='usage: update-fix-source BASE TIP'
base=${1:?$usage} tip=${2:?$usage}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

refused=0
refuse() {
  refused=1
  printf 'flake.lock: %s %s\n' "$name" "$1"
}
unanswered=0
no_answer() {
  unanswered=1
  printf 'update-fix-source: %s: %s\n' "$name" "$1" >&2
}

git show "$base:flake.lock" >"$work/old.lock" && git show "$tip:flake.lock" >"$work/new.lock" || exit 2

# One line for each new entry, its fields separated by the byte 1f. An entry that
# no input leads to is refused before any download, because update-fix-check, which
# follows the inputs, never saw its source. An attribute that this script does not
# know could change what Nix downloads.
if ! jq -nr --slurpfile old "$work/old.lock" --slurpfile new "$work/new.lock" '
  def entries: .root as $root | .nodes | to_entries[] | select(.key != $root);
  def origin: [.value.locked, .value.original];
  def reached: .nodes as $nodes
    | {seen: [.root], next: [.root]}
    | until(.next == []; .seen as $seen
        | .next = ([.next[] | $nodes[.].inputs // {} | .[] | strings] | unique - $seen)
        | .seen += .next)
    | .seen;
  [$old[0] | entries | origin] as $held
  | $new[0] | if (.nodes | keys) - reached != [] then error("an entry that no input leads to") else . end
  | entries | select(origin as $o | any($held[]; . == $o) | not)
  | .key as $name | (.value.locked // {}) as $l | (.value.original // {}) as $o
  | ($l | keys - ["type", "owner", "repo", "url", "ref", "rev", "narHash", "lastModified", "revCount", "dir"] | join(" ")) as $unknown
  | [$name, $l.type, $l.owner, $l.repo, $l.url, $l.ref, $o.ref, $o.rev, $l.rev, $l.narHash, $unknown]
  | map(if . == null then "" elif type == "string" and all(explode[]; . > 31) then . else error("a value of another shape") end)
  | join("\u001f")' >"$work/entries" 2>/dev/null; then
  echo "flake.lock: the commit holds no valid lock file"
  exit 1
fi

word='^[A-Za-z0-9._-]+$'
branch='^[A-Za-z0-9._/-]+$'
commit='^[0-9a-f]{40}$'
release='^v[0-9]+(\.[0-9]+)*$'
link='^https://[A-Za-z0-9._~/%:@+-]+$'

# follows_github: whether the revision is on the branch that the input follows,
# or is its release. GitHub serves a commit of a fork under the name of the
# repository too, but compares it as ahead of the branch or not at all. Returns
# 1 when it is not and 2 when GitHub does not answer.
follows_github() {
  local answer
  if ! answer=$(gh api "repos/$owner/$repo/compare/${follows:-HEAD}...$rev?per_page=1" --jq .status 2>"$work/error"); then
    ! grep -q '(HTTP 404)' "$work/error" || return 1
    cat "$work/error" >&2
    return 2
  fi
  case $answer in
    identical) ;;
    behind) [[ ! $follows =~ $release ]] ;;
    ahead | diverged) return 1 ;;
    *) return 2 ;;
  esac
}

# follows_git: the same for a Git repository elsewhere.
follows_git() {
  rm -rf -- "$work/repository"
  git init -q --bare "$work/repository" &&
    git -C "$work/repository" fetch -q --no-tags "$url" "$ref" >&2 || return 2
  git -C "$work/repository" cat-file -e "$rev^{commit}" 2>/dev/null || return 1
  git -C "$work/repository" merge-base --is-ancestor "$rev" FETCH_HEAD || return $(($? == 1 ? 1 : 2))
}

while IFS=$'\x1f' read -r -u 3 name type owner repo url ref follows pinned rev hash unknown; do
  if [[ -n $unknown ]]; then
    refuse "has attributes that this check does not know: $unknown"
    continue
  fi
  if [[ -n $pinned && $pinned != "$rev" ]]; then
    refuse "moves to $rev, but is pinned to $pinned"
    continue
  fi
  rc=0
  case $type in
    github)
      if ! [[ $owner =~ $word && $repo =~ $word && $rev =~ $commit && -z $url$ref && (-z $follows || $follows =~ $branch) ]]; then
        refuse "names no commit of a GitHub repository"
        continue
      fi
      source=github:$owner/$repo/$rev
      follows_github || rc=$?
      ;;
    git)
      # Nix keeps the ref as the input wrote it, with or without refs/heads/.
      [[ -z $ref || $ref == refs/* ]] || ref=refs/heads/$ref
      if ! [[ $url =~ $link && $ref == refs/heads/?* && $ref =~ $branch && $rev =~ $commit ]]; then
        refuse "names no commit on a branch of a Git repository"
        continue
      fi
      source="git+$url?ref=$ref&rev=$rev"
      follows_git || rc=$?
      ;;
    tarball)
      if ! [[ $url =~ $link ]]; then
        refuse "names no plain https address"
        continue
      fi
      source=tarball+$url
      ;;
    *)
      refuse "has a source that this check does not know"
      continue
      ;;
  esac
  case $rc in
    0) ;;
    1)
      refuse "moves to $rev, which is not on ${follows:-the default branch} of its upstream"
      continue
      ;;
    *)
      no_answer "cannot tell whether $rev is on its branch"
      continue
      ;;
  esac
  # Given the claimed hash or a used cache, Nix could take content that is
  # already on this host for the download.
  rm -rf -- "$work/cache"
  if ! found=$(XDG_CACHE_HOME=$work/cache nix --extra-experimental-features 'nix-command flakes' flake prefetch --json "$source" </dev/null | jq -er .hash); then
    no_answer "cannot download $source"
  elif [[ $found != "$hash" ]]; then
    refuse "claims another content hash than a fresh download of $source has"
  fi
done 3<"$work/entries"

if ((refused)); then exit 1; fi
if ((unanswered)); then exit 2; fi
