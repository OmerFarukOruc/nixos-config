{
  pkgs,
  environment ? { },
}:
pkgs.writeShellApplication {
  name = "upgrade-lifecycle";
  runtimeInputs = with pkgs; [
    coreutils
    curl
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
  };
  text = builtins.readFile ../scripts/upgrade-lifecycle.sh;
}
