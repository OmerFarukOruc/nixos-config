{ nixosConfigurations }:
let
  host = nixosConfigurations.nixos-desktop;
  inherit (host) pkgs;
  inherit (pkgs) lib;
  upgrade = lib.findFirst (
    p: lib.getName p == "upgrade"
  ) (throw "nixos-desktop has no upgrade command") host.config.environment.systemPackages;
in
{
  # nixos-desktop installs without a night reboot. Its upgrade command runs
  # against fake sudo, systemctl and journalctl, whose journal holds a run
  # that postponed its activation or one that did not. The fake follower runs
  # until the command stops it, as journalctl --follow does.
  upgrade-command = pkgs.runCommand "upgrade-command" { } ''
    mkdir bin
    cat >bin/sudo <<'SH'
    #!/bin/sh
    case $1 in
      systemctl | journalctl) exec "$@" ;;
    esac
    SH
    cat >bin/systemctl <<'SH'
    #!/bin/sh
    exit 0
    SH
    cat >bin/journalctl <<SH
    #!/bin/sh
    case "\$*" in
      *--show-cursor*) echo '-- cursor: c' ;;
      *--follow*) exec sleep 600 ;;
      *"--output json"*SYSLOG_IDENTIFIER=*)
        if [ -e $PWD/postponed ]; then
          echo '{"MESSAGE":"Activation postponed by the new system\u0027s Core check. oruc: hc-serve-0123abcd: drain before changing Core builds"}'
        fi
        ;;
    esac
    SH
    chmod +x bin/*
    export PATH=$PWD/bin:$PATH
    ${upgrade}/bin/upgrade
    touch postponed
    status=0
    ${upgrade}/bin/upgrade 2>err || status=$?
    cat err
    if [ "$status" != 1 ] || ! grep -q '^Activation postponed by the new system' err; then
      echo "upgrade exited $status for a postponed activation, expected 1" >&2
      exit 1
    fi
    touch "$out"
  '';
}
