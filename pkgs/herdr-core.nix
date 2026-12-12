{
  callPackage,
  llm-agents,
  systemd,
  server ? false,
}:
let
  scopes = callPackage ./work-scopes.nix { inherit server; };
in
llm-agents.herdr-core.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./herdr-core.patch ];
  env = (old.env or { }) // {
    HC_SYSTEMD_RUN = "${systemd}/bin/systemd-run";
    HC_TERMINAL_SCOPE = scopes.terminalArgs;
    HC_JOB_SCOPE = scopes.jobArgs;
  };
})
