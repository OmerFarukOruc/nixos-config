{ nixosConfigurations }:
let
  host = nixosConfigurations.nixos-rog;
  inherit (host) pkgs;
  check = host.config.home-manager.users.${host.config.oruc.machine.user}.oruc.coreCheck;
in
{
  # The Core check that checkCoreUpgrade, the hourly install and deploy.sh run
  # refuses every Core settings file that the activation's settings check
  # refuses, before it inspects any session. The build has no user runtime
  # directory, so a check that gets past the settings finds no session.
  core-check = pkgs.runCommand "core-check" { } ''
    # check NAME SETTINGS EXPECTED: runs the check for a home whose Core
    # settings file holds SETTINGS, or none when it is empty, and compares the
    # exit status with EXPECTED.
    check() {
      local status=0 out
      mkdir -p "$1/.config/herdr-core"
      if [ -n "$2" ]; then
        printf '%s\n' "$2" >"$1/.config/herdr-core/config.toml"
      fi
      out=$(env -i HOME="$PWD/$1" ${check} 2>&1) || status=$?
      if [ "$status" != "$3" ]; then
        printf '%s: exit %s, expected %s\n%s\n' "$1" "$status" "$3" "$out" >&2
        exit 1
      fi
      printf '%s\n' "$out" >"$1.out"
    }
    check none "" 0
    check plain 'theme = "dark"' 0
    check socket 'socket = "/elsewhere.sock"' 1
    grep -qF 'Custom Core socket configured' socket.out
    check invalid 'socket = ' 1
    touch "$out"
  '';
}
