{
  pkgs,
  latitude ? false,
}:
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
  runtimeEnv =
    pkgs.lib.optionalAttrs latitude {
      REBOOT_SCRIPT = "${../machines/nixos-latitude/upgrade-reboot.sh}";
    }
    // {
      DEPLOY_LIB = "${../scripts/lib/deploy-target.sh}";
    };
  text = builtins.readFile (
    if latitude then
      ../machines/nixos-latitude/upgrade-lifecycle.sh
    else
      ../scripts/upgrade-lifecycle.sh
  );
}
