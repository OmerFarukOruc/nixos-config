fixer_home = "/var/lib/update-fixer"
fixer_run = "1-0123456789abcdef"
fixer_unit = f"update-fixer-agent@{fixer_run}.service"
fixer_gate = f"update-fixer-gate@{fixer_run}.service"
fixer_as_omer = f"runuser -u {BOX_USER} --"
fixer_sudo = f"{fixer_as_omer} /run/wrappers/bin/sudo -n -u update-fixer --"
fixer_systemctl = f"{fixer_as_omer} systemctl --no-ask-password"

machine.succeed(f"test $(stat -c %U:%a {fixer_home}) = update-fixer:700")
machine.succeed(f"test $(stat -c %U:%a {fixer_home}/.config/claude-tokens) = update-fixer:700")
machine.fail("grep -E '^update-fixer:' /etc/subuid /etc/subgid")
machine.succeed(f"{fixer_as_omer} bash -c 'echo secret >/home/{BOX_USER}/probe && chmod 644 /home/{BOX_USER}/probe'")
machine.fail(f"{fixer_sudo} cat /home/{BOX_USER}/probe")
machine.fail(f"{fixer_as_omer} ls {fixer_home}")
machine.succeed(f"echo test-token | {fixer_sudo} bash -c 'umask 077; cat >{fixer_home}/.config/claude-tokens/test'")
machine.succeed(f"test $(stat -c %U:%a {fixer_home}/.config/claude-tokens/test) = update-fixer:600")

# The run "other" lacks nothing but a name that omer may start.
machine.succeed(f"{fixer_sudo} mkdir {fixer_home}/runs/{fixer_run} {fixer_home}/runs/other {fixer_home}/gates/{fixer_run} {fixer_home}/gates/other")
for fixer_link in (fixer_run, "other"):
    machine.succeed(f"{fixer_sudo} ln -s {fixer_home}/.config/claude-tokens/test {fixer_home}/run-tokens/{fixer_link}")
machine.succeed(f"{fixer_sudo} bash -c 'echo secret | tee {fixer_home}/runs/other/probe >/dev/shm/probe'")

# The real service of omer reads the tokens of the agent's user, so its PATH and
# its folder count. No Claude account has room here, so it then wants to say so
# on GitHub, and fails for lack of a login.
fixer_state = f"/home/{BOX_USER}/.local/state/update-fixer/runs/{fixer_run}"
machine.succeed(f"{fixer_as_omer} mkdir -p {fixer_state}")
for fixer_file, fixer_text in {
    "agent-user": "update-fixer", "branch": "fix/probe", "issue": "1", "issue.md": "probe", "item": "probe",
    "kind": "patch", "phase": "starting",
}.items():
    machine.succeed(f"echo {fixer_text} | {fixer_as_omer} tee {fixer_state}/{fixer_file}")
machine.execute(f"systemctl --user -M {BOX_USER}@ start update-fixer.service")
fixer_log = machine.succeed("journalctl -t update-fixer --no-pager")
assert "gh auth login" in fixer_log and "cannot read" not in fixer_log, f"the update-fixer service of omer cannot act as the agent's user: {fixer_log}"
machine.succeed(f"rm -r {fixer_state}")

machine.succeed(f"{fixer_systemctl} start {fixer_unit}")
machine.wait_until_succeeds(f"test -e {fixer_home}/runs/{fixer_run}/probe")
fixer_probe = machine.succeed(f"{fixer_sudo} cat {fixer_home}/runs/{fixer_run}/probe")
assert "leak: " not in fixer_probe, f"the agent of update-fixer reaches too much: {fixer_probe}"
for fixer_need in ("works: token", "works: nix", "works: names", "works: commit"):
    assert fixer_need in fixer_probe, f"the agent of update-fixer lacks {fixer_need}: {fixer_probe}"
machine.succeed("reboot-work | grep -Fx 'the agent of update-fixer is running'")
machine.fail(f"{fixer_systemctl} restart {fixer_unit}")
machine.succeed("test $(pgrep -c -u update-fixer) -ge 2")
machine.succeed(f"{fixer_systemctl} stop {fixer_unit}")
machine.fail("pgrep -u update-fixer")
machine.succeed(f"{fixer_sudo} head -n 1 {fixer_home}/runs/{fixer_run}/commit.bundle | grep -E '^# v[23] git bundle$'")
machine.fail("reboot-work | grep -F update-fixer")
for fixer_other in ("agent", "gate"):
    machine.fail(f"{fixer_systemctl} start update-fixer-{fixer_other}@other.service")
    machine.succeed(f"systemctl start update-fixer-{fixer_other}@other.service")
machine.succeed("systemctl stop update-fixer-agent@other.service")
machine.fail(f"{fixer_systemctl} stop upower.service")

machine.succeed(f"{fixer_systemctl} start {fixer_gate}")
fixer_probe = machine.succeed(f"{fixer_sudo} cat {fixer_home}/gates/{fixer_run}/probe")
assert fixer_probe == "works: gate\n", f"the checks of update-fixer reach too much: {fixer_probe}"
machine.succeed(f"{fixer_sudo} touch {fixer_home}/gates/{fixer_run}/fails")
machine.fail(f"{fixer_systemctl} start {fixer_gate}")

fixer_uid = machine.succeed("id -u update-fixer").strip()
for fixer_tool in ("iptables", "ip6tables"):
    machine.succeed(f"{fixer_tool} -S OUTPUT | grep -Fx -e '-A OUTPUT -m owner --uid-owner {fixer_uid} -j update-fixer-out'")
    for fixer_out in ("lo", "tailscale0"):
        machine.succeed(f"{fixer_tool} -S update-fixer-out | grep -F -e '-o {fixer_out} -j REJECT'")
