{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.oruc.machine) user;
  whisrs = pkgs.callPackage ../../pkgs/whisrs.nix { };
  toml = pkgs.formats.toml { };
  settings = toml.generate "whisrs-config.toml" {
    general = {
      backend = "local-whisper";
      language = "tr";
    };
    local-whisper.model_path = "${pkgs.callPackage ./whisper-model.nix { }}";
    audio.device = "hushmic_source";
  };
  profileFiles = lib.mapAttrs (name: toml.generate "whisrs-${name}.toml") {
    openai = {
      general.backend = "openai-realtime";
      openai.model = "gpt-live-transcribe";
    };
    openai-batch = {
      general.backend = "openai";
      openai.model = "gpt-transcribe";
    };
  };
in
{
  hardware.uinput.enable = true;
  users.users.${user}.extraGroups = [ "uinput" ];

  sops.secrets.whisrs-openai-api-key = { };
  sops.templates."whisrs.env" = {
    owner = user;
    content = ''
      WHISRS_OPENAI_API_KEY=${config.sops.placeholder.whisrs-openai-api-key}
    '';
  };

  home-manager.users.${user} = {
    home.packages = [ whisrs ];

    xdg.configFile = {
      "whisrs/config.toml".source = settings;
    }
    // lib.mapAttrs' (
      name: source: lib.nameValuePair "whisrs/profiles/${name}.toml" { inherit source; }
    ) profileFiles;

    systemd.user.services.whisrs = {
      Unit = {
        Description = "whisrs dictation daemon";
        After = [
          "graphical-session.target"
          "hushmic.service"
        ];
        PartOf = [ "graphical-session.target" ];
        X-Restart-Triggers = [ "${settings}" ] ++ map toString (lib.attrValues profileFiles);
      };
      Service = {
        ExecStart = lib.getExe' whisrs "whisrsd";
        EnvironmentFile = "-${config.sops.templates."whisrs.env".path}";
        # The Vulkan loader opens every driver it finds, and the daemon keeps the
        # model loaded, so opening the RTX 4070 would keep it awake.
        Environment = [ "VK_LOADER_DRIVERS_SELECT=*radeon*" ];
        Restart = "on-failure";
        RestartSec = 3;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    programs.plasma.hotkeys.commands.whisrs-toggle = {
      comment = "Start or stop whisrs dictation";
      command = "${lib.getExe whisrs} toggle";
      key = "Meta+Alt+D";
    };
  };
}
