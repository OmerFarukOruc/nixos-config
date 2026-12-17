# The test script of the VM check recovery-kit-stick. ci/recovery-kit.nix defines "terminal".
import shlex
from pathlib import Path

PASSPHRASE = "alpha horse battery staple one"
STICK = "/run/media/owner/STICK"
KIT = f"{STICK}/alpha"


def owner(command: str, session: bool = True) -> str:
    """The command line that runs a command as the desktop user, with or without its user session."""
    runtime = "export XDG_RUNTIME_DIR=/run/user/1000; " if session else "unset XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS; "
    return "su - owner -c " + shlex.quote("set -e; " + runtime + command) + " 2>&1"


def typed(prompts: list[str], command: str) -> str:
    answers = "".join(f"{prompt}\t{PASSPHRASE}\n" for prompt in prompts)
    return f"printf %s {shlex.quote(answers)} | python3 {terminal} {command}"


def plug_in(kind: str, make: str | None = None) -> None:
    machine.send_monitor_command("device_add usb-storage,id=usbstick,bus=xhci.0,drive=stick,removable=on")
    machine.wait_until_succeeds("test -b /dev/disk/by-id/usb-QEMU*-0:0", timeout=60)
    device = machine.succeed("readlink -f /dev/disk/by-id/usb-QEMU*-0:0").strip()
    if make:
        machine.succeed(f"{make} {device}")
    machine.succeed(f"mkdir -p {STICK} && mount -t {kind} -o uid=1000,gid=100,fmask=0022,dmask=0022 {device} {STICK}")


def pull_out() -> None:
    machine.send_monitor_command("device_del usbstick")
    machine.wait_until_fails("ls /dev/disk/by-id/usb-QEMU*", timeout=60)


def verify(*texts: str) -> None:
    # 3: nothing failed, but no other domain is there to stay shut.
    status, shown = machine.execute(owner(typed(["Enter passphrase"], f"recovery-kit verify {KIT}")))
    assert status == 3, f"verify: exit {status}\n{shown}"
    for text in texts:
        assert text in shown, f"verify does not show {text!r}:\n{shown}"
    assert PASSPHRASE not in shown, f"verify shows the passphrase:\n{shown}"


with (Path(machine.state_dir) / "stick.img").open("wb") as image:
    image.truncate(300 << 20)
machine.start()
machine.wait_for_unit("multi-user.target")
machine.wait_for_unit("user@1000.service")
machine.succeed("fallocate -l 256M /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile")
machine.succeed(owner(
    "mkdir -p alpha/secrets; age-keygen -o admin.key; echo 'token: synthetic' > alpha/secrets/one.yaml; "
    "sops encrypt -i --age $(age-keygen -y admin.key) alpha/secrets/one.yaml; "
    "printf '%s\\n' 'version = 1' 'domain = \"alpha\"' 'title = \"Synthetic\"' '[[source]]' 'name = \"main\"' "
    "'path = \"alpha\"' 'files = [\"secrets/*\"]' 'repository = \"https://github.com/example/alpha\"' > alpha.toml"
))
make_kit = typed(["New passphrase", "again: "], f"recovery-kit create alpha.toml {STICK}")

with subtest("a fixed disk is refused"):
    machine.succeed("mkfs.ext4 -q /dev/vdb && mkdir -p /mnt/disk && mount /dev/vdb /mnt/disk && chown owner /mnt/disk")
    shown = machine.fail(owner("recovery-kit create alpha.toml /mnt/disk"))
    assert "not on a USB stick" in shown, shown

with subtest("create refuses while the swap file can get the key, and writes a FAT stick once it cannot"):
    plug_in("vfat", "mkfs.vfat -F 32 -I")
    shown = machine.fail(owner(make_kit, session=False))
    assert "can write memory to /swapfile" in shown, shown
    machine.succeed(owner(make_kit))
    machine.succeed(owner(
        f"SOPS_AGE_KEY_FILE=admin.key sops rotate -i --add-age $(cat {KIT}/recipient.txt) alpha/secrets/one.yaml; "
        f"recovery-kit refresh alpha.toml {STICK}"
    ))
    verify("opens       main/secrets/one.yaml")

with subtest("restore.sh refuses the swap file before it asks for anything"):
    restore = f"sh {KIT}/restore.sh check"
    shown = machine.fail(owner(restore + " < /dev/null"))
    assert "through /swapfile" in shown and "sudo swapoff -a" in shown and "passphrase" not in shown, shown
    machine.succeed("swapoff -a")
    status, shown = machine.execute(owner(typed(["Enter passphrase"], restore)))
    assert status == 3 and "opens       main/secrets/one.yaml" in shown, f"exit {status}\n{shown}"
    machine.succeed("swapon /swapfile")

with subtest("a stick pulled out during a write keeps its old kit"):
    machine.succeed(owner("cp alpha/secrets/one.yaml alpha/secrets/two.yaml"))
    machine.succeed(
        "systemd-run --unit=refresh --uid=owner --working-directory=/home/owner "
        f"--property=StandardError=file:/tmp/refresh.log /run/current-system/sw/bin/recovery-kit refresh alpha.toml {STICK}"
    )
    machine.wait_until_succeeds(f"test -e {STICK}/.recovery-kit-alpha/new/tools/age-keygen", timeout=60)
    assert machine.succeed("systemctl is-active refresh").strip() == "active", "the write ended before the pull"
    pull_out()
    machine.wait_until_succeeds("systemctl is-failed refresh", timeout=120)
    shown = machine.succeed("cat /tmp/refresh.log")
    assert "the stick was removed or is failing" in shown, shown
    machine.succeed(f"umount -l {STICK}")

    plug_in("vfat")
    names = machine.succeed(f"ls {STICK}").split()
    assert names == ["alpha"], names
    assert "main/secrets/two.yaml" not in machine.succeed(f"cat {KIT}/files.txt")
    verify("opens       main/secrets/one.yaml")
    machine.succeed(owner(f"recovery-kit refresh alpha.toml {STICK}"))
    assert machine.succeed(f"ls -A {STICK}").split() == ["alpha"]
    verify("opens       main/secrets/two.yaml")

with subtest("an exFAT stick works too"):
    machine.succeed(f"umount {STICK}")
    pull_out()
    plug_in("exfat", "mkfs.exfat")
    machine.succeed(owner(make_kit))
    # A new key, so the files are not encrypted to it yet.
    verify("opens       a new test file", "NOT YET     main/secrets/two.yaml")
