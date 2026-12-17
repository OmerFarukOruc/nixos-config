# The stages of ci/host-identity.nix, one after another on one host.
import re

scripts = "/etc/repository-scripts"
KEPT = "/nix/var/nix/profiles/system-profiles/old-key"
IDENTITY = "/var/lib/sops-nix/key.txt"
SSH_KEY = "/etc/ssh/ssh_host_ed25519_key"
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


def kept_entry():
    """The entry that the menu shows below the profile old-key, as one of its own."""
    conf = machine.succeed("cat /boot/limine/limine.conf")
    section = conf.split("/+NixOS profile 'old-key'\n")[1]
    return "/kept\n" + section.split("\n/")[0].split("\n", 1)[1] + "\n"


def installers_accept(system):
    """What deploy.sh and the hourly install ask before they activate a system."""
    status, output = machine.execute(f"bash -c '. {scripts}/lib/deploy-target.sh; check_secrets_open {system}' 2>&1")
    print(output)
    assert status in (0, 89), f"the check exited {status}"
    return status == 0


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

with subtest("a missing SSH host key is no proof that the key opens nothing"):
    machine.succeed(f"mv {SSH_KEY} /root/ssh-key")
    status, output = machine.execute(f"bash -s -- --on-host any <{scripts}/host-identity.sh 2>&1")
    assert status == 1 and "is missing or cannot be used" in output, f"exit {status}: {output}"
    machine.succeed(f"ssh-keygen -q -t ed25519 -N \"\" -f /root/other && install -m 0600 /root/other {SSH_KEY}")
    status, output = machine.execute(f"bash -s -- --on-host any <{scripts}/host-identity.sh 2>&1")
    assert status == 1 and "are not one key pair" in output, f"exit {status}: {output}"
    machine.succeed(f"mv /root/ssh-key {SSH_KEY}")
    check("ssh")

with subtest("the first activation makes a post-quantum identity and keeps the secrets"):
    machine.fail(f"test -e {IDENTITY}")
    assert installers_accept(identity), "an installer refuses the first system with an identity"
    machine.fail(f"test -e {IDENTITY}")
    moves_to(identity, 1)
    assert machine.succeed(f"stat -c '%a %U %G' {IDENTITY}").strip() == "600 root root"
    own = machine.succeed(f"age-keygen -y {IDENTITY}").strip()
    assert own.startswith("age1pq1"), f"the identity is {own[:8]}..."
    check("ssh")
    machine.fail(f"bash {scripts}/host-identity.sh --expect both")

with subtest("the installers refuse an identity that is not one post-quantum key, although the SSH host key opens the file"):
    machine.succeed(
        f"mv {IDENTITY} /root/own.txt",
        "umask 077 && age-keygen -pq=false -o /root/classic.txt && age-keygen -o /root/second.txt",
    )
    for content in ("/root/classic.txt", "/root/own.txt /root/second.txt"):
        machine.succeed(f"cat {content} | install -m 0600 /dev/stdin {IDENTITY}")
        assert not installers_accept(identity), f"an installer accepts the identity made of {content}"
    machine.succeed(f"mv /root/own.txt {IDENTITY}")
    assert installers_accept(identity)

with subtest("the file names both keys"):
    publish(2, admin, ssh, own)
    moves_to(both, 2)
    assert machine.succeed(f"age-keygen -y {IDENTITY}").strip() == own, "a later activation replaced the identity"
    check("both")

with subtest("the file names the identity alone, under a new data key"):
    machine.succeed(f"mkdir -p {KEPT.rsplit('/', 1)[0]} && nix-env --profile {KEPT} --set {both}")
    publish(3, admin, own, new_data_key=True)
    moves_to(alone, 3)
    check("identity")
    entries = re.findall(r"init=(/nix/store/\S+)/init", machine.succeed("cat /boot/limine/limine.conf"))
    assert entries[0] == alone, "the kept entry changed the boot default"
    assert both in kept_entry(), "the menu does not list the kept system"

with subtest("the installers refuse a system whose files a lost identity opened, and make no other"):
    assert installers_accept(alone)
    machine.succeed(f"mv {IDENTITY} /root/lost.txt")
    assert not installers_accept(alone)
    machine.fail(f"test -e {IDENTITY}")

with subtest("a switch past that check fails and keeps the installed secrets"):
    status, output = switch(alone)
    assert status != 0, "the switch passed without the identity that opens the file"
    assert "Error getting data key" in output, f"the switch failed for another cause: {output}"
    installed(3)
    assert machine.succeed(f"age-keygen -y {IDENTITY}").strip() != own

with subtest("without the identity the kept entry starts with the files its SSH host key opens"):
    # What a person picks in the menu, here as the first entry.
    conf = machine.succeed("cat /boot/limine/limine.conf")
    position = conf.index("\n/") + 1
    chosen = conf[:position] + kept_entry() + conf[position:]
    machine.succeed(f"cat >/boot/limine/limine.conf <<'EOF'\n{chosen}\nEOF\nsync")
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("multi-user.target")
    assert machine.succeed("readlink -f /run/booted-system").strip() == both, "another entry started"
    installed(2)
    assert not installers_accept(alone)

with subtest("a new identity made on the running host replaces the lost one"):
    machine.succeed(f"rm {IDENTITY}", f"umask 077 && mkdir -p /var/lib/sops-nix && age-keygen -pq -o {IDENTITY}")
    assert not installers_accept(alone), "an installer accepts files that do not name the new identity"
    publish(3, admin, machine.succeed(f"age-keygen -y {IDENTITY}").strip(), new_data_key=True)
    assert installers_accept(alone)
    moves_to(alone, 3)
    check("identity")
