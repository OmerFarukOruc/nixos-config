{ inputs, nixosConfigurations }:
let
  pkgs = inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;
  policy =
    host:
    let
      c = host.config;
      home = c.home-manager.users.${c.oruc.machine.user};
      service = home.systemd.user.services.herdr-core.Service;
      package = name: lib.findSingle (p: p.pname or p.name or "" == name) null null home.home.packages;
      core = package "herdr-core";
      scopes = package "work-scopes";
    in
    assert !(home.systemd.user.slices ? session-hc);
    assert
      !(service ? MemoryHigh || service ? MemoryMax || service ? MemorySwapMax || service ? TasksMax);
    assert lib.hasPrefix "${core}/bin/hc " (lib.head service.ExecStart);
    {
      inherit core scopes;
    };
  desktop = policy nixosConfigurations.nixos-desktop;
  laptop = policy nixosConfigurations.nixos-rog;
  box = policy nixosConfigurations.devbox;
  devbox = nixosConfigurations.devbox.config;
in
{
  work-scopes =
    assert desktop == laptop;
    assert desktop.core != box.core;
    assert devbox.systemd.user.units ? "factory-warm-.scope";
    assert devbox.users.users.sl-factory.uid == 1000;
    assert devbox.systemd.slices ? user-1000;
    assert devbox.systemd.user.units ? "factory-agent-.scope";
    pkgs.testers.runNixOSTest {
      name = "work-scopes";
      nodes.machine = {
        imports = [ ../machines/devbox/factory-resources.nix ];
        boot.kernel.sysctl."vm.panic_on_oom" = 0;
        environment.systemPackages = [
          pkgs.python3
          pkgs.jq
          pkgs.zsh
        ];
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
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("user@1000.service")
        machine.wait_for_unit("user@1003.service")

        def run(user: str, command: str) -> str:
            return machine.succeed("su - " + user + " -c " + shlex.quote(
                "set -eu; export XDG_RUNTIME_DIR=/run/user/$(id -u); " + command
            )).strip()

        read = "cat memory.max memory.swap.max pids.max memory.oom.group memory.high"
        account = machine.succeed(f"cd /sys/fs/cgroup/user.slice/user-1000.slice && {read}")
        assert account.split() == [str(48 << 30), str(10 << 30), "16384", "0", "max"], account
        machine.succeed("grep -qx max /sys/fs/cgroup/user.slice/user-1003.slice/memory.max")
        probe = shlex.quote(f'cd /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup) && {read}')
        for prefix in ["factory-agent", "factory-warm"]:
            actual = run("sl-factory", "systemd-run --user --scope --quiet --collect --expand-environment=no "
                         f"--unit={prefix}-test-one.scope bash -ec {probe}")
            assert actual.split() == [str(32 << 30), str(8 << 30), "4096", "1", "max"], actual

        for core, scopes, ram, swap, job_ram, job_swap in [
            ("${desktop.core}", "${desktop.scopes}", 20, 6, 18, 4),
            ("${box.core}", "${box.scopes}", 32, 8, 32, 8),
        ]:
            print(run("operator", f"export PATH={core}/bin:{scopes}/bin:$PATH; "
                      f"python3 ${./work-scopes.py} {ram} {swap} {job_ram} {job_swap}"))
      '';
    };
}
