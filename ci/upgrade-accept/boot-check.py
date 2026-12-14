systems = setup()

print("phase: the hourly install switches to a system and accepts it")
publish("accepted")
status, out = upgrade()
assert status == 0, "the install of the first system failed"
assert running() == boot_profile() == loader_default() == systems["accepted"], "the first system is not running and the boot default"

print("phase: Limine boots the system installed last, not the newest generation")
sh(f"{systems['base']}/bin/switch-to-configuration boot")
assert boot_profile() == systems["accepted"], "installing the boot entries changed the profile"
assert loader_default() == systems["base"], "Limine's default entry is not the system installed last"
reboot()
assert booted() == systems["base"], "Limine did not boot the system installed last"
sh(f"{systems['accepted']}/bin/switch-to-configuration boot")
reboot()
assert booted() == loader_default() == systems["accepted"], "the accepted system is not back as the boot default"

print("phase: a staged system boots without sshd while main moves on")
publish("broken")
status, out = upgrade()
assert status == 0, "staging the broken system failed"
assert running() == systems["accepted"], "staging switched the running system"
assert boot_profile() == loader_default() == systems["broken"], "the broken system is not the next boot"
publish("next")
power_cut()
assert booted() == systems["broken"], "the staged system did not boot"
machine.fail("systemctl is-active --quiet sshd.service")
status, out = upgrade()
assert systems["next"] not in (boot_profile(), loader_default()), "main was installed over a booted system that failed its check"
assert status != 0, "upgrade reported success under a hold"

print("phase: the accepted system is the boot default again")
assert boot_profile() == loader_default() == systems["accepted"], "the boot default is not the accepted system"
assert loader_is_signed(), "the fallback install left Limine unsigned"
hold = record("hold")
assert hold and hold["version"] == "1", f"no hold was recorded: {hold}"
assert (hold["candidate"], hold["target"], hold["attempt"], hold["fallback"]) == (
    systems["broken"], systems["accepted"], "used", "installed"), f"the hold records {hold}"
assert record("accepted")["system"] == systems["accepted"], "the accepted record moved"
assert record("pending") is None, "the failed candidate is still pending"
assert sh("readlink -f /nix/var/nix/gcroots/upgrade-accepted") == systems["accepted"]
assert "boot check" in sh(f"cat {state}/failed-units"), "the failure report names no failed check"
# The installer from before the hold record reads only transaction and committing.
assert sh(f"cut -d' ' -f1 {state}/transaction") == "hold", "the hold left no marker for older installers"

print("phase: repeated runs under the hold change nothing")
before = snapshot()
for _ in range(2):
    status, out = upgrade()
    assert status != 0 and "hold" in out, "upgrade did not report the hold"
machine.succeed("systemctl start nixos-upgrade.service || true")
assert snapshot() == before, "a run under the hold changed the boot default or the records"

print("phase: upgrade --recover that fails before it installs keeps the hold")
publish_broken()
status, out = upgrade("--recover")
assert status != 0, "upgrade --recover of a main that does not evaluate succeeded"
assert record("hold") and record("hold")["candidate"] == systems["broken"], "the failed override ended the hold"
assert snapshot() == before, "the failed override changed the boot default or the records"

print("phase: the hold refuses a deploy")
publish("recovered")
status, out = deploy("switch")
assert status == 83, f"a deploy under the hold gave exit {status}, not 83"
assert "--recover" in out, "the refusal does not name the override"
assert snapshot() == before and running() == systems["broken"], "the refused deploy changed the host"

print("phase: deploy.sh --recover waits for a running boot check")
sh(f"systemd-run --unit=lifecycle-lock-holder flock {state}/lifecycle.lock /run/current-system/sw/bin/sleep 600")
machine.wait_until_succeeds("systemctl is-active --quiet lifecycle-lock-holder.service")
machine.succeed("systemctl start --no-block nixos-upgrade-accept.service")
machine.wait_until_succeeds('test "$(systemctl show -P ActiveState nixos-upgrade-accept.service)" = activating', timeout=60)
status, out = deploy("switch", "--recover")
assert status == 77 and "nixos-upgrade-accept.service" in out, f"a deploy during the boot check gave exit {status}"
sh("systemctl stop lifecycle-lock-holder.service")
machine.wait_until_succeeds('test "$(systemctl show -P ActiveState nixos-upgrade-accept.service)" != activating', timeout=600)
assert snapshot() == before and running() == systems["broken"], "the deploy changed the host during the boot check"

print("phase: the night reboot goes into the fallback once")
night()
first = boot_id()
forget_console()
machine.succeed("systemctl start --no-block nixos-upgrade-accept.service")
await_guest_reboot(first)
assert booted() == running() == systems["accepted"], "the night reboot did not boot the fallback"
assert record("hold")["check"] == "passed", "the fallback's own check was not recorded"
night()
second = boot_id()
before = snapshot()
machine.succeed("systemctl start nixos-upgrade-accept.service")
machine.fail("systemctl list-jobs --no-legend | grep -q reboot.target")
assert boot_id() == second and snapshot() == before, "the host acted again after its fallback"
daytime()

print("phase: a later boot of the failed system does not reboot again")
sh(f"{systems['broken']}/bin/switch-to-configuration boot")
reboot()
assert booted() == systems["broken"], "the failed system did not boot"
night()
third = boot_id()
machine.succeed("systemctl start nixos-upgrade-accept.service || true")
machine.fail("systemctl list-jobs --no-legend | grep -q reboot.target")
assert boot_id() == third, "the host rebooted into its fallback a second time"
daytime()
sh(f"{systems['accepted']}/bin/switch-to-configuration boot")
reboot()
assert booted() == systems["accepted"]

