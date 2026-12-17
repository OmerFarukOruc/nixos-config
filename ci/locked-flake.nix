# A folder like this repository for a VM without a network: the scripts and the
# guard of the secrets snapshot, and a flake whose hosts are systems that the
# VM's store already holds. systems.json names the system of each host. Once
# secrets-snapshot/lock.json exists, a system evaluates only with the snapshot
# that the lock names for its host, through the verify.nix of the real hosts.
{ pkgs }:
let
  program = (import ../secrets-snapshot { inherit pkgs; }).resolver;
  flake = pkgs.writeText "flake.nix" ''
    {
      inputs.secrets = {
        url = "path:./secrets-snapshot/placeholder";
        flake = false;
      };
      outputs =
        { self, secrets }:
        let
          inherit (builtins) fromJSON mapAttrs pathExists readFile seq;
          built = path: builtins.appendContext path { ''${path}.path = true; };
          lock = ./secrets-snapshot/lock.json;
          guard =
            host:
            if pathExists lock then
              (import ./secrets-snapshot/verify.nix {
                inherit host;
                kind = "live";
                lock = fromJSON (readFile lock);
                src = "''${secrets}/''${host}";
              }).digest
            else
              null;
        in
        {
          nixosConfigurations = mapAttrs (host: system: {
            config = {
              oruc = {
                machine.deployLogin = null;
                secretsSnapshotProgram = built "${program}";
              };
              system.build.toplevel = seq (guard host) (built system);
            };
          }) (fromJSON (readFile ./systems.json));
        };
    }
  '';
in
pkgs.runCommand "locked-flake" { } ''
  mkdir -p $out/scripts/lib
  cp ${flake} $out/flake.nix
  cp ${../deploy.sh} $out/deploy.sh
  cp ${../scripts/deliver-secrets.sh} $out/scripts/deliver-secrets.sh
  cp ${../scripts/install-host.sh} $out/scripts/install-host.sh
  cp ${../scripts/lib/deploy-target.sh} $out/scripts/lib/deploy-target.sh
  cp ${../scripts/lib/secrets-input.sh} $out/scripts/lib/secrets-input.sh
  cp ${../scripts/lib/ssh.sh} $out/scripts/lib/ssh.sh
  cp -r --no-preserve=mode ${../secrets-snapshot} $out/secrets-snapshot
  rm -f $out/secrets-snapshot/lock.json
  chmod +x $out/deploy.sh $out/scripts/*.sh
''
