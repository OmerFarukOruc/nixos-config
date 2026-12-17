# The move from tracked secrets to a snapshot, on a host whose sops-nix decrypts
# the real files of each system. Expects candidates (the systems, by name),
# snapshots (ci/live-snapshots.nix), locked_flake (ci/locked-flake.nix) and
# stock_rebuild (the nixos-rebuild of nixpkgs), beside what common.py expects.
import json

systems = setup()
systems.update(candidates)
inbox = "/var/lib/secrets-snapshot/inbox"
private = f"/home/{USER}/private"
lock = "secrets-snapshot/lock.json"
digests = {
    version: json.loads(sh(f"cat {snapshots}/{version}/bundles/lock.json"))["hosts"][HOST] for version in ("one", "two")
}
FAILED_UNITS = "nixos-upgrade-failed.service"
IDENTITY = "/var/lib/sops-nix/key.txt"


def bundle(version, host=HOST):
    return sh(f"ls {snapshots}/{version}/bundles/{host}-*.tar")


def in_inbox(version):
    return f"{inbox}/{HOST}-{digests[version]}.tar"


def probe():
    """What this host's sops-nix decrypted for the running system."""
    return sh("cat /run/secrets/probe")


def state_of_host():
    return (running(), booted(), probe(), snapshot())


def push(name):
    """Makes main a revision whose system for this host is NAME. It has a secrets
    lock once deliver-secrets.sh wrote one into the checkout."""
    hosts = json.dumps({HOST: systems[name], "other-host": systems[name]})
    as_user(f"cd {checkout} && echo {shlex.quote(hosts)} > systems.json && git add -A && git commit -q --allow-empty -m {name}")
    sh(f"git -C {origin} -c safe.directory={checkout}/.git fetch -q {checkout} +main:main && sync")


def timer_run():
    """What the hourly timer starts. GitHub's answer for this main is cached, and
    the VM claims the memory that a real evaluation needs. Returns the phases
    that the run recorded."""
    sh("test -e /run/meminfo || { echo 'MemAvailable: 20480000 kB' > /run/meminfo && mount --bind /run/meminfo /proc/meminfo; }")
    sh(f"git -C {origin} rev-parse main > {state}/eligible")
    seen = int(sh(f"cat {state}/events 2>/dev/null | wc -l"))
    machine.execute("systemctl start nixos-upgrade.service")
    machine.wait_until_fails(f"systemctl is-active --quiet {FAILED_UNITS} || systemctl list-jobs --no-legend | grep -q nixos-upgrade", timeout=300)
    print(machine.succeed("journalctl -u nixos-upgrade -u nixos-upgrade-failed -n 25 -o cat"))
    return events_since(seen)


def refused_by_timer(why):
    """A timer run that finds no usable bundle changes nothing on the host."""
    before = state_of_host()
    phases = timer_run()
    assert phases[0] == "snapshot" and "evaluation" not in phases, f"phases: {phases}"
    assert state_of_host() == before, "a run without a usable bundle changed the host"
    failure = record("failure")
    assert failure["class"] == "build" and why in failure["check"], f"the failure record reads {failure}"
    machine.fail(f"test -e {state}/transaction -o -e {state}/hold")


def deliver(options=""):
    status, out = machine.execute(
        f"runuser -l {USER} -c {shlex.quote(f'cd {checkout} && scripts/deliver-secrets.sh {options} {private}')} 2>&1"
    )
    print(f"deliver-secrets.sh {options} exited {status}:\n{out}")
    return status, dict(line.split("\t") for line in out.splitlines() if "\t" in line), out


def lock_to(version, name):
    """Delivers a snapshot to every host and pushes a main whose lock names it."""
    private_folder(version)
    as_user(f"cd {private} && git add -A && git commit -q -m {version}")
    status, hosts, out = deliver()
    assert status == 0 and set(hosts.values()) <= {"delivered", "already there"}, f"exit {status}, hosts {hosts}"
    push(name)


def keys_refused(why, timer=False):
    """Neither installer activates a system that the host's keys do not serve."""
    before, key = state_of_host(), sh(f"stat -c '%a %i %F' {IDENTITY} 2>&1 || true")
    for action in ("switch", "boot", "test"):
        status, out = deploy(action)
        assert status == 89 and why in out, f"a deploy with such keys gave exit {status}"
        assert state_of_host() == before, f"the refused {action} changed the host"
    if timer:
        phases = timer_run()
        assert phases[-1] == "failed-preflight" and "activation" not in phases and "boot" not in phases, f"phases: {phases}"
        assert state_of_host() == before, "the refused hourly run changed the host"
        assert record("failure")["check"].startswith("secrets check: "), f"the failure record reads {record('failure')}"
        machine.fail(f"test -e {state}/transaction -o -e {state}/hold")
    assert sh(f"stat -c '%a %i %F' {IDENTITY} 2>&1 || true") == key, "the refusal changed the identity file"


