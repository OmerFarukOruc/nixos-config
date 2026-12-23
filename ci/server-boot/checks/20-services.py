

import json as svc_json
import re as svc_re
import shlex as svc_shlex
import socket as svc_socket
import ssl as svc_ssl
import time as svc_time

svc_uid = machine.succeed(f"id -u {BOX_USER}").strip()
svc_rt = f"/run/user/{svc_uid}"


def svc_user(command):
    """Run a shell command as the box user with the user manager's environment."""
    env = f"XDG_RUNTIME_DIR={svc_rt} DBUS_SESSION_BUS_ADDRESS=unix:path={svc_rt}/bus HOME=/home/{BOX_USER}"
    return machine.succeed(
        f"runuser -u {BOX_USER} -- env {env} bash -c {svc_shlex.quote(command)}"
    )


for svc_tool in [
    "Xvnc",
    "Xvfb",
    "xdotool",
    "xdpyinfo",
    "xrandr",
    "xrdb",
    "xset",
    "xsetroot",
    "xprop",
    "xwininfo",
    "xauth",
    "ffmpeg",
    "magick",
    "bwrap",
    "parallel",
    "labwc",
    "wlr-randr",
    "dbus-run-session",
    "cmake",
    "sqlite3",
    "unzip",
    "tree",
    "startxfce4",
    "xfce4-session",
    "xfwm4",
    "xfce4-panel",
    "xfdesktop",
    "chromium",
    "podman",
    "docker",
]:
    machine.succeed(f"PATH=/etc/profiles/per-user/{BOX_USER}/bin:$PATH command -v {svc_tool}")
machine.succeed(f"PATH=/etc/profiles/per-user/{BOX_USER}/bin:$PATH python3 -I -c 'import yaml; from PIL import Image'")
machine.succeed("docker compose version")

machine.wait_for_unit("rex-login-server.service")
svc_rex_accounts = svc_json.loads(machine.succeed("cat /run/secrets/rendered/rex-accounts.jsonc"))
svc_rex_accounts["accounts"][BOX_USER]["principals"].sort()
assert svc_rex_accounts == {
    "version": 1,
    "accounts": {BOX_USER: {"principals": ["tailscale:owner@example.com", "tailscale:tag:desktop-relay"]}},
}, f"the Rex accounts file admits {svc_rex_accounts}"

svc_backends = {"openchamber": 3000, "herdr": 7317, "openchamber-enes": 3001, "herdr-enes": 7318}
machine.succeed("test $(stat -c '%a' /run/secrets/cloudflare-acme-dns-token) = 400")
machine.succeed(
    "grep -Fx test-token-not-for-cloudflare /run/secrets/cloudflare-acme-dns-token"
)
for svc_site in svc_backends:
    svc_unit = f"acme-order-renew-{svc_site}.risoluto.dev.service"
    svc_cat = machine.succeed(f"systemctl cat {svc_unit}")
    assert "LoadCredential=CLOUDFLARE_DNS_API_TOKEN_FILE:" in svc_cat, (
        f"{svc_site} has no DNS token credential"
    )
    svc_script = machine.succeed(
        f"grep -oE '/nix/store/[^ ]*' <<< \"$(systemctl show -p ExecStart --value {svc_unit})\" | head -n 1"
    ).strip()
    machine.succeed(f"grep -F -e --dns.propagation.disable-rns {svc_script}")

machine.wait_for_unit("caddy.service")
for svc_port in svc_backends.values():
    machine.wait_for_open_port(svc_port)


def svc_site_headers(name):
    """The headers that the backend of a site received for a request that carries a forged Tailscale-User-Login."""
    return machine.succeed(
        f"curl -sk --max-time 10 --resolve {name}.risoluto.dev:443:127.0.0.1 "
        f"-H 'Tailscale-User-Login: probe@example.com' https://{name}.risoluto.dev/"
    ).lower()


for svc_site in svc_backends:
    svc_headers = svc_site_headers(svc_site)
    assert f"x-backend-port: {svc_backends[svc_site]}\n" in svc_headers, (
        f"{svc_site} reached another backend: {svc_headers!r}"
    )
    assert "x-forwarded-for:" in svc_headers, (
        f"{svc_site} did not proxy: {svc_headers!r}"
    )
    assert "tailscale-user-login" not in svc_headers, (
        f"{svc_site} passes a forged Tailscale-User-Login on"
    )
