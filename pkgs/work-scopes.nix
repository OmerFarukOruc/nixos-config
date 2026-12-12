{
  lib,
  linkFarm,
  systemd,
  writeShellApplication,
  server ? false,
}:
let
  common = "--user --scope --quiet --collect --expand-environment=no -p TasksMax=4096";
  jobArgs =
    "${common} --slice=app-jobs.slice -p OOMPolicy=kill"
    + " -p MemoryMax=${
       if server then "32G" else "18G"
     } -p MemorySwapMax=${if server then "8G" else "4G"}";
  terminalArgs =
    "${common} --slice=session-terminals.slice -p ManagedOOMPreference=avoid -p OOMPolicy=continue"
    + " -p MemoryMax=${
       if server then "32G" else "20G"
     } -p MemorySwapMax=${if server then "8G" else "6G"}";
  job = writeShellApplication {
    name = "heavy";
    text = ''
      [[ $# -gt 0 ]] || { echo "usage: heavy <command> [argument...]" >&2; exit 2; }

      # A marker can survive a move to a different terminal or SSH session.
      export HEAVY_ACTIVE=1
      if [[ $(</proc/self/cgroup) == 0::*/app.slice/app-jobs.slice/*.scope ]]; then
        exec "$@"
      fi
      exec ${systemd}/bin/systemd-run ${jobArgs} --description="Build or test job" -- "$@"
    '';
  };
in
(linkFarm "work-scopes" { "bin/heavy" = lib.getExe job; }).overrideAttrs {
  passthru = { inherit jobArgs terminalArgs; };
}
