# The host's encrypted secrets, as oruc.secretFiles."<name>". They come from the
# flake input `secrets`, whose folder <host>/ must be the snapshot that this
# revision's lock names (secrets-snapshot/README.md). Only a read of a file or
# of the system itself checks it, so every other option evaluates without one.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  host = config.oruc.machine.name;
  folder = "${inputs.secrets}/${host}";
  # Only the tracked fixtures carry their own lock beside the host folders.
  fixture = builtins.pathExists "${inputs.secrets}/lock.json";

  snapshot = import ../secrets-snapshot/verify.nix {
    inherit host;
    kind = if fixture then "fixture" else "live";
    lock = lib.importJSON (
      if fixture then ../ci/secrets-fixtures/lock.json else ../secrets-snapshot/lock.json
    );
    # A store path of its own, so a system depends on its host's folder alone.
    src =
      if builtins.pathExists folder then
        builtins.path {
          path = folder;
          name = "secrets-${host}";
        }
      else
        folder;
  };
in
{
  imports = lib.optional fixture ./secrets-fixture.nix;

  options.oruc.secretFiles = lib.mkOption {
    type = lib.types.attrsOf lib.types.path;
    readOnly = true;
    description = "The host's sops files by name, for sopsFile.";
  };

  # deploy.sh and scripts/install-host.sh build it from the revision they
  # install, so it reads the schema of that revision's lock.
  options.oruc.secretsSnapshotProgram = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    default = (import ../secrets-snapshot { inherit pkgs; }).resolver;
    description = "The secrets-snapshot program of this revision.";
  };

  config = {
    # Every host has the program and the inbox, so a new lock is only data.
    environment.systemPackages = [ config.oruc.secretsSnapshotProgram ];
    systemd.tmpfiles.settings.secrets-snapshot =
      lib.genAttrs
        [
          "/var/lib/secrets-snapshot"
          "/var/lib/secrets-snapshot/inbox"
        ]
        (_: {
          d = {
            mode = "0755";
            user = "root";
            group = "root";
          };
        });

    oruc.secretFiles = snapshot.files;
    environment.etc.secrets-snapshot.text = snapshot.marker;
  };
}
