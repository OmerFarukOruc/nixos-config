#!/usr/bin/env bash
# Exercise the real build helper and garbage collector against a private store.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "${tmp:?}"' EXIT
mkdir -p "$tmp"/{home,conf,repo/scripts}
cp -r scripts/{lib,build.sh} "$tmp/repo/scripts/"
export HOME="$tmp/home" XDG_CACHE_HOME="$tmp/cache" XDG_CONFIG_HOME="$tmp/config"
export NIX_STORE_DIR="$tmp/store" NIX_STATE_DIR="$tmp/state" NIX_LOG_DIR="$tmp/log"
export NIX_REMOTE=local NIX_CONF_DIR="$tmp/conf"
unset NIX_USER_CONF_FILES NIX_CONFIG NIX_PATH NIX_DAEMON_SOCKET_PATH
cat >"$tmp/conf/nix.conf" <<'CONF'
experimental-features = nix-command flakes
sandbox = false
build-users-group =
substituters =
builders =
CONF
cd "$tmp/repo"
git init -q
test "$(nix eval --raw --expr builtins.storeDir)" = "$tmp/store"
cat >flake.nix <<'NIX'
{
  outputs = _: let
    build = name: derivation {
      inherit name;
      system = "x86_64-linux";
      builder = "/bin/sh";
      args = [ "-c" "test $name != fail && echo $name > $out" ];
    };
  in {
    checks.x86_64-linux = {
      deploy-script = build (builtins.readFile ./input);
      other = build "unrelated";
    };
  };
}
NIX
check=.#checks.x86_64-linux.deploy-script
mkdir -p "$XDG_CACHE_HOME" "$tmp/links"
ln -s "$tmp/links" "$XDG_CACHE_HOME/nixos-config"
printf first >input
first=$(scripts/build.sh "$check")
other=$(scripts/build.sh .#checks.x86_64-linux.other)
test "$(cat "$first")" = first
test -e "$other"
printf fail >input
if scripts/build.sh "$check" 2>"$tmp/error"; then
  echo "The failing candidate passed" >&2
  exit 1
fi
grep -Fq 'fail.drv' "$tmp/error" || {
  cat "$tmp/error" >&2; exit 1
}
collect() {
  test "$(nix eval --raw --expr builtins.storeDir)" = "$tmp/store"
  nix store gc
}
collect
test ! -e "$other"
test -e "$first" || {
  echo "The last successful VM result was collected" >&2; exit 1
}
printf first >input
test "$(scripts/build.sh "$check")" = "$first"
printf second >input
second=$(scripts/build.sh "$check")
collect
test ! -e "$first"
test "$(cat "$second")" = second

root=$XDG_CACHE_HOME/nixos-config/deploy-script
test -L "$root"
touch -h -d '167 hours ago' "$root"
before=$(stat -c %Y "$root")
scripts/build.sh .#checks.x86_64-linux.other >/dev/null
collect
test -e "$second"
test "$(scripts/build.sh "$check")" = "$second"
test "$(stat -c %Y "$root")" -gt "$before"
touch -h -d '169 hours ago' "$root"
scripts/build.sh .#checks.x86_64-linux.other >/dev/null
collect
test ! -L "$root"
test ! -e "$second"
