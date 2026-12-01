{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  whisrs = pkgs.callPackage ../../pkgs/whisrs.nix { };
  settings = (pkgs.formats.toml { }).generate "whisrs-config.toml" {
    general = {
      backend = "local-whisper";
      language = "tr";
    };
    local-whisper.model_path = "${pkgs.callPackage ./whisper-model.nix { }}";
    audio.device = "hushmic_source";
  };
in
{
  home.packages = [ whisrs ];

  xdg.configFile."whisrs/config.toml".source = settings;

  systemd.user.services.whisrs = {
    Unit = {
      Description = "whisrs dictation daemon";
      After = [
        "graphical-session.target"
        "hushmic.service"
      ];
      PartOf = [ "graphical-session.target" ];
      X-Restart-Triggers = [ "${settings}" ];
    };
    Service = {
      ExecStart = lib.getExe' whisrs "whisrsd";
      # whisper.cpp's Vulkan backend prefers a discrete GPU, and the daemon
      # keeps the model loaded, which would keep the RTX 4070 awake. With only
      # the Radeon's driver listed, Vulkan never opens the RTX.
      Environment = [
        "VK_DRIVER_FILES=${osConfig.hardware.graphics.package}/share/vulkan/icd.d/radeon_icd.x86_64.json"
      ];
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
}
