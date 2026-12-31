#!/usr/bin/env bash

set -euo pipefail

SERVICE_DIR=$(cd "$(dirname "$0")" && pwd)
STATE="${THREADSIFT_STATE_DIR:-$HOME/.local/state/threadsift}"
KEEP_BACKUPS=7
WAIT_SECONDS=120
HOLD_PROBES=3
HOLD_SECONDS=10

if [ -z "${XDG_RUNTIME_DIR:-}" ] || [ ! -d "${XDG_RUNTIME_DIR:-}" ]; then
  echo "threadsift-up: XDG_RUNTIME_DIR is unset or not a directory" >&2
  exit 78
fi
SECRETS=(
  THREADSIFT_SECRET_KEY SETUP_CODE TUNNEL_TOKEN ANTHROPIC_API_KEY
  THREADSIFT_BACKUP_ENDPOINT THREADSIFT_BACKUP_ACCESS_KEY_ID THREADSIFT_BACKUP_SECRET_ACCESS_KEY
)
for secret in "${SECRETS[@]}"; do
  if [ -z "${!secret:-}" ]; then
    if [ "${1:-}" != stop ]; then
      echo "threadsift-up: the sops secret $secret is missing; start it through threadsift.service" >&2
      exit 78
    fi
    printf -v "$secret" stop
  fi
  export "${secret?}"
done

export DOCKER_HOST="unix://$XDG_RUNTIME_DIR/podman/podman.sock"
export COMPOSE_PROJECT_NAME=threadsift COMPOSE_FILE="$SERVICE_DIR/compose.yml"
export THREADSIFT_DATA_PATH="$STATE/data"
export THREADSIFT_IMAGE=unset

set -a
# shellcheck disable=SC1091
. "$SERVICE_DIR/env.public"
set +a

LOCAL_REPO=localhost/threadsift
BACKUPS="$STATE/backups"
GOOD="$STATE/good-image"
REJECTED="$STATE/rejected-image"

CLI_PACKAGES=(@anthropic-ai/claude-code @openai/codex)
CLI_HOUR=4
CLI_LIVE="$STATE/data/cli"
CLI_STAGED="$STATE/data/cli.next"
CLI_OLD="$STATE/data/cli.old"
CLI_DAY="$STATE/cli-day"
CLI_REJECTED="$STATE/rejected-clis"

image_id() {
  docker image inspect --format '{{.Id}}' "$1"
}

describe() {
  docker image inspect --format '{{.Id}} {{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}' "$1"
}

running_image_id() {
  docker inspect --format '{{.Image}}' threadsift 2>/dev/null
}

