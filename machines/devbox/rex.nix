{
  config,
  inputs,
  lib,
  ...
}:
let
  accounts = config.sops.templates."rex-accounts.jsonc";
  rex = config.services.rex.loginServer;
in
{
  imports = [ inputs.rex.nixosModules.default ];

  sops.templates."rex-accounts.jsonc" = {
    content = builtins.toJSON {
      version = 1;
      accounts.${config.oruc.machine.user}.principals = [
        "tailscale:${config.sops.placeholder.rex-owner-login}"
        "tailscale:tag:desktop-relay"
      ];
    };
    reloadUnits = [ "rex-login-server.service" ];
  };

  services.rex.loginServer = {
    enable = true;
    accountsFile = accounts.path;
    extraListen = [ "tailnet://:7297" ];
  };

  systemd.services.rex-login-server.serviceConfig.ExecStartPre =
    lib.mkIf (lib.any (endpoint: lib.hasPrefix "tailnet://" (lib.toLower endpoint)) rex.extraListen)
      (
        lib.escapeShellArgs [
          (lib.getExe config.services.tailscale.package)
          "wait"
        ]
      );
}
