#!/usr/bin/env bash
# usage: ci/gate.sh [--no-private-scan] [--working-copy]
# Checks the commits from origin/main to the pushed revision (PRE_COMMIT_TO_REF in the pre-push hook, else HEAD):
# ci/private-scan.sh on them unless --no-private-scan is given, ci/public-ciphertext.py on them and the pushed tree
# always, and ci/agents-checks.sh on the agents/ paths they touch. Without a merge base with origin/main the pushed
# range is unknown and the gate refuses, except with --working-copy, for a copy without commits such as the one
# scripts/check.sh makes: it checks the staged tree of the copy and treats every path as changed. Unless every path
# they touch is under agents/, named by no .nix file, and neither inside a skill folder nor a Codex, Grok or Antigravity role file that only one of the two revisions holds (home-manager/modules/agent-skills lists agents/skills and
# home-manager/modules/agents.nix lists agents/codex/agents, agents/grok/agents and agents/antigravity/agents at evaluation), it then runs ci/checks.sh. Before that it
# runs the deploy-script, host-identity, secrets-fixture and gastrodili-web VM tests and the script tests whose paths
# changed, or all of them when no merge base exists, and scripts/test-workload.sh always; --no-private-scan skips
# deploy-script, host-identity, gastrodili-web, the lifecycle script tests and test-workload.sh, not secrets-fixture.
set -euo pipefail
cd "$(dirname "$0")/.."

scan=true copy=false
for arg in "$@"; do
  case $arg in
    --no-private-scan) scan=false ;;
    --working-copy) copy=true ;;
    *)
      echo "usage: $0 [--no-private-scan] [--working-copy]" >&2
      exit 2
      ;;
  esac
done

head=${PRE_COMMIT_TO_REF:-HEAD}
base=
if ! $copy; then
  base=$(git merge-base origin/main "$head" 2>/dev/null) || {
    echo "gate: $head has no merge base with origin/main, so the pushed commits are unknown; fetch origin and push again" >&2
    exit 1
  }
fi
agents=() nix=0
if [[ -n $base ]]; then
  while IFS= read -r -d '' path; do
    [[ -n $path ]] || continue
    if [[ $path != agents/* ]]; then
      nix=1
      continue
    fi
    agents+=("$path")
    if git grep -qF -e "$path" "$head" -- '*.nix'; then nix=1; fi
    folder=${path%/*}
    while [[ $folder == agents/* ]]; do
      if ! git cat-file -e "$head:$folder" 2>/dev/null && git grep -qF -e "$folder" "$head" -- '*.nix'; then nix=1; fi
      folder=${folder%/*}
    done
    listed=
    if [[ $path == agents/skills/*/* ]]; then
      listed=${path#agents/skills/}
      listed=agents/skills/${listed%%/*}
    elif [[ $path == agents/codex/agents/* || $path == agents/grok/agents/* || $path == agents/antigravity/agents/* ]]; then
      listed=$path
    fi
    if [[ -n $listed ]]; then
      git cat-file -e "$base:$listed" 2>/dev/null && git cat-file -e "$head:$listed" 2>/dev/null || nix=1
    fi
  done < <(git -c core.quotePath=false log --diff-merges=first-parent --no-renames --name-only -z --format= "$base..$head")
  if $scan && [[ -n $(git rev-list -1 "$base..$head") ]]; then
    ci/private-scan.sh "$base" "$head"
  fi
fi

# Needs no private value, so --no-private-scan keeps it.
if [[ -n $base ]]; then
  python3 -I ci/public-ciphertext.py --base "$base" "$head"
else
  tree=$(git write-tree)
  python3 -I ci/public-ciphertext.py "$tree"
fi

if ((${#agents[@]})); then
  mapfile -d '' -t agents < <(printf '%s\0' "${agents[@]}" | sort -zu)
  ci/agents-checks.sh "$head" "${agents[@]}"
  if ((! nix)); then
    echo "gate: every changed path is under agents/ and no .nix file reads it, so the Nix checks are skipped"
    exit 0
  fi
fi

# changed PATHSPEC...: whether the pushed commits touch a path. In a working
# copy, as scripts/check.sh makes, nothing shows what changed, so every path
# counts as changed.
changed() {
  [[ -z $base ]] || ! git diff --quiet "$base" "$head" -- "$@"
}

# The local pre-push gate exercises changed deploy paths. The dependency
# updater uses --no-private-scan and does not run the KVM test on its runner;
# the validate workflow runs it on GitHub after the push.
mapfile -t lifecycle < <(grep -vE '^(#|$)' ci/lifecycle-paths.txt)
if $scan && changed "${lifecycle[@]}"; then
  scripts/build.sh .#checks.x86_64-linux.deploy-script
  bash scripts/test-install-report.sh
  bash scripts/test-upgrade-policy.sh
fi

# A few seconds of script checks, among them deliver-secrets.sh's host filter
# that the lifecycle VM tests on GitHub depend on, so every local push runs them.
# scripts/test-workload.sh runs this gate on stubs, its own included.
if $scan; then
  bash scripts/test-workload.sh
fi

if changed machines/devbox/update-fixer.sh machines/devbox/update-fixer-{agent,bundle,gate}.sh machines/devbox/update-fix-{check,source}.sh machines/devbox/update-fixer-briefs/ scripts/test-update-fixer.sh; then
  bash scripts/test-update-fixer.sh
fi

if changed ci/update.sh scripts/lib/build-error.sh scripts/test-update-issues.sh; then
  bash scripts/test-update-issues.sh
fi

if changed scripts/gastrodili-health.sh scripts/lib/github-issue.sh scripts/test-gastrodili-health.sh; then
  bash scripts/test-gastrodili-health.sh
fi

# A nixpkgs move can change how a system activates or boots, so a lock change
# runs the fixture system's refusal test too, also in the update workflow's
# move job, which runs this gate with --no-private-scan before anything is
# published.
if changed nixosModules/secrets-fixture.nix ci/secrets-fixture.nix ci/secrets-fixture/ scripts/lib/deploy-target.sh flake.lock; then
  scripts/build.sh .#checks.x86_64-linux.secrets-fixture
fi

if $scan && changed nixosModules/host-identity.nix nixosModules/secrets-readable.nix scripts/secrets-readable.sh \
  ci/host-identity.nix ci/host-identity/ scripts/host-identity.sh scripts/lib/deploy-target.sh; then
  scripts/build.sh .#checks.x86_64-linux.host-identity
fi

# gastrodili-web installs validated main by itself, so a change to it or to
# nixpkgs runs its VM test and system build.
mapfile -t web < <(grep -vE '^(#|$)' ci/gastrodili-web-paths.txt)
if $scan && changed "${web[@]}"; then
  scripts/build.sh .#checks.x86_64-linux.gastrodili-web .#checks.x86_64-linux.gastrodili-web-system
fi

if command -v heavy >/dev/null; then
  exec heavy ci/checks.sh
fi
exec ci/checks.sh
