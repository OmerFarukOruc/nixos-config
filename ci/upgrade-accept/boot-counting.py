systems = setup()

print("phase: a staged boot that passes its check is blessed")
assert sh("systemctl show -P LoadState systemd-bless-boot.service") == "masked"
publish("good")
status, out = upgrade()
assert status == 0, "the install of the good system failed"
assert loader_default() == systems["good"] and "+2" in entry_file(systems["good"])
reboot()
assert booted() == systems["good"]
assert "+" not in entry_file(systems["good"]).rsplit("/", 1)[1], "the passed boot was not blessed"

print("phase: a boot that fails its check is not blessed and the accepted system is the default again")
publish("broken")
status, out = upgrade()
assert status == 0, "the runtime switch to the broken system failed"
assert loader_default() == systems["broken"]
reboot()
assert booted() == systems["broken"]
machine.fail("systemctl is-active --quiet sshd.service")
assert loader_default() == systems["good"], "the accepted system is not the boot default again"
assert "+" in entry_file(systems["broken"]).rsplit("/", 1)[1], "the failed boot was blessed"
hold = record("hold")
assert hold and (hold["candidate"], hold["target"], hold["attempt"]) == (systems["broken"], systems["good"], "used"), f"hold: {hold}"
reboot()
assert booted() == systems["good"] and record("hold")["check"] == "passed"
assert "+" not in entry_file(systems["good"]).rsplit("/", 1)[1], "the fallback entry gained a counter"

print("phase: the accepted generation stays in the menu below a candidate, above older generations")
# Generations newer than the accepted one fill the five-entry menu, as after
# a rollback to an older generation by hand.
accepted_generation = sh(f"readlink {profile}").split("-")[1]
for name in ["recovered", "broken"] * 3:
    sh(f"nix-env -p {profile} --set {systems[name]}")
sh(f"nix-env -p {profile} --switch-generation {accepted_generation}")
assert boot_profile() == systems["good"]

print("phase: a boot that never completes runs out of tries and lands on the accepted entry")
publish("crashing")
status, out = upgrade("--recover")
assert status == 0, "upgrade --recover with the crashing system failed"
assert loader_default() == systems["crashing"] and record("hold") is None
reboot()
assert booted() == systems["good"], "the loader did not fall back to the accepted entry"
assert "+0-" in entry_file(systems["crashing"]), "the crashing entry is not marked bad"
hold = record("hold")
assert hold and (hold["candidate"], hold["attempt"], hold["fallback"], hold["check"]) == (
    systems["crashing"], "used", "loader", "passed"), f"hold: {hold}"
assert boot_profile() == loader_default() == systems["good"], "the profile does not name the fallback"
status, out = upgrade()
assert status != 0, "upgrade ran after the loader fell back"
# Making the fallback the default again wrote a newer generation of it, whose
# entry counts tries of its own; each boot of it passes the check again.
assert "+" in entry_file(systems["good"]).rsplit("/", 1)[1], "the new fallback entry counts no tries"
for _ in range(3):
    reboot()
    assert booted() == systems["good"] and record("hold")["check"] == "passed"
    assert "+" not in entry_file(systems["good"]).rsplit("/", 1)[1], "a boot of the checked fallback was not marked good"
assert loader_default() == systems["good"], "the loader no longer starts the fallback"

