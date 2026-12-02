{
  config,
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  rex = lib.getExe config.programs.rex.package;
  completions =
    pkgs.runCommand "rex-completions" { nativeBuildInputs = [ pkgs.installShellFiles ]; }
      ''
        installShellCompletion --cmd rex \
          --bash <(${rex} completion bash) \
          --fish <(${rex} completion fish) \
          --zsh <(${rex} completion zsh)
      '';
in
{
  imports = [ inputs.rex.homeManagerModules.default ];

  programs.rex = {
    enable = true;
    sshGuard = false;
  };

  home.packages = [ completions ];

  home.sessionVariables = lib.mkIf (!(osConfig.services.rex.loginServer.enable or false)) {
    REX_SERVER = "http://rex.risoluto.dev:7297";
  };
}
