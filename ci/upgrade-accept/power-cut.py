systems = setup()
publish("accepted")
status, out = upgrade()
assert status == 0 and running() == loader_default() == systems["accepted"], "the first install failed"


def assert_held(reason):
    before = snapshot()
    status, out = upgrade()
    assert status != 0, f"upgrade ran after {reason}"
    status, out = deploy("test")
    assert status == 83, f"a deploy after {reason} gave exit {status}, not 83"
    assert snapshot() == before, f"a refused run after {reason} changed the host"


print("phase: a power cut during the live trial")
publish("trialblock")
sh("touch /run/block-activation")
start_upgrade()
machine.wait_for_file("/run/activation-blocked", timeout=minutes(5))
machine.succeed(f"test -s {state}/transaction")
power_cut()
assert booted() == loader_default() == systems["accepted"], "the boot default moved during the trial"
assert_held("a cut trial")
publish("recovered")
status, out = deploy("switch", "--recover")
assert status == 0, f"the recovery deploy gave exit {status}"
assert running() == loader_default() == record("accepted")["system"] == systems["recovered"]
machine.fail(f"test -e {state}/transaction")

print("phase: a power cut while the boot entries are written")
publish("next")
sh("touch /var/lib/test-block-install && sync")
start_upgrade()
machine.wait_for_file("/run/install-blocked", timeout=minutes(5))
machine.succeed(f"test -e {state}/committing")
power_cut()
sh("rm /var/lib/test-block-install && sync")
assert record("accepted")["system"] == systems["recovered"], "a cut boot write changed the accepted system"
assert record("pending") is None, "a cut boot write published a pending system"
assert_held("a cut boot write")
status, out = upgrade("--recover")
assert status == 0, "upgrade --recover after a cut boot write failed"
assert boot_profile() == loader_default() == systems["next"]
reboot()
assert booted() == systems["next"] and record("accepted")["system"] == systems["next"]

print("phase: a power cut while the fallback is written")
publish("broken")
status, out = upgrade()
assert status == 0 and loader_default() == systems["broken"], "staging the broken system failed"
sh("touch /var/lib/test-block-install && sync")
machine.crash()
machine.start(allow_reboot=True)
machine.wait_for_file("/run/install-blocked", timeout=minutes(10))
hold = record("hold")
assert hold and (hold["attempt"], hold["fallback"]) == ("used", "writing"), f"the fallback began without its record: {hold}"
power_cut()
sh("rm /var/lib/test-block-install && sync")
hold = record("hold")
assert hold["attempt"] == "used" and hold["fallback"] != "installed", f"hold after a cut fallback: {hold}"
before = snapshot()
machine.succeed("systemctl start nixos-upgrade-accept.service || true")
assert snapshot() == before, "the boot check tried the fallback a second time"
assert_held("a cut fallback")