def private_folder(version):
    as_user(f"mkdir -p {private} && rm -rf {private}/policy.json {private}/secrets && cp -r --no-preserve=mode {snapshots}/{version}/private/. {private}/")


print("phase: the host accepts a system that decrypts its tracked secrets")
as_user(f"cp -r --no-preserve=ownership {locked_flake}/. {checkout}/ && chmod -R u+w {checkout}")
push("base")
status, out = upgrade()
assert status == 0 and record("accepted")["system"] == running() == systems["base"], "the first system is not accepted"
assert probe() == "tracked"

print("phase: a delivery gives this host its own bundle only, and no lock while a host lacks one")
private_folder("one")
as_user(f"cd {private} && git init -q -b main")
status, _, out = deliver()
assert status == 1 and "uncommitted changes" in out, "a private folder with uncommitted changes was used"
machine.fail(f"ls {inbox}/*.tar")
as_user(f"cd {private} && git add -A && git commit -q -m one")
status, hosts, out = deliver()
assert status == 3 and hosts == {HOST: "delivered", "other-host": "unreachable"}, f"exit {status}, hosts {hosts}"
machine.fail(f"test -e {checkout}/{lock}")
assert sh(f"ls -A {inbox}") == in_inbox("one").rsplit("/", 1)[1], "the inbox holds more than this host's bundle"
status, hosts, out = deliver("--offline-ok other-host")
assert status == 0 and hosts[HOST] == "already there", f"exit {status}, hosts {hosts}"
sh(f"jq -S . {snapshots}/one/bundles/lock.json | cmp - {checkout}/{lock}")
assert as_user(f"cd {checkout} && git status --porcelain").split() == ["??", lock], "the delivery wrote more than the lock"

print("phase: the first revision with a lock, without its bundle")
sh(f"rm {in_inbox('one')}")
push("live1")
status, out = deploy("switch")
assert status == 88 and "has not been delivered" in out, f"a deploy without the bundle gave exit {status}"
assert running() == boot_profile() == loader_default() == systems["base"], "the refused deploy changed the host"
refused_by_timer("has not been delivered")
machine.fail(f"test -e {state}/failed")
refused_by_timer("has not been delivered")
assert sh(f"cat {state}/failed") == sh(f"git -C {origin} rev-parse main"), "the second failure is not marked"
report = json.loads(sh(f"cat {state}/outbox/*.json"))
assert report["mode"] == "failed" and "secrets snapshot" in report["title"] and "deliver-secrets.sh" in report["body"]
assert f"Snapshot: {digests['one']}" in report["body"] and "/var/lib/secrets-snapshot" not in report["body"]
assert timer_run() == ["skipped"], "a run without a new bundle did not skip"

print("phase: a bundle of another host, and a damaged one")
for source in (f"cat {bundle('one', 'other-host')}", f"head -c 5000 {bundle('one')}"):
    sh(f"{source} > {in_inbox('one')}")
    before = state_of_host()
    status, out = deploy("switch")
    assert status == 88 and "damaged or was made for another host" in out, f"a deploy with that bundle gave exit {status}"
    assert state_of_host() == before, "the refused deploy changed the host"
    refused_by_timer("damaged or was made for another host")

print("phase: a stock nixos-rebuild of a revision with a lock changes nothing, the boot default included")
before = state_of_host()
for action in ("switch", "boot"):
    status, out = machine.execute(f"{stock_rebuild} {action} --no-reexec --flake path:{checkout}#{HOST} 2>&1")
    print(out)
    assert status != 0 and "no staged snapshot was supplied" in out, f"nixos-rebuild {action} exited {status}"
    assert state_of_host() == before, f"nixos-rebuild {action} changed the host"

print("phase: the late bundle is installed by the next timer run")
sh(f"cat {bundle('one')} > {in_inbox('one')}")
phases = timer_run()
assert "healthy" in phases, f"phases: {phases}"
assert running() == boot_profile() == loader_default() == record("accepted")["system"] == systems["live1"]
assert probe() == "one"
for system in (systems["live1"], f"{systems['live1']}/specialisation/child"):
    assert sh(f"cat {system}/etc/secrets-snapshot").split("\n") == ["kind=live", f"host={HOST}", f"digest={digests['one']}"]

print("phase: a second snapshot reaches a host that was unreachable, and a timer run installs it")
as_user(
    "ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519 && cp ~/.ssh/id_ed25519.pub ~/.ssh/authorized_keys"
    " && printf 'Host other-host\n  HostName 127.0.0.1\n  StrictHostKeyChecking accept-new\n' > ~/.ssh/config"
)
private_folder("two")
as_user(f"cd {private} && git add -A && git commit -q -m two")
status, hosts, out = deliver()
assert status == 0 and hosts == {HOST: "delivered", "other-host": "delivered"}, f"exit {status}, hosts {hosts}"
before = sh(f"cat {checkout}/{lock}")
status, hosts, out = deliver()
assert status == 0 and set(hosts.values()) == {"already there"}, f"exit {status}, hosts {hosts}"
assert sh(f"cat {checkout}/{lock}") == before
push("live2")
phases = timer_run()
assert "healthy" in phases, f"phases: {phases}"
assert running() == boot_profile() == loader_default() == systems["live2"] and probe() == "two"

