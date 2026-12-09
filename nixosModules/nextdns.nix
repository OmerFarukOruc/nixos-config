{
  config,
  lib,
  pkgs,
  ...
}:
let
  profile = config.sops.placeholder.nextdns-profile;
  device = config.networking.hostName;
  servers = [
    "45.90.28.0"
    "45.90.30.0"
  ];
  captiveDns = pkgs.writeShellApplication {
    name = "captive-dns";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      dropin=/run/systemd/resolved.conf.d/zz-captive-dns.conf
      case ''${1:-status} in
        on)
          mkdir -p "''${dropin%/*}"
          printf '%s\n' '[Resolve]' 'DNS=' 'Domains=' 'DNSOverTLS=no' 'DNSSEC=no' >"$dropin"
          systemctl reload systemd-resolved || {
            rm -f "$dropin"
            exit 1
          }
          echo "Plain DNS from the network until the network reports full connectivity, 'captive-dns off' or a reboot."
          ;;
        off)
          rm -f "$dropin"
          systemctl reload systemd-resolved
          echo "DNS-over-TLS to NextDNS again."
          ;;
        status)
          if [[ -e $dropin ]]; then echo on; else echo off; fi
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
      nextdns_answers() {
        local server
        for server in ${lib.escapeShellArgs servers}; do
          dig +tls +time=3 +tries=1 +short "@$server" nixos.org A | grep -qE '^[0-9.]+$' && return 0
        done
        return 1
      }

      nextdns_answers_within_15s() {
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
        FULL) if [[ $state == on ]] && nextdns_answers_within_15s; then captive-dns off; fi ;;
        NONE) [[ $state == off ]] || captive-dns off ;;
      esac
    '';
  };
in
{
  assertions = [
    {
      assertion = builtins.stringLength device <= 56 && !lib.hasInfix "--" device;
      message = "nextdns.nix: the host name '${device}' must be at most 56 characters and hold no '--', because NextDNS reads it from the first DNS label before the 6-character profile ID and turns '--' into a space.";
    }
  ];

  services.resolved = {
    enable = true;
    settings.Resolve = {
      DNS = map (server: "${server}#dns.nextdns.io") servers;
      DNSOverTLS = "yes";
      DNSSEC = "allow-downgrade";
      Domains = [ "~." ];
    };
  };

  sops.secrets.nextdns-profile = { };
  sops.templates."nextdns.conf" = {
    group = "systemd-resolve";
    mode = "0440";
    restartUnits = [ "systemd-resolved.service" ];
    content = ''
      [Resolve]
      DNS=
      ${lib.concatMapStrings (server: "DNS=${server}#${device}-${profile}.dns.nextdns.io\n") servers}'';
  };
  environment.etc."systemd/resolved.conf.d/nextdns.conf".source =
    config.sops.templates."nextdns.conf".path;

  environment.systemPackages = [ captiveDns ];

  networking.networkmanager.dispatcherScripts = [ { source = lib.getExe followPortal; } ];
}
