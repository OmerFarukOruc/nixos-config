# The VM test of nixosModules/gastrodili-web.nix on gastrodili-web's own
# configuration: the site root, the reload handshake through the path unit, and
# the confinement of Caddy, of the reload unit and of the deploy user. The
# deploy tool itself runs against a VM by hand (docs/gastrodili-web.md, Tests).
{ inputs, host }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  keys = import "${pkgs.path}/nixos/tests/ssh-keys.nix" pkgs;
in
{
  # The system with the placeholder facts, so a change that no longer builds
  # shows before the install.
  gastrodili-web-system = host.config.system.build.toplevel;

  gastrodili-web = pkgs.testers.runNixOSTest {
    name = "gastrodili-web";
    nodes.server =
      { lib, ... }:
      {
        imports = [ ../machines/gastrodili-web/configuration.nix ];
        system.stateVersion = "27.05";
        system.autoUpgrade.enable = lib.mkForce false;
        oruc.gastrodiliWeb.deployKeys = lib.mkForce [ keys.snakeOilPublicKey ];
        users.users.root.openssh.authorizedKeys.keys = lib.mkForce [ ];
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
