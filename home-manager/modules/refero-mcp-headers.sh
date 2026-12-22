#!/usr/bin/env bash
# usage: refero-mcp-headers IDS_FILE
# Prints the Authorization header of the Refero MCP server as JSON, for Claude
# Code's headersHelper. IDS_FILE sets INFISICAL_PERSONAL_SECRETS_PROJECT; Claude
# Code removes that variable from the environment of a plugin's helper, because
# its name looks like a credential.
# Tracing would print the key.
{ set +x; } 2>/dev/null
# shellcheck source=/dev/null
source "$1"

folder=/refero-mcp
# devbox has no Infisical login. Its machine identity reads only /harness/**.
token_file=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/infisical-agent/token
if [[ -r $token_file ]]; then
  INFISICAL_TOKEN=$(<"$token_file")
  export INFISICAL_TOKEN
  folder=/harness/refero-mcp
fi

# With an expired login the CLI waits minutes for a browser sign-in, and Claude
# Code gives the helper 10 s.
if ! key=$(timeout 8 infisical secrets get REFERO_API_KEY --plain --silent \
  --projectId "$INFISICAL_PERSONAL_SECRETS_PROJECT" \
  --domain https://eu.infisical.com --env secrets --path "$folder" </dev/null); then
  echo "refero-mcp-headers: Infisical did not return $folder; on a PC, run: infisical login" >&2
  exit 1
fi
if [[ -z $key || $key == FILL_ME ]]; then
  echo "refero-mcp-headers: REFERO_API_KEY in Infisical personal-secrets $folder is not set" >&2
  exit 1
fi
REFERO_API_KEY=$key jq -cn '{Authorization: "Bearer \(env.REFERO_API_KEY)"}'
