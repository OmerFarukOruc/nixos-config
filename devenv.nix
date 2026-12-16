{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  hooks = config.git-hooks;
  git = lib.getExe hooks.gitPackage;
  prek = lib.getExe hooks.package;
  llmAgents = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  secretsToolchain = import ./secrets-toolchain { inherit pkgs; };
  heavy =
    command:
    "bash -c 'if command -v heavy >/dev/null; then exec heavy ${command}; else exec ${command}; fi'";
in
{
  packages = with pkgs; [
    (pkgs.callPackage ./pkgs/claude-code.nix { llm-agents = llmAgents; })
    secretsToolchain.package
    secretsToolchain.interop
    deadnix
    gitleaks
    jq
    keep-sorted
    lychee
    nixfmt
    python3
    ruff
    shellcheck
    shfmt
    ssh-to-age
    statix
  ];

  git-hooks.hooks = {
    nix-fmt = {
      enable = true;
      name = "nix fmt";
      entry = "nix fmt --no-update-lock-file";
      pass_filenames = false;
      always_run = true;
    };
    gate = {
      enable = true;
      name = "ci/gate.sh";
      entry = heavy "ci/gate.sh";
      pass_filenames = false;
      always_run = true;
      stages = [ "pre-push" ];
    };
  };

  tasks = {
    # devenv's installer looks only for hook files, which prek 0.6.1 no longer always writes
    # (ci/install-git-hooks.sh).
    "devenv:git-hooks:install".exec =
      let
        events = lib.remove "manual" hooks.installStages;
      in
      lib.mkForce ''
        GIT=${git} PREK=${prek} ${lib.getExe pkgs.bash} ${./ci/install-git-hooks.sh} ${lib.escapeShellArg hooks.configPath} ${
          lib.escapeShellArgs (if events == [ ] then [ "pre-commit" ] else events)
        }
      '';
    "ci:gate" = {
      exec = heavy "ci/gate.sh";
      cwd = config.devenv.root;
      before = [ "devenv:enterTest" ];
    };
    "secrets:interop" = {
      exec = "secrets-toolchain-interop --expect ${secretsToolchain.package}";
      cwd = config.devenv.root;
    };
    "ci:build-hosts" = {
      exec = heavy "ci/build-hosts.sh";
      cwd = config.devenv.root;
      after = [ "ci:gate" ];
    };
  };
}