for svc_site in svc_backends:
    machine.succeed(
        f"echo | openssl s_client -connect 127.0.0.1:443 -servername {svc_site}.risoluto.dev 2>/dev/null"
        f" | openssl x509 -noout -subject | grep -F {svc_site}.risoluto.dev"
    )


def svc_tls_handshake():
    context = svc_ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = svc_ssl.CERT_NONE
    try:
        with svc_socket.create_connection(("127.0.0.1", 12443), timeout=5) as conn:
            with context.wrap_socket(conn, server_hostname="openchamber.risoluto.dev"):
                return True
    except OSError:
        return False


machine.forward_port(12443, 443)
assert not svc_tls_handshake(), "Caddy answers outside the tailnet interface"
machine.succeed("iptables -I nixos-fw -p tcp --dport 443 -j nixos-fw-accept")
retry(lambda _last_try: svc_tls_handshake())
machine.succeed("iptables -D nixos-fw -p tcp --dport 443 -j nixos-fw-accept")

svc_tmpfiles = machine.succeed("systemd-tmpfiles --cat-config")
for svc_path in ["/tmp/tmux-*", "/tmp/.X11-unix", "/tmp/.ICE-unix"]:
    assert svc_re.search(
        rf"^'?x'? '?{svc_re.escape(svc_path)}'? ", svc_tmpfiles, svc_re.M
    ), f"systemd-tmpfiles has no x rule for {svc_path}"

machine.wait_until_succeeds(f"test -S {svc_rt}/docker.sock")
machine.wait_until_succeeds(
    f"curl -s --max-time 10 --unix-socket {svc_rt}/podman/podman.sock http://d/_ping | grep -Fx OK"
)
machine.succeed(
    f"curl -s --max-time 10 --unix-socket {svc_rt}/docker.sock http://d/_ping | grep -Fx OK"
)
machine.succeed(
    f"stat -c '%U' {svc_rt}/docker.sock {svc_rt}/podman/podman.sock | sort -u | grep -Fx {BOX_USER}"
)
svc_docker = f"docker --host unix://{svc_rt}/docker.sock"
svc_info = svc_user(f"{svc_docker} info --format '{{{{json .SecurityOptions}}}}'")
assert "rootless" in svc_info, "dockerd does not run rootless"
svc_user(
    f"podman --url unix://{svc_rt}/podman/podman.sock info --format '{{{{.Host.Security.Rootless}}}}' | grep -Fx true"
)
svc_user(
    "grep -F defaultMaxUsedSpace $(systemctl --user show docker.service -p ExecStart"
    " | grep -oE -- '--config-file=[^ ;]+' | head -n 1 | cut -d= -f2)"
)

machine.succeed("sysctl -n net.ipv4.ip_local_port_range | grep -E '^61000\\s+65535$'")
svc_user(f"{svc_docker} load -i /etc/server-boot/probe-image.tar")
svc_cid = svc_user(
    f"{svc_docker} run -d --rm -p 127.0.0.1::8080 probe:1 httpd -f -p 8080 -h /bin"
).strip()
svc_port = int(
    svc_user(
        f"{svc_docker} port {svc_cid} 8080/tcp | head -n 1 | sed 's/.*://'"
    ).strip()
)
assert svc_port < 61000, f"docker published port {svc_port}, inside the host's range"
machine.wait_until_succeeds(
    f"curl -s --max-time 5 -o /dev/null -w '%{{http_code}}' http://127.0.0.1:{svc_port}/busybox | grep -Fx 200"
)
svc_user(f"{svc_docker} rm -f {svc_cid}")
svc_addr = machine.succeed(
    "ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n 1"
).strip()
svc_cid = svc_user(
    f"{svc_docker} run -d --rm -p 8080 probe:1 httpd -f -p 8080 -h /bin"
).strip()
svc_port = int(
    svc_user(
        f"{svc_docker} port {svc_cid} 8080/tcp | head -n 1 | sed 's/.*://'"
    ).strip()
)
machine.wait_until_succeeds(
    f"curl -s --max-time 5 -o /dev/null -w '%{{http_code}}' http://{svc_addr}:{svc_port}/busybox | grep -Fx 200"
)
svc_user(f"{svc_docker} rm -f {svc_cid}")
svc_podman_docker = f"env DOCKER_HOST=unix://{svc_rt}/podman/podman.sock docker"
svc_user(f"{svc_podman_docker} load -i /etc/server-boot/probe-image.tar")
svc_user(f"{svc_podman_docker} run --rm probe:1 echo podman-ok | grep -Fx podman-ok")

