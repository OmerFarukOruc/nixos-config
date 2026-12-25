runner_network = "gastrodili-runners-network.service"
runner_rules = "{ iptables-save; ip6tables-save; } | grep -E 'gastrodili-runners-out|nix-build-out'"
runner_links = {"gastrodili-ci": "gci-host", "gastrodili-publish": "gpub-host"}


def runner_drops():
    rows = machine.succeed("iptables -t raw -vnxL gastrodili-runners-out").splitlines()[2:]
    return sum(int(row.split()[0]) for row in rows)


machine.wait_for_unit(runner_network)
for runner_name, runner_link in runner_links.items():
    machine.succeed(f"ip -4 -o addr show {runner_link} | grep -F 10.98.97.")
    machine.succeed(f"ip netns exec {runner_name} ip route show default | grep -F 'via 10.98.97.'")
    for runner_target in ["10.98.97.1", "100.100.100.100", "192.168.1.1", "169.254.169.254"]:
        runner_before = runner_drops()
        machine.fail(f"ip netns exec {runner_name} timeout 2 bash -c ': < /dev/tcp/{runner_target}/22'")
        assert runner_drops() > runner_before, f"{runner_name} may send to {runner_target}"

machine.succeed("test $(stat -c %U:%a /run/gastrodili-web-ssh.sock) = gastrodili-publish:600")

runner_first = machine.succeed(runner_rules)
machine.succeed(f"systemctl restart {runner_network}")
assert machine.succeed(runner_rules) == runner_first, "a restart changes the rules of the runners"
machine.succeed(f"systemctl stop {runner_network}")
machine.fail(runner_rules)
for runner_name, runner_link in runner_links.items():
    machine.fail(f"ip netns list | grep {runner_name}")
    machine.fail(f"ip link show {runner_link}")
machine.succeed(f"systemctl start {runner_network}")
