{
  agents,
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  cfg = osConfig.oruc.ovis;
  ovis = pkgs.callPackage ../../pkgs/ovis.nix { };
  state = "${config.home.homeDirectory}/.local/state/${if cfg.serve then "ovis" else "herdr-web-ui"}";
  start = pkgs.writeShellScript "ovis-start" ''
    set -eu
    ${lib.optionalString (!cfg.serve) ''
      OVIS_TOKEN=$(<${config.oruc.ovis.tokenFile})
      [[ -n $OVIS_TOKEN ]] || { echo "Empty Ovis token" >&2; exit 1; }
      export OVIS_TOKEN
    ''}
    exec ${lib.getExe ovis}
  '';
in
{
  options.oruc.ovis.tokenFile = lib.mkOption {
    type = lib.types.str;
    default = osConfig.sops.secrets.herdr-web-token.path;
    defaultText = lib.literalExpression "osConfig.sops.secrets.herdr-web-token.path";
    description = "File that holds the token which signs a browser in to Ovis behind Caddy.";
  };

  config.systemd.user.services.ovis = {
    Unit = {
      Description = "Ovis for the local Herdr Core session";
      Requires = [ "herdr-core.service" ];
      After = [ "herdr-core.service" ];
      ConditionPathExists = "!%h/.local/state/herdr-maintenance/ui";
    };
    Service = {
      ExecStartPre = "${pkgs.systemd}/bin/systemctl --system is-active ${
        if osConfig.networking.nftables.enable then "nftables" else "firewall"
      }.service";
      ExecStart = toString start;
      UnsetEnvironment =
        "HC_SOCKET HC_SESSION HC_TERMINAL_ID HC_TERMINAL_SOCKET OVIS_TOKEN"
        + lib.optionalString (!cfg.serve) " OVIS_TAILSCALE_SERVE_ONLY";
      Environment = [
        "HOST=127.0.0.1"
        "PORT=${toString cfg.ports.${config.home.username}}"
        "OVIS_RUNTIME=herdr-core"
        "OVIS_HC_BIN=${agents.herdr-core}/bin/hc"
        "OVIS_APP_NAME=${osConfig.networking.hostName}"
        "OVIS_TELEMETRY=0"
        "OVIS_AUTO_UPDATE=0"
        "OVIS_MANAGED_CHROME=0"
        "OVIS_STATE_DIR=${state}"
        "OVIS_PASTE_DIR=${state}/paste"
        "PATH=${
          lib.makeBinPath [
            pkgs.tailscale
            pkgs.systemd
          ]
        }:/etc/profiles/per-user/${config.home.username}/bin:/run/current-system/sw/bin"
      ]
      ++ lib.optionals cfg.serve [
        "OVIS_TAILSCALE_SERVE_ONLY=1"
        "OVIS_TAILSCALE_HTTPS_PORT=${toString cfg.httpsPort}"
      ];
      Restart = "on-failure";
      RestartSec = 3;
    };
    Install.WantedBy = [ "default.target" ];
  };
}
