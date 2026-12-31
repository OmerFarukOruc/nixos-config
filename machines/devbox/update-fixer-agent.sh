#!/usr/bin/env bash
# usage: update-fixer-agent
# The main process of update-fixer-agent@RUN.service. It runs as the user
# update-fixer with the run's folder as its HOME, where update-fixer put
# brief.md, issue.md and session, a line with the model and the branch. The
# Claude token is the unit's credential "token". It runs Claude Code on the brief
# in a clone of nixos-config, which a later attempt of the same run finds again.
# When the unit stops, update-fixer-bundle.sh leaves the commits of the clone in
# commit.bundle. The agent can change anything here, so update-fixer trusts none
# of it.
set -euo pipefail

cd "$HOME"
rm -rf commit.bundle
read -r model branch <session
token=$(tr -d '[:space:]' <"${CREDENTIALS_DIRECTORY:?}/token")
if [[ -z $token ]]; then
  echo "update-fixer-agent: the file with the Claude token is empty" >&2
  exit 1
fi
if [[ ! -d nixos-config ]]; then
  rm -rf clone.new
  git clone -q "${REPOSITORY:?}" clone.new
  git -C clone.new switch -q -c "$branch"
  mv clone.new nixos-config
fi
# The hook guard-main-edit.py refuses edits in a clone without this.
git -C nixos-config config agents.mainCheckoutEdits true
mkdir -p .claude
ln -sfn "${CLAUDE_FILES:?}"/* .claude/

cd nixos-config
{
  direnv allow . &&
    CLAUDE_CODE_OAUTH_TOKEN=$token direnv exec . \
      claude -p --model "$model" --effort high --dangerously-skip-permissions <"$HOME/brief.md"
} >>"$HOME/claude.log" 2>&1
