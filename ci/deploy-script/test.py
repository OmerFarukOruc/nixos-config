import shlex

checkout = f"/home/{USER}/nixos-config"
other = f"/home/{USER}/other"
state = f"/home/{USER}/.local/state/nixos-config-deploy"
profile = "/nix/var/nix/profiles/system"

machine.start()
machine.wait_for_unit("multi-user.target")
machine.wait_for_unit("sshd.service")
machine.wait_for_unit("tailscaled.service")
machine.wait_until_succeeds(f"systemctl --user -M {USER}@ is-active --quiet session-test.service ignored-test.service")
machine.succeed(f"nix-env --profile {profile} --set /run/current-system")

systems = {
    name: machine.succeed(f"readlink -f /run/current-system/specialisation/{name}").strip()
    for name in machine.succeed("ls /run/current-system/specialisation").split()
}


def as_user(command):
    return machine.succeed(f"runuser -l {USER} -c {shlex.quote(command)}").strip()


def publish(name, directory=checkout):
    path = systems[name]
    flake = (
        "{\n"
        "  outputs = _: {\n"
        f"    nixosConfigurations.{HOST}.config.system.build.toplevel =\n"
        f'      builtins.appendContext "{path}" {{ "{path}" = {{ path = true; }}; }};\n'
        "  };\n"
        "}\n"
    )
    machine.succeed(f"cat > {directory}/flake.nix <<'EOF'\n{flake}EOF\nchown {USER}: {directory}/flake.nix")
    as_user(f"cd {directory} && git add -A && git commit -q -m {name}")


def deploy(action, directory=checkout, options=""):
    status, out = machine.execute(
        f"runuser -l {USER} -c {shlex.quote(f'cd {directory} && ./deploy.sh {options} {HOST} {action}')} 2>&1"
    )
    print(f"deploy.sh {options} {HOST} {action} from {directory} exited {status}; its output ends:")
    print("\n".join(f"  | {line[:240]}" for line in out.splitlines()[-16:]))
    return status, out


def running():
    return machine.succeed("readlink -f /run/current-system").strip()


def boot_default():
    return machine.succeed(f"readlink -f {profile}").strip()


def assert_on_good(phase, name="good"):
    assert running() == systems[name], f"{phase}: the {name} system does not run"
    assert boot_default() == systems[name], f"{phase}: the {name} system is not the boot default"
    machine.fail("systemctl is-active --quiet deploy-rollback.timer")


def loader_is_signed():
    return machine.execute(f"sbverify --cert {signing_certificate} {loader}")[0] == 0


machine.succeed(
    f"install -d -m 0700 {signing_key.rsplit('/', 1)[0]}"
    f" && openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 2 -subj '/CN=deploy-script/'"
    f" -keyout {signing_key} -out {signing_certificate}"
)
machine.copy_from_host(target_lib, "/tmp/deploy-target.sh")
machine.copy_from_host(deploy_sh, "/tmp/deploy.sh")
as_user(
    f"mkdir {checkout} && cd {checkout} && git init -q -b main"
    " && git config --global user.name test && git config --global user.email test@example.invalid"
    " && install -m 0755 /tmp/deploy.sh deploy.sh"
    " && install -Dm0644 /tmp/deploy-target.sh scripts/lib/deploy-target.sh"
    " && echo '{\"nodes\":{\"root\":{}},\"root\":\"root\",\"version\":7}' > flake.lock"
    " && echo first > notes.txt"
    " && mkdir sub && echo inside > sub/file && ln -s sub link"
)
publish("good")
as_user(f"git clone -q {checkout} {other}")

print("phase: a good system")
as_user(f"cd {checkout} && echo second > notes.txt")
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy of the good system failed"
assert "Deployment completed" in out
assert_on_good("good")
machine.succeed(f"grep -qx 'system={systems['good']}' \"$(readlink -f {state}/current).source\"")
machine.succeed("test -s /boot/limine/limine.conf")
assert loader_is_signed(), "the install of the good system left Limine unsigned"

upgrade = "/var/lib/nixos-upgrade"
machine.succeed(f"mkdir -p {upgrade} && git init -q --bare -b main {upgrade}/repo.git")


def stage_hourly(name):
    publish(name)
    machine.succeed(f"git -C {upgrade}/repo.git -c safe.directory={checkout}/.git fetch {checkout} +main:main")
    machine.succeed(f"git -C {upgrade}/repo.git rev-parse main > {upgrade}/candidate")


