# tailscaled answers every local user who can reach its socket, so its folder lets
# in root, the administrators and the services that ask it for the tailnet's state.
{ config, pkgs, ... }:
{
  systemd.services.tailscaled.serviceConfig = {
    RuntimeDirectoryMode = "0710";
    ExecStartPre = [
      "${pkgs.acl}/bin/setfacl -m g:wheel:x,u:${config.systemd.services.gastrodili-health.serviceConfig.User}:x /run/tailscale"
    ];
  };
}
