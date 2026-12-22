{
  agents,
  lib,
  pkgs,
  ...
}:
let
  # Stripe recommends its own script over a package: only a script install updates itself
  # (https://docs.stripe.com/stripe-cli/install).
  stripeSetup = pkgs.writeShellApplication {
    name = "stripe-setup";
    runtimeInputs = [
      agents.codex
      pkgs.coreutils
      pkgs.curl
      pkgs.gawk
      pkgs.gnugrep
      pkgs.gnused
      pkgs.gnutar
      pkgs.gzip
      pkgs.openssl
    ];
    text = ''
      # The script edits a shell profile when its folder is not on PATH.
      export PATH="$HOME/.stripe/bin:$PATH"
      if [[ ! -x $HOME/.stripe/bin/stripe ]]; then
        script=$(curl -fsSL --max-time 30 https://cli.stripe.com/install.sh)
        sh -c "$script"
      fi
      stripe agent setup --client codex --yes </dev/null
    '';
  };
in
{
  home.sessionPath = [ "$HOME/.stripe/bin" ];

  home.activation.stripe = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    run ${lib.getExe' pkgs.coreutils "timeout"} --kill-after=5s 3m ${lib.getExe stripeSetup} ||
      warnEcho "The Stripe CLI or its Codex plugin could not be set up; the next switch tries again"
  '';
}