def hourly(name, success=False, hold=False):
    stage_hourly(name)
    status, _ = machine.execute("systemctl start hourly-test.service")
    print(machine.succeed("journalctl -u hourly-test.service -n 18 -o cat"))
    assert (status == 0) == success, f"unexpected hourly result for {name}"
    assert_on_good(f"hourly {name}", name if success else "good")
    if hold:
        machine.succeed(f"test -s {upgrade}/transaction && grep -qx recovery-required {upgrade}/phase")
    else:
        machine.fail(f"test -e {upgrade}/transaction")


print("phase: a busy Core refuses a test deploy and defers the hourly install")
stage_hourly("good2")
machine.succeed("touch /run/deploy-test-core-busy")
status, out = deploy("test")
assert status == 86 and "Core fixture still busy" in out, f"unexpected Core refusal: {status}"
assert_on_good("Core refusal")
machine.fail(f"test -e {upgrade}/transaction")
machine.succeed("systemctl start hourly-test.service")
machine.succeed(f"grep -qx deferred {upgrade}/phase")
machine.succeed("journalctl -u hourly-test.service -o cat | grep -F 'Core fixture still busy'")
machine.fail(f"test -e {upgrade}/transaction")
machine.succeed(f"grep -qx 'system={systems['good']}' {upgrade}/accepted")
assert_on_good("hourly deferral")
machine.succeed("unlink /run/deploy-test-core-busy")

print("phase: hourly candidate fails during activation")
hourly("broken")
machine.succeed(f"grep -qx rolled-back {upgrade}/phase")
print("phase: hourly boot installation fails")
hourly("bootfail")
machine.succeed(f"grep -qx rolled-back {upgrade}/phase")
print("phase: active generator without a device file")
hourly("missingcdi")
machine.succeed(f"grep -qx health {upgrade}/failed-phase && grep -qx rolled-back {upgrade}/phase")
print("phase: hourly session regression")
hourly("session")
machine.succeed(f"grep -qx health {upgrade}/failed-phase")
machine.succeed(f"systemctl --user -M {USER}@ restart session-test.service ignored-test.service")
print("phase: hourly failed rollback")
machine.succeed("touch /run/deploy-test-restore-fails")
hourly("restorefail", hold=True)
machine.succeed("unlink /run/deploy-test-restore-fails && systemctl start restore-blocker.service")

print("phase: the hold of an interrupted hourly install refuses a deploy and the next hourly run")
publish("good")
held = machine.succeed(f"cat {upgrade}/transaction")
status, out = deploy("test")
assert status == 83, f"a deploy over a held install gave exit {status}, not 83"
assert "--recover" in out, "the refusal does not name the override"
status, _ = machine.execute("systemctl start hourly-test.service")
assert status != 0, "the hourly run ignored the hold"
assert machine.succeed(f"cat {upgrade}/transaction") == held, "a refused run changed the held transaction"
assert_on_good("refused under the hold")

print("phase: deploy.sh --recover ends the hold with a checked switch")
status, out = deploy("switch", options="--recover")
assert status == 0, f"the recovery deploy gave exit {status}"
machine.fail(f"test -e {upgrade}/transaction")
machine.succeed(f"ls {upgrade}/recovered/*/transaction")
assert_on_good("recovered")
machine.succeed(f"grep -qx 'system={systems['good']}' {upgrade}/accepted")

print("phase: hourly replacement")
hourly("good2", success=True)
machine.succeed(f"test -e {upgrade}/baseline/ssh")
machine.succeed(f"grep -qx 'system={systems['good2']}' {upgrade}/accepted")
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"

print("phase: shutdown already scheduled")
machine.succeed("shutdown -r +30")
status, out = deploy("test")
machine.succeed("shutdown -c")
assert status == 77 and "scheduled shutdown" in out
print("phase: another deploy holds the lock")
held = f"flock {state}/deploy.lock sh -c 'cd {checkout} && ./deploy.sh {HOST} test'"
status, out = machine.execute(f"runuser -l {USER} -c {shlex.quote(held)} 2>&1")
print(out[-600:])
assert status == 77, f"a held lock gave exit {status}, not 77"
assert f"Another deploy to {HOST} is running" in out

print("phase: a rollback timer is still pending")
machine.succeed("systemd-run --unit=deploy-rollback --on-active=600 true")
status, out = deploy("test")
assert status == 70, f"a pending rollback timer gave exit {status}, not 70"
machine.succeed("systemctl stop deploy-rollback.timer")

