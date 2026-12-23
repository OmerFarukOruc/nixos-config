#!/usr/bin/env bash
# usage: scripts/update-app.sh NAME
# Moves pkgs/NAME.nix to the newest release its vendor publishes, and sets the
# hash from the vendor's checksum. The file names one source:
#   passthru.aptIndex     an APT Packages index that lists package NAME, or
#                         the package that passthru.aptPackage names. With a
#                         passthru.aptKeyring line, a keyring path relative
#                         to pkgs/, the script reads the index only through
#                         the suite's InRelease: it checks that file's
#                         signature against the keyring with gpgv, fetches
#                         the index by the SHA256 it lists and refuses a
#                         version below the current one, because InRelease
#                         carries no expiry date and an old signed copy
#                         would otherwise move the package down.
#   passthru.releaseFeed  an electron-builder latest-linux.yml feed
#   passthru.npmPackage   an npm package, at its latest dist-tag. With a
#                         pkgs/NAME/ folder, the package is a wrapper project
#                         there: the script rewrites its package.json and
#                         lockfile and sets npmDepsHash instead of hash.
#   passthru.githubRepo   OWNER/REPO, at its newest release tagged v and
#                         digits. The script sets the source hash and the
#                         hash of each set of locked dependencies the file
#                         names in a cargoHash, vendorHash or outputHash
#                         line, at any indentation, from one build that
#                         gives each of those lines its own placeholder.
#                         With a passthru.depsBun line that outputHash also
#                         changes with nixpkgs' bun, so the script learns it
#                         again when bun is not that version.
#                         With a passthru.releaseTagPrefix line, the release
#                         is tagged that prefix and a dated Proton version,
#                         such as cachyos-11.0-20261015-slr, and the hash
#                         comes from the .sha512sum file published beside the
#                         url's .tar.xz asset.
#   passthru.githubTags   OWNER/REPO, at its newest tag that is a v and digits,
#                         for a repository that tags a version without a
#                         GitHub release. The script sets the hashes as it
#                         does for passthru.githubRepo, without a
#                         passthru.releaseTagPrefix.
#   passthru.releasePointer  a release bucket whose latest file names the
#                         version. When the url lies under VERSION/, that
#                         folder's manifest.json holds the sha256 of each
#                         platform's binary, and the platform is the url's
#                         path segment after the version; otherwise the
#                         binary's sha256 is the first word of the url's
#                         .sha256 file. The script follows latest down as
#                         well as up, because the vendor withdraws a release
#                         by moving it back.
#   passthru.releaseChannel  a signed channel envelope of Linear's release
#                         bucket. The script checks its signature against
#                         pkgs/NAME/release-key.pem with openssl, checks that
#                         it is schema 1 and names the channel of the URL's
#                         file name, then takes the build ID (VERSION-BUILDID)
#                         and the sha256 of the artifact whose path is the
#                         url's file name. It follows the channel down as well
#                         as up, as Linear's install.sh does.
# A package whose url also embeds a build ID names it in a buildId line, and
# the script moves it to the build ID in the feed's URL for the new version.
# Prints the new version, or nothing when the package is already current or
# names no source.
# On a failure it exits non-zero and prints the problem as the last line on
# stderr; scripts/prepare-update.sh shows that line as a warning.
set -euo pipefail

name=${1:?usage: update-app.sh NAME}
root=$(cd "$(dirname "$0")/.." && pwd)
file=$root/pkgs/$name.nix

