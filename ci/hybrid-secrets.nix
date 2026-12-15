# The flake check hybrid-secrets: the hosts' sops-install-secrets and the
# push scan with hybrid post-quantum age keys. See ci/hybrid-secrets.sh.
{ inputs, host }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  toolchain = import ../secrets-toolchain { inherit pkgs; };
in
{
  hybrid-secrets =
    pkgs.runCommand "hybrid-secrets"
      {
        nativeBuildInputs = [
          toolchain.package
          host.config.sops.package
          pkgs.git
          pkgs.gitleaks
          pkgs.jq
          pkgs.openssh
          pkgs.ssh-to-age
          pkgs.yq-go
        ];
        TOOLCHAIN = toolchain.package;
        INSTALLER = host.config.sops.package;
        GITLEAKS_CONFIG_FILE = ../.gitleaks.toml;
        PRIVATE_SCAN = ./private-scan.sh;
      }
      ''
        bash ${./hybrid-secrets.sh}
      '';
}
