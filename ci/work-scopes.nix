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
  rog = nixosConfigurations.nixos-rog.config;
  prefix =
    c:
    c.home-manager.users.${c.oruc.machine.user}.programs.claude-code.settings.env.CLAUDE_CODE_SHELL_PREFIX;
  boxLimits = pkgs.writeText "overrides.conf" devbox.systemd.user.units."app-jobs-core-.slice".text;
in
{
  agent-scopes =
    assert lib.all (c: prefix c == "/etc/profiles/per-user/${c.oruc.machine.user}/bin/agent-shell") [
      rog
      devbox
    ];
    assert !(devbox.systemd.user.units ? "app-jobs-agents.slice");
    pkgs.testers.runNixOSTest {
      name = "agent-scopes";
      nodes.machine = {
        virtualisation.memorySize = 2048;
        boot.kernel.sysctl = {
          "vm.panic_on_oom" = 0;
          "kernel.dmesg_restrict" = 0;
        };
        environment.systemPackages = [ pkgs.python3 ];
        systemd.user = {
          units = {
            inherit (rog.systemd.user.units)
              "app-ghostty-surface-transient-.scope"
              "app-jobs-agents.slice"
              "app-jobs-core-.slice"
              ;
          };
          settings.Manager = { inherit (rog.systemd.user.settings.Manager) DefaultOOMPolicy; };
        };
        users.users.operator = {
          isNormalUser = true;
          linger = true;
          uid = 1003;
        };
      };
      testScript = ''
        import shlex
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("user@1003.service")

        def run(command: str) -> str:
            return machine.succeed("su - operator -c " + shlex.quote(
                "export XDG_RUNTIME_DIR=/run/user/1003; systemd-run --user --scope --quiet --collect " + command
            ), timeout=900).strip()

        # The operator's own drop-in stands in for devbox's, then goes away.
        dropin = "/home/operator/.config/systemd/user/app-jobs-core-.slice.d"
        run(f"install -D ${boxLimits} {dropin}/overrides.conf")
        run("systemctl --user daemon-reload")
        print(run("python3 ${./agent-scopes.py} ${box.scopes}/bin/agent-shell ${box.scopes}/bin/heavy "
                  "'${box.scopes.terminalArgs}' 24 8 32 8 32"))
        run(f"rm {dropin}/overrides.conf")
        run("systemctl --user daemon-reload")
        print(run("--unit=app-ghostty-surface-transient-1.scope --slice=app.slice "
                  "python3 ${./agent-scopes.py} ${laptop.scopes}/bin/agent-shell ${laptop.scopes}/bin/heavy "
                  "'${laptop.scopes.terminalArgs}' 12 4 20 6 18"))
      '';
    };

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