attr() { sed -n "s/^  $1 = \"\(.*\)\";$/\1/p" "$file"; }
url_for() {
  local url
  url=$(sed -n 's|^    url = "\(.*\)";$|\1|p' "$file")
  # shellcheck disable=SC2016 # the Nix ${version} and ${buildId}, not shell expansions
  url=${url//'${version}'/$1}
  # shellcheck disable=SC2016
  printf '%s\n' "${url//'${buildId}'/${2:-}}"
}
index=$(attr passthru.aptIndex)
package=$(attr passthru.aptPackage)
keyring=$(attr passthru.aptKeyring)
feed=$(attr passthru.releaseFeed)
npm=$(attr passthru.npmPackage)
github=$(attr passthru.githubRepo)
tags=$(attr passthru.githubTags)
repo=${github:-$tags}
pointer=$(attr passthru.releasePointer)
prefix=$(attr passthru.releaseTagPrefix)
channel=$(attr passthru.releaseChannel)
wrapper=$(dirname "$file")/$name
current=$(attr version)
build=$(attr buildId)
newbuild=
[[ -n $index$feed$npm$repo$pointer$channel ]] || exit 0
[[ -n $current ]] || {
  echo "$file names no version" >&2
  exit 1
}
# shellcheck disable=SC2016 # the Nix ${buildId}, not a shell expansion
if [[ -z $build ]] && grep -qF '${buildId}' "$file"; then
  echo "$file uses \${buildId} but has no buildId line" >&2
  exit 1
fi

if [[ -n $index ]]; then
  apt=$(mktemp -d)
  trap 'rm -rf -- "$apt"' EXIT
  if [[ -n $keyring ]]; then
    keyring=$(dirname "$file")/$keyring
    [[ -f $keyring ]] || {
      echo "$file names the keyring $keyring, which does not exist" >&2
      exit 1
    }
    dists='^(.*/dists/[^/]+)/(.+)$'
    [[ $index =~ $dists ]] || {
      echo "$index does not lie under dists/SUITE/" >&2
      exit 1
    }
    suite=${BASH_REMATCH[1]}
    member=${BASH_REMATCH[2]}
    curl -fsSL --max-time 20 --retry 2 -o "$apt/InRelease" "$suite/InRelease" || {
      echo "could not fetch $suite/InRelease" >&2
      exit 1
    }
    nix shell --inputs-from "$root" nixpkgs#gnupg -c gpgv --version >/dev/null || {
      echo "could not get gpgv from nixpkgs" >&2
      exit 1
    }
    # --output keeps only the signed text, so nothing outside the signature
    # reaches the parser.
    nix shell --inputs-from "$root" nixpkgs#gnupg -c \
      gpgv --homedir "$apt" --keyring "$keyring" --output "$apt/Release" "$apt/InRelease" 2>"$apt/gpgv.log" || {
        cat "$apt/gpgv.log" >&2
        echo "$suite/InRelease carries no valid signature from $keyring" >&2
        exit 1
      }
    signed=$(awk -v m="$member" '/^[^ ]/ { s = $1 == "SHA256:" } s && NF == 3 && $3 == m { print $1 }' "$apt/Release")
    [[ $signed =~ ^[0-9a-f]{64}$ ]] || {
      echo "$suite/InRelease lists no SHA256 for $member" >&2
      exit 1
    }
    # By hash, the index cannot change between the InRelease read and this one.
    source=$index
    grep -qx 'Acquire-By-Hash: yes' "$apt/Release" && source=$suite/${member%/*}/by-hash/SHA256/$signed
    curl -fsSL --max-time 20 --retry 2 -o "$apt/Packages" "$source" || {
      echo "could not fetch $source" >&2
      exit 1
    }
    [[ $(sha256sum "$apt/Packages" | cut -d ' ' -f 1) == "$signed" ]] || {
      echo "$source does not match the SHA256 that $suite/InRelease lists" >&2
      exit 1
    }
  else
    curl -fsSL --max-time 20 --retry 2 -o "$apt/Packages" "$index" || : >"$apt/Packages"
  fi
  entry=$(awk -v name="${package:-$name}" '/^Package:/ { p = $2 } /^Version:/ { v = $2 } /^SHA256:/ && p == name { print v, $2 }' "$apt/Packages" |
    sort -V | tail -n 1)
  rm -rf -- "$apt"
  trap - EXIT
  read -r latest sha <<<"$entry"
  [[ $sha =~ ^[0-9a-f]{64}$ ]] || sha=
  if [[ -n $latest && ! $latest =~ ^[0-9A-Za-z.+~-]+$ ]]; then
    echo "$index lists the version '$latest' for ${package:-$name}, which holds more than letters, digits and .+~-" >&2
    exit 1
  fi
  if [[ -n $keyring && -n $latest ]] && ! printf '%s\n' "$current" "$latest" | sort -V -C; then
    echo "$index lists ${package:-$name} $latest, below the current version $current" >&2
    exit 1
  fi
elif [[ -n $repo ]]; then
  if [[ -n $github ]]; then
    auth=()
    token=${GITHUB_TOKEN:-${GH_TOKEN:-}}
    [[ -n $token ]] && auth=(-H "Authorization: Bearer $token")
    pattern='^v[0-9][0-9.]*$'
    [[ -n $prefix ]] && pattern="^${prefix}[0-9]+\\.[0-9]+-[0-9]{8}(\\.[0-9]+)?(-slr)?\$"
    latest=$(curl -fsSL --max-time 20 --retry 2 "${auth[@]}" "https://api.github.com/repos/$github/releases?per_page=30" |
      jq -r --arg pattern "$pattern" --arg prefix "${prefix:-v}" '.[] | select(.draft | not) | select(.prerelease | not) | .tag_name | select(test($pattern)) | ltrimstr($prefix)' |
      sort -V | tail -n 1) || latest=
  else
    latest=$(GIT_TERMINAL_PROMPT=0 timeout 60 git ls-remote --tags --refs "https://github.com/$tags" |
      sed -nE 's|^[0-9a-f]+\trefs/tags/v([0-9][0-9.]*)$|\1|p' | sort -V | tail -n 1) || latest=
  fi
  if [[ -z $latest ]]; then
    sha=
  elif [[ -n $prefix ]]; then
    asset=$(url_for "$latest")
    hex=$(curl -fsSL --max-time 20 --retry 2 "${asset%.tar.xz}.sha512sum" | cut -d ' ' -f 1) || hex=
    sha=$([[ -n $hex ]] && nix hash convert --hash-algo sha512 --to sri "$hex") || sha=
  else
    sha=$(nix flake prefetch --json "https://github.com/$repo/archive/refs/tags/v$latest.tar.gz" | jq -r .hash) || sha=
  fi
elif [[ -n $pointer ]]; then
  latest=$(curl -fsSL --max-time 20 --retry 2 "$pointer/latest") || latest=
  [[ $latest =~ ^[0-9]+(\.[0-9]+)+$ ]] || latest=
  asset=$(url_for "$latest")
  if [[ -z $latest ]]; then
    sha=
  elif [[ $asset == "$pointer/$latest/"* ]]; then
    platform=${asset#"$pointer/$latest/"}
    platform=${platform%%/*}
    sha=$(curl -fsSL --max-time 20 --retry 2 "$pointer/$latest/manifest.json" |
      jq -r --arg p "$platform" '.platforms[$p].checksum // empty') || sha=
  else
    sha=$(curl -fsSL --max-time 20 --retry 2 "$asset.sha256" | awk 'NR == 1 { print $1 }') || sha=
  fi
  [[ $sha =~ ^[0-9a-f]{64}$ ]] || sha=
elif [[ -n $channel ]]; then
  command -v openssl >/dev/null || {
    echo "openssl is required to check $channel" >&2
    exit 1
  }
  envelope=$(curl -fsSL --max-time 20 --retry 2 "$channel") || envelope=
  latest=
  sha=
  if [[ -n $envelope ]]; then
    payload=$(jq -r '.payload // empty' <<<"$envelope" 2>/dev/null) || payload=
    signature=$(jq -r '.signature // empty' <<<"$envelope" 2>/dev/null) || signature=
    if [[ -z $payload || -z $signature ]] || ! base64 -d <<<"$payload" >/dev/null 2>&1 ||
      ! base64 -d <<<"$signature" >/dev/null 2>&1; then
      echo "$channel is not a signed envelope" >&2
      exit 1
    fi
    openssl dgst -sha256 -verify "$wrapper/release-key.pem" -signature <(base64 -d <<<"$signature") \
      <(base64 -d <<<"$payload") >/dev/null || {
        echo "$channel does not carry a valid signature of $wrapper/release-key.pem" >&2
        exit 1
      }
    wanted=${channel##*/}
    wanted=${wanted%.json}
    asset=$(url_for "" "")
    asset=${asset##*/}
    fields=$(base64 -d <<<"$payload" | jq -r --arg path "$asset" \
      '[(.schemaVersion | tostring), .channel // "", .release.buildId // "",
        (first(.release.artifacts[]? | select(.path == $path) | .sha256) // "")] | join("|")' 2>/dev/null) || fields=
    IFS='|' read -r schema signed id sha <<<"$fields"
    if [[ $schema != 1 ]]; then
      echo "$channel holds no manifest of schema 1" >&2
      exit 1
    elif [[ $signed != "$wanted" ]]; then
      echo "$channel carries the manifest of the channel '$signed', not '$wanted'" >&2
      exit 1
    elif [[ ! $sha =~ ^[0-9a-f]{64}$ ]]; then
      echo "$channel lists no sha256 for $asset" >&2
      exit 1
    elif [[ ! $id =~ ^([1-9][0-9]*\.[1-9][0-9]*)-([0-9a-f]{40})$ ]]; then
      echo "$channel names the build ID '$id', not VERSION-SHA40" >&2
      exit 1
    fi
    latest=${BASH_REMATCH[1]}
    newbuild=${BASH_REMATCH[2]}
  fi
elif [[ -n $npm ]]; then
  meta=$(curl -fsSL --max-time 20 --retry 2 "https://registry.npmjs.org/$npm") || meta=
  latest=$(jq -r '."dist-tags".latest // empty' <<<"$meta" 2>/dev/null) || latest=
  sha=$(jq -r --arg v "$latest" '.versions[$v].dist.integrity // empty' <<<"$meta" 2>/dev/null) || sha=
else
  yml=$(curl -fsSL --max-time 20 --retry 2 "$feed") || yml=
  latest=$(sed -n 's/^version: //p' <<<"$yml")
  sha=$(sed -n 's/^sha512: //p' <<<"$yml")
  path=$(sed -n 's/^path: //p' <<<"$yml")
  if [[ -n $build ]]; then
    url=$(awk -v path="$path" '$1 == "-" && $2 == "url:" { n = split($3, part, "/"); if (part[n] == path) { print $3; exit } }' <<<"$yml")
    segment='/[^/]*-([0-9]+)/'
    [[ $url =~ $segment ]] && newbuild=${BASH_REMATCH[1]}
    want=$(url_for "$latest" "$newbuild")
    if [[ -n $latest && -z $url ]]; then
      echo "$feed lists no URL for $path" >&2
      exit 1
    elif [[ -n $latest && $url != "$want" ]]; then
      echo "$feed points at $url, not $want" >&2
      exit 1
    fi
  else
    asset=$(url_for "$latest")
    asset=${asset##*/}
    if [[ -n $latest && $path != "$asset" ]]; then
      echo "$feed points at $path, not $asset" >&2
      exit 1
    fi
  fi
fi
[[ -n $latest && -n $sha ]] || {
  echo "could not read $name from ${index:-${feed:-${repo:-${pointer:-${channel:-npm}}}}}" >&2
  exit 1
}
depsbun=$(attr passthru.depsBun)
if [[ -n $depsbun ]]; then
  bunv=$(nix eval --raw --impure --expr \
    "(builtins.getFlake \"path:$root\").inputs.nixpkgs.legacyPackages.\${builtins.currentSystem}.bun.version") || {
      echo "could not read the bun version of nixpkgs" >&2
      exit 1
    }
fi
[[ $latest == "$current" && $newbuild == "$build" && ${depsbun:-} == "${bunv:-}" ]] && exit 0

if [[ -n $index || -n $pointer || -n $channel ]]; then
  sri=$(nix hash convert --hash-algo sha256 --to sri "$sha")
elif [[ -n $npm || -n $repo ]]; then
  sri=$sha
else
  sri=sha512-$sha
fi
edited=$(mktemp)
trap 'rm -f -- "$edited"' EXIT
if [[ -n $npm && -d $wrapper ]]; then
  scratch=$(mktemp -d)
  trap 'rm -f -- "$edited"; rm -rf -- "$scratch"' EXIT
  jq --arg v "$latest" --arg p "$npm" '.version = $v | .dependencies[$p] = $v' "$wrapper/package.json" >"$scratch/package.json"
  (cd "$scratch" && nix shell --inputs-from "$root" nixpkgs#nodejs_26 -c npm install --package-lock-only --ignore-scripts --min-release-age=0 >&2) ||
    {
      echo "npm could not lock $npm $latest" >&2
      exit 1
    }
  deps=$(nix run --inputs-from "$root" nixpkgs#prefetch-npm-deps -- "$scratch/package-lock.json") || {
    echo "prefetch-npm-deps failed for $npm $latest" >&2
    exit 1
  }
  sed -e "s|^  version = \".*\";|  version = \"$latest\";|" \
    -e "s|^  npmDepsHash = \".*\";|  npmDepsHash = \"$deps\";|" "$file" >"$edited"
  if ! grep -qxF "  version = \"$latest\";" "$edited" || ! grep -qxF "  npmDepsHash = \"$deps\";" "$edited"; then
    echo "could not set version $latest and npmDepsHash in $file" >&2
    exit 1
  fi
  cp "$scratch/package.json" "$scratch/package-lock.json" "$wrapper/"
  cat "$edited" >"$file"
  echo "$latest"
  exit 0
fi
sed -e "s|^  version = \".*\";|  version = \"$latest\";|" \
  -e "s|^    hash = \"sha[0-9]*-.*\";|    hash = \"$sri\";|" \
  -e "s|^  buildId = \".*\";|  buildId = \"$newbuild\";|" "$file" >"$edited"
if ! grep -qxF "  version = \"$latest\";" "$edited" || ! grep -qxF "    hash = \"$sri\";" "$edited" ||
  { [[ -n $build ]] && ! grep -qxF "  buildId = \"$newbuild\";" "$edited"; }; then
  echo "could not set version $latest and its hash${build:+ and build ID} in $file" >&2
  exit 1
fi
deps_line='^[[:blank:]]*(outputHash|cargoHash|vendorHash) = "'
if [[ -n $repo ]] && grep -qE "$deps_line" "$edited"; then
  placeholders=()
  while IFS=: read -r line _; do
    placeholder=$(nix hash convert --hash-algo sha256 --to sri "$(printf '%064x' $((${#placeholders[@]} + 1)))")
    sed -i -E "${line}s|= \"[^\"]*\";|= \"$placeholder\";|" "$edited"
    placeholders+=("$placeholder")
  done < <(grep -nE "$deps_line" "$edited")
  probe=$(dirname "$file")/.$name.probe.nix
  probelog=$(mktemp)
  trap 'rm -f -- "$edited" "$probe" "$probelog"' EXIT
  cp "$edited" "$probe"
  nix build --no-link --keep-going --impure --expr \
    "(builtins.getFlake \"path:$root\").inputs.nixpkgs.legacyPackages.\${builtins.currentSystem}.callPackage $probe { }" \
    >/dev/null 2>"$probelog" || true
  for placeholder in "${placeholders[@]}"; do
    deps=$(awk -v p="$placeholder" '$1 == "specified:" { mine = $2 == p } mine && $1 == "got:" { print $2; exit }' "$probelog")
    if [[ -z $deps ]]; then
      cat "$probelog" >&2
      echo "could not learn the dependencies' hash of $name $latest: $(grep -m 1 'error:' "$probelog" | sed 's/^ *//')" >&2
      exit 1
    fi
    sed -i "s|= \"$placeholder\";|= \"$deps\";|" "$edited"
    ! grep -qF "\"$placeholder\"" "$edited" || {
      echo "could not set the dependencies' hash in $file" >&2
      exit 1
    }
  done
fi
if [[ -n $depsbun ]]; then
  sed -i "s|^  passthru.depsBun = \".*\";|  passthru.depsBun = \"$bunv\";|" "$edited"
  grep -qxF "  passthru.depsBun = \"$bunv\";" "$edited" || {
    echo "could not set the bun version in $file" >&2
    exit 1
  }
fi
cat "$edited" >"$file"
echo "$latest"
