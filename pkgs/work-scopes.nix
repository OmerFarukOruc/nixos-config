{
  lib,
  linkFarm,
  systemd,
  writeShellApplication,
  zsh,
  server ? false,
}:
let
  scope = ''
    exec ${systemd}/bin/systemd-run --user --scope --quiet --collect --expand-environment=no \
      -p TasksMax=4096'';
  job = writeShellApplication {
    name = "heavy";
    text = ''
      [[ $# -gt 0 ]] || { echo "usage: heavy <command> [argument...]" >&2; exit 2; }

      # Workers share their job's budget. An inherited variable alone is stale
      # after a move to a new terminal, container or SSH session.
      export HEAVY_ACTIVE=1
      if [[ $(</proc/self/cgroup) == 0::*/app.slice/app-jobs.slice/*.scope ]]; then
        exec "$@"
      fi
      ${scope} --slice=app-jobs.slice --description="Build or test job" \
        -p MemoryMax=${if server then "32G" else "18G"} \
        -p MemorySwapMax=${if server then "8G" else "4G"} \
        -p OOMPolicy=kill -- "$@"
    '';
  };
  terminal = writeShellApplication {
    name = "zsh";
    text = ''
      # Give Herdr the real shell PID and keep nested shells in this terminal.
      export SHELL=${lib.getExe zsh}
      unset HEAVY_ACTIVE
      ${scope} --slice=session-terminals.slice --description="Herdr terminal" \
        -p MemoryMax=${if server then "32G" else "20G"} \
        -p MemorySwapMax=${if server then "8G" else "6G"} \
        -p ManagedOOMPreference=avoid -p OOMPolicy=continue -- "$SHELL" "$@"
    '';
  };
in
linkFarm "work-scopes" {
  "bin/heavy" = lib.getExe job;
  "libexec/zsh" = lib.getExe terminal;
}
