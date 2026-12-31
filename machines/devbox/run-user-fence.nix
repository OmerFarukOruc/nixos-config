# Firewall commands that keep USER's packets off loopback and the tailnet, except
# DNS and what RULES let through.
user: rules: ''
  iptables -w -N ${user}-out 2>/dev/null || true
  ip6tables -w -N ${user}-out 2>/dev/null || true
  iptables-restore -w --noflush <<'RULES'
  *filter
  -F ${user}-out
  -A ${user}-out -o lo -d 127.0.0.53 -p udp --dport 53 -j RETURN
  -A ${user}-out -o lo -d 127.0.0.53 -p tcp --dport 53 -j RETURN
  -A ${user}-out -o lo -d 127.0.0.54 -p udp --dport 53 -j RETURN
  -A ${user}-out -o lo -d 127.0.0.54 -p tcp --dport 53 -j RETURN
  -A ${user}-out -o lo -j REJECT
  ${builtins.concatStringsSep "\n" (
    map (rule: "-A ${user}-out ${rule}") (rules ++ [ "-o tailscale0 -j REJECT" ])
  )}
  COMMIT
  RULES
  ip6tables-restore -w --noflush <<'RULES'
  *filter
  -F ${user}-out
  -A ${user}-out -o lo -j REJECT
  -A ${user}-out -o tailscale0 -j REJECT
  COMMIT
  RULES
  iptables -w -C OUTPUT -m owner --uid-owner ${user} -j ${user}-out 2>/dev/null ||
    iptables -w -I OUTPUT -m owner --uid-owner ${user} -j ${user}-out
  ip6tables -w -C OUTPUT -m owner --uid-owner ${user} -j ${user}-out 2>/dev/null ||
    ip6tables -w -I OUTPUT -m owner --uid-owner ${user} -j ${user}-out
''
