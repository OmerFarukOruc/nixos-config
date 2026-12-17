{
  pkgs,
  environment ? { },
}:
let
  inherit (pkgs) lib;
in
pkgs.writeShellApplication {
  name = "upgrade-lifecycle";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    diffutils
    getent
    openssh
    gawk
    gitMinimal
    gnugrep
    gnused
    iproute2
    jq
    nix
    procps
    systemd
    util-linux
  ];
  runtimeEnv = environment // {
    DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
    SECRETS_LIB = "${../scripts/lib/secrets-input.sh}";
    SECRETS_SNAPSHOT_PROGRAM = lib.getExe (import ../secrets-snapshot { inherit pkgs; }).resolver;
  };
  text = builtins.readFile ../scripts/upgrade-lifecycle.sh;
}
