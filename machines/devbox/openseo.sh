#!/usr/bin/env bash
set -euo pipefail

usage="usage: openseo.sh wait FILE|up|stop|health|backup|resume|restore FOLDER"
unit=openseo.service
applied=$XDG_RUNTIME_DIR/openseo/applied

# Every command that changes the stack holds this lock, so a check never
# restarts a runtime that a backup stopped.
lock() {
  exec 9>"$XDG_RUNTIME_DIR/openseo.lock"
  flock "$@" 9
}

fingerprint() {
  docker compose config | sha256sum
}

# compose.yaml refuses every command while the key is unset. Stopping,
# restarting and archiving existing containers need no real value.
without_secret() {
  export STORAGE_SECRET_KEY=${STORAGE_SECRET_KEY:-unread}
}

wait_for() {
  for _ in {1..60}; do
    [[ -s $1 ]] && return
    sleep 1
  done
  echo "the Infisical Agent wrote no $1 within 60 s" >&2
  return 1
}

up() {
  if [[ -z ${STORAGE_SECRET_KEY-} ]]; then
    echo "openseo.env of the Infisical Agent holds no STORAGE_SECRET_KEY" >&2
    return 1
  fi
  lock -w 900
  docker compose up -d --quiet-pull --force-recreate init web crawl-gateway
  fingerprint >"$applied"
}

health() {
  case $(systemctl --user show -P ActiveState "$unit") in
    active) ;;
    failed)
      echo "$unit failed, so this run starts it again"
      systemctl --user start "$unit"
      return
      ;;
    *) return ;;
  esac

  # A reload needs a working runtime, so a failed one leaves the check to run.
  local result=0
  if [[ -n ${STORAGE_SECRET_KEY-} && $(fingerprint) != "$(<"$applied")" ]]; then
    echo "a secret changed, so this run applies it"
    systemctl --user reload "$unit" && return
    result=1
  fi

  without_secret
  lock -n || return "$result"
  local failed=$XDG_RUNTIME_DIR/openseo/check-failed restarts=$STATE_DIRECTORY/restarts
  if curl -fsS -m 10 -o /dev/null "http://127.0.0.1:$PORT/api/health"; then
    rm -f "$failed"
    return "$result"
  fi
  if [[ ! -e $failed ]]; then
    touch "$failed"
    echo "the first failed check; a second one in a row restarts the runtime"
    return "$result"
  fi

  touch "$restarts"
  local recent
  recent=$(awk -v since=$((EPOCHSECONDS - 6 * 3600)) '$1 > since' "$restarts")
  if [[ $(grep -c . <<<"$recent") -ge 3 ]]; then
    echo "OpenSEO does not answer after 3 restarts of its runtime in 6 hours, so this run leaves it alone" >&2
    return 1
  fi
  printf '%s\n' "$recent" "$EPOCHSECONDS" | grep . >"$restarts"
  echo "two failed checks in a row: the runtime's last log lines follow, then its restart"
  docker compose logs --no-color --tail 200 runtime
  docker compose restart runtime
  rm "$failed"
  return "$result"
}

backup() {
  if ! systemctl --user is-active --quiet "$unit"; then
    echo "$unit is not active, so there is nothing to back up" >&2
    return 1
  fi
  without_secret
  lock -w 900
  local backups=$STATE_DIRECTORY/backups new
  new=$backups/$(date -u +%Y-%m-%dT%H%M%SZ)
  mkdir -p "$backups"
  rm -rf -- "$backups"/*.partial
  node "$OPENSEO_BACKUP" backup "$new.partial"
  mv -- "$new.partial" "$new"
  find "$backups" -mindepth 1 -maxdepth 1 -type d -name '20*Z' -mtime +6 -exec rm -r -- {} +
}

# A backup that systemd or a shutdown kills leaves the stack stopped.
resume() {
  if [[ $SERVICE_RESULT == success ]] || ! systemctl --user is-active --quiet "$unit"; then
    return
  fi
  without_secret
  docker compose start storage runtime crawl-gateway web
}

restore() {
  if systemctl --user is-active --quiet "$unit"; then
    echo "stop $unit before a restore" >&2
    return 1
  fi
  lock -w 900
  node "$OPENSEO_BACKUP" restore "$1"
}

case ${1-} in
  up | health | backup | resume) "$1" ;;
  stop)
    without_secret
    lock -w 900
    docker compose stop
    ;;
  wait) wait_for "${2:?$usage}" ;;
  restore) restore "${2:?$usage}" ;;
  *)
    echo "$usage" >&2
    exit 2
    ;;
esac
