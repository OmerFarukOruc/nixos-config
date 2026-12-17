# shellcheck shell=bash
# shellcheck disable=SC2016,SC2034,SC2086,SC2154,SC2155
check captive-dns-off "$(captive-dns status)" test "$(captive-dns status)" = off
check captive-dns-dispatcher "NetworkManager runs captive-dns-follow-portal" \
  bash -c 'grep -lq nextdns_answers_with_retries /etc/NetworkManager/dispatcher.d/*'
check nextdns-secret "/run/secrets/nextdns-profile" sudo test -s /run/secrets/nextdns-profile
check tailscale0-default-route "tailscale0 takes every lookup (~.)" bash -c 'resolvectl domain tailscale0 | grep -q "~\.$"'
nextdns_test=$(curl -s --max-time 10 "https://x$(date +%s%N).test.nextdns.io/")
# Functions read the response and the profile from variables and files, so neither reaches a command line.
nextdns_via_tailscale() {
  jq -e '.status == "ok" and .protocol == "DOH" and .clientName == "tailscale"' <<<"$nextdns_test" >/dev/null
}
check nextdns-through-tailscale "$(jq -c '{status, protocol, clientName}' <<<"$nextdns_test" 2>/dev/null)" nextdns_via_tailscale
tailscale_resolver_is_profile() {
  local resolvers
  resolvers=$(tailscale dns status | sed -n '/^Resolvers/,/^$/p' | grep -E '^ *- ')
  [[ $(grep -c . <<<"$resolvers") == 1 ]] || {
    echo "not exactly one global resolver" >&2; return 1
  }
  sed -nE 's#^ *- https://dns\.nextdns\.io/([^/?]+)(\?.*)?$#\1#p' <<<"$resolvers" | sudo grep -qxFf /run/secrets/nextdns-profile
}
check tailscale-resolver-is-profile "Tailscale's only global resolver is the profile in /run/secrets/nextdns-profile" tailscale_resolver_is_profile
check public-name-resolves "resolvectl query nixos.org" resolvectl query nixos.org
risoluto_answer=$(resolvectl query --cache=no --legend=no openchamber.risoluto.dev 2>/dev/null | awk 'NR == 1 { print $2 }')
check risoluto-dev-allowlisted "openchamber.risoluto.dev -> ${risoluto_answer:-no answer}" \
  bash -c '[[ $1 == 100.* ]]' _ "$risoluto_answer"
statuslantern_answer=$(resolvectl query --cache=no --legend=no signoz.statuslantern.com 2>/dev/null | awk 'NR == 1 { print $2 }')
check statuslantern-com-allowlisted "signoz.statuslantern.com -> ${statuslantern_answer:-no answer}" \
  bash -c '[[ $1 == 100.* ]]' _ "$statuslantern_answer"
tailnet_name=$(tailscale status --json --peers=false 2>/dev/null |
  sed -n 's/^ *"DNSName": "\(.*\)\.",$/\1/p')
check tailscale-running "${tailnet_name:-not logged in}" test -n "$tailnet_name"
check magicdns-resolves "$tailnet_name" resolvectl query "$tailnet_name"
for discord_name in discord.com gateway.discord.gg cdn.discordapp.com; do
  discord_answer=$(resolvectl query --cache=no --legend=no -4 "$discord_name" 2>/dev/null | awk 'NR == 1 { print $2 }')
  check "${discord_name//./-}-resolves" "$discord_name -> ${discord_answer:-no answer}" \
    bash -c '[[ -n $1 && $1 != 0.0.0.0 ]]' _ "$discord_answer"
done
