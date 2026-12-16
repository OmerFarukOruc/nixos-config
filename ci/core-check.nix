{ nixosConfigurations }:
let
  host = nixosConfigurations.nixos-rog;
  inherit (host) pkgs;
  home = host.config.home-manager.users.${host.config.oruc.machine.user};
  check = home.oruc.coreCheck;
in
{
  # The Core check that checkCoreUpgrade, the hourly install and deploy.sh run
  # refuses every Core settings file that the activation's settings check
  # refuses, before it inspects any session. The build has no user runtime
  # directory, so a check that gets past the settings finds no session. Then a
  # runtime directory with a Core session and no user manager, made in its own
  # mount namespace, shows that the session check's refusal reaches the caller.
  core-check = pkgs.runCommand "core-check" { nativeBuildInputs = [ pkgs.bubblewrap ]; } ''
    # check NAME SETTINGS EXPECTED: runs the check for a home whose Core
    # settings file holds SETTINGS, or none when it is empty, and compares the
    # exit status with EXPECTED.
    check() {
      local status=0 out
      mkdir -p "$1/.config/herdr-core"
      if [ -n "$2" ]; then
        printf '%s\n' "$2" >"$1/.config/herdr-core/config.toml"
      fi
      # Only the configured path contains the fixture. The calling shell's
      # environment must not redirect the check away from activation's file.
      out=$(bwrap --ro-bind /nix /nix --proc /proc --dev /dev --tmpfs /run \
        --ro-bind "$PWD/$1/.config" "${home.xdg.configHome}" \
        "''${run[@]}" -- env -i HOME=/empty XDG_CONFIG_HOME=/elsewhere ${check} 2>&1) || status=$?
      if [ "$status" != "$3" ]; then
        printf '%s: exit %s, expected %s\n%s\n' "$1" "$status" "$3" "$out" >&2
        exit 1
      fi
      printf '%s\n' "$out" >"$1.out"
    }
    run=()
    check none "" 0
    check plain 'theme = "dark"' 0
    check socket 'socket = "/elsewhere.sock"' 1
    grep -qF 'Custom Core socket configured' socket.out
    check invalid 'socket = ' 1
    grep -qxF 'Invalid Herdr Core settings. Check config.toml.' invalid.out
    run=(--dir "/run/user/$(id -u)/hc-serve-0123abcd")
    check session "" 1
    grep -qxF 'cannot inspect Core without the user manager' session.out
    touch "$out"
  '';
}
