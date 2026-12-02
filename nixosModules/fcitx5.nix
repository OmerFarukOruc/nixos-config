{ config, ... }:
let
  inherit (config.services.xserver.xkb) layout;
  im = "keyboard-${layout}";
  fcitx5Entry = "${config.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
in
{
  i18n.inputMethod = {
    enable = true;
    type = "fcitx5";
    fcitx5 = {
      waylandFrontend = true;
      settings.inputMethod = {
        GroupOrder."0" = "Default";
        "Groups/0" = {
          Name = "Default";
          "Default Layout" = layout;
          DefaultIM = im;
        };
        "Groups/0/Items/0".Name = im;
      };
    };
  };

  home-manager.users.${config.oruc.machine.user} = {
    programs.plasma.configFile.kwinrc.Wayland.InputMethod = fcitx5Entry;
    xdg.configFile."autostart/org.fcitx.Fcitx5.desktop".text = ''
      [Desktop Entry]
      Hidden=true
    '';
  };
}