box_browser = (
    f"runuser -u {BOX_USER} -- env XDG_RUNTIME_DIR={svc_rt} DBUS_SESSION_BUS_ADDRESS=unix:path={svc_rt}/bus "
    f"PATH=/etc/profiles/per-user/{BOX_USER}/bin:/run/current-system/sw/bin box-browser"
)
machine.wait_until_succeeds(f"{box_browser} status")
for box_port in (5920, 9344):
    box_listeners = machine.succeed(rf"ss -Htln | awk '$4 ~ /:{box_port}$/ {{print $4}}'").split()
    assert "127.0.0.1:" + str(box_port) in box_listeners, f"nothing listens on 127.0.0.1:{box_port}: {box_listeners}"
    box_outside = [a for a in box_listeners if not a.startswith(("127.0.0.1:", "[::1]:"))]
    assert not box_outside, f"port {box_port} listens beyond loopback: {box_outside}"
for box_port in (5920, 9344):
    box_connect = f"-- bash -c 'exec 3<> /dev/tcp/127.0.0.1/{box_port}'"
    machine.succeed(f"runuser -u {BOX_USER} {box_connect}")
    machine.fail(f"runuser -u nobody {box_connect}")


def svc_box_pages():
    targets = svc_json.loads(machine.succeed("curl -s http://127.0.0.1:9344/json/list"))
    return [t for t in targets if t["type"] == "page"]


def svc_box_open(url):
    machine.succeed(f"{box_browser} --session boot-test open {url}")
    pinned = [t["id"] for t in svc_box_pages() if t["url"] == url]
    assert len(pinned) == 1, f"no single page shows {url}: {svc_box_pages()}"
    return pinned[0]


machine.succeed("curl -s -X PUT 'http://127.0.0.1:9344/json/new?about:blank'")
box_pinned = svc_box_open("data:text/plain,boot-test-a")
box_before = {t["id"] for t in svc_box_pages()}
machine.succeed(f"{box_browser} --session boot-test close")
box_after = {t["id"] for t in svc_box_pages()}
assert box_after == box_before - {box_pinned}, f"close did not close only the session's tab: {box_before} before, {box_after} after"

box_pinned = svc_box_open("data:text/plain,boot-test-b")
for box_page in svc_box_pages():
    if box_page["id"] != box_pinned:
        machine.succeed(f"curl -s http://127.0.0.1:9344/json/close/{box_page['id']}")
for _ in range(50):
    if len(svc_box_pages()) == 1:
        break
    svc_time.sleep(0.2)
machine.succeed(f"{box_browser} --session boot-test close")
box_last = svc_box_pages()
assert [(t["id"], t["url"]) for t in box_last] == [(box_pinned, "about:blank")], f"close of the last tab did not blank it: {box_last}"

svc_hm_vars = f"/etc/profiles/per-user/{BOX_USER}/etc/profile.d/hm-session-vars.sh"
svc_user(
    f'. {svc_hm_vars} && test -n "$PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS" && '
    "$PLAYWRIGHT_BROWSERS_PATH/chromium-*/chrome-linux64/chrome --headless --disable-gpu --no-sandbox "
    "--dump-dom 'data:text/html,<p>playwright-ok</p>' 2>/dev/null | grep -F '<p>playwright-ok</p>'"
)

for svc_file, svc_owner in [("cliproxy-config.yaml", BOX_USER), ("cliproxy.env", BOX_USER), ("threadsift.env", BOX_THREADSIFT_USER)]:
    machine.succeed(f"test \"$(stat -c '%U %a' /run/secrets/rendered/{svc_file})\" = '{svc_owner} 400'")
svc_cliproxy = svc_json.loads(svc_user("cat /run/secrets/rendered/cliproxy-config.yaml"))
assert svc_cliproxy["api-keys"] == ["test-api-key-omer", "test-api-key-friend"], svc_cliproxy["api-keys"]
assert svc_cliproxy["remote-management"]["secret-key"] == "test-management-key"
svc_user("grep -Fx CLIPROXY_SHARE_HOST=cliproxy.example.ts.net /run/secrets/rendered/cliproxy.env")
machine.succeed(
    f"runuser -u {BOX_THREADSIFT_USER} -- grep -Fx CLAUDE_CODE_OAUTH_TOKEN=test-claude-code-oauth-token /run/secrets/rendered/threadsift.env"
)

svc_upgrade_timer = machine.succeed("systemctl show -P ActiveState nixos-upgrade.timer").strip()
assert svc_upgrade_timer == "inactive", f"nixos-upgrade.timer is {svc_upgrade_timer}"
