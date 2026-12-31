{
  lib,
  coreutils,
  linkFarm,
  systemd,
  writeShellApplication,
  writeShellScript,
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
  # The limit leaves room for a second command in the slice, whose limits are
  # in nixosModules/memory.nix. OOMPolicy=continue keeps the shell, which tells
  # the agent that its program was killed. The slice of a Core terminal stops
  # after each last command, and a start replaces a stop that is still queued.
  agentArgs =
    "${common} --job-mode=replace -p OOMPolicy=continue"
    + " -p MemoryMax=${
       if server then "24G" else "12G"
     } -p MemorySwapMax=${if server then "8G" else "4G"}";
  job = writeShellApplication {
    name = "heavy";
    text = ''
      [[ $# -gt 0 ]] || { echo "usage: heavy <command> [argument...]" >&2; exit 2; }

      # A marker can survive a move to a different terminal or SSH session.
      export HEAVY_ACTIVE=1
      group=$(</proc/self/cgroup)
      if [[ $group == 0::*/app.slice/app-jobs.slice/*.scope && $group != */app-jobs-*.slice/* ]]; then
        exec "$@"
      fi
      exec ${systemd}/bin/systemd-run ${jobArgs} --description="Build or test job" -- "$@"
    '';
  };
  joinScope = writeShellScript "join-scope" ''
    read -r group </proc/self/cgroup
    echo "$1" >"/sys/fs/cgroup''${group#0::}/cgroup.procs"
  '';
  # Claude Code passes every command line it starts to CLAUDE_CODE_SHELL_PREFIX
  # as one argument.
  agentShell = writeShellApplication {
    name = "agent-shell";
    text = ''
      [[ $# -eq 1 ]] || { echo "usage: agent-shell <command line>" >&2; exit 2; }

      # Claude Code sets CLAUDE_PROJECT_DIR for hooks, status lines and MCP
      # servers, and leaves it unset for the commands of its tools.
      if [[ ''${CLAUDE_CODE_CHILD_SESSION-} == 1 && -z ''${CLAUDE_PROJECT_DIR-} ]]; then
        group=$(</proc/self/cgroup)
        # With its own memory cap on, Claude Code starts commands in a cgroup
        # beside the agent's, which does not name the tab or terminal.
        if [[ $group == */claude-code-bash ]]; then
          { group=$(<"/proc/''${CLAUDE_PID-}/cgroup"); } 2>/dev/null || group=
        fi
        # A job, a service or a sandbox keeps its commands in its own cgroup.
        slice=
        case $group in
          */app-ghostty-surface-transient-*.scope | */app-jobs-agents.slice/*.scope)
            slice=app-jobs-agents.slice
            ;;
          */app-jobs-core-*.slice/*.scope)
            slice=''${group%/*}
            slice=''${slice##*/}
            ;;
          */session-terminals.slice/*.scope)
            # A dash in the name of a slice would add a level of slices.
            slice=''${group##*/}
            slice=''${slice%.scope}
            slice=app-jobs-core-''${slice//-/_}.slice
            ;;
        esac
        if [[ -n $slice ]]; then
          # A helper in the new scope moves this shell there, so a scope that
          # cannot start leaves the shell where it is and the command still runs.
          ${coreutils}/bin/timeout --foreground 5 ${systemd}/bin/systemd-run ${agentArgs} \
            --slice="$slice" --description="Agent command" -- ${joinScope} "$$" </dev/null &>/dev/null || true
        fi
      fi
      exec "''${CLAUDE_CODE_SHELL:-bash}" -c "$1"
    '';
  };
in
(linkFarm "work-scopes" {
  "bin/agent-shell" = lib.getExe agentShell;
  "bin/heavy" = lib.getExe job;
}).overrideAttrs
  {
    passthru = { inherit jobArgs terminalArgs; };
  }
