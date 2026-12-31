#!/usr/bin/env bash
# usage: update-fixer-bundle
# Runs in the sandbox of update-fixer-agent@RUN.service once its processes are
# gone, also when update-fixer or a time limit stopped them, and leaves the
# commits of the clone in commit.bundle for update-fixer.
set -euo pipefail

cd "$HOME"
rm -rf commit.bundle
git -C nixos-config bundle create -q "$HOME/commit.bundle" origin/main..HEAD ||
  echo "update-fixer-bundle: the clone holds no commit" >&2
