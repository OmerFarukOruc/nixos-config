{
  agents,
  config,
  lib,
  pkgs,
  ...
}:
let
  reconcile = pkgs.writers.writePython3 "core-reconcile" { } (builtins.readFile ./core-reconcile.py);
  settingsPath = lib.escapeShellArg "${config.xdg.configHome}/herdr-core/config.toml";
  settings =
    pkgs.writers.writePython3 "core-settings"
      {
        libraries = [ (pkgs.callPackage ./settings-file.nix { }) ];
      }
      ''
        import os
        import sys
        import tomlkit
        from settings_file import read, replace

        path = sys.argv[1]
        text = read(path)
        try:
            doc = tomlkit.parse(text)
        except tomlkit.exceptions.TOMLKitError:
            sys.exit("Invalid Herdr Core settings. Check config.toml.")
        if "socket" in doc:
            sys.exit("Custom Core socket configured, resolve before migration")
        if len(sys.argv) == 2 and not os.path.exists(path):
            replace(path, "")
      '';
in
{
  options.oruc.coreCheck = lib.mkOption {
    type = lib.types.package;
    readOnly = true;
    internal = true;
    description = "The Core check of checkCoreUpgrade, which the updater and deploy.sh run before they activate a system.";
  };

  config = {
    oruc.coreCheck = pkgs.writeShellScript "core-check" ''
      ${settings} ${settingsPath} --check || exit
      exec ${reconcile} ${agents.herdr-core}/bin/hc ${agents.herdr-core.version} --check "$@"
    '';
    # The check before the switch defers at once. Once the switch runs, an
    # exec, a transfer or a terminal start that an agent began since then
    # gets a minute to end before the activation fails and rolls back.
    home.activation.checkCoreUpgrade = lib.hm.dag.entryBefore [ "writeBoundary" ] ''
      run ${config.oruc.coreCheck} --wait 60
    '';
    # The system switch has already put the new hc on PATH, and it refuses the
    # running Core of another build until reconcileCore replaces it, so both
    # run before the slower steps after writeBoundary.
    home.activation.coreSettings =
      lib.hm.dag.entryBetween
        [ "agentsPull" "linkGeneration" ]
        [
          "writeBoundary"
        ]
        ''
          run ${settings} ${settingsPath}
        '';
    home.activation.reconcileCore =
      lib.hm.dag.entryBetween
        [
          "agentsPull"
          "linkGeneration"
          "reloadSystemd"
        ]
        [ "coreSettings" ]
        ''
          run ${reconcile} ${agents.herdr-core}/bin/hc ${agents.herdr-core.version} --wait 60
        '';
    systemd.user.services.herdr-core = {
      Unit.Description = "Initialize the default Herdr Core session";
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        UnsetEnvironment = "HC_SOCKET HC_SESSION HC_TERMINAL_ID HC_TERMINAL_SOCKET";
        ExecStart = "${agents.herdr-core}/bin/hc ls --json";
        StandardOutput = "null";
        WorkingDirectory = "%h";
      };
      Install.WantedBy = [ "default.target" ];
    };
  };
}
