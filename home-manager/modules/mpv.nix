{ lib, pkgs, ... }:
let
  modernzConf =
    { scheme, ... }:
    let
      color = scheme.withHashtag;
    in
    lib.generators.toKeyValue { } {
      download_button = "no";
      osc_color = color.base00;
      window_title_color = color.base05;
      window_controls_color = color.base05;
      windowcontrols_close_hover = color.base08;
      windowcontrols_max_hover = color.base0A;
      windowcontrols_min_hover = color.base0B;
      title_color = color.base05;
      cache_info_color = color.base05;
      seekbar_cache_color = color.base03;
      seekbarfg_color = color.base0D;
      seekbarbg_color = color.base02;
      seek_handle_color = color.base0D;
      seek_handle_border_color = color.base05;
      time_color = color.base05;
      chapter_title_color = color.base05;
      side_buttons_color = color.base05;
      middle_buttons_color = color.base05;
      playpause_color = color.base05;
      held_element_color = color.base03;
      hover_effect_color = color.base0D;
      thumbnail_box_color = color.base01;
      thumbnail_box_outline = color.base03;
      nibble_color = color.base0D;
      nibble_current_color = color.base05;
      ab_loop_color = color.base0C;
    };
  osdColors =
    { scheme, ... }:
    lib.generators.toKeyValue { } {
      osd-color = ''"${scheme.withHashtag.base05}"'';
      osd-border-color = ''"${scheme.withHashtag.base00}"'';
      sub-color = ''"${scheme.withHashtag.base05}"'';
      sub-outline-color = ''"${scheme.withHashtag.base00}"'';
    };
in
{
  programs.mpv = {
    enable = true;
    scripts = with pkgs.mpvScripts; [
      # keep-sorted start
      dynamic-crop
      modernz
      mpris
      thumbfast
      # keep-sorted end
    ];
    config = {
      vo = "gpu-next";
      gpu-api = "vulkan";
      gpu-context = "waylandvk";
      target-colorspace-hint = true;
      scale = "ewa_lanczossharp";
      cscale = "ewa_lanczossharp";
      hwdec = lib.mkDefault "auto-copy";
      osc = false;
      include = "~/.config/mpv/oruc-colors.conf";
    };
  };

  oruc.themeFiles = {
    ".config/mpv/script-opts/modernz.conf" = modernzConf;
    ".config/mpv/oruc-colors.conf" = osdColors;
  };
}
