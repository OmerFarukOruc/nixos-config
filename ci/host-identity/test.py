# The stages of ci/host-identity.nix, one after another on one host.
scripts = "/etc/repository-scripts"
IDENTITY = "/var/lib/sops-nix/key.txt"
STORE = "/root/private"


def switch(system):
    machine.succeed(f"nix-env --profile /nix/var/nix/profiles/system --set {system}")
    return machine.execute(f"{system}/bin/switch-to-configuration switch 2>&1")


def installed(stage):
    token = machine.succeed("cat /run/secrets/token")
    assert token == f"token-{stage}", f"the host reads {token!r} after stage {stage}"
    password = machine.succeed("getent shadow probe | cut -d: -f2").strip()
    assert password == f"$y$probe-{stage}", f"the account has {password!r} after stage {stage}"


def moves_to(system, stage):
    status, output = switch(system)
    assert status == 0, f"the switch to stage {stage} exited {status}: {output}"
    installed(stage)
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("multi-user.target")
    assert machine.succeed("readlink -f /run/current-system").strip() == system, "the reboot started another system"
    installed(stage)


def check(expect):
    """As the script runs on another host: from stdin."""
    print(machine.succeed(f"bash -s -- --on-host {expect} <{scripts}/host-identity.sh"))


def publish(stage, *readers, new_data_key=False):
    """The private side: the readers of the file change through .sops.yaml."""
    recipients = "".join(f"          - {reader}\n" for reader in readers)
    rules = f"creation_rules:\n  - path_regex: secrets/host\\.yaml$\n    key_groups:\n      - age:\n{recipients}"
    machine.succeed(f"cat >{STORE}/.sops.yaml <<'EOF'\n{rules}EOF")
    sops = f"cd {STORE} && SOPS_AGE_KEY_FILE=/root/admin.txt sops"
    if stage == 1:
        machine.succeed(f"printf 'token: token-1\npassword-hash: $y$probe-1\n' >{STORE}/secrets/host.yaml")
        machine.succeed(f"{sops} encrypt --in-place secrets/host.yaml")
    else:
        machine.succeed(f"{sops} updatekeys --yes secrets/host.yaml")
    if new_data_key:
        machine.succeed(f"{sops} rotate --in-place secrets/host.yaml")
    if stage > 1:
        for key, value in (("token", f"token-{stage}"), ("password-hash", f"$y$probe-{stage}")):
            machine.succeed(f"""{sops} set secrets/host.yaml '["{key}"]' '"{value}"'""")
    machine.succeed(f"install -D -m 0444 {STORE}/secrets/host.yaml /var/lib/stages/{stage}.yaml")


machine.wait_for_unit("multi-user.target")
first = machine.succeed("readlink -f /run/current-system").strip()
identity, both, alone = (f"{first}/specialisation/{name}" for name in ("identity", "both", "alone"))
identity, both, alone = (machine.succeed(f"readlink -f {path}").strip() for path in (identity, both, alone))

machine.succeed(
    "rm -f /etc/ssh/ssh_host_ed25519_key*",
    "mkdir -p /etc/ssh && ssh-keygen -q -t ed25519 -N \"\" -f /etc/ssh/ssh_host_ed25519_key",
    f"mkdir -p {STORE}/secrets",
    "umask 077 && age-keygen -o /root/admin.txt 2>/dev/null",
)
admin = machine.succeed("age-keygen -y /root/admin.txt").strip()
ssh = machine.succeed("ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub").strip()

with subtest("a host reads its file with the SSH host key"):
    publish(1, admin, ssh)
    moves_to(first, 1)
    check("ssh")

with subtest("the first activation makes a post-quantum identity and keeps the secrets"):
    machine.fail(f"test -e {IDENTITY}")
    moves_to(identity, 1)
    assert machine.succeed(f"stat -c '%a %U %G' {IDENTITY}").strip() == "600 root root"
    own = machine.succeed(f"age-keygen -y {IDENTITY}").strip()
    assert own.startswith("age1pq1"), f"the identity is {own[:8]}..."
    check("ssh")
    machine.fail(f"bash {scripts}/host-identity.sh --expect both")

with subtest("the file names both keys"):
    publish(2, admin, ssh, own)
    moves_to(both, 2)
    assert machine.succeed(f"age-keygen -y {IDENTITY}").strip() == own, "a later activation replaced the identity"
    check("both")

with subtest("the file names the identity alone, under a new data key"):
    publish(3, admin, own, new_data_key=True)
    moves_to(alone, 3)
    check("identity")

with subtest("a lost identity fails the switch and keeps the installed secrets"):
    machine.succeed(f"mv {IDENTITY} /root/lost.txt")
    status, output = switch(alone)
    assert status != 0, "the switch passed without the identity that opens the file"
    assert "Error getting data key" in output, f"the switch failed for another cause: {output}"
    installed(3)
    assert machine.succeed(f"age-keygen -y {IDENTITY}").strip() != own

with subtest("without the identity the host rolls back to the files its SSH host key opens"):
    moves_to(both, 2)
    moves_to(first, 1)

with subtest("with the identity back, the last stage installs again"):
    machine.succeed(f"mv /root/lost.txt {IDENTITY}")
    moves_to(alone, 3)
    check("identity")
