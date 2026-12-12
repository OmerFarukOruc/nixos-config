{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.ovis;
  inherit (config.oruc.machine) user;
  mapping = pkgs.writeShellApplication {
    name = "ovis-mapping";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.tailscale
      pkgs.util-linux
    ];
    text = builtins.readFile ./ovis-mapping.sh;
  };
in
{
  options.oruc.ovis = {
    enable = lib.mkEnableOption "Ovis on loopback";
    serve = lib.mkEnableOption "private Tailscale HTTPS access to Ovis";
    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 443;
    };
  };
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        home-manager.users.${user}.imports = [ ../home-manager/modules/ovis.nix ];
      }
      (lib.mkIf cfg.serve {
        oruc.ownerLoopbackPorts = [ 7317 ];
        oruc.failurePopupUnits = [ "ovis-serve" ];
        systemd.services.ovis-serve = {
          description = "Publish Ovis privately through Tailscale Serve";
          requires = [
            "tailscaled.service"
            "nftables.service"
          ];
          after = [
            "tailscaled.service"
            "nftables.service"
          ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            StateDirectory = "ovis-serve";
            StateDirectoryMode = "0700";
            ExecStop = "${lib.getExe mapping} stop ${toString cfg.httpsPort}";
          };
          script = "exec ${lib.getExe mapping} start ${toString cfg.httpsPort}";
        };
      })
      (lib.mkIf (!cfg.serve) {
        assertions = [
          {
            assertion = config.networking.firewall.enable && !config.networking.nftables.enable;
            message = "The Ovis Caddy proxy requires the iptables loopback policy.";
          }
        ];
        networking.firewall.extraCommands = ''
          for ipt in iptables ip6tables; do
            "$ipt" -w -N ovis-local 2>/dev/null || true
            "$ipt-restore" -w --noflush <<'RULES'
          *filter
          -F ovis-local
          -A ovis-local -m owner --uid-owner 0 -j RETURN
          -A ovis-local -m owner --uid-owner ${user} -j RETURN
          -A ovis-local -m owner --uid-owner caddy -j RETURN
          -A ovis-local -p tcp -j REJECT --reject-with tcp-reset
          COMMIT
          RULES
            "$ipt" -w -C OUTPUT -o lo -p tcp --dport 7317 -j ovis-local 2>/dev/null ||
              "$ipt" -w -I OUTPUT -o lo -p tcp --dport 7317 -j ovis-local
          done
        '';
      })
    ]
  );
}