print("phase: a system with an ordering cycle")
publish("cycle")
status, out = deploy("switch")
assert status == 80, f"an ordering cycle gave exit {status}, not 80"
assert "would not finish booting" in out
assert_on_good("cycle")

print("phase: systems built by the private secrets snapshot layout")
for name, kind in [("fixture", "fixture"), ("snapshot", "live")]:
    marker = f"{systems[name]}/etc/secrets-snapshot"
    # hourly publishes the system, and each deploy below takes that commit.
    hourly(name)
    machine.succeed(f"grep -qx preflight {upgrade}/phase")
    machine.succeed(
        "journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -P InvocationID hourly-test.service) -o cat"
        f" | grep -qF '{marker}'"
    )
    for action in ["switch", "boot", "test"]:
        status, out = deploy(action)
        assert status == 86, f"a {kind} system gave exit {status} for {action}, not 86"
        assert marker in out, f"the refusal of {action} does not name the {kind} marker"
        assert "kind=" not in out, f"the refusal of {action} printed the marker's contents"
        assert_on_good(f"{name} {action}")

print("phase: a system that breaks sshd")
publish("broken")
status, out = deploy("switch")
assert status == 4, f"a system that breaks sshd gave exit {status}, not 4"
assert "Restoring the previous system now" in out, "the deploy did not roll back"
assert "THE ROLLBACK FAILED" not in out, "the deploy reported a working restore as failed"
assert_on_good("broken")
machine.wait_for_unit("sshd.service")

print("phase: a system that breaks sshd, and a restore that fails")
publish("restorefail")
machine.succeed("touch /run/deploy-test-restore-fails")
status, out = deploy("switch")
assert status == 4, f"a system that breaks sshd gave exit {status}, not 4"
assert "THE ROLLBACK FAILED (deploy-rollback.service result: 4)" in out, "the deploy did not report the failed restore"
recorded = machine.succeed("cat /run/deploy-rollback.status").split()
assert recorded[1:] == ["4"], f"the restore recorded {recorded}, not status 4"
machine.succeed("systemctl is-active --quiet deploy-rollback.timer")
machine.succeed("unlink /run/deploy-test-restore-fails")
machine.succeed("systemctl stop deploy-rollback.timer")
machine.succeed("systemctl start restore-blocker.service")
assert_on_good("restorefail")
machine.wait_for_unit("sshd.service")
# The failed restore left the deploy's transaction, so the host holds until a
# deploy overrides it.
machine.succeed(f"grep -q '^deploy:' {upgrade}/transaction")
publish("good")
status, out = deploy("switch", options="--recover")
assert status == 0, f"the recovery deploy after a failed restore gave exit {status}"
machine.fail(f"test -e {upgrade}/transaction")

print("phase: a system that breaks a session service")
publish("session")
status, out = deploy("switch")
assert status == 75, f"a broken session service gave exit {status}, not 75"
assert "These session services broke after the switch: session-test.service" in out
assert "ignored-test" not in out, "the session check did not ignore ignored-test.service"
assert "THE ROLLBACK FAILED" not in out, "the deploy reported a working restore as failed"
assert_on_good("session")
machine.succeed(f"systemctl --user -M {USER}@ restart session-test.service ignored-test.service")

print("phase: a system that stops a session service cleanly")
publish("sessionstop")
status, out = deploy("switch")
assert status == 75, f"a cleanly stopped session service gave exit {status}, not 75"
assert "These session services broke after the switch: session-test.service" in out
assert_on_good("sessionstop")
machine.succeed(f"systemctl --user -M {USER}@ restart session-test.service")

print("phase: a system that removes a session service")
publish("sessiongone")
status, out = deploy("switch")
assert status == 0, f"a removed session service gave exit {status}, not 0"
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"
machine.succeed(f"systemctl --user -M {USER}@ daemon-reload && systemctl --user -M {USER}@ restart session-test.service")

print("phase: an hourly install with nobody logged in")
uid = machine.succeed(f"id -u {USER}").strip()
machine.succeed(f"loginctl disable-linger {USER} && systemctl stop user@{uid}.service user-runtime-dir@{uid}.service")
machine.wait_until_fails(f"test -S /run/user/{uid}/bus")
hourly("good3", success=True)
machine.succeed(f"loginctl enable-linger {USER}")
machine.wait_until_succeeds(f"systemctl --user -M {USER}@ is-active --quiet session-test.service ignored-test.service")

