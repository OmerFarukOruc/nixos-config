# Expects HOST, system (the toplevel the revision builds for it), wrong (systems
# with another snapshot's marker, by where they carry it), snapshots
# (ci/live-snapshots.nix) and locked_flake (ci/locked-flake.nix).
import json

install = f"cd /mnt/etc/nixos && scripts/install-host.sh {HOST} --no-root-passwd --no-channel-copy 2>&1"
digest = json.loads(open(f"{snapshots}/one/bundles/lock.json").read())["hosts"][HOST]


def refused(code, why, options=""):
    status, out = installer.execute(f"{install} {options}")
    print(out)
    assert status == code and why in out, f"the install exited {status}, not {code}"
    installer.fail("test -e /mnt/nix/var/nix/profiles/system")


installer.start()
installer.wait_for_unit("multi-user.target")
installer.wait_for_unit("sshd.service")

with subtest("an empty disk, partitioned as the install document says"):
    # The VM makes its disk with a file system.
    installer.succeed("wipefs -a /dev/vda")
    installer.fail("blkid /dev/vda")
    installer.succeed(
        "parted --script /dev/vda -- mklabel gpt mkpart ESP fat32 1MiB 1025MiB set 1 esp on mkpart root ext4 1025MiB 100%",
        "udevadm settle",
        "mkfs.fat -F 32 -n BOOT /dev/vda1",
        "mkfs.ext4 -q -L nixos /dev/vda2",
        "udevadm settle",
        "mkdir -p /mnt && mount /dev/disk/by-label/nixos /mnt",
        "mkdir -p /mnt/boot /mnt/etc/nixos",
        "mount -o umask=077 /dev/disk/by-label/BOOT /mnt/boot",
    )

with subtest("the PC delivers the bundle to the installer and gets the lock"):
    installer.succeed(
        "git config --global user.name test && git config --global user.email test@example.invalid",
        f"cp -r {locked_flake} /root/checkout && cd /root/checkout && git init -q -b main",
        f"echo {json.dumps(json.dumps({HOST: system, 'other-host': system}))} > /root/checkout/systems.json",
        "cd /root/checkout && git add -A && git commit -q -m public",
        f"cp -r --no-preserve=mode {snapshots}/one/private /root/private",
        "cd /root/private && git init -q -b main && git add -A && git commit -q -m private",
        "ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_ed25519 && cp /root/.ssh/id_ed25519.pub /root/.ssh/authorized_keys",
        "ssh-keyscan localhost > /root/.ssh/known_hosts",
        f"cd /root/checkout && scripts/deliver-secrets.sh --offline-ok other-host --installer {HOST}=root@localhost /root/private >&2",
        "cd /root/checkout && git add secrets-snapshot/lock.json && git commit -q -m lock",
    )
    assert installer.succeed("ls -A /mnt/var/lib/secrets-snapshot/inbox").strip() == f"{HOST}-{digest}.tar"
    installer.fail("test -e /var/lib/secrets-snapshot")

with subtest("the installer unpacks the pushed commit, with no Git repository"):
    installer.succeed("cd /root/checkout && git archive HEAD | tar -x -C /mnt/etc/nixos && rm -r /root/checkout /root/private")

with subtest("without the host key or the bundle nothing is installed"):
    refused(1, "ssh_host_ed25519_key is missing")
    installer.succeed(f"install -Dm0600 {snapshots}/keys/{HOST} /mnt/etc/ssh/ssh_host_ed25519_key")
    installer.succeed(f"install -Dm0644 {snapshots}/keys/{HOST}.pub /mnt/etc/ssh/ssh_host_ed25519_key.pub")
    installer.succeed("mv /mnt/var/lib/secrets-snapshot /mnt/aside")
    refused(42, "has not been delivered")
    installer.succeed("rm -r /mnt/var/lib/secrets-snapshot && mv /mnt/aside /mnt/var/lib/secrets-snapshot")

with subtest("a system that carries another snapshot's marker is not installed"):
    systems = "/mnt/etc/nixos/systems.json"
    installer.succeed(f"cp {systems} /root/systems.json")
    for place, other in wrong.items():
        installer.succeed(f"jq --arg h {HOST} --arg s {other} '.[$h] = $s' /root/systems.json > {systems}")
        refused(86, "specialisation/child/etc" if place == "specialisation" else f"{other}/etc")
    installer.succeed(f"mv /root/systems.json {systems}")

with subtest("no option replaces the checked system or its disk"):
    for option in (f"--system {wrong['system']}", f"--flake .#{HOST}", "--root /", "--override-input secrets path:/tmp"):
        refused(2, "usage: ", option)

with subtest("the install"):
    print(installer.succeed(install))
    assert installer.succeed("readlink -f /mnt/nix/var/nix/profiles/system").strip().endswith(system)
    installer.succeed("umount -R /mnt && sync")
    installer.shutdown()

with subtest("the installed disk boots with its secrets"):
    target.state_dir = installer.state_dir
    target.start()
    target.wait_for_unit("multi-user.target")
    target.wait_for_unit("sshd.service")
    assert target.succeed("readlink -f /run/current-system /run/booted-system").split() == [system, system]
    assert target.succeed("cat /run/secrets/probe").strip() == "one"
    assert f"digest={digest}\n" in target.succeed("cat /etc/secrets-snapshot")
    key = open(f"{snapshots}/keys/{HOST}.pub").read().split()[1]
    assert key in target.succeed("ssh-keyscan -t ed25519 localhost"), "the host made another SSH host key"

with subtest("the installed host stages the same snapshot for its next update"):
    target.succeed(
        f"secrets-snapshot stage /etc/nixos/secrets-snapshot/lock.json {HOST} /var/lib/secrets-snapshot/inbox /var/lib/secrets-snapshot"
    )
