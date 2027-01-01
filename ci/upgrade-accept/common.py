import datetime as dt
import fnmatch
import re
import shlex

state = "/var/lib/nixos-upgrade"
profile = "/nix/var/nix/profiles/system"
origin = "/var/lib/test-main.git"
checkout = f"/home/{USER}/nixos-config"
minutes = lambda n: dt.timedelta(minutes=n)


def sh(command):
    return machine.succeed(command).strip()


def as_user(command):
    return sh(f"runuser -l {USER} -c {shlex.quote(command)}")


def running():
    return sh("readlink -f /run/current-system")


def booted():
    return sh("readlink -f /run/booted-system")


def boot_profile():
    return sh(f"readlink -f {profile}")


def boot_id():
    return sh("cat /proc/sys/kernel/random/boot_id")


def init_of(entry):
    for word in entry.split():
        if word.startswith("init="):
            return word.removeprefix("init=").removesuffix("/init")
    raise AssertionError("the boot entry names no init")


def entry_rank(text):
    """Newer generations first, and a generation before its specialisations."""
    generation = re.search(r"^version (?:Generation )?(\d+)", text, re.MULTILINE)
    title = re.search(r"^title (.*)$", text, re.MULTILINE)
    group = re.match(r"\S+(?: \[[^\]]*\])? \((?!Generation )", title.group(1)) if title else None
    return (int(generation.group(1)) if generation else -1, group is None)


def entry_file(system):
    """The entry of the newest generation that boots a system; a specialisation
    of another generation shares its init, and its title names it."""
    found = []
    for path in sh(f"grep -l 'init={system}/init' /boot/loader/entries/*.conf || true").split():
        text = sh(f"cat {path}")
        rank = entry_rank(text)
        if rank[1]:
            found.append((rank, path))
    if not found:
        raise AssertionError(f"no generation entry boots {system}")
    return max(found)[1]


def efi_entry(name):
    status, out = machine.execute(f"od -An -v -tx1 /sys/firmware/efi/efivars/{name}-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f")
    if status != 0:
        return None
    return bytes(int(byte, 16) for byte in out.split())[4:].decode("utf-16-le").rstrip("\x00") or None


def loader_default():
    """The system that the boot loader starts when nobody touches the menu, as
    the loader chooses it. Limine starts its first entry. systemd-boot 262
    (config_select_default_entry in src/boot/boot.c) sorts entries with no
    tries left last and newer generations first, then takes the first entry
    that matches, in order: the EFI one-shot entry, the EFI preferred and the
    loader.conf preferred entry among those with tries left, the EFI default
    and the loader.conf default entry, and else the first entry. Written apart
    from the lifecycle's own reading, which the tests check."""
    if machine.execute("test -e /boot/limine/limine.conf")[0] == 0:
        conf = sh("cat /boot/limine/limine.conf")
        assert not re.search(r"^\s*(default_entry:[ \t]*(?![ \t]|1[ \t]*$)|remember_last_entry:[ \t]*(yes|1))", conf, re.MULTILINE | re.IGNORECASE), \
            "Limine starts another entry than its first"
        return init_of(conf)
    entries = []
    for name in sh("ls /boot/loader/entries").split():
        stem, _, counter = name.removesuffix(".conf").partition("+")
        spent = counter.split("-")[0] == "0"
        text = sh(f"cat /boot/loader/entries/{name}")
        rank = entry_rank(text)
        entries.append(((spent, -rank[0], not rank[1]), f"{stem}.conf", spent, text))
    entries.sort(key=lambda entry: entry[0])
    settings = [line.split() for line in sh("cat /boot/loader/loader.conf").splitlines() if line.split()]

    def setting(key):
        return next((words[1] for words in settings if words[0] == key and len(words) > 1), None)

    slots = [
        (efi_entry("LoaderEntryOneShot"), False),
        (efi_entry("LoaderEntryPreferred"), True),
        (setting("preferred"), True),
        (efi_entry("LoaderEntryDefault"), False),
        (setting("default"), False),
    ]
    for pattern, needs_tries in slots:
        if not pattern:
            continue
        pattern = pattern.lower()
        for _, entry_id, spent, text in entries:
            if fnmatch.fnmatchcase(entry_id, pattern) and not (needs_tries and spent):
                return init_of(text)
    if entries:
        return init_of(entries[0][3])
    raise AssertionError("no boot entry is the default")


def record(name):
    status, text = machine.execute(f"cat {state}/{name}")
    if status != 0:
        return None
    return dict(line.split("=", 1) for line in text.splitlines() if "=" in line)


def snapshot():
    """What a held host must leave alone: the boot default, the loader and the records."""
    return sh(
        f"readlink {profile}; readlink -f {profile}; ls /nix/var/nix/profiles;"
        " { cat /boot/limine/limine.conf /boot/loader/loader.conf 2>/dev/null || true; } | md5sum;"
        f" cat {state}/accepted {state}/pending {state}/hold 2>/dev/null || true"
    )


