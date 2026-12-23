# What each person who works on devbox gets: the agent CLIs and their tools,
# OpenChamber and a Secret Service. home.nix adds what only Omer runs, and
# enes.nix what only Enes needs.
{
  agents,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  nodeRuntime = {
    inherit (inputs.nodepkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}) nodejs_26;
  };
in
{
  imports = [
    ./openchamber.nix
    ../../home-manager/modules/agent-cli.nix
    ../../home-manager/modules/claude-tools.nix
    ../../home-manager/modules/playwright.nix
  ];

  home.packages = [
    agents.amp
    pkgs.aws-signing-helper
    pkgs.awscli2
    (pkgs.callPackage ../../pkgs/cf.nix nodeRuntime)
    pkgs.defuddle
    pkgs.devenv
    pkgs.glow
    (pkgs.callPackage ../../pkgs/impeccable.nix nodeRuntime)
    pkgs.openssl
    pkgs.wrangler
  ];

  # Node from a project's mise.toml comes prebuilt and runs through nix-ld;
  # mise's default on NixOS compiles it, which fails.
  home.sessionVariables.MISE_NODE_COMPILE = "false";
  home.sessionVariables.PYTHONNOUSERSITE = "true";

  # /etc/zshenv replaces a unit's PATH, so every zsh, interactive or not, gets
  # the CLIs that installers put in ~/.local/bin.
  home.sessionPath = [ "$HOME/.local/bin" ];

  services.gnome-keyring = {
    enable = true;
    components = [ "secrets" ];
  };
  systemd.user.services.gnome-keyring = {
    Unit.PartOf = lib.mkForce [ ];
    Service = {
      Type = "dbus";
      BusName = "org.freedesktop.secrets";
    };
    Install.WantedBy = lib.mkForce [ "default.target" ];
  };
}
