# Only root, the administrators and the services that ask for the tailnet's state
# use tailscaled's socket.
{ config, pkgs, ... }:
{
  systemd.services.tailscaled.serviceConfig = {
    RuntimeDirectoryMode = "0710";
    ExecStartPre = [
      "${pkgs.acl}/bin/setfacl -m g:wheel:x,u:${config.systemd.services.gastrodili-health.serviceConfig.User}:x /run/tailscale"
    ];
  };
}
