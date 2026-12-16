#!/usr/bin/env bash

set -euo pipefail

SERVICE_DIR=$(cd "$(dirname "$0")" && pwd)
ENV_PUBLIC="$SERVICE_DIR/env.public"
COMPOSE="$SERVICE_DIR/compose.yml"
STATE="${CLIPROXY_STATE_DIR:-$HOME/.local/state/fleet/cliproxy}"
RUNTIME="${CLIPROXY_RUNTIME_DIR:-${XDG_RUNTIME_DIR:-}/cliproxy}"

if [ -z "${XDG_RUNTIME_DIR:-}" ] || [ ! -d "${XDG_RUNTIME_DIR:-}" ]; then
  echo "cliproxy-up: XDG_RUNTIME_DIR is unset or not a directory" >&2
  exit 78
fi
if [ ! -f "$ENV_PUBLIC" ] || [ ! -f "$COMPOSE" ]; then
  echo "cliproxy-up: cliproxy config files are missing under $SERVICE_DIR" >&2
  exit 78
fi
if [ "${1:-}" = stop ]; then
  : "${CLIPROXY_SHARE_HOST:=stop}"
elif [ ! -s "${CLIPROXY_RENDERED_CONFIG:-}" ] || [ -z "${CLIPROXY_SHARE_HOST:-}" ]; then
  echo "cliproxy-up: the sops config or CLIPROXY_SHARE_HOST is missing; start it through cliproxy.service" >&2
  exit 78
fi
if [ "${1:-}" != stop ] && ! jq -e '(."api-keys" | length > 0 and all(length > 0))
    and (."remote-management"."secret-key" | length > 0)' "$CLIPROXY_RENDERED_CONFIG" >/dev/null; then
  echo "cliproxy-up: the config is not valid JSON, or it has an empty API key or management key" >&2
  exit 78
fi

export DOCKER_HOST="unix://$XDG_RUNTIME_DIR/podman/podman.sock"
export COMPOSE_PROJECT_NAME=cliproxy COMPOSE_FILE="$COMPOSE" COMPOSE_PROFILES=share

mkdir -p "$STATE/auths" "$STATE/logs" "$STATE/plugins" "$STATE/tailscale" "$STATE/caddy" "$RUNTIME/ts-socket"
chmod 700 "$STATE" "$STATE/auths" "$STATE/tailscale" "$STATE/caddy" "$RUNTIME" "$RUNTIME/ts-socket"

export CLIPROXY_CONFIG_PATH="$RUNTIME/config.yaml"
export CLIPROXY_AUTH_PATH="$STATE/auths"
export CLIPROXY_LOG_PATH="$STATE/logs"
export CLIPROXY_PLUGIN_PATH="$STATE/plugins"
export CLIPROXY_TS_STATE="$STATE/tailscale"
export CLIPROXY_TS_SERVE_DIR="$SERVICE_DIR/ts-serve"
export CLIPROXY_TS_SOCKET_DIR="$RUNTIME/ts-socket"
export CLIPROXY_CADDY_DATA="$STATE/caddy"
export CLIPROXY_CLOUDFLARE_TOKEN_PATH="$RUNTIME/cloudflare-dns-token"
PUBLIC_SITE="$STATE/caddy/public-host.caddy"

set -a
# shellcheck disable=SC1090,SC1091
. "$ENV_PUBLIC"
set +a

# The legacy builder through Podman's API; compose would hand the build to buildx,
# which leaves a BuildKit container running.
build_tls_proxy() {
  DOCKER_BUILDKIT=0 docker build -q "$@" -t "$CLIPROXY_TLS_IMAGE" "$SERVICE_DIR/tls-proxy" >/dev/null
}

ensure_dns() {
  if [ "$(docker inspect --format '{{.State.Running}}' cliproxy-share 2>/dev/null)" = true ]; then
    "$SERVICE_DIR/dns-record.sh" apply ||
      echo "cliproxy-up: warning: the $CLIPROXY_PUBLIC_HOST record check failed" >&2
  fi
}

image_id() {
  docker image inspect --format '{{.Id}}' "$1"
}

keep_previous() {
  local tag="localhost/cliproxy-previous/$1:latest" older
  older=$(image_id "$tag" 2>/dev/null || true)
  docker tag "$2" "$tag" || return
  echo "cliproxy-up: $1: the previous image $2 stays as $tag"
  if [ -n "$older" ] && [ "$older" != "$2" ]; then
    docker rmi "$older" >/dev/null 2>&1 || true
  fi
}