local_name() {
  local hex=${1#sha256:}
  echo "$LOCAL_REPO:${hex:0:12}"
}

use_image() {
  THREADSIFT_IMAGE=$(local_name "$1")
  export THREADSIFT_IMAGE
  docker tag "$1" "$THREADSIFT_IMAGE"
}

good_image_id() {
  local id
  id=$(cat "$GOOD" 2>/dev/null || true)
  if [ -n "$id" ] && image_id "$id" >/dev/null 2>&1; then
    echo "$id"
    return
  fi
  if ! image_id "$THREADSIFT_SOURCE_IMAGE" >/dev/null 2>&1; then
    docker pull -q "$THREADSIFT_SOURCE_IMAGE" >/dev/null
  fi
  image_id "$THREADSIFT_SOURCE_IMAGE"
}

app_answers() {
  [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$THREADSIFT_PORT/api/session")" = 200 ]
}

tunnel_ready() {
  [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://127.0.0.1:$THREADSIFT_TUNNEL_PORT/ready")" = 200 ]
}

ready() {
  app_answers && tunnel_ready
}

restart_count() {
  docker inspect --format '{{.RestartCount}}' threadsift
}

wait_ready() {
  local deadline=$((SECONDS + WAIT_SECONDS))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if ready; then
      return 0
    fi
    sleep 2
  done
  echo "threadsift-up: GET /api/session and the tunnel's /ready did not both answer 200 within ${WAIT_SECONDS}s" >&2
  return 1
}

hold_window() {
  local restarts probe
  restarts=$(restart_count) || return 1
  for ((probe = 0; probe < HOLD_PROBES; probe++)); do
    sleep "$HOLD_SECONDS"
    if ! ready || [ "$(restart_count)" != "$restarts" ]; then
      echo "threadsift-up: the app or the tunnel stopped answering, or restarted, within ${HOLD_PROBES}x${HOLD_SECONDS}s after its first 200" >&2
      return 1
    fi
  done
}

up_stack() {
  mkdir -p "$STATE/data" "$BACKUPS"
  chmod 700 "$STATE" "$STATE/data" "$BACKUPS"
  use_image "$(good_image_id)" && docker compose up -d
}

recreate_app() {
  docker compose up -d --force-recreate --no-deps threadsift
}

settle_clis() {
  if [ -d "$CLI_OLD" ]; then
    echo "threadsift-up: putting the earlier Claude Code and Codex back" >&2
    if [ -d "$CLI_LIVE" ]; then
      rm -rf -- "$CLI_STAGED" && mv -T -- "$CLI_LIVE" "$CLI_STAGED" || return 1
    fi
    mv -T -- "$CLI_OLD" "$CLI_LIVE" || return 1
  fi
  rm -rf -- "$CLI_STAGED" || true
}

start_stack() {
  settle_clis || echo "threadsift-up: putting the earlier Claude Code and Codex back failed" >&2
  if ! up_stack || ! wait_ready || ! hold_window; then
    return 1
  fi
  running_image_id >"$GOOD"
}

newest_backup() {
  find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name '20*' 2>/dev/null | sort | tail -n 1
}

backup_database() {
  local stamp tmp old
  if [ ! -f "$STATE/data/threadsift.db" ]; then
    echo "threadsift-up: no database yet, nothing to copy"
    return 0
  fi
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  tmp="$BACKUPS/.$stamp.tmp"
  if ! { mkdir -p "$BACKUPS" && mkdir "$tmp" && cp "$STATE"/data/threadsift.db* "$tmp"/ && mv "$tmp" "$BACKUPS/$stamp"; }; then
    rm -rf -- "${tmp:?}"
    return 1
  fi
  mapfile -t old < <(find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name '20*' | sort -r | tail -n +$((KEEP_BACKUPS + 1)))
  if [ "${#old[@]}" -gt 0 ]; then
    rm -rf -- "${old[@]}"
  fi
}

prune_local_images() {
  local tag
  while read -r tag; do
    if [[ $tag == "$LOCAL_REPO":* ]] && [ "$tag" != "$(local_name "$1")" ] && [ "$tag" != "$(local_name "$2")" ]; then
      docker rmi "$tag" >/dev/null 2>&1 || true
    fi
  done < <(docker images --format '{{.Repository}}:{{.Tag}}' "$LOCAL_REPO")
}

resume_image() {
  use_image "$1" && recreate_app && wait_ready
}

install_image() {
  use_image "$1" && recreate_app && wait_ready && hold_window
}

roll_back() {
  local previous_id=$1 failed_id=$2
  echo "threadsift-up: rolling back: $(describe "$failed_id") failed, returning to $(describe "$previous_id")" >&2
  echo "$failed_id" >"$REJECTED"
  if resume_image "$previous_id"; then
    echo "threadsift-up: rollback done, the app answers on $(describe "$previous_id")" >&2
  else
    echo "threadsift-up: the previous image does not answer either; the copy from before the update is $(newest_backup)" >&2
  fi
  prune_local_images "$previous_id" "$previous_id"
}

update_app() {
  local running_id new_id
  if [ "$(docker inspect --format '{{.State.Running}}' threadsift 2>/dev/null)" != true ]; then
    start_stack
    return
  fi
  running_id=$(running_image_id)
  if ! docker pull -q "$THREADSIFT_SOURCE_IMAGE" >/dev/null; then
    echo "threadsift-up: pulling $THREADSIFT_SOURCE_IMAGE failed, the app keeps running $(describe "$running_id")" >&2
    return 1
  fi
  new_id=$(image_id "$THREADSIFT_SOURCE_IMAGE")
  if [ "$new_id" = "$running_id" ]; then
    echo "threadsift-up: $THREADSIFT_SOURCE_IMAGE is already running ($(describe "$running_id"))"
    up_stack && wait_ready
    return
  fi
  if [ "$new_id" = "$(cat "$REJECTED" 2>/dev/null || true)" ]; then
    echo "threadsift-up: $(describe "$new_id") failed its start check earlier; waiting for a newer $THREADSIFT_SOURCE_IMAGE" >&2
    return 1
  fi
  echo "threadsift-up: $THREADSIFT_SOURCE_IMAGE moves from $(describe "$running_id") to $(describe "$new_id")"
  if ! docker compose stop threadsift || ! backup_database; then
    echo "threadsift-up: stopping the app or copying the database failed; the app keeps running $(describe "$running_id")" >&2
    resume_image "$running_id" || echo "threadsift-up: the app does not answer on $(describe "$running_id")" >&2
    return 1
  fi
  if install_image "$new_id"; then
    echo "$new_id" >"$GOOD"
    rm -f "$REJECTED"
    prune_local_images "$new_id" "$running_id"
    echo "threadsift-up: update done, the app answers on $(describe "$new_id")"
    return
  fi
  roll_back "$running_id" "$new_id"
  return 1
}

in_app() {
  docker exec threadsift "$@"
}

clis_due() {
  [ "$(date +%-H)" -ge "$CLI_HOUR" ] && [ "$(cat "$CLI_DAY" 2>/dev/null || true)" != "$(date +%F)" ]
}

stage_clis() {
  in_app timeout 300 npm install --global --no-fund --no-audit --no-update-notifier --loglevel=error \
    --prefix /data/cli.next --cache /data/cli.next/.npm "$@" &&
    rm -rf -- "$CLI_STAGED/.npm"
}

staged_clis_pass() {
  # shellcheck disable=SC2016
  in_app timeout 120 sh -c '
    scratch=$(mktemp -d) || exit
    trap "rm -rf \"$scratch\"" EXIT
    export PATH="/data/cli.next/bin:$PATH" HOME="$scratch"
    export CLAUDE_CONFIG_DIR="$scratch/claude" CODEX_HOME="$scratch/codex"
    [ -x /data/cli.next/bin/claude ] && [ -x /data/cli.next/bin/codex ] &&
      claude --version && node src/targets/node/codex-check.ts
  '
}

start_app() {
  docker compose up -d --no-deps threadsift && wait_ready
}

go_back_clis() {
  use_image "$(docker inspect --format '{{.Image}}' threadsift)" &&
    docker compose stop threadsift && settle_clis && start_app
}

update_clis() {
  local package have want wanted=() moves=""
  date +%F >"$CLI_DAY"
  use_image "$(running_image_id)"
  rm -rf -- "$CLI_STAGED"
  for package in "${CLI_PACKAGES[@]}"; do
    if ! have=$(in_app node -p "require('/data/cli/lib/node_modules/$package/package.json').version") ||
      ! want=$(in_app timeout 30 npm view --no-update-notifier "$package" version) || [ -z "$want" ]; then
      echo "threadsift-up: reading the versions of $package failed, nothing changes" >&2
      return 1
    fi
    wanted+=("$package@$want")
    if [ "$have" != "$want" ]; then
      moves+=" $package $have to $want;"
    fi
  done
  if [ -z "$moves" ]; then
    echo "threadsift-up: ${wanted[*]} are the newest"
    return
  fi
  if [ "${wanted[*]}" = "$(cat "$CLI_REJECTED" 2>/dev/null || true)" ]; then
    echo "threadsift-up: ${wanted[*]} stopped the app from answering earlier; waiting for newer ones" >&2
    return 1
  fi
  echo "threadsift-up: moving$moves"
  if ! stage_clis "${wanted[@]}"; then
    rm -rf -- "$CLI_STAGED"
    echo "threadsift-up: installing ${wanted[*]} beside the running ones failed, nothing changes" >&2
    return 1
  fi
  if ! staged_clis_pass; then
    rm -rf -- "$CLI_STAGED"
    echo "threadsift-up: ${wanted[*]} do not pass the check of the app, nothing changes" >&2
    return 1
  fi
  if docker compose stop threadsift && mv -T -- "$CLI_LIVE" "$CLI_OLD" && mv -T -- "$CLI_STAGED" "$CLI_LIVE" &&
    start_app && hold_window && mv -T -- "$CLI_OLD" "$CLI_STAGED"; then
    rm -rf -- "$CLI_STAGED"
    rm -f "$CLI_REJECTED"
    echo "threadsift-up: the app answers with ${wanted[*]}"
    return
  fi
  echo "threadsift-up: the app does not answer with ${wanted[*]}" >&2
  if [ -d "$CLI_OLD" ]; then
    echo "${wanted[*]}" >"$CLI_REJECTED" || true
  fi
  go_back_clis || echo "threadsift-up: going back failed; the next run tries again" >&2
  return 1
}

case "${1:-}" in
  start | "") start_stack ;;
  update)
    if [ -d "$CLI_OLD" ]; then
      go_back_clis
    fi
    update_app
    if clis_due; then
      update_clis
    fi
    ;;
  stop) exec docker compose stop ;;
  *)
    echo "usage: threadsift-up.sh [start|update|stop]" >&2
    exit 64
    ;;
esac
