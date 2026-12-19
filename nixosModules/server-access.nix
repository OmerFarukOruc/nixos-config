{ config, lib, ... }:
let
  cfg = config.oruc.machine;
in
lib.mkIf (cfg.kind == "server") {
  services.tailscale = {
    useRoutingFeatures = "server";
    extraSetFlags = [
      "--ssh"
      "--advertise-exit-node"
      "--accept-dns=true"
      "--operator=${cfg.user}"
    ];
  };

  networking.firewall.allowPing = false;

  services.openssh = {
    enable = true;
    ports = [ 2222 ];
    settings = {
      PermitRootLogin = "prohibit-password";
      AllowUsers = [
        "root"
        cfg.user
      ];
    };
    extraConfig = lib.mkAfter ''
      Match User root
        AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
    '';
  };

  users.users.root.openssh.authorizedKeys.keys = import ./server-root-keys.nix;
}
