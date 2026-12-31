#!/usr/bin/env bash
# usage: update-fixer-gate
# The main process of update-fixer-gate@RUN.service. It runs as the user
# update-fixer with a new folder as its HOME, where update-fixer put
# candidate.bundle and branch, the name of the bundle's one branch. It runs the
# pre-push checks of that commit on the commit itself, so the code that the
# commit changes, such as the dev shell and the formatter, runs here and never
# as the user of update-fixer. It succeeds when the checks pass, and leaves the
# file checks-began once the clone and the dev shell work.
set -euo pipefail

cd "$HOME"
exec >gate.log 2>&1
git clone -q "${REPOSITORY:?}" nixos-config
cd nixos-config
git fetch -q "$HOME/candidate.bundle" "refs/heads/$(<"$HOME/branch")"
git switch -q --detach FETCH_HEAD
direnv allow .
# One dev shell for both, so one that fails to load never counts as a rejection.
# shellcheck disable=SC2016 # the dev shell expands it
direnv exec . bash -c 'touch "$HOME/checks-began" && exec ci/gate.sh'
