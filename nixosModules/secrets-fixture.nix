# A system built with public synthetic secrets for CI. nixosModules/secrets.nix
# imports it for a host that is evaluated with ci/secrets-fixtures.
#
# It writes etc/secrets-snapshot, which check_secrets_layout in
# scripts/lib/deploy-target.sh refuses, so the hourly install and deploy.sh
# never activate the system. Every other way to activate it refuses and
# activates nothing: its switch-to-configuration for every action, whatever
# NIXOS_NO_CHECK says, which covers nixos-rebuild and a deploy.sh from before
# that check; its activate script, which nixos-enter runs, ignoring its exit
# status; its dry-activate script; and its prepare-root, which the initrd's
# NixOS Activation service runs when a boot entry starts the system, so that
# boot stops in the initrd before the switch to the root file system. Another
# way to activate that a later nixpkgs adds is not refused. A caller can change
# things before it runs one of these: nixos-rebuild switch and boot point the
# system profile at the system first and leave it there.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  message =
    name:
    "${name}: refused. This system uses public synthetic secrets for CI and never runs on a host, so ${name} activated nothing. A caller such as nixos-rebuild may already have pointed the system profile at it.";
  refusal =
    name:
    pkgs.writeShellScript "refuse-${name}" ''
      echo ${lib.escapeShellArg (message name)} >&2
      exit 1
    '';
in
{
  assertions = [
    {
      assertion = config.boot.initrd.enable && !config.system.nixos-init.enable;
      message = "nixosModules/secrets-fixture.nix stops a boot through prepare-root, which only a system with an initrd and without nixos-init runs.";
    }
  ];

  # nixosModules/secrets.nix writes the same marker with the digest.
  environment.etc.secrets-snapshot.text = lib.mkDefault "kind=fixture\nhost=${config.networking.hostName}\n";

  system.systemBuilderCommands = lib.mkAfter ''
    mkdir -p $out/bin
    rm -f $out/bin/switch-to-configuration $out/activate $out/dry-activate $out/prepare-root
    cp ${refusal "switch-to-configuration"} $out/bin/switch-to-configuration
    cp ${refusal "activate"} $out/activate
    cp ${refusal "dry-activate"} $out/dry-activate
    cp ${refusal "prepare-root"} $out/prepare-root
  '';
}