print("phase: a host from before the accepted record starts with its running system accepted")
machine.succeed(
    f"rm {upgrade}/accepted /nix/var/nix/gcroots/upgrade-accepted"
    f" && printf 'system=%s\\nrevision=%s\\n' {systems['good3']} $(cat {upgrade}/candidate) > {upgrade}/installed"
)
machine.succeed("systemctl start hourly-test.service")
machine.succeed(f"grep -qx 'source=migration' {upgrade}/accepted && grep -qx 'system={systems['good3']}' {upgrade}/accepted")
assert machine.succeed(f"cat {upgrade}/phase").strip() == "unchanged", "the migrated host installed main again"
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"

print("phase: a deploy records the running system as accepted before it stages a boot")
machine.succeed(
    f"rm {upgrade}/accepted /nix/var/nix/gcroots/upgrade-accepted"
    f" && printf 'system=%s\\nrevision=0000000000000000000000000000000000000000\\n' {systems['good']} > {upgrade}/installed"
)
publish("good2")
status, out = deploy("boot")
assert status == 0, f"the boot deploy on a host without an accepted record gave exit {status}"
machine.succeed(f"grep -qx 'source=migration' {upgrade}/accepted && grep -qx 'system={systems['good']}' {upgrade}/accepted")
machine.succeed(f"grep -qx 'system={systems['good2']}' {upgrade}/pending")
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"
machine.fail(f"test -e {upgrade}/pending")

print("phase: a system whose boot entries fail to install")
menu = machine.succeed("cat /boot/limine/limine.conf")
publish("bootfail")
status, out = deploy("switch")
assert status == 73, f"a failed boot entry install gave exit {status}, not 73"
assert f"The boot default is {systems['good']} again." in out
assert_on_good("boot entry failure")
assert boot_default() == systems["good"], "the good system is not the boot default again"
links = machine.succeed(f"for l in {profile}-*-link; do readlink -f $l; done").split()
assert systems["bootfail"] not in links, "the failed generation stays in the system profile"
assert machine.succeed("cat /boot/limine/limine.conf") == menu, "the boot menu is not the one before the deploy"
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"
assert_on_good("back to good")

print("phase: a system whose install leaves a declared boot loader unsigned")
publish("unsigned")
status, out = deploy("switch")
assert status == 73, f"an unsigned boot loader gave exit {status}, not 73"
assert f"{loader} carries no signature" in out
assert f"The boot default is {systems['good']} again." in out
assert boot_default() == systems["good"], "the good system is not the boot default again"
assert loader_is_signed(), "the restore left Limine unsigned"
assert_on_good("unsigned boot loader")
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"
assert_on_good("back to good after unsigned")

print("phase: a checkout that lacks a file of the running release")
status, out = deploy("switch", other)
assert status == 78, f"a deploy that drops a file gave exit {status}, not 78"
dropped = out.split("so this deploy would drop them:\n", 1)[-1].splitlines()
assert [line for line in dropped if line.startswith("  ")] == ["  notes.txt"], (
    "the deploy does not name exactly the file it would drop"
)
assert_on_good("drop")
status, out = deploy("switch", other, "--replace")
assert status == 0, "the deploy with --replace failed"
assert_on_good("replace")

print("phase: the deploy loses its wait for the activation, which then succeeds")
publish("dropped")
status, out = deploy("switch")
assert status == 0, f"a lost wait for a working activation gave exit {status}, not 0"
ended = machine.succeed("journalctl -b -u client-ender.service -o cat | sed -n 's/^client-ender: ended \\([0-9]*\\) clients$/\\1/p'")
assert ended.split() and all(int(n) >= 1 for n in ended.split()), f"client-ender ended no client: {ended!r}"
assert "deploy-activate recorded status 0." in out, "the deploy did not read the status the activation recorded"
assert "Restoring the previous system" not in out, "the deploy rolled back a working activation"
assert running() == systems["dropped"], "the candidate does not keep running"
assert boot_default() == systems["dropped"], "the candidate is not the boot default"
machine.fail("systemctl is-active --quiet deploy-rollback.timer")

