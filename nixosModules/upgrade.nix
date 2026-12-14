{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.oruc.upgrade) updater nowFile recoverFile;

  runUpdater = pkgs.writeShellApplication {
    name = "upgrade";
    runtimeInputs = with pkgs; [
      coreutils
      gnugrep
      gnused
      jq
    ];
    text = ''
      unit=${updater}.service
      identifier=${updater}
      recover=false
      if ${lib.boolToString (recoverFile != null)} && (($# == 1)) && [[ $1 == --recover ]]; then
        recover=true
      elif (($#)); then
        echo "usage: upgrade${lib.optionalString (recoverFile != null) " [--recover]"}" >&2
        exit 2
      fi
      if ! ${config.systemd.package}/bin/systemd-ac-power; then
        echo "The deploy runs only on AC power. Plug in and run upgrade again." >&2
        exit 1
      fi
      sudo -v
      cursor=$(journalctl --show-cursor --lines 0 --no-pager | sed -n 's/^-- cursor: //p')
      ${lib.optionalString (nowFile != null) "sudo touch ${lib.escapeShellArg nowFile}"}
      if $recover; then
        sudo touch ${lib.escapeShellArg (toString recoverFile)}
      fi
      journalctl --follow --after-cursor "$cursor" --output cat \
        _SYSTEMD_UNIT="$unit" SYSLOG_IDENTIFIER="$identifier" + _PID=1 UNIT="$unit" &
      follow=$!
      err=$(mktemp)
      trap 'kill "$follow" 2>/dev/null; rm -f -- "$err"' EXIT
      status=0
      # A oneshot start returns when the run ends, and joins a run the timer
      # already started. With a terminal on stdin, sudo runs the command in a
      # new pseudo-terminal and puts this terminal in raw mode, so each log
      # line printed meanwhile starts where the previous one ended.
      sudo systemctl start "$unit" </dev/null 2>"$err" || status=$?
      cat "$err" >&2
      job_result() {
        journalctl --after-cursor "$cursor" --output json --no-pager \
          _PID=1 UNIT="$unit" JOB_TYPE=start | jq -r 'select(.JOB_RESULT) | .JOB_RESULT' | tail -n 1
      }
      # A switch that re-executes systemd cuts systemctl's D-Bus connection
      # while the run goes on, so the start job's result in the journal decides.
      if ((status != 0)) && grep -q 'D-Bus connection terminated' "$err"; then
        result=""
        waits=0
        until result=$(job_result) && [[ -n $result ]]; do
          if state=$(systemctl show "$unit" -p ActiveState --value 2>/dev/null) && [[ $state == activating ]]; then
            waits=0
          elif ((++waits > 12)); then
            echo "upgrade lost its connection to systemd and found no result of the run within a minute; journalctl -u $unit shows it." >&2
            break
          fi
          sleep 5
        done
        if [[ $result == "done" ]]; then
          status=0
        fi
      fi
      ${lib.optionalString (nowFile != null) "sudo rm -f ${lib.escapeShellArg nowFile}"}
      if $recover; then
        sudo rm -f ${lib.escapeShellArg (toString recoverFile)}
      fi
      ${
        lib.optionalString (config.networking.hostName != "nixos-latitude") ''
          sudo journalctl --sync
          condition_skip=$(journalctl --after-cursor "$cursor" --output json --no-pager \
            _PID=1 UNIT="$unit" JOB_TYPE=start | jq -r 'select(.MESSAGE | strings | contains("ConditionPathExists=!/var/lib/nixos-upgrade/maintenance")) | .MESSAGE' | tail -n 1)
          if [[ -n $condition_skip ]]; then
            echo "Upgrade skipped by a unit condition. Inspect systemctl status $unit and the maintenance hold." >&2
            exit 1
          fi
        ''
      }${lib.optionalString config.oruc.autoUpgrade.reboot ''
        postponed=$(journalctl --after-cursor "$cursor" --output json --no-pager \
          _SYSTEMD_UNIT="$unit" SYSLOG_IDENTIFIER="$identifier" | jq -r 'select(.MESSAGE | strings | startswith("Activation postponed ")) | .MESSAGE' | tail -n 1)
        if [[ -n $postponed ]]; then
          echo "$postponed" >&2
          exit 1
        fi
      ''}sleep 1
      skipped=$(journalctl --after-cursor "$cursor" --output json --no-pager \
        _PID=1 UNIT="$unit" UNIT_RESULT=exec-condition | jq -r '.INVOCATION_ID' | tail -n 1)
      if [[ -n $skipped ]]; then
        reason=$(journalctl --output cat --no-pager _SYSTEMD_INVOCATION_ID="$skipped" SYSLOG_IDENTIFIER="$identifier" | tail -n 1)
        echo "The run skipped: ''${reason:-no reason logged}" >&2
        exit 1
      fi
      exit "$status"
    '';
  };

  stockRebuild = config.system.build.nixos-rebuild;

  rollbackOnlyRebuildBin = pkgs.writeShellApplication {
    name = "nixos-rebuild";
    text = ''
      rebuild=${stockRebuild}/bin/nixos-rebuild
      case "''${1-}" in
        list-generations | --help | -h)
          exec "$rebuild" "$@"
          ;;
        switch | boot | test)
          for arg in "''${@:2}"; do
            if [[ $arg == --rollback ]]; then
              exec "$rebuild" "$@" --no-reexec
            fi
          done
          ;;
      esac
      echo "This host deploys only the main branch of nixos-config. Run upgrade to install it." >&2
      echo "nixos-rebuild here runs only switch --rollback, boot --rollback, test --rollback, list-generations and --help." >&2
      exit 1
    '';
  };

  rollbackOnlyRebuild = pkgs.symlinkJoin {
    name = "nixos-rebuild";
    paths = [ rollbackOnlyRebuildBin ];
    postBuild = "ln -s ${stockRebuild}/share $out/share";
  };
in
{
  options.oruc.upgrade.nowFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "/var/lib/nixos-upgrade/now";
    description = "A file that `upgrade` creates before it starts the updater, so that run skips the checks that only defer it.";
  };

  options.oruc.upgrade.recoverFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "/var/lib/nixos-upgrade/recover";
    description = "A file that `upgrade --recover` creates before it starts the updater, so that run installs main over a hold (docs/recovery.md). With null, `upgrade` takes no option.";
  };

  options.oruc.upgrade.updater = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    example = "nixos-upgrade";
    description = "Base name of the systemd unit that `upgrade` starts to install the newest main. With null, the host has no `upgrade`.";
  };

  config = {
    system.tools.nixos-rebuild.enable = false;
    environment.systemPackages = [ rollbackOnlyRebuild ] ++ lib.optional (updater != null) runUpdater;
  };
}
