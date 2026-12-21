# The VM test of nixosModules/gastrodili-web.nix on gastrodili-web's own
# configuration: the site root, the reload handshake through the path unit, the
# confinement of Caddy, of the reload unit and of the deploy user, the
# firewall, sshd, the gate of the nightly upgrade, the host's hardening and
# Tailscale before its login. The deploy tool itself runs against a VM by hand
# (docs/gastrodili-web.md, Tests).
{ inputs, host }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
in
{
  # The system with the server's facts, so a change that no longer builds
  # shows before the nightly upgrade or a reinstall.
  gastrodili-web-system = host.config.system.build.toplevel;

  gastrodili-web = pkgs.testers.runNixOSTest {
    name = "gastrodili-web";
    nodes.server =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        imports = [ ../machines/gastrodili-web/configuration.nix ];
        system.stateVersion = "27.05";
        # The nightly upgrade runs only when the test starts it, against a
        # local repository and a file in place of GitHub's list of runs.
        systemd.timers.nixos-upgrade.wantedBy = lib.mkForce [ ];
        systemd.services.nixos-upgrade.environment = {
          REPOSITORY = lib.mkForce "file:///var/lib/upstream";
          VALIDATION_RUNS = lib.mkForce "file:///var/lib/runs.json";
        };
        environment.systemPackages = [ pkgs.gitMinimal ];
        oruc.gastrodiliWeb.deployKeys = lib.mkForce [ keys.snakeOilPublicKey ];
        oruc.gastrodiliWeb.monitorKeys = lib.mkForce [ keys.snakeOilPublicKey ];
        # The VM's tailscaled never logs in, so the SSH fallback reads
        # Tailscale's state from a stand-in script while the test has put one
        # at /run/tailscale-stand-in, and from tailscale otherwise.
        systemd.services.public-ssh-fallback.environment.TAILSCALE = lib.mkForce (
          toString (
            pkgs.writeShellScript "tailscale" ''
              if [ -e /run/tailscale-stand-in ]; then
                exec ${pkgs.bash}/bin/bash /run/tailscale-stand-in "$@"
              fi
              exec ${lib.getExe config.services.tailscale.package} "$@"
            ''
          )
        );
      };
    nodes.client = {
      environment.systemPackages = [ pkgs.curl ];
      system.stateVersion = "27.05";
    };
    testScript = ''
      private_key = "${keys.snakeOilPrivateKey}"
    ''
    + builtins.readFile ./gastrodili-web/test.py;
  };
}