print("phase: a failed deploy --recover puts the hold back")
publish("broken")
status, out = deploy("switch", "--recover")
assert status not in (0, 83), f"the deploy of the broken system gave exit {status}"
machine.wait_until_fails("systemctl is-active --quiet deploy-rollback.timer deploy-rollback.service", timeout=300)
assert running() == systems["accepted"], "the failed deploy left the broken system running"
hold = record("hold")
assert hold and hold["candidate"] == systems["broken"], f"the failed deploy ended the hold: {hold}"
publish("recovered")

print("phase: deploy.sh --recover ends the hold with a checked switch")
status, out = deploy("switch", "--recover")
assert status == 0, f"the recovery deploy gave exit {status}"
assert "hold" in out, "the recovery deploy did not show the hold it overrides"
assert record("hold") is None, "the recovery deploy left the hold"
assert running() == boot_profile() == loader_default() == systems["recovered"]
assert record("accepted")["system"] == systems["recovered"], "the recovered system is not accepted"
machine.succeed(f"ls {state}/recovered/*/hold")

print("phase: a fallback that differs only in userspace still gets its one reboot")
publish("brokenuser")
status, out = deploy("boot")
assert status == 0, f"the boot deploy gave exit {status}"
assert record("pending")["system"] == systems["brokenuser"] and record("accepted")["system"] == systems["recovered"]
power_cut()
assert booted() == systems["brokenuser"], "the staged system did not boot"
hold = record("hold")
assert hold and (hold["target"], hold["fallback"]) == (systems["recovered"], "installed"), f"hold: {hold}"
night()
first = boot_id()
forget_console()
machine.succeed("systemctl start --no-block nixos-upgrade-accept.service")
await_guest_reboot(first)
assert booted() == running() == systems["recovered"], "the fallback reboot did not happen"
assert record("hold")["reboot"] == "used"
daytime()

print("phase: a fallback that fails its own check holds and does nothing more")
publish("broken")
status, out = upgrade("--recover")
assert status == 0 and loader_default() == systems["broken"], "staging the broken system again failed"
sh("touch /var/lib/test-break-sshd && sync")
power_cut()
assert booted() == systems["broken"]
assert loader_default() == systems["recovered"], "the second failure did not restore the accepted default"
reboot()
assert booted() == systems["recovered"], "the fallback did not boot"
assert record("hold")["check"] == "failed", "the failed fallback check was not recorded"
before = snapshot()
night()
third = boot_id()
machine.succeed("systemctl start nixos-upgrade-accept.service || true")
machine.fail("systemctl list-jobs --no-legend | grep -q reboot.target")
status, out = upgrade()
assert status != 0, "upgrade ran after a failed fallback"
assert boot_id() == third and snapshot() == before, "the host acted after its failed fallback"
daytime()
sh("rm /var/lib/test-break-sshd && sync && systemctl reset-failed sshd.service && systemctl restart sshd.service")

print("phase: upgrade --recover installs main over the hold, and the staged system passes its boot check")
publish("good")
status, out = upgrade("--recover")
assert status == 0, "upgrade --recover failed"
assert record("hold") is None, "upgrade --recover left the hold"
pending = record("pending")
assert pending and pending["system"] == systems["good"] and pending["accepted"] == systems["recovered"], f"pending: {pending}"
power_cut()
assert booted() == systems["good"]
assert record("accepted")["system"] == systems["good"], "the passing boot was not accepted"
assert record("pending") is None and record("hold") is None
assert f"system={systems['good']}" in sh(f"cat {state}/installed"), "the accepted boot did not record the install"

print("phase: upgrade takes the full path even when main is accepted")
seen = int(sh(f"wc -l < {state}/events"))
publish("good")
status, out = upgrade()
assert status == 0, "the manual run of an accepted main failed"
phases = events_since(seen)
assert "unchanged" not in phases and "build" in phases, f"phases: {phases}"

print("phase: a run that installs nothing keeps the records of earlier runs")
sh(f"echo 0000000000000000000000000000000000000000 > {state}/failed && echo kept > {state}/retry"
   f" && echo '1 /nix/store/none' > {state}/rejected && cp {state}/installed /tmp/installed-before"
   f" && echo unchanged > {state}/phase")
post_path = re.search(r"path=(\S+)", sh("systemctl show -P ExecStartPost nixos-upgrade.service"))
assert post_path, "nixos-upgrade.service has no ExecStartPost path"
post = post_path.group(1)
machine.succeed(f"{post} || true")
machine.succeed(f"test -e {state}/failed -a -e {state}/retry -a -e {state}/rejected")
machine.succeed(f"cmp {state}/installed /tmp/installed-before")
sh(f"rm {state}/failed {state}/retry {state}/rejected")

print("phase: main moves on after a passed boot check")
publish("next")
status, out = upgrade()
assert status == 0
assert boot_profile() == loader_default() == systems["next"], "main did not proceed after the passed check"
assert record("pending")["system"] == systems["next"]

print("phase: a booted system without its check blocks both installers")
sh("mkdir -p /etc/systemd/system.control && ln -s /dev/null /etc/systemd/system.control/nixos-upgrade-accept.service && sync")
power_cut()
assert booted() == systems["next"]
before = snapshot()
status, out = deploy("test")
assert status == 83 and "not checked" in out, f"a deploy over an unchecked boot gave exit {status}"
status, out = upgrade()
assert status != 0 and "not checked" in out, "upgrade ran over an unchecked boot"
assert snapshot() == before
sh("rm /etc/systemd/system.control/nixos-upgrade-accept.service && sync && systemctl daemon-reload")
machine.succeed("systemctl start nixos-upgrade-accept.service")
assert record("accepted")["system"] == systems["next"], "the late check did not accept the boot"