print("phase: deploy.sh takes only a system with the snapshot its lock names")
push("live1")
before = state_of_host()
for action in ("switch", "boot", "test"):
    status, out = deploy(action)
    assert status == 86 and "was not built with the live secrets snapshot" in out, f"a system with another snapshot gave exit {status}"
    assert state_of_host() == before, f"the refused {action} changed the host"
push("live2")
status, out = deploy("switch")
assert status == 0 and running() == boot_profile() == systems["live2"], f"the deploy of a locked revision gave exit {status}"

print("phase: a snapshot for a key this host does not have")
lock_to("own", "own1")
sh(f"rm -f {state}/outbox/*.json")
keys_refused(f"No key of this host opens the secret file {HOST}.yaml.", timer=True)
push("ownbare")
keys_refused(f"No key of this host opens the secret file {HOST}.yaml.")
assert running() == systems["live2"] and probe() == "two"
machine.fail(f"test -e {IDENTITY}")

print("phase: the identity that opens the files lets the same system in")
sh(f"install -D -m 0600 {snapshots}/keys/{HOST}.identity {IDENTITY}")
status, out = deploy("switch")
assert status == 0 and running() == systems["ownbare"] and probe() == "own", f"the deploy gave exit {status}"
push("own1")
status, out = deploy("switch")
assert status == 0 and running() == boot_profile() == loader_default() == systems["own1"], f"the deploy gave exit {status}"
assert probe() == "own"

print("phase: a host that lost its identity keeps its system and its secrets, and makes no other key")
push("own2")
sh(f"mv {IDENTITY} /root/identity")
keys_refused(f"No key of this host opens the secret file {HOST}.yaml.", timer=True)
assert running() == systems["own1"] and probe() == "own"
report = json.loads(sh(f"jq -s 'map(select(.mode == \"failed\")) | last' {state}/outbox/*.json"))
assert "(secrets check)" in report["title"] and "age key file cannot be used" in report["body"], f"the report reads {report}"
assert ".yaml" not in report["body"] and IDENTITY not in report["body"], "the public report names a private file"

print("phase: an identity that others can read, a link to one and a file that age cannot read")
for command, why in (
    (f"install -m 0640 /root/identity {IDENTITY}", "is open to other users than root"),
    (f"ln -s /root/identity {IDENTITY}", "is not a regular file"),
    (f"install -m 0600 /dev/null {IDENTITY}", "holds no key that age can read"),
):
    sh(f"rm -f {IDENTITY} && {command}")
    keys_refused(why)
sh(f"rm {IDENTITY} && mv /root/identity {IDENTITY}")
status, out = deploy("switch")
assert status == 0 and running() == boot_profile() == systems["own2"] and probe() == "own", f"the deploy gave exit {status}"

print("phase: an update cut off by a power loss resumes from the staged snapshot")
lock_to("two", "live2")
status, out = deploy("switch")
assert status == 0 and running() == systems["live2"] and probe() == "two", f"the deploy gave exit {status}"
push("live2block")
sh("touch /run/block-activation")
start_upgrade()
machine.wait_for_file("/run/activation-blocked", timeout=minutes(5))
power_cut()
assert booted() == running() == loader_default() == systems["live2"] and probe() == "two", "the cut update moved the boot default"
sh(f"rm -r {inbox}")
status, out = upgrade()
assert status != 0 and "interrupted install" in out, "the cut update holds nothing"
status, out = upgrade("--recover")
assert status == 0, "the resumed update failed without the inbox"
assert running() == boot_profile() == loader_default() == systems["live2block"] and probe() == "two"

print("phase: a system with a snapshot that fails its boot check falls back to the one before")
push("live2broken")
status, out = upgrade()
assert status == 0 and loader_default() == systems["live2broken"], "the broken system is not staged"
power_cut()
assert booted() == systems["live2broken"]
assert boot_profile() == loader_default() == systems["live2block"], "the boot default is not the accepted system"

print("phase: without a network, an inbox or a staged snapshot, the host starts and rolls back with its secrets")
sh("rm -r /var/lib/secrets-snapshot /var/lib/test-route-up /var/lib/test-tailnet-up && sync")
reboot()
assert booted() == running() == systems["live2block"] and probe() == "two", "the offline start lost the secrets"
for name, value in (("live1", "one"), ("base", "tracked")):
    number = sh(
        f"for l in {profile}-*-link; do [ $(readlink -f $l) != {systems[name]} ] || echo $l; done | tail -n 1 | tr -dc 0-9"
    )
    sh(f"nix-env --profile {profile} --switch-generation {number} && {profile}/bin/switch-to-configuration switch")
    assert running() == boot_profile() == loader_default() == systems[name] and probe() == value, f"the rollback to {name} failed"
