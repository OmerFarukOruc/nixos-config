{
  config,
  lib,
  pkgs,
  ...
}:
# NextDNS reaches this host through Tailscale: the tailnet's DNS settings name
# the NextDNS profile as the global nameserver with "Override DNS servers" on,
# and `--accept-dns=true` (connectivity.nix) makes tailscale0 the default route
# of every lookup. No host setting names the profile (docs/home-network.md).
let
  probeServers = [
    "45.90.28.0"
    "45.90.30.0"
  ];
  # Lives in /run, so a reboot ends captive mode.
  marker = "/run/captive-dns";
  captiveDns = pkgs.writeShellApplication {
    name = "captive-dns";
    runtimeInputs = [
      config.services.tailscale.package
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      # One switch at a time, so a tailscaled restart cannot interleave with a manual one.
      if [[ ''${1:-status} != status ]]; then
        exec 9>${marker}.lock
        flock 9
      fi
      # The marker changes only after tailscale set succeeds, so it never claims a state Tailscale lacks.
      case ''${1:-status} in
        on)
          tailscale set --accept-dns=false
          touch ${marker}
          echo "The network's own DNS until the network reports full connectivity, 'captive-dns off' or a reboot."
          ;;
        off)
          tailscale set --accept-dns=true
          rm -f ${marker}
          echo "NextDNS through Tailscale again."
          ;;
        reapply)
          # tailscaled-set applies --accept-dns=true each time tailscaled starts.
          if [[ -e ${marker} ]]; then tailscale set --accept-dns=false; fi
          ;;
        status)
          if [[ -e ${marker} ]]; then echo on; else echo off; fi
          ;;
        *)
          echo "usage: captive-dns on|off|status" >&2
          exit 64
          ;;
      esac
    '';
  };
  followPortal = pkgs.writeShellApplication {
    name = "captive-dns-follow-portal";
    runtimeInputs = [
      captiveDns
      pkgs.coreutils
      pkgs.dnsutils
      pkgs.gnugrep
    ];
    text = ''
      # DoH to NextDNS's addresses, the way Tailscale's resolver reaches it.
      nextdns_answers() {
        local server answer
        for server in ${lib.escapeShellArgs probeServers}; do
          answer=$(dig +https +tls-ca +tls-hostname=dns.nextdns.io +time=3 +tries=1 +short "@$server" nixos.org A) || continue
          grep -qE '^[0-9.]+$' <<<"$answer" && return 0
        done
        return 1
      }

      nextdns_answers_with_retries() {
        local try
        for try in 1 2 3 4 5; do
          nextdns_answers && return 0
          (( try == 5 )) || sleep 3
        done
        return 1
      }

      [[ $2 == connectivity-change ]] || exit 0
      state=$(captive-dns status)
      case ''${CONNECTIVITY_STATE:-} in
        PORTAL) [[ $state == on ]] || captive-dns on ;;
        LIMITED) if [[ $state == off ]] && ! nextdns_answers; then captive-dns on; fi ;;
        FULL) if [[ $state == on ]] && nextdns_answers_with_retries; then captive-dns off; fi ;;
        NONE) [[ $state == off ]] || captive-dns off ;;
      esac
    '';
  };
in
{
  services.resolved.enable = true;

  # Nothing on the host reads it; it stays so a check can compare a router,
  # Tailscale or Windows setting against the ID without printing it.
  sops.secrets.nextdns-profile = { };

  environment.systemPackages = [ captiveDns ];

  networking.networkmanager.dispatcherScripts = [ { source = lib.getExe followPortal; } ];

  systemd.services.tailscaled-set.serviceConfig.ExecStartPost = "${lib.getExe captiveDns} reapply";
}
