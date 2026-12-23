{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.oruc.openchamber;
  openchamberWeb = pkgs.callPackage ../../pkgs/openchamber-web.nix {
    inherit (inputs.nodepkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}) nodejs_26;
  };
  openchamberRefresh = pkgs.writeShellApplication {
    name = "openchamber-refresh";
    runtimeInputs = with pkgs; [
      coreutils
      curl
      gnugrep
      jq
      procps
      systemd
    ];
    text = builtins.readFile ./openchamber-refresh.sh;
  };
  needs = [
    "network-online.target"
  ]
  ++ lib.optional (cfg.harnessEnvironment != null) "infisical-agent.service";
in
{
  options.oruc.openchamber = {
    port = lib.mkOption {
      type = lib.types.port;
      description = "The loopback port of this user's OpenChamber.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.str;
      description = "File that sets OPENCHAMBER_UI_PASSWORD and OPENCODE_SERVER_PASSWORD.";
    };
    harnessEnvironment = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "File of provider keys that the user's infisical-agent.service writes for OpenCode.";
    };
  };

  # OpenCode's background server continues each unfinished chat in the shared
  # database when it starts, also one that OpenChamber's own OpenCode is running.
  # With the service disabled, a command such as `opencode models` starts a
  # private server instead, which continues none. OpenCode keeps the service's
  # password in the same file.
  config.home.activation.opencodeServiceOff = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.hm.generators.mkImpureConfigMerger {
      inherit pkgs;
      format = "json";
      empty = "{}";
      mode = "600";
      path = "${config.xdg.configHome}/opencode/service.json";
      staticSettings = (pkgs.formats.json { }).generate "opencode-service.json" { disabled = true; };
      jqOperation = "$dynamic * $static";
    }
  );

  config.systemd.user = {
    services.openchamber = {
      Unit = {
        Description = "OpenChamber web UI for OpenCode (loopback only)";
        After = needs;
        Wants = needs;
        X-SwitchMethod = "keep-old";
      };
      Service = {
        EnvironmentFile = lib.optional (cfg.harnessEnvironment != null) "-${cfg.harnessEnvironment}" ++ [
          cfg.environmentFile
        ];
        ExecStart = "${lib.getExe pkgs.zsh} -c 'exec ${lib.getExe openchamberWeb} --port ${toString cfg.port} --host 127.0.0.1 --foreground'";
        WorkingDirectory = "${config.home.homeDirectory}/Desktop/workspace";
        Restart = "on-failure";
        RestartSec = 3;
      };
      Install.WantedBy = [ "default.target" ];
    };

    services.openchamber-refresh = {
      Unit.Description = "Restart OpenChamber into its installed version and environment once no OpenCode session runs";
      Service = {
        Type = "oneshot";
        EnvironmentFile = cfg.environmentFile;
        ExecStart = lib.concatStringsSep " " (
          [
            (lib.getExe openchamberRefresh)
            (toString openchamberWeb)
            (toString cfg.port)
          ]
          ++ lib.optional (cfg.harnessEnvironment != null) cfg.harnessEnvironment
        );
      };
    };
    timers.openchamber-refresh = {
      Unit.Description = "Check every 10 minutes whether OpenChamber runs its installed version and environment";
      Timer.OnCalendar = "*:0/10";
      Install.WantedBy = [ "timers.target" ];
    };
  };
}
