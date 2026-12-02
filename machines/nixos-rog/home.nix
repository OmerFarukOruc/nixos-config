{
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  podsRust = (lib.importTOML "${inputs.pods}/Cargo.toml").workspace.package.rust-version;
  podsRustPlatform =
    if lib.versionAtLeast pkgs.rustc.version podsRust then
      pkgs.rustPlatform
    else
      pkgs."rustPackages_${lib.replaceStrings [ "." ] [ "_" ] podsRust}".rustPlatform;
in
{
  home.packages = [
    pkgs.awscli2
    pkgs.aws-signing-helper
  ];

  imports = [
    ./easyeffects.nix
    ./hdr.nix
    ./hushmic.nix
    ./inbox-browser-tests.nix
    ./mpv.nix
    ./oled-care.nix
    inputs.pods.homeManagerModules.default
  ];

  services.pods = {
    enable = true;
    plasmaWidget.enable = true;
    package = inputs.pods.packages.${pkgs.stdenv.hostPlatform.system}.pods.override {
      rustPlatform = podsRustPlatform;
    };
  };

  # pods 1.0.1 dropped these limits so podsd starts where user namespaces lack
  # capabilities (https://github.com/superultrainc/pods/pull/84); NixOS has no
  # such restriction, and podsd ran with them through 1.0.0.
  xdg.configFile."systemd/user/podsd.service.d/sandbox.conf".text = ''
    [Service]
    CapabilityBoundingSet=
    ProtectKernelModules=yes
    ProtectKernelLogs=yes
    ProtectClock=yes
  '';

  oruc.deskflow.role = "client";

  programs.plasma.configFile.kwinrc.Wayland.InputMethod =
    "${osConfig.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
  xdg.configFile."autostart/org.fcitx.Fcitx5.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';

  # This sets only these keys, because input.touchpads would also delete every
  # touchpad key it does not set, such as pointer speed. The group name is this
  # laptop's vendor, product and device name.
  programs.plasma.configFile.kcminputrc."Libinput/10248/537/ASUF1209:00 2808:0219 Touchpad" = {
    Enabled = true;
    TapToClick = osConfig.oruc.machine.touchpad.tapToClick;
    NaturalScroll = osConfig.oruc.machine.touchpad.naturalScroll;
  };

  programs.plasma.hotkeys.commands.aura-next = {
    comment = "Next keyboard light effect";
    command = "${lib.getExe' osConfig.services.asusd.package "asusctl"} aura effect --next-mode";
    key = "Launch (3)";
  };

  oruc.plasma.dockLaunchers = lib.mkAfter [
    "applications:org.opengamingcollective.rog-control-center.desktop"
  ];
}
