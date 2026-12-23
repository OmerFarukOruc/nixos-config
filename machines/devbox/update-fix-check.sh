#!/usr/bin/env bash
# usage: update-fix-check KIND INPUT ISSUE BASE TIP
# Run in a checkout of nixos-config. Prints one line for each change between
# the commits BASE and TIP that a run of update-fixer for the flake input INPUT
# may not make, and exits 1 when there is one, else 0. KIND is patch or eval,
# and ISSUE is the file with the warning that started the run. Every allowed
# path is read from BASE and ISSUE, so TIP cannot widen its own limits.
set -euo pipefail

usage='usage: update-fix-check KIND INPUT ISSUE BASE TIP'
kind=${1:?$usage} input=${2:?$usage} issue=${3:?$usage} base=${4:?$usage} tip=${5:?$usage}
case $kind in
  patch | eval) ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac

refused=0
refuse() {
  refused=1
  printf '%s\n' "$1"
}

# names PATH TEXT: whether PATH holds TEXT in BASE.
names() { git grep -qF -e "$2" "$base" -- ":(literal)$1"; }

lock_of() { git show "$1:flake.lock"; }

# Each root input whose lock differs, with everything below it, as its name, old
# and new source, old and new revision, and old and new ref, separated by the
# byte 1f. A source leaves out the ref, the revision and the version number in
# the resolved url of a tarball. Fails when TIP's lock has nodes of another
# shape.
moved_inputs() {
  jq -nr --slurpfile old <(lock_of "$base") --slurpfile new <(lock_of "$tip") '
    def tree($nodes): if type == "string" then
        $nodes[.] as $n | {locked: $n.locked, original: $n.original, flake: $n.flake,
          inputs: (($n.inputs // {}) | map_values(tree($nodes)))}
      else . end;
    def roots: .nodes as $nodes | $nodes[.root].inputs | map_values(tree($nodes));
    def source: if type != "object" then tojson else
        [(.original | {type, host, owner, repo, url, path, dir}),
          (.locked | {type, host, owner, repo, path, dir, url: (.type as $type | .url // ""
            | if $type == "tarball" then sub("[0-9]+(\\.[0-9]+)+(-[a-z]+(\\.[0-9]+)*)?"; "VERSION") else . end)})] | tojson end;
    def revision: if type != "object" then "" else .locked | .rev // .narHash // "" end;
    def ref: if type != "object" then "" else .original | .ref // .rev // "" end;
    if ($new | length) != 1 then error("not one value") else . end
    | ($old[0] | roots) as $a | ($new[0] | roots) as $b
    | ($a + $b | keys[]) | select($a[.] != $b[.])
    | [., ($a[.] | source), ($b[.] | source), ($a[.] | revision), ($b[.] | revision), ($a[.] | ref), ($b[.] | ref)] | join("\u001f")'
}

declare -A status=()
while IFS= read -r -d '' how && IFS= read -r -d '' path; do
  status[$path]=$how
done < <(git diff --no-renames --name-status -z "$base" "$tip")

moved=
release='^v[0-9]+(\.[0-9]+)*$'
if [[ ${status["flake.lock"]:-} != M ]]; then
  refuse "flake.lock: the commit does not move the input"
elif ! moves=$(moved_inputs 2>/dev/null); then
  refuse "flake.lock: the commit holds no valid lock file"
elif [[ -z $moves || $moves == *$'\n'* ]]; then
  refuse "flake.lock: the commit must move one input, and it moves $(cut -d $'\x1f' -f1 <<<"$moves" | paste -sd ' ')"
else
  IFS=$'\x1f' read -r moved old_source new_source old_revision new_revision old_ref new_ref <<<"$moves"
  [[ $old_source == "$new_source" ]] || refuse "flake.lock: the source of $moved changed"
  [[ $old_revision != "$new_revision" ]] || refuse "flake.lock: $moved stays at its revision"
  [[ $kind != eval || $moved == "$input" ]] || refuse "flake.lock: the commit moves $moved instead of $input"
  # Only scripts/update-release-tags.sh changes a ref, from one release to a newer one.
  if [[ $old_ref != "$new_ref" ]] && ! [[ $old_ref =~ $release && $new_ref =~ $release &&
    $(printf '%s\n' "$old_ref" "$new_ref" | sort -V | tail -n 1) == "$new_ref" ]]; then
    refuse "flake.lock: the ref of $moved changes, and only a release may move to a newer one"
  fi
fi

# url_change: prints the new url when BASE and TIP differ in flake.nix only by
# the value of the url line of the moved input, written as "NAME.url = " or as
# "url = " inside "NAME = {".
url_change() {
  local hunk line old new owner
  hunk=$(git diff --no-ext-diff --no-textconv -U0 "$base" "$tip" -- flake.nix | sed -n '/^@@/,$p')
  [[ $(wc -l <<<"$hunk") == 3 && $hunk =~ ^@@\ -([0-9]+)\ \+([0-9]+)\ @@ && ${BASH_REMATCH[1]} == "${BASH_REMATCH[2]}" ]] || return 1
  line=${BASH_REMATCH[1]}
  old=$(sed -n 's/^-//p' <<<"$hunk")
  new=$(sed -n 's/^+//p' <<<"$hunk")
  [[ $old == *'url = "'*'";' && ${old%%\"*} == "${new%%\"*}" && $new =~ ^[^\"]*\"([^\"]*)\"\;$ ]] || return 1
  owner=$(git show "$base:flake.nix" | awk -v line="$line" '
    { indent = match($0, /[^ ]/) - 1 }
    NR < line && /^ *[^ ]+ = \{$/ { name[indent] = $1 }
    NR == line {
      if ($1 == "url") { while (--indent >= 0) if (indent in name) { print name[indent]; exit } }
      else if ($1 ~ /^[A-Za-z0-9_-]+\.url$/) { sub(/\.url$/, "", $1); print $1 }
      exit
    }')
  [[ $owner == "$moved" ]] || return 1
  sed -E 's/^[^"]*"([^"]*)";$/\1/' <<<"$new"
}

if [[ -n ${status["flake.nix"]:-} ]]; then
  locked=$(lock_of "$tip" 2>/dev/null | jq -r --arg name "$moved" '
    .nodes[.nodes[.root].inputs[$name] | strings].original | select(.type == "github")
    | "github:\(.owner)/\(.repo)" + ((.ref // .rev) | if . then "/" + . else "" end)' 2>/dev/null) || locked=
  if ! url=$(url_change) || [[ -z $locked || $url != "$locked" ]]; then
    refuse "flake.nix: only the url of the moved input may change, to the one flake.lock holds"
  fi
fi

# names_any PATH TEXT...: whether PATH holds one of the texts in BASE.
names_any() {
  local path=$1 text
  shift
  for text; do
    if names "$path" "$text"; then return 0; fi
  done
  return 1
}

# drops_only PATH TEXT...: whether the change of PATH only takes out what holds
# one of the texts. Each removed line holds one, or is a comment or an empty
# line next to one in a .nix file. Each added line is such a removed line of its
# hunk with characters taken out.
drops_only() {
  local path=$1
  shift
  (($# > 0)) || return 1
  git diff --no-ext-diff --no-textconv -U0 "$base" "$tip" -- ":(literal)$path" |
    awk -v nix="$([[ $path != *.nix ]] || echo 1)" -v texts="$(printf '%s\n' "$@")" '
      function within(short, long, at, i) {
        for (i = 1; i <= length(short); i++) {
          at = index(long, substr(short, i, 1))
          if (!at) return 0
          long = substr(long, at + 1)
        }
        return 1
      }
      function holds(line, name, at) {
        while (name != "" && (at = index(line, name))) {
          if (substr(line, at - 1, at > 1) !~ /[A-Za-z0-9_-]/ && substr(line, at + length(name), 1) !~ /[A-Za-z0-9_-]/) return 1
          line = substr(line, at + 1)
        }
        return 0
      }
      BEGIN { count = split(texts, text, "\n") }
      /^@@/ { if (hunks++ && !named) bad = 1; named = 0; next }
      !hunks { next }
      { line = substr($0, 2) }
      /^-/ {
        for (i = 1; i <= count; i++) if (holds(line, text[i])) { removed[++named] = line; next }
        if (!nix || line !~ /^[ \t]*(#.*)?$/) bad = 1
      }
      /^\+/ {
        for (i = 1; i <= named; i++) if (within(line, removed[i])) next
        bad = 1
      }
      END { exit !(hunks && named && !bad) }'
}

# sources_without SKILL...: whether agents/skills/SOURCES.md only loses the
# SKILLs from its patch entries, "- NAME, NAME: TEXT", and the entries that then
# name none.
sources_without() {
  local path=agents/skills/SOURCES.md
  (($# > 0)) || return 1
  cmp -s <(git show "$base:$path" | awk -v names="$(printf '%s\n' "$@")" '
    BEGIN { count = split(names, name, "\n"); for (i = 1; i <= count; i++) gone[name[i]] = 1 }
    /^- [^:]*:/ {
      head = substr($0, 3, index($0, ":") - 3)
      kept = ""
      count = split(head, name, ", ")
      for (i = 1; i <= count; i++) if (!(name[i] in gone)) kept = kept (kept == "" ? "" : ", ") name[i]
      if (kept != "") print "- " kept substr($0, index($0, ":"))
      next
    }
    { print }') <(git show "$tip:$path")
}

# The patch at which each build log of the warning ends: a build stops at the
# first patch that fails. The triage section is a model's text and does not count.
declare -A broken=()
while IFS= read -r name; do
  broken[$name]=1
done < <(awk '
  /^## Triage/ { exit }
  /^Log of / { if (last != "") print last; last = "" }
  match($0, /^applying patch \/nix\/store\/[0-9a-z]+-[^\/ ]+\.patch$/) { last = $3; sub(/^\/nix\/store\/[0-9a-z]+-/, "", last) }
  END { if (last != "") print last }' "$issue" | sort -u)

# What the commit removes: the broken patches it deletes, those that a .nix file
# fetches, and the overlays that name one. Other files may change only where
# they name something removed.
gone=()
skills=()
checks=()
for name in "${!broken[@]}"; do
  held=$(git ls-tree -r --name-only "$base" | awk -F / -v name="$name" '$NF == name')
  if [[ -z $held ]]; then
    ! git grep -qF -e "$name" "$base" -- '*.nix' || gone+=("$name")
  else
    while IFS= read -r path; do
      [[ ${status[$path]:-} == D ]] || continue
      gone+=("$name")
      [[ $path != home-manager/modules/agent-skills/patches/* ]] || skills+=("${name%.patch}")
    done <<<"$held"
  fi
done
for path in "${!status[@]}"; do
  if [[ $path == overlays/*.nix && ${status[$path]} == D ]] && names_any "$path" "${gone[@]}"; then
    name=$(basename "$path")
    gone+=("$name")
    checks+=("${name%.nix}")
  fi
done
# A guide in docs/ may change when it names one of these changed files by path.
code=()
for path in "${!status[@]}"; do
  case $path in
    flake.nix) ;;
    *.patch | *.nix) ((${#gone[@]} == 0)) || code+=("$path") ;;
  esac
done

allowed() {
  local path=$1 how=$2
  [[ $how == M || $how == D ]] || return 1
  if [[ $kind == patch ]]; then
    case $path in
      ci/canary.patch)
        [[ $how == M && -n ${broken["canary.patch"]:-} ]]
        return
        ;;
      ci/patches.nix)
        [[ $how == M ]] && drops_only "$path" "${checks[@]}"
        return
        ;;
      agents/skills/SOURCES.md)
        [[ $how == M ]] && sources_without "${skills[@]}"
        return
        ;;
    esac
  fi
  case $path in
    ci/* | scripts/* | .github/* | agents/* | .claude/* | machines/devbox/update-fix* | devenv.* | .envrc | */.envrc) return 1 ;;
  esac
  if [[ $kind == eval ]]; then
    [[ $how == M && $path == *.nix ]] && names "$path" "$input"
    return
  fi
  case $path in
    *.patch) [[ -n ${broken[$(basename "$path")]:-} ]] ;;
    overlays/*.nix) names_any "$path" "${gone[@]}" ;;
    *.nix) [[ $how == M ]] && drops_only "$path" "${gone[@]}" ;;
    docs/*.md) [[ $how == M ]] && names_any "$path" "${code[@]}" ;;
    *) return 1 ;;
  esac
}

while IFS= read -r -d '' path; do
  case $path in
    flake.lock | flake.nix) continue ;;
  esac
  allowed "$path" "${status[$path]}" || refuse "$path: this run may not change it"
done < <(((${#status[@]} == 0)) || printf '%s\0' "${!status[@]}" | sort -z)

exit "$refused"
