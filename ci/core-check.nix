{ nixosConfigurations }:
let
  host = nixosConfigurations.nixos-rog;
  inherit (host) pkgs;
  user = host.config.oruc.machine.user;
  home = host.config.home-manager.users.${user};
  check = host.config.environment.etc."nixos-config-deploy/core-check/${user}".source;
in
{
  # Redirect only the published check's file locations. A nested mount
  # namespace requires permissions that a hosted builder may not have.
  core-check = pkgs.runCommand "core-check" { } ''
    test -x ${check}
    reconcile=$(awk '$1 == "exec" {print $2}' ${check})
    test -x "$reconcile"
    substitute "$reconcile" ./reconcile \
      --replace-fail '/run/user/' "$PWD/runtime/"
    substitute ${check} ./check \
      --replace-fail "$reconcile" "$PWD/reconcile" \
      --replace-fail "${home.xdg.configHome}/herdr-core/config.toml" "$PWD/config.toml"
    chmod +x ./check ./reconcile

    check() {
      local status=0 out
      rm -f config.toml
      if [ -n "$2" ]; then
        printf '%s\n' "$2" >config.toml
      fi
      out=$(env -i HOME=/empty XDG_CONFIG_HOME=/elsewhere ./check 2>&1) || status=$?
      if [ -n "$2" ]; then
        printf '%s\n' "$2" | cmp - config.toml
      else
        test ! -e config.toml
      fi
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
    grep -qxF 'Invalid Herdr Core settings. Check config.toml.' invalid.out
    mkdir -p "runtime/$(id -u)/hc-serve-0123abcd"
    check session "" 1
    grep -qxF 'cannot inspect Core without the user manager' session.out
    touch "$out"
  '';
}
