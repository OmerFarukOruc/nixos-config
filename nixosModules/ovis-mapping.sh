#!/usr/bin/env bash
action=$1
port=$2
target=http://127.0.0.1:7317
owner=${STATE_DIRECTORY:?}/mapping
exec 9>"$STATE_DIRECTORY/lock"
flock -n 9
tailscale wait --timeout=60s
host=$(tailscale status --json | jq -er 'select(.BackendState=="Running") | .Self.DNSName | select(length>1) | rtrimstr(".")')
key=$host:$port

mapping_state() {
  tailscale serve status --json | jq -er --arg key "$key" --arg port "$port" --arg target "$target" '
    def forport: (. // {}) | with_entries(select(.key | endswith(":" + $port)));
    if type != "object" or (.AllowFunnel | forport | length) != 0 then "conflict"
    elif (.TCP[$port] == null and (.Web | forport) == {}) then "free"
    elif .TCP[$port] == {HTTPS:true} and (.Web | forport) == {($key):{Handlers:{"/":{Proxy:$target}}}} then "mapped"
    else "conflict" end'
}

state=$(mapping_state)
if [[ -f $owner.pending ]]; then
  [[ $(<"$owner.pending") == "$key $target" && $state != conflict ]] || {
    echo "Pending Serve operation conflicts with current handlers" >&2
    exit 1
  }
  if [[ $state == mapped ]]; then
    mv "$owner.pending" "$owner"
  else
    rm -- "$owner.pending"
  fi
fi
if [[ -f $owner ]]; then
  [[ $(<"$owner") == "$key $target" ]] || {
    echo "Ovis Serve ownership changed" >&2; exit 1
  }
elif [[ $state != free ]]; then
  echo "Serve port $port already has an unmanaged handler" >&2
  exit 1
fi
case "$action:$state" in
  start:free)
    printf '%s %s\n' "$key" "$target" >"$owner.new"
    mv "$owner.new" "$owner.pending"
    tailscale serve --bg --https="$port" "$target" >/dev/null
    [[ $(mapping_state) == mapped ]] || {
      echo "Ovis mapping verification failed" >&2; exit 1
    }
    mv "$owner.pending" "$owner"
    ;;
  start:mapped) ;;
  stop:mapped)
    tailscale serve --https="$port" off >/dev/null
    [[ $(mapping_state) == free ]] || {
      echo "Serve port still in use" >&2; exit 1
    }
    rm -- "$owner"
    ;;
  stop:free) rm -f -- "$owner" ;;
  *)
    echo "Refusing to modify Serve port $port with conflicting configuration" >&2; exit 1
    ;;
esac