if [ -z "${CLIPROXY_TS_AUTHKEY:-}" ]; then
  unset COMPOSE_PROFILES
  echo "cliproxy-up: CLIPROXY_TS_AUTHKEY empty, share sidecar skipped" >&2
fi

# A failed pull or build leaves that image as it is. The update still does the
# rest, then exits 75, so the reload and cliproxy-update.service fail.
update_failures=()
finish() {
  local failed
  if [ "${#update_failures[@]}" -gt 0 ]; then
    printf -v failed '%s, ' "${update_failures[@]}"
    echo "cliproxy-up: error: these update steps failed: ${failed%, }" >&2
    exit 75
  fi
  exit 0
}

declare -A replaced=()
case "${1:-}" in
  stop)
    COMPOSE_PROFILES=share exec docker compose stop
    ;;
  update)
    if ! docker compose pull; then
      echo "cliproxy-up: warning: an image pull failed, keeping the local images" >&2
      update_failures+=("image pull")
    fi
    if ! build_tls_proxy --pull; then
      echo "cliproxy-up: warning: the tls-proxy build failed, keeping the local image" >&2
      update_failures+=("tls-proxy build")
    fi
    containers=$(docker compose ps -a -q)
    for c in $containers; do
      read -r name image running <<<"$(docker inspect --format '{{.Name}} {{.Config.Image}} {{.Image}}' "$c")"
      pulled=$(image_id "$image")
      if [ "$pulled" != "$running" ]; then
        echo "cliproxy-up: ${name#/}: $image moves from $running to $pulled"
        replaced[${name#/}]=$running
      fi
    done
    expected=$(docker compose config --services | sort)
    started=$(docker compose ps --services --status running | sort)
    if [ "${#replaced[@]}" = 0 ] && [ -n "$expected" ] && [ "$expected" = "$started" ]; then
      echo "cliproxy-up: the containers run and already use the local images"
      ensure_dns
      finish
    fi
    ;;
  "") ;;
  *)
    echo "usage: cliproxy-up.sh [stop|update]" >&2
    exit 64
    ;;
esac

if ! docker image inspect "$CLIPROXY_TLS_IMAGE" >/dev/null 2>&1; then
  build_tls_proxy
fi

(
  umask 077
  cat "$CLIPROXY_RENDERED_CONFIG" >"$CLIPROXY_CONFIG_PATH.new"
  mv -f "$CLIPROXY_CONFIG_PATH.new" "$CLIPROXY_CONFIG_PATH"
  # sops-nix's files are 0400, and cp keeps that mode, so each copy replaces the file.
  if [ -s "${CLIPROXY_DNS_TOKEN_FILE:-}" ]; then
    cat "$CLIPROXY_DNS_TOKEN_FILE" >"$CLIPROXY_CLOUDFLARE_TOKEN_PATH.new"
  else
    : >"$CLIPROXY_CLOUDFLARE_TOKEN_PATH.new"
  fi
  mv -f "$CLIPROXY_CLOUDFLARE_TOKEN_PATH.new" "$CLIPROXY_CLOUDFLARE_TOKEN_PATH"
)
chmod 600 "$CLIPROXY_CONFIG_PATH"

# The Cloudflare provider rejects an empty token, and a provider error fails the whole Caddy
# config. Without a token the public site stays out of the config so the share host still works.
if [ -s "$CLIPROXY_CLOUDFLARE_TOKEN_PATH" ]; then
  cat >"$PUBLIC_SITE.new" <<SITE
https://$CLIPROXY_PUBLIC_HOST {
	tls {
		dns cloudflare {file./run/secrets/cloudflare-dns-token}
		resolvers 1.1.1.1
	}
	import api
}
SITE
  mv "$PUBLIC_SITE.new" "$PUBLIC_SITE"
else
  rm -f "$PUBLIC_SITE"
  echo "cliproxy-up: no Cloudflare DNS token, $CLIPROXY_PUBLIC_HOST left out of the tls-proxy" >&2
fi

docker compose up -d
if [ -z "${CLIPROXY_TS_AUTHKEY:-}" ]; then
  docker rm -f cliproxy-share cliproxy-tls-proxy >/dev/null 2>&1 || true
fi

ensure_dns

for container in "${!replaced[@]}"; do
  keep_previous "$container" "${replaced[$container]}" ||
    echo "cliproxy-up: warning: could not keep the previous image of $container" >&2
done
if [ "${#replaced[@]}" -gt 0 ]; then
  docker image prune -f --filter label=dev.risoluto.cliproxy.build-stage=tls-proxy >/dev/null || true
fi
finish