print("phase: a boot without a route is marked good on local checks and stays staged until the network passes")
publish("offline")
status, out = upgrade("--recover")
assert status == 0, "upgrade --recover with the offline system failed"
assert record("hold") is None and record("pending")["system"] == systems["offline"], f"pending: {record('pending')}"
accepted_before = record("accepted")["system"]
sh("rm /var/lib/test-route-up /var/lib/test-tailnet-up && sync")
reboot()
assert booted() == systems["offline"]
assert sh("ip -4 route show default") == sh("ip -6 route show default") == "", "the boot has a default route"
assert sh("systemctl show -P ExecMainStatus nixos-upgrade-accept.service") == "2", "the check did not wait for a route"
assert "+" not in entry_file(systems["offline"]).rsplit("/", 1)[1], "the boot without a route was not marked good"
assert record("accepted")["system"] == accepted_before, "a boot without a route was accepted"
assert record("pending")["system"] == systems["offline"], "the staged record went before the network passed"
upgrade()
machine.wait_until_succeeds(
    "journalctl -b -u nixos-upgrade.service -o cat | grep -q 'not checked yet'", timeout=60
)
assert record("pending")["system"] == systems["offline"], "upgrade ran while the staged system waited for the network"
sh("touch /var/lib/test-route-up /var/lib/test-tailnet-up && sync && systemctl start test-network.service")
machine.succeed("systemctl start nixos-upgrade-accept.service")
assert sh("systemctl show -P ExecMainStatus nixos-upgrade-accept.service") == "0", "the check did not pass with the network"
assert record("accepted")["system"] == systems["offline"], "the staged system was not accepted once the network passed"
assert "network" in record("accepted")["capabilities"].split(), "the accepted record lost the network check"
assert record("pending") is None

print("phase: a boot after a cut boot entry install is neither checked nor marked good")
publish("good")
status, out = upgrade()
assert status == 0 and record("pending")["system"] == systems["good"], f"pending: {record('pending')}"
assert "+2" in entry_file(systems["good"]), "the staged entry has no boot counter"
# What a cut after the boot entries and before the end of the install leaves.
sh(f"echo 'cut {systems['offline']} {systems['good']} {systems['offline']} -' > {state}/transaction"
   f" && touch {state}/committing && sync")
power_cut()
assert booted() == systems["good"]
assert sh("systemctl show -P ExecMainStatus nixos-upgrade-accept.service") == "1", "the check did not hold the boot"
assert "+" in entry_file(systems["good"]).rsplit("/", 1)[1], "a boot after a cut install was marked good"
assert loader_default() == systems["good"], "the check changed the boot default"
assert record("accepted")["system"] == systems["offline"] and record("pending")["system"] == systems["good"]

print("phase: a boot after a cut between the two last steps of an install is checked")
sh(f"rm {state}/committing && sync")
power_cut()
assert booted() == systems["good"]
assert record("accepted")["system"] == systems["good"], "the boot was not checked"
assert record("pending") is None
assert "+" not in entry_file(systems["good"]).rsplit("/", 1)[1], "the checked boot was not marked good"

print("phase: a cut after the boot is marked good and before it is accepted")
publish("recovered")
status, out = upgrade("--recover")
assert status == 0 and record("pending")["system"] == systems["recovered"], f"pending: {record('pending')}"
sh("mkdir -p /etc/systemd/system.control && ln -s /dev/null /etc/systemd/system.control/nixos-upgrade-accept.service && sync")
reboot()
assert booted() == systems["recovered"]
sh("/run/current-system/systemd/lib/systemd/systemd-bless-boot good && sync")
assert "+" not in entry_file(systems["recovered"]).rsplit("/", 1)[1]
assert record("pending")["system"] == systems["recovered"]
sh("rm /etc/systemd/system.control/nixos-upgrade-accept.service && sync")
power_cut()
assert booted() == systems["recovered"]
assert record("accepted")["system"] == systems["recovered"], "the marked boot was not accepted"
assert record("pending") is None and record("hold") is None

print("phase: a boot of a system that nothing staged or accepted keeps its boot counter")
# As after an install by hand, or a staged record an override moved aside.
sh(f"nix-env -p {profile} --set {systems['good']} && {systems['good']}/bin/switch-to-configuration boot && sync")
assert loader_default() == systems["good"] and "+2" in entry_file(systems["good"])
reboot()
assert booted() == systems["good"] and record("pending") is None
assert record("accepted")["system"] == systems["recovered"]
assert "+" in entry_file(systems["good"]).rsplit("/", 1)[1], "an unchecked boot was marked good"