def settle():
    """Waits for the boot, and for the boot check where the system has one."""
    machine.wait_for_unit("multi-user.target")
    if sh("systemctl show -P LoadState nixos-upgrade-accept.service") == "loaded":
        # The check is a oneshot without RemainAfterExit: it is done once it
        # left activating and its main process exited in this boot.
        machine.wait_until_succeeds(
            'test "$(systemctl show -P ActiveState nixos-upgrade-accept.service)" != activating'
            ' && test "$(systemctl show -P ExecMainExitTimestampMonotonic nixos-upgrade-accept.service)" != 0',
            timeout=minutes(10),
        )
    print(machine.succeed(f"journalctl -b -u nixos-upgrade-accept.service -o cat | tail -n 20; cat {state}/hold 2>/dev/null || true"))


def power_cut():
    machine.crash()
    machine.start(allow_reboot=True)
    settle()


def reboot():
    machine.reboot()
    settle()


def await_guest_reboot(before):
    machine.wait_for_console_text("reboot: Restarting system", timeout=minutes(10))
    machine.connected = False
    settle()
    assert boot_id() != before, "the host did not reboot"


def forget_console():
    while not machine.last_lines.empty():
        machine.last_lines.get_nowait()


def night():
    sh("date -s '04:00'")


def daytime():
    sh("date -s '12:00'")


def publish_broken():
    """A main whose evaluation fails."""
    machine.succeed(f"echo '{{ outputs = _: throw \"broken main\"; }}' > {checkout}/flake.nix && chown {USER}: {checkout}/flake.nix")
    as_user(f"cd {checkout} && git add -A && git commit -q --allow-empty -m broken")
    sh(f"git -C {origin} -c safe.directory={checkout}/.git fetch -q {checkout} +main:main && sync")


def events_since(seen):
    return sh(f"tail -n +{seen + 1} {state}/events | cut -d' ' -f3").split()


def publish(name):
    path = systems[name]
    flake = (
        "{\n"
        "  outputs = _: {\n"
        f"    nixosConfigurations.{HOST}.config.system.build.toplevel =\n"
        f'      builtins.appendContext "{path}" {{ "{path}" = {{ path = true; }}; }};\n'
        "  };\n"
        "}\n"
    )
    machine.succeed(f"cat > {checkout}/flake.nix <<'EOF'\n{flake}EOF\nchown {USER}: {checkout}/flake.nix")
    as_user(f"cd {checkout} && git add -A && git commit -q --allow-empty -m {name}")
    sh(f"git -C {origin} -c safe.directory={checkout}/.git fetch -q {checkout} +main:main && sync")


def upgrade(*options):
    """The upgrade command, which runs nixos-upgrade.service and waits for it."""
    command = " ".join(["upgrade", *options])
    status, out = machine.execute(f"runuser -l {USER} -c {shlex.quote(command)} 2>&1")
    print(f"{command} exited {status}; its output ends:")
    print("\n".join(f"  | {line[:240]}" for line in out.splitlines()[-24:]))
    return status, out


def start_upgrade():
    """Starts a manual run without waiting for it."""
    sh(f"touch {state}/now && systemctl start --no-block nixos-upgrade.service")


def deploy(action, options=""):
    status, out = machine.execute(
        f"runuser -l {USER} -c {shlex.quote(f'cd {checkout} && ./deploy.sh {options} {HOST} {action}')} 2>&1"
    )
    print(f"deploy.sh {options} {HOST} {action} exited {status}; its output ends:")
    print("\n".join(f"  | {line[:240]}" for line in out.splitlines()[-24:]))
    return status, out


def loader_is_signed():
    return machine.execute(f"sbverify --cert {signing_certificate} {loader}")[0] == 0


def setup():
    machine.start(allow_reboot=True)
    settle()
    # Each boot check needs the network, so every boot starts with a route and
    # a tailnet unless a test removes them.
    sh("touch /var/lib/test-route-up /var/lib/test-tailnet-up && sync && systemctl start test-network.service")
    machine.wait_for_unit("sshd.service")
    machine.wait_until_succeeds(f"systemctl --user -M {USER}@ is-active --quiet session-test.service")
    machine.succeed(
        f"install -d -m 0700 {signing_key.rsplit('/', 1)[0]}"
        f" && openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 2 -subj '/CN=upgrade-test/'"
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
    )
    sh(
        f"git init -q --bare -b main {origin}"
        f" && git init -q --bare -b main {state}/repo.git"
        f" && git -C {state}/repo.git remote add origin {origin}"
    )
    found = {"base": running()}
    for name in machine.succeed("ls /run/current-system/specialisation").split():
        found[name] = sh(f"readlink -f /run/current-system/specialisation/{name}")
    return found
