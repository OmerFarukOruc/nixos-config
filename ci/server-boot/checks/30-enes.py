import json as enes_json
import re as enes_re


def as_user(user, command):
    return f"runuser -u {user} -- env HOME=/home/{user} {command}"


for enes_account in [BOX_USER, "enes"]:
    machine.wait_for_unit(f"home-manager-{enes_account}.service")
machine.succeed("id enes | grep -Fx 'uid=1101(enes) gid=1101(enes) groups=1101(enes),1(wheel)'")
machine.succeed("grep -Fx enes:300000:65536 /etc/subuid && grep -Fx enes:300000:65536 /etc/subgid")
machine.succeed("test $(stat -c %U:%a /home/enes) = enes:700")
assert "allowusers enes" in sshd_settings("enes"), "sshd does not admit enes"
machine.succeed("grep -c . /etc/ssh/authorized_keys.d/enes | grep -Fx 2")
enes_key = "grep -Ff <(awk 'NF {print $2}' /etc/ssh/authorized_keys.d/enes) /etc/ssh/authorized_keys.d"
machine.succeed("grep -c . /etc/ssh/authorized_keys.d/root | grep -Fx 4")
machine.succeed(f"{enes_key}/root")
machine.fail(f"{enes_key}/{BOX_USER}")

machine.succeed("passwd -S enes | grep -E '^enes L '")
machine.fail("printf 'one\\ntwo\\n' | enes-sudo-password")
machine.succeed("passwd -S enes | grep -E '^enes L '")
machine.succeed("printf 'probe-pass\\nprobe-pass\\n' | enes-sudo-password")
machine.succeed("test $(stat -c %U:%a /var/lib/accounts/enes.password-hash) = root:600")
enes_sudo = as_user("enes", "/run/wrappers/bin/sudo -k -S id -u")
machine.succeed(f"echo probe-pass | {enes_sudo} | grep -Fx 0")
machine.fail(f"echo wrong | {enes_sudo}")
machine.succeed("/run/current-system/activate")
machine.succeed(f"echo probe-pass | {enes_sudo} | grep -Fx 0")

for enes_owner, enes_port in [(BOX_USER, 7317), ("enes", 7318)]:
    for enes_client in [BOX_USER, "enes", "nobody"]:
        enes_connect = f"runuser -u {enes_client} -- bash -c ': < /dev/tcp/127.0.0.1/{enes_port}'"
        if enes_client == enes_owner:
            machine.succeed(enes_connect)
        else:
            machine.fail(enes_connect)

enes_trusted = set(machine.succeed("nix config show trusted-users").split())
assert enes_trusted and enes_trusted.isdisjoint({"enes", "@enes", "@wheel", "*"}), f"Nix trusts {enes_trusted}"
enes_adb = "bash -c ': < /dev/tcp/127.0.0.1/5037'"
machine.wait_until_succeeds(f"runuser -u {BOX_USER} -- {enes_adb}")
machine.fail(f"runuser -u enes -- {enes_adb}")

enes_logins = "/home/enes/.local/state/web-logins"
machine.succeed(f"test $(stat -c %U:%a {enes_logins}) = enes:700")
for enes_file, enes_names in [
    ("openchamber.env", ["OPENCHAMBER_UI_PASSWORD=", "OPENCODE_SERVER_PASSWORD="]),
    ("ovis-token", [""]),
]:
    machine.succeed(f"test $(stat -c %U:%a {enes_logins}/{enes_file}) = enes:600")
    enes_lines = machine.succeed(f"cat {enes_logins}/{enes_file}").splitlines()
    assert len(enes_lines) == len(enes_names), f"{enes_file} has {len(enes_lines)} lines"
    for enes_line, enes_name in zip(enes_lines, enes_names, strict=True):
        assert enes_re.fullmatch(enes_name + "[0-9a-f]{48}", enes_line), f"{enes_file} lacks {enes_name or 'a token'}"
enes_before = machine.succeed(f"sha256sum {enes_logins}/*")
machine.succeed("systemctl restart home-manager-enes.service")
assert machine.succeed(f"sha256sum {enes_logins}/*") == enes_before, "a later activation replaced the web passwords"

for enes_text in ["shared/core.md", "CLAUDE.md"]:
    machine.succeed(as_user("enes", f"test -s /home/enes/.claude/{enes_text}"))
for enes_text in [".claude/shared/core.md", ".codex/AGENTS.md", ".config/opencode/AGENTS.md"]:
    machine.succeed(f"head -n 1 /home/enes/{enes_text} | grep -Fx '# Whose account this is'")
    machine.succeed(f"head -n 1 /home/{BOX_USER}/{enes_text} | grep -Fx '# Shared rules for every agent'")
machine.fail("test -e /home/enes/.config/claude-tools/accounts.json")
enes_settings = enes_json.loads(machine.succeed("cat /home/enes/.claude/settings.json"))
assert enes_settings["model"], "enes has no Claude Code settings"
enes_secrets = machine.succeed("find -L /run/secrets /run/secrets-for-users -type f").splitlines()
assert len(enes_secrets) > 20, f"found only {len(enes_secrets)} secrets"
for enes_secret in enes_secrets:
    machine.fail(as_user("enes", f"test -r {enes_secret}"))
