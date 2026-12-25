{ lib, ... }:
{
  # The runners would register at GitHub with the fixture keys. Their network
  # stays, for ci/server-boot/checks/40-gastrodili-runners.py.
  services.github-runners = {
    gastrodili-ci.enable = lib.mkForce false;
    gastrodili-publish.enable = lib.mkForce false;
  };
}
