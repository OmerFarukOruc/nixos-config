{ inputs, nixosConfigurations }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;
  scopes =
    host:
    let
      c = host.config;
      home = c.home-manager.users.${c.oruc.machine.user};
      server = home.systemd.user.services.herdr-default.Service;
      package = lib.findSingle (p: p.name or "" == "work-scopes") null null home.home.packages;
    in
    assert server.Slice == "session.slice" && server.OOMPolicy == "continue";
    assert server.ManagedOOMPreference == "avoid";
    assert
      c.oruc.machine.kind == "server"
      || (server.MemoryMax == "20G" && server.MemorySwapMax == "6G" && server.TasksMax == 4096);
    assert lib.elem "SHELL=${package}/libexec/zsh" server.Environment;
    package;
  desktop = scopes nixosConfigurations.nixos-desktop;
  laptop = scopes nixosConfigurations.nixos-rog;
  box = scopes nixosConfigurations.devbox;
  devbox = nixosConfigurations.devbox.config;
in
{
  work-scopes =
    assert desktop == laptop;
    assert devbox.users.users.sl-factory.uid == 1000;
    assert devbox.systemd.slices ? user-1000;
    assert devbox.systemd.user.units ? "factory-agent-.scope";
    pkgs.testers.runNixOSTest {
      name = "work-scopes";
      nodes.machine = {
        imports = [ ../machines/devbox/factory-resources.nix ];
        users.users = {
          sl-factory = {
            isNormalUser = true;
            linger = true;
          };
          operator = {
            isNormalUser = true;
            linger = true;
            uid = 1003;
          };
        };
      };
      testScript = ''
        import shlex

        machine.wait_for_unit("user@1000.service")
        machine.wait_for_unit("user@1003.service")

        def run(user: str, uid: int, command: str) -> str:
            return machine.succeed(
                f"sudo -u {user} env XDG_RUNTIME_DIR=/run/user/{uid} "
                f"bash -ec {shlex.quote(command)}"
            ).strip()

        def limits(actual: str, ram: int, swap: int, oom: int, tasks: int = 4096) -> None:
            expected = [str(ram << 30), str(swap << 30), str(tasks), str(oom), "max"]
            assert actual.split() == expected, (actual, expected)

        read = "cat memory.max memory.swap.max pids.max memory.oom.group memory.high"
        limits(machine.succeed(f"cd /sys/fs/cgroup/user.slice/user-1000.slice && {read}"), 48, 10, 0, 16384)
        machine.succeed("grep -qx max /sys/fs/cgroup/user.slice/user-1003.slice/memory.max")

        # Read limits from inside the scope before systemd collects it.
        probe = shlex.quote(f'cd /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup) && {read}')
        factory = ("systemd-run --user --scope --quiet --collect --expand-environment=no "
                   f"--unit=factory-agent-test-one.scope bash -ec {probe}")
        limits(run("sl-factory", 1000, factory), 32, 8, 1)

        for package, ram, swap, job_ram, job_swap in [
            ("${desktop}", 20, 6, 18, 4),
            ("${box}", 32, 8, 32, 8),
        ]:
            # A real terminal, a job and a nested invocation report their own groups.
            report = "cut -d: -f3 /proc/self/cgroup"
            heavy = f"{package}/bin/heavy"
            nested = (f'test "$HEAVY_ACTIVE" = 1; {report}; '
                      f'env -u HEAVY_ACTIVE {heavy} {report}; ps -o ni= -p $$')
            launch = (
                'test -z "$HEAVY_ACTIVE" || exit 1; '
                f'"$SHELL" -c "{report}"; '
                f'systemctl --user show --value -p ManagedOOMPreference "$(basename $({report}))"; '
                f'HEAVY_ACTIVE=1 {heavy} bash -ec {shlex.quote(nested)}; {report}'
            )
            output = run("operator", 1003, f"HEAVY_ACTIVE=1 {package}/libexec/zsh -c {shlex.quote(launch)}")
            shell, preference, job, worker, nice, after = output.split()
            assert shell == after and "/session.slice/session-terminals.slice/" in shell, output
            assert preference == "avoid", output
            assert job == worker and "/app.slice/app-jobs.slice/" in job and nice == "0", output
            limits(run("operator", 1003, f"{package}/libexec/zsh -c {probe}"), ram, swap, 0)
            limits(run("operator", 1003, f"{heavy} bash -ec {probe}"), job_ram, job_swap, 1)
      '';
    };
}
