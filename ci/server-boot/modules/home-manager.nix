{
  config,
  lib,
  pkgs,
  ...
}:
let
  users = lib.attrValues config.home-manager.users;
  closure = pkgs.closureInfo { rootPaths = map (user: user.home.activationPackage) users; };
  units = map (name: "home-manager-${name}") (lib.attrNames config.home-manager.users);
  services = map (unit: "${unit}.service") units;
in
{
  # The VM's store is the builder's, mounted from inside the build sandbox,
  # where root cannot give it to the nixbld group. The Nix daemon tries that at
  # each connection while the group is set.
  nix.settings.build-users-group = lib.mkForce "";

  # disko registers the system's store paths with the installer's Nix alone,
  # and an activation starts by asking Nix for its own path.
  systemd.services = {
    server-boot-store-paths = {
      description = "Test only: register the Home Manager store paths";
      before = services;
      requiredBy = services;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = "${config.nix.package}/bin/nix-store --load-db <${closure}/registration";
    };
  }
  # Without KVM an activation takes longer than its five minutes.
  // lib.genAttrs units (_: {
    serviceConfig.TimeoutStartSec = lib.mkForce "30min";
  });
}
