# The flake check host-identity: a host moves its sops files from the key derived
# from its SSH host key to the identity it makes itself
# (nixosModules/host-identity.nix). Each stage is a system of its own that names
# its own ciphertext, as a revision with its own secrets does.
{ inputs }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  toolchain = import ../secrets-toolchain { inherit pkgs; };
  stage =
    number: modules:
    { lib, ... }:
    {
      imports = modules;
      sops.defaultSopsFile = lib.mkForce "/var/lib/stages/${toString number}.yaml";
    };
in
{
  host-identity = pkgs.testers.runNixOSTest {
    name = "host-identity";
    globalTimeout = 1800;

    nodes.machine =
      { config, ... }:
      {
        imports = [
          inputs.sops-nix.nixosModules.sops
          ../nixosModules/secrets-readable.nix
        ];
        # Each reboot starts the system the last switch made the default.
        virtualisation = {
          useBootLoader = true;
          useEFIBoot = true;
        };
        boot.loader = {
          limine.enable = true;
          efi.canTouchEfiVariables = true;
          timeout = 0;
        };
        system.switch.enable = true;
        environment.etc.repository-scripts.source = ../scripts;
        environment.systemPackages = [
          toolchain.package
          pkgs.jq
          pkgs.ssh-to-age
        ];

        # The test makes every key and file, so none is in the store.
        sops = {
          validateSopsFiles = false;
          defaultSopsFile = "/var/lib/stages/1.yaml";
          age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
          secrets.token = { };
          secrets.password-hash.neededForUsers = true;
        };
        users.mutableUsers = false;
        users.users.probe = {
          isNormalUser = true;
          hashedPasswordFile = config.sops.secrets.password-hash.path;
        };

        specialisation = {
          identity.configuration = stage 1 [ ../nixosModules/host-identity.nix ];
          both.configuration = stage 2 [ ../nixosModules/host-identity.nix ];
          alone.configuration =
            { lib, ... }:
            {
              imports = [ (stage 3 [ ../nixosModules/host-identity.nix ]) ];
              sops.age.sshKeyPaths = lib.mkForce [ ];
            };
        };
      };

    testScript = builtins.readFile ./host-identity/test.py;
  };
}
