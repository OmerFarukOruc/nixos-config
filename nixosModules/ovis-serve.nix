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
    ports = lib.mkOption {
      type = lib.types.attrsOf lib.types.port;
      default = { };
      example = {
        alice = 7318;
      };
      description = "The loopback port of each user's own Ovis. The machine's user has 7317. Behind Caddy the firewall lets only that user, root and Caddy connect to it.";
    };
  };
  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        oruc.ovis.ports.${user} = 7317;
        home-manager.users = lib.mapAttrs (_: _: {
          imports = [ ../home-manager/modules/ovis.nix ];
        }) cfg.ports;
      }
      (lib.mkIf cfg.serve {
        assertions = [
          {
            assertion = lib.attrNames cfg.ports == [ user ];
            message = "Tailscale Serve publishes one Ovis, the one of oruc.machine.user.";
          }
        ];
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
          -A ovis-local -m owner --uid-owner caddy -j RETURN
          ${lib.concatStringsSep "\n" (
            lib.mapAttrsToList (
              owner: port: "-A ovis-local -p tcp --dport ${toString port} -m owner --uid-owner ${owner} -j RETURN"
            ) cfg.ports
          )}
          -A ovis-local -p tcp -j REJECT --reject-with tcp-reset
          COMMIT
          RULES
            for port in ${lib.escapeShellArgs (lib.attrValues cfg.ports)}; do
              "$ipt" -w -C OUTPUT -o lo -p tcp --dport "$port" -j ovis-local 2>/dev/null ||
                "$ipt" -w -I OUTPUT -o lo -p tcp --dport "$port" -j ovis-local
            done
          done
        '';
      })
    ]
  );
}
