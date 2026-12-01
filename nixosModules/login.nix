{
  config,
  lib,
  pkgs,
  sessions,
  ...
}:
let
  themed = sessions.hasAnyDesktop config.oruc.machine;
  jake = (pkgs.sddm-astronaut.override { embeddedTheme = "jake_the_dog"; }).overrideAttrs (old: {
    postInstall = (old.postInstall or "") + ''
      themes=$out/share/sddm/themes/sddm-astronaut-theme/Themes
      chmod u+w "$themes"
      ln -s ${config.oruc.themeRoot.colorsFile} "$themes/jake_the_dog.conf.user"
    '';
  });
in
{
  options.oruc.login.image = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    readOnly = true;
    description = "Still image of the video the login screen plays, for a lock screen that matches it, or null on a host without the themed login screen.";
  };

  config = lib.mkMerge [
    {
      oruc.login.image =
        if themed then
          "${jake}/share/sddm/themes/sddm-astronaut-theme/Backgrounds/jake_the_dog.png"
        else
          null;
    }

    (lib.mkIf themed {
      services.displayManager.sddm = {
        theme = "sddm-astronaut-theme";
        extraPackages = [ jake ];
      };
      environment.systemPackages = [ jake ];
      # The theme names its fonts but does not load them, so fontconfig must
      # find them.
      fonts.packages = [ jake ];
    })
  ];
}