print("phase: the connection that holds the lock drops during activation")
publish("relock")
status, out = deploy("switch")
assert status == 0, f"a dropped lock connection gave exit {status}, not 0"
assert "dropped with its connection. Taking it again." in out, "the deploy did not take the lock again"
assert running() == systems["relock"], "the candidate does not keep running"
assert boot_default() == systems["relock"], "the candidate is not the boot default"
machine.fail("systemctl is-active --quiet deploy-rollback.timer")

print("phase: the lock goes while its connection still runs")
publish("stalled")
status, out = deploy("switch")
assert status == 0, f"a lock freed under a live connection gave exit {status}, not 0"
assert "is free although its connection still runs" in out, "the deploy did not see that its lock was free"
assert running() == systems["stalled"], "the candidate does not keep running"
assert boot_default() == systems["stalled"], "the candidate is not the boot default"
machine.fail("systemctl is-active --quiet deploy-rollback.timer")

print("phase: another deploy takes the lock during activation")
publish("stolen")
status, out = deploy("switch")
assert status == 77, f"a lock taken during activation gave exit {status}, not 77"
assert f"Another deploy to {HOST} is running: lock-thief since the test" in out
assert "leaves the rollback timer armed and the candidate running" in out
assert running() == systems["stolen"], "the candidate does not keep running"
assert boot_default() == systems["stalled"], "the candidate became the boot default without the lock"
machine.succeed("systemctl is-active --quiet deploy-rollback.timer")
machine.succeed("systemctl stop lock-thief.service")
machine.succeed("systemctl start deploy-rollback.service")
machine.wait_until_succeeds(f"test \"$(readlink -f /run/current-system)\" = {systems['stalled']}", timeout=180)
machine.wait_until_fails("systemctl is-active --quiet deploy-rollback.service", timeout=180)
machine.succeed("systemctl stop deploy-rollback.timer")
# A restore that succeeds ends the deploy's transaction; one that fails, here
# because a unit of the restored system fails, leaves the host held.
restored = machine.succeed("cat /run/deploy-rollback.status").split()[1] == "0"
held = machine.execute(f"test -e {upgrade}/transaction")[0] == 0
assert held != restored, f"restore status 0: {restored}, transaction left: {held}"
publish("stalled")
status, out = deploy("switch", options="--recover")
assert status == 0, f"the recovery deploy after the stolen lock gave exit {status}"
machine.fail(f"test -e {upgrade}/transaction")


print("phase: a deploy records what it installs")
machine.succeed(f"grep -qx 'system={systems['stalled']}' {upgrade}/accepted")
accepted = machine.succeed(f"cat {upgrade}/accepted")
publish("good2")
status, out = deploy("test")
assert status == 0, "the test deploy failed"
assert machine.succeed(f"cat {upgrade}/accepted") == accepted, "a test deploy changed the accepted record"
machine.fail(f"test -e {upgrade}/pending -o -e {upgrade}/transaction")
# A boot deploy of the system the test deploy activated still waits for its boot check.
status, out = deploy("boot")
assert status == 0, "the boot deploy of the tested system failed"
machine.succeed(f"grep -qx 'system={systems['good2']}' {upgrade}/pending")
assert machine.succeed(f"cat {upgrade}/accepted") == accepted, "a boot deploy accepted a system that only ran a test"

print("phase: only the deploy that owns the transaction writes boot entries")
before = boot_default()
status, out = machine.execute(
    f"/etc/nixos-config-deploy/upgrade-lifecycle deploy-commit another-release {systems['good3']} 0000 '' boot 2>&1"
)
assert status == 85, f"a commit without the transaction gave exit {status}, not 85"
assert boot_default() == before, "a commit without the transaction changed the boot default"
publish("good3")
status, out = deploy("boot")
assert status == 0, "the boot deploy failed"
assert boot_default() == systems["good3"]
machine.succeed(f"grep -qx 'system={systems['good3']}' {upgrade}/pending")
assert machine.succeed(f"cat {upgrade}/accepted") == accepted, "a boot deploy changed the accepted record"
publish("broken")
status, out = deploy("switch")
assert status == 4, f"a system that breaks sshd gave exit {status}, not 4"
machine.wait_for_unit("sshd.service")
machine.fail(f"test -e {upgrade}/transaction")
assert boot_default() == systems["good3"], "a failed switch moved the staged boot default"
publish("good")
status, out = deploy("switch")
assert status == 0, "the deploy back to the good system failed"
machine.succeed(f"grep -qx 'system={systems['good']}' {upgrade}/accepted")
machine.fail(f"test -e {upgrade}/pending")
