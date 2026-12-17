{ config, ... }:
let
  inherit (config.oruc.machine) user;
in
{
  sops.secrets = {
    agents-private-values = {
      sopsFile = config.oruc.secretFiles."agents.yaml";
      owner = user;
    };
    agents-infisical-ids = {
      sopsFile = config.oruc.secretFiles."agents.yaml";
      owner = user;
    };
    claude-tools-accounts = {
      sopsFile = config.oruc.secretFiles."agents.yaml";
      owner = user;
    };
    agents-linear-notes = {
      sopsFile = config.oruc.secretFiles."agents.yaml";
      owner = user;
    };
  };

  environment.etc."codex/config.toml".source = ../agents/codex/config.toml;
  environment.etc."grok/managed_config.toml".source = ../agents/grok/managed_config.toml;

  home-manager.users.${user}.imports = [
    ../home-manager/modules/agents.nix
    ../home-manager/modules/codex-roles.nix
    ../home-manager/modules/linear-coding-worker.nix
  ];
}
