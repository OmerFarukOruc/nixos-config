# gastrodili-web, the VPS that serves the gastrodili website
# (docs/gastrodili-web.md). ./facts.nix holds what only the rented server
# decides.
{ lib, ... }:
let
  sharedKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMV6Kg6JIDEOFDbA5ezTsHnxFq2fXzB75x0+tybHlB/h omer-all-devices";
  # DECISION, Omer's to change (2026-12-20): the key that omer holds on
  # devbox logs in as the deploy user, never as root, so agents there can
  # deploy the site. It is not the devbox key of the servers' list.
  devboxDeployKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJBFdXJz4cbCb1zbXHoSBicUeyodRfaKKKY1ztKIHu3m omer@devbox-deploy";
  # The runner gastrodili-publish on devbox, whose jobs run only workflows of
  # main (nixosModules/gastrodili-runners.nix). It works only from a tailnet
  # address.
  publishKey = ''from="100.64.0.0/10,fd7a:115c:a1e0::/48" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICG0tg76h6VA4bR03Eic4M3I7V6G5+jaZTDxB91lDdF5 gastrodili-publish@devbox'';
  # The hourly health check on devbox; its private half is
  # /var/lib/gastrodili-health/id_ed25519 there.
  healthCheckKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK6Bz/XYwkShiTkzIw4ZDZtibfOZ2GDk81SX7gmX/HL9 gastrodili-health@devbox";
  # DECISION, Omer's to change: root takes only Omer's shared key of the
  # servers' list, not devbox's key nor the co-admin's.
  rootKeys = builtins.filter (lib.hasSuffix " omer-all-devices") (
    import ../../nixosModules/server-root-keys.nix
  );
in
{
  imports = [ ../../nixosModules/gastrodili-web.nix ];

  networking.hostName = "gastrodili-web";
  # The night window of the automatic upgrades is local time.
  time.timeZone = "Europe/Istanbul";

  oruc.gastrodiliWeb = {
    enable = true;
    # Omer's shared key, because the deploy tool runs on his PCs, the key of
    # omer on devbox, and the key of the runner that publishes main.
    deployKeys = [
      sharedKey
      devboxDeployKey
      publishKey
    ];
    monitorKeys = [ healthCheckKey ];
  };

  # DECISION, Omer's to change: the journal, which holds Caddy's own log,
  # keeps entries for one month.
  services.journald.settings.Journal.MaxRetentionSec = "1month";

  # Root logs in by key alone, as on devbox, for nixos-anywhere and later
  # rebuilds. No user has a password, so a console login needs the provider's
  # rescue system.
  users.mutableUsers = false;
  users.users.root.openssh.authorizedKeys.keys = rootKeys;
  assertions = [
    {
      assertion = rootKeys == [ sharedKey ];
      message = "gastrodili-web: nixosModules/server-root-keys.nix must hold Omer's shared key, and no other key with its comment omer-all-devices, or root has no way in.";
    }
  ];
  services.openssh = {
    settings = {
      PermitRootLogin = "prohibit-password";
      AllowUsers = [ "root" ];
    };
    extraConfig = ''
      Match User root
        AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
    '';
  };
}
