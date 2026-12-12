{ pkgs }:
pkgs.writeShellApplication {
  name = "upgrade-lifecycle";
  runtimeInputs = with pkgs; [
    coreutils
    curl
    openssh
    gawk
    gitMinimal
    gnugrep
    gnused
    jq
    nix
    procps
    systemd
    util-linux
  ];
  runtimeEnv.REBOOT_SCRIPT = "${../scripts/lib/upgrade-reboot.sh}";
  runtimeEnv.DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
  text = builtins.readFile ../scripts/upgrade-lifecycle.sh;
}
