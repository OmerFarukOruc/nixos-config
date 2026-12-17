#!/usr/bin/env bash
# usage: scripts/build.sh [ATTRIBUTE...]
# Builds each flake ATTRIBUTE in a copy of this checkout on this host
# (scripts/lib/work-copy.sh) and prints each output path. Each ATTRIBUTE is a
# flake attribute such as .#nixosConfigurations.nixos-rog.pkgs.deskflow, or a
# package file such as pkgs/claude-tools.nix, which modules reach only through
# callPackage; the file is built with nixos-rog's pkgs.callPackage and no extra
# arguments. A file that takes an argument pkgs lacks, such as src, exits 2 and
# names a system build that proves it instead. With no ATTRIBUTE it builds
# .#nixosConfigurations.nixos-rog.config.system.build.toplevel. It activates
# nothing and stops at the first failure with that build's exit status.
set -euo pipefail
cd "$(dirname "$0")/.."

attrs=("$@")
if ((${#attrs[@]} == 0)); then
  attrs=(.#nixosConfigurations.nixos-rog.config.system.build.toplevel)
fi
for attr in "${attrs[@]}"; do
  if [[ $attr == -* || ($attr != *#* && ! ($attr == pkgs/*.nix && -f $attr)) ]]; then
    echo "usage: $0 [ATTRIBUTE...]" >&2
    echo "$0: '$attr' is neither a flake attribute such as .#nixosConfigurations.nixos-rog.pkgs.deskflow nor a file pkgs/NAME.nix" >&2
    exit 2
  fi
done

# shellcheck source=/dev/null
. scripts/lib/work-copy.sh
copy_open
copy_run "${attrs[@]}" <<'REMOTE'
set -e
cd "$1"
shift
# shellcheck source=/dev/null
. scripts/lib/secrets-input.sh
cache=${XDG_CACHE_HOME:-${HOME:?}/.cache}/nixos-config
root=$cache/deploy-script
# Keep one successful pre-push VM result across nightly garbage collection.
# Nix still resolves the candidate on every invocation.
if [[ -d $cache ]]; then
  find -H "$cache" -ignore_readdir_race -maxdepth 1 -name deploy-script -type l -mtime +6 -delete
fi
for attr in "$@"; do
  if [[ $attr == *#* ]]; then
    link=(--no-link)
    if [[ $attr == .#checks.x86_64-linux.deploy-script ]]; then
      mkdir -p "$cache"
      link=(--out-link "$root")
    fi
    secrets_input_for "$attr"
    nix build "${link[@]}" --print-out-paths --no-write-lock-file "${SECRETS_INPUT[@]}" "$attr" </dev/null
  else
    missing=$(nix eval --raw --impure --expr "
      let
        pkgs = (builtins.getFlake \"path:$PWD\").nixosConfigurations.nixos-rog.pkgs;
        args = builtins.functionArgs (import $PWD/$attr);
        filled = a: args.\${a} || (pkgs ? \${a} && (builtins.tryEval pkgs.\${a}).success);
      in
      builtins.concatStringsSep \" \" (builtins.filter (a: !filled a) (builtins.attrNames args))
    " </dev/null)
    if [[ -n $missing ]]; then
      echo "build.sh: $attr takes $missing, which pkgs.callPackage cannot fill; build a system that uses it instead, such as scripts/build.sh with no argument (nixos-rog's system) or .#nixosConfigurations.devbox.config.system.build.toplevel" >&2
      exit 2
    fi
    nix build --no-link --print-out-paths --impure --expr \
      "(builtins.getFlake \"path:$PWD\").nixosConfigurations.nixos-rog.pkgs.callPackage $PWD/$attr { }" </dev/null
  fi
done
REMOTE
