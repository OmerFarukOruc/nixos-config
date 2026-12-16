# Expects fixture (the toplevel of a system built with
# nixosModules/secrets-fixture.nix, with the specialisation child), image (a
# qcow2 root file system holding its closure), qemu (a bin directory with
# qemu-kvm and qemu-img) and target_lib (scripts/lib/deploy-target.sh).
import os
import subprocess

REFUSAL = "uses public synthetic secrets for CI and never runs on a host"
SYSTEMS = (fixture, f"{fixture}/specialisation/child")


def links():
    running, profile, etc = machine.succeed(
        "readlink -f /run/current-system /nix/var/nix/profiles/system /etc/static"
    ).split()
    generations = machine.succeed("ls /nix/var/nix/profiles").split()
    return {"running": running, "profile": profile, "etc": etc, "generations": generations}


def refused(command, program):
    status, output = machine.execute(f"{command} 2>&1")
    print(f"{command}: exit {status}: {output.strip()}")
    assert status == 1, f"{command} exited {status}, not 1"
    assert f"{program}: refused. " in output and REFUSAL in output, f"{command} printed no refusal of {program}"


machine.wait_for_unit("multi-user.target")
# A test VM boots without a system profile; a host has one, naming the
# running system.
machine.succeed("nix-env --profile /nix/var/nix/profiles/system --set $(readlink -f /run/current-system)")
before = links()
assert before["profile"] == before["running"]
assert before["running"] != fixture

for system in SYSTEMS:
    with subtest(f"{system} carries the fixture marker, which the managed installers' check refuses"):
        marker = machine.succeed(f"cat {system}/etc/secrets-snapshot")
        assert marker == "kind=fixture\nhost=fixture\n", f"the marker reads {marker!r}"
        status, output = machine.execute(f"bash -c 'source {target_lib}; check_secrets_layout {system}' 2>&1")
        assert status == 86, f"check_secrets_layout exited {status}: {output}"
        assert f"{system}/etc/secrets-snapshot" in output, f"check_secrets_layout named another path: {output}"

    with subtest(f"switch-to-configuration of {system} refuses every action"):
        for action in ("dry-activate", "test", "boot", "switch"):
            refused(f"{system}/bin/switch-to-configuration {action}", "switch-to-configuration")
            refused(f"NIXOS_NO_CHECK=1 {system}/bin/switch-to-configuration {action}", "switch-to-configuration")
            assert links() == before, f"{action} changed the host"

    with subtest(f"activate, dry-activate and prepare-root of {system} refuse when called directly"):
        for program in ("activate", "dry-activate", "prepare-root"):
            refused(f"{system}/{program}", program)
            assert links() == before, f"{program} changed the host"

with subtest("a stock nixos-rebuild of the fixture activates nothing but can leave the profile on it"):
    generation = machine.succeed("readlink /nix/var/nix/profiles/system").strip()
    number = generation.removeprefix("system-").removesuffix("-link")
    # test leaves the profile alone; switch and boot each set it before they
    # run switch-to-configuration and do not undo that after its refusal.
    for action, profile in (("test", before["profile"]), ("switch", fixture), ("boot", fixture)):
        assert links()["profile"] == before["profile"], f"the profile names the fixture before {action}"
        status, output = machine.execute(f"nixos-rebuild {action} --store-path {fixture} 2>&1")
        print(f"nixos-rebuild {action}: exit {status}: {output.strip()}")
        assert status != 0, f"nixos-rebuild {action} succeeded"
        assert "switch-to-configuration: refused. " in output, f"nixos-rebuild {action} printed no refusal"
        after = links()
        assert after["running"] == before["running"], f"nixos-rebuild {action} changed the running system"
        assert after["etc"] == before["etc"], f"nixos-rebuild {action} changed /etc"
        assert after["profile"] == profile, f"nixos-rebuild {action} left the profile on {after['profile']}"
        # The undo docs/architecture.md names: back to the earlier generation,
        # without an activation.
        machine.succeed(f"nix-env --profile /nix/var/nix/profiles/system --switch-generation {number}")
        after = links()
        assert after["profile"] == before["profile"], f"the undo after {action} left the profile on the fixture"
        assert after["running"] == before["running"] and after["etc"] == before["etc"]

# A boot entry names a system's kernel, initrd, kernel-params and init; the
# initrd mounts the root file system and runs the system's prepare-root.
for name, system in zip(("fixture", "child"), SYSTEMS):
    with subtest(f"a boot entry of {system} stops in the initrd before it switches root"):
        disk = os.path.join(os.environ["TMPDIR"], f"{name}.qcow2")
        subprocess.run(
            [f"{qemu}/qemu-img", "create", "-q", "-f", "qcow2", "-b", image, "-F", "qcow2", disk],
            check=True,
        )
        # The console forwarding shows the journal of the initrd, and so the
        # refusal, which the console of a system without it does not show.
        with open(f"{system}/kernel-params") as params:
            append = f"{params.read().strip()} init={system}/init console=ttyS0 systemd.journald.forward_to_console=1"
        booted = create_machine(
            f"{qemu}/qemu-kvm -m 1024 -nic none -drive file={disk},if=virtio,format=qcow2"
            f" -kernel {system}/kernel -initrd {system}/initrd -append '{append}'",
            name=f"boot_{name}",
        )
        # Machines from create_machine are not stopped at the test's cleanup.
        try:
            booted.start()
            # systemd colors unit names, so .* spans the escape codes.
            booted.wait_for_console_text("prepare-root: refused. ", timeout=300)
            booted.wait_for_console_text("Failed to start .*NixOS Activation", timeout=60)
            booted.wait_for_console_text("Dependency failed for .*Switch Root", timeout=60)
            booted.wait_for_console_text("Reached target .*Emergency Mode", timeout=60)
            # The fixture keeps boot.initrd.systemd.emergencyAccess at its default.
            booted.wait_for_console_text("root account is locked", timeout=60)
            assert "Switching root" not in booted.get_console_log(), "the initrd switched to the root file system"
        finally:
            booted.crash()
