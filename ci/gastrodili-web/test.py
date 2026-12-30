import json
import shlex

root = "/srv/gastrodili"
password = "rehearsal-password"


# A login shell, as over SSH, so PATH holds the user's packages.
def as_deploy(command):
    return server.succeed(f"runuser -l gastrodili-deploy -c {shlex.quote(f'cd {root} && {command}')}")


def deploy_fails(command):
    server.fail(f"runuser -l gastrodili-deploy -c {shlex.quote(f'cd {root} && {command}')}")


def in_caddy(command):
    pid = server.succeed("systemctl show -P MainPID caddy.service").strip()
    return f"nsenter -t {pid} -m -- setpriv --reuid=caddy --regid=caddy --init-groups -- sh -c {shlex.quote(command)}"


def request(id):
    as_deploy(f"printf '%s\\n' {id} > reload-request")


def answered(id):
    server.wait_until_succeeds(f"grep -qx {id} {root}/reload-done", timeout=60)


def refused(id, reason):
    server.wait_until_succeeds("systemctl is-failed gastrodili-reload.service", timeout=60)
    server.succeed(f"head -n 1 {root}/reload-failed | grep -qx {id}")
    server.succeed(f"tail -n +2 {root}/reload-failed | grep -qF {shlex.quote(reason)}")


def owners(path):
    return server.succeed(f"stat -c '%U %G %a' {path}").strip()


def stage(path="/", auth=True):
    user = f"-u gastrodili:{password} " if auth else ""
    return client.succeed(f"curl -s -D - {user}-H 'Host: stage.localhost' http://gastrodili-web{path}")


def write_host(text):
    as_deploy(f"printf '%s' {shlex.quote(text)} > host.caddy.new && mv -T host.caddy.new host.caddy")


def site(release, body):
    as_deploy(
        f"mkdir -p releases/{release}/site && printf '%s\\n' {body} > releases/{release}/site/index.html"
        f" && printf 'root * {root}/releases/{release}/site\\nfile_server\\n' > releases/{release}/site.caddy"
    )


def stage_host(release):
    return (
        "http://stage.localhost {\n\theader X-Robots-Tag noindex\n"
        f"\tbasic_auth {{\n\t\timport {root}/auth/stage\n\t}}\n\timport {root}/releases/{release}/site.caddy\n}}\n"
    )


# A login that hangs ends its subtest instead of holding the test until the
# driver's one-hour limit. sshd drops a login after 20 s (logingracetime), so
# both limits leave room for a slow runner. timeout runs ssh in the background,
# where the kernel stops a process that changes its terminal, as ssh -tt does to
# the driver's shell even with -n, so /dev/null takes the terminal's place.
ssh = "</dev/null timeout -k 10 120 ssh -o ConnectTimeout=60 -o StrictHostKeyChecking=no -o BatchMode=yes"


# ssh exits 255 when sshd refuses the request and when the connection times
# out, so the reason sshd gives has to be in the output too.
def ssh_refused(arguments, reason):
    command = f"{ssh} {arguments}"
    with client.nested(f"must be refused: {command}"):
        status, output = client.execute(f"{command} 2>&1")
        assert status == 255 and reason in output, f"{command}: exit {status}, expected 255 with {reason!r}: {output}"
    return output


fallback = "/run/public-ssh-fallback"
stand_in = "/run/tailscale-stand-in"


def server_address(family):
    return server.succeed(f"ip -{family} -br addr show dev eth1 scope global").split()[2].split("/")[0]


# 0 when the connection opens, 1 when it is refused, 124 when the firewall
# drops it and the timeout ends it.
def connect(port, family="4"):
    status, _ = client.execute(f"timeout 5 bash -c '</dev/tcp/{server_address(family)}/{port}'")
    return status


def public_ssh(open):
    expected = 0 if open else 124
    for family, iptables in [("4", "iptables"), ("6", "ip6tables")]:
        rules = server.succeed(f"{iptables} -S nixos-fw")
        assert rules.count("--dport 22 -j nixos-fw-accept") == (1 if open else 0), rules
        status = connect(22, family)
        assert status == expected, f"IPv{family} TCP 22: {status}, expected {expected}"
        assert connect(80, family) == 0, f"IPv{family} TCP 80"


def backend_state(expected):
    state = None
    for _ in range(30):
        state = json.loads(server.succeed("tailscale status --json"))["BackendState"]
        if state == expected:
            break
        server.sleep(2)
    return state


start_all()

with subtest("public TCP 22 is closed after boot until the fallback's first run"):
    server.wait_for_unit("firewall.service")
    server.succeed(
        "test $(systemctl show -P ExecMainStartTimestampMonotonic public-ssh-fallback.service) = 0"
        f" && test ! -e {fallback}/open"
        " && ! iptables -S nixos-fw | grep -qF -- '--dport 22 '"
        " && ! ip6tables -S nixos-fw | grep -qF -- '--dport 22 '"
    )

server.wait_for_unit("caddy.service")
server.wait_for_unit("gastrodili-reload.path")
server.wait_for_unit("sshd.service")
client.wait_for_unit("multi-user.target")

with subtest("the site root and its files have the contract's owners and modes"):
    for path, expected in [
        (root, "gastrodili-deploy gastrodili-deploy 750 directory"),
        (f"{root}/auth", "gastrodili-deploy gastrodili-deploy 750 directory"),
        (f"{root}/releases", "gastrodili-deploy gastrodili-deploy 755 directory"),
        (f"{root}/incoming", "gastrodili-deploy gastrodili-deploy 755 directory"),
        (f"{root}/host.caddy", "gastrodili-deploy gastrodili-deploy 644 regular empty file"),
        (f"{root}/reload-done", "caddy caddy 644 regular empty file"),
        (f"{root}/reload-failed", "caddy caddy 644 regular empty file"),
        (f"{root}/logs", "gastrodili-deploy gastrodili-deploy 2770 directory"),
        (f"{root}/logs/access.log", "caddy gastrodili-deploy 640 regular empty file"),
    ]:
        actual = server.succeed(f"stat -c '%U %G %a %F' {path}").strip()
        assert actual == expected, f"{path}: {actual}, expected {expected}"
    server.succeed("id -nG caddy | tr ' ' '\\n' | grep -qx gastrodili-deploy")

with subtest("a request is answered only after Caddy loaded the new host.caddy"):
    as_deploy(f"umask 027 && printf 'gastrodili %s\\n' \"$(printf '%s\\n' {password} | caddy hash-password)\" > auth/stage")
    site("one", "first")
    write_host(stage_host("one"))
    request("id-one")
    answered("id-one")
    response = stage()
    assert "first" in response and "X-Robots-Tag: noindex" in response, response
    assert " 401" in stage(auth=False).splitlines()[0]

with subtest("a host.caddy that fails validation is not loaded and gets no answer"):
    write_host("http://stage.localhost {\n\tno_such_directive\n}\n")
    request("id-bad")
    refused("id-bad", "unrecognized directive: no_such_directive")
    server.succeed(f"grep -qx id-one {root}/reload-done")
    assert "first" in stage()

with subtest("a request after a refused one is answered"):
    site("two", "second")
    write_host(stage_host("two"))
    request("id-two")
    answered("id-two")
    assert "second" in stage()

with subtest("Caddy binds no port besides 80 and 443"):
    write_host(stage_host("two") + "http://:8081 {\n\trespond other\n}\n")
    request("id-port")
    refused("id-port", "8081")
    server.succeed(f"grep -qx id-two {root}/reload-done")
    server.fail("ss -Hltn 'sport = :8081' | grep -q .")
    write_host(stage_host("two"))
    request("id-back")
    answered("id-back")

with subtest("Caddy sees nothing outside the site root and its own state"):
    server.succeed("mkdir -p /srv/other /home/someone && echo private > /srv/other/file && echo private > /home/someone/file")
    for path in ["/var/lib/nixos", "/var/log/journal", "/srv/other/file", "/home/someone/file", "/root"]:
        server.fail(in_caddy(f"ls {path}"))
    server.succeed(in_caddy(f"cat {root}/releases/two/site/index.html"))
    server.succeed(in_caddy(f"cat {root}/auth/stage"))
    server.fail(in_caddy(f"touch {root}/x"))
    server.fail(in_caddy("touch /etc/x"))
    server.succeed(in_caddy("ls /var/lib/caddy"))
    caps = server.succeed("grep -E '^Cap(Eff|Bnd|Amb)' /proc/$(systemctl show -P MainPID caddy.service)/status")
    assert all(line.split()[1] == "0000000000000400" for line in caps.splitlines()), caps

with subtest("a site whose rules reach outside the site root serves nothing from there"):
    as_deploy("mkdir -p releases/three && printf 'root * /var/lib/nixos\\nfile_server browse\\n' > releases/three/site.caddy")
    write_host(stage_host("three"))
    request("id-three")
    answered("id-three")
    assert " 404" in stage("/uid-map").splitlines()[0]
    write_host(stage_host("two"))
    request("id-four")
    answered("id-four")

with subtest("Caddy writes the page-count log, and the deploy user reads and deletes its rolled files"):
    count_host = (
        "http://count.localhost {\n\tlog {\n"
        f"\t\toutput file {root}/logs/access.log {{\n"
        "\t\t\tmode 0640\n\t\t\troll_interval 1s\n\t\t\troll_uncompressed\n\t\t}\n\t}\n"
        "\trespond counted\n}\n"
    )
    write_host(stage_host("two") + count_host)
    request("id-count")
    answered("id-count")
    rolled = f"find {root}/logs -name 'access-*.log' -size +0 -printf '%f\\n'"
    # A write after the interval rolls the file, so three rounds leave two
    # rolled files with lines.
    for _ in range(3):
        client.succeed("for i in $(seq 5); do curl -sf -H 'Host: count.localhost' http://gastrodili-web/; done")
        server.sleep(2)
    server.wait_until_succeeds(f"[ $({rolled} | wc -l) -ge 2 ]", timeout=30)
    first = server.succeed(f"{rolled} | sort | head -n 1").strip()
    assert owners(f"{root}/logs/{first}") == "caddy gastrodili-deploy 640", owners(f"{root}/logs/{first}")
    assert owners(f"{root}/logs/access.log") == "caddy gastrodili-deploy 640"
    as_deploy(f"grep -q count.localhost logs/{first} && rm -f logs/{first}")
    server.fail(f"test -e {root}/logs/{first}")
    write_host(stage_host("two"))
    request("id-uncount")
    answered("id-uncount")

with subtest("the daily job runs count-views.sh of the current release as the deploy user"):
    calendar = server.succeed("systemctl show -P TimersCalendar gastrodili-count-views.timer")
    assert "OnCalendar=*-*-* 00:15:00 Europe/Istanbul" in calendar, calendar
    assert server.succeed("systemctl show -P Persistent gastrodili-count-views.timer").strip() == "yes"
    server.succeed("systemctl is-active gastrodili-count-views.timer")
    # A stand-in for the release's job with the rights and programs it needs:
    # it takes a lock, reads an Istanbul day with date -f, reads the rolled
    # files through the group with awk, deletes them and writes counts/.
    job = r"""set -eu
[ "$2" = 25 ]
mkdir -p "$1/counts"
exec 9>"$1/counts/.lock"
flock -n 9
[ "$(echo 2026-12-18T22:30:00Z | TZ=Europe/Istanbul date -f - +%F)" = 2026-12-19 ]
for f in "$1"/logs/access-*.log; do
	[ -e "$f" ] || continue
	awk '{ print }' "$f" >>"$1/counts/stand-in.tsv"
	rm -f -- "$f"
done
"""
    as_deploy(f"mkdir -p releases/count && printf '%s' {shlex.quote(job)} > releases/count/count-views.sh && ln -sfn releases/count current")
    server.succeed("systemctl start gastrodili-count-views.service")
    assert server.succeed("systemctl show -P Result gastrodili-count-views.service").strip() == "success"
    assert server.succeed("systemctl show -P ExecMainStatus gastrodili-count-views.service").strip() == "0"
    server.succeed(f"grep -q count.localhost {root}/counts/stand-in.tsv")
    server.fail(f"ls {root}/logs/access-*.log")
    assert owners(f"{root}/counts/stand-in.tsv").startswith("gastrodili-deploy gastrodili-deploy")

with subtest("Caddy restores the log folder and file before it starts"):
    server.succeed(f"systemctl stop caddy.service && rm -rf {root}/logs && systemctl start caddy.service")
    server.wait_for_unit("caddy.service")
    assert owners(f"{root}/logs") == "gastrodili-deploy gastrodili-deploy 2770"
    assert owners(f"{root}/logs/access.log") == "caddy gastrodili-deploy 640"
    server.succeed(f"rm {root}/logs/access.log && chmod 0700 {root}/logs && systemctl restart caddy.service")
    server.wait_for_unit("caddy.service")
    assert owners(f"{root}/logs") == "gastrodili-deploy gastrodili-deploy 2770"
    assert owners(f"{root}/logs/access.log") == "caddy gastrodili-deploy 640"
    assert "second" in stage()
    # Caddy writes the log it restored.
    write_host(stage_host("two") + count_host)
    request("id-recount")
    answered("id-recount")
    client.succeed("curl -sf -H 'Host: count.localhost' http://gastrodili-web/")
    server.wait_until_succeeds(f"grep -q count.localhost {root}/logs/access*.log", timeout=30)
    # A folder the deploy user deletes while Caddy runs, made again as the
    # tool does before a reload: the reload passes, but Caddy keeps writing
    # the deleted file until a restart binds the new folder writable.
    as_deploy("rm -rf logs && mkdir -p -m 2770 logs")
    write_host(stage_host("two") + count_host.replace("respond counted", "respond recounted"))
    request("id-deleted")
    answered("id-deleted")
    client.succeed("curl -sf -H 'Host: count.localhost' http://gastrodili-web/ | grep -qx recounted")
    server.sleep(2)
    server.fail(f"grep -q count.localhost {root}/logs/access*.log")
    server.succeed("systemctl restart caddy.service")
    server.wait_for_unit("caddy.service")
    client.succeed("curl -sf -H 'Host: count.localhost' http://gastrodili-web/")
    server.wait_until_succeeds(f"grep -q count.localhost {root}/logs/access*.log", timeout=30)
    write_host(stage_host("two"))
    request("id-unrecount")
    answered("id-unrecount")

with subtest("Caddy's error lines hold no client address, header or TLS detail"):
    write_host(stage_host("two") + 'https://error.localhost {\n\ttls internal\n\terror gastrodili-test-error 500\n}\n')
    request("id-error")
    answered("id-error")
    client_ip = client.succeed("ip -4 -br addr show dev eth1").split()[2].split("/")[0]
    # Caddy issues the site's certificate after the reload, so the first
    # handshakes can fail.
    client.wait_until_succeeds(
        "curl -sk -o /dev/null -w '%{http_code}' --connect-to error.localhost:443:gastrodili-web:443"
        " -H 'User-Agent: agent-secret' -H 'Cookie: c=cookie-secret' -H 'Referer: http://referrer-secret.test/'"
        " 'https://error.localhost/path?query=query-secret' | grep -qx 500",
        timeout=60,
    )
    lines = server.wait_until_succeeds("journalctl -u caddy.service -o cat --no-pager | grep -F gastrodili-test-error", timeout=60)
    assert '"status":500' in lines, lines
    for secret in ["remote_ip", "remote_port", "client_ip", '"headers"', '"tls"', client_ip, "agent-secret", "cookie-secret", "referrer-secret"]:
        assert secret not in lines, f"{secret} in {lines}"
    write_host(stage_host("two"))
    request("id-noerror")
    answered("id-noerror")

with subtest("unknown names get the catch-all's 404 and served names keep their redirect"):
    site("pv", "preview")
    as_deploy("cp auth/stage auth/preview")

    def hidden(name, auth, release):
        return (
            f"{name} {{\n\theader X-Robots-Tag noindex\n\tbasic_auth {{\n\t\timport {root}/auth/{auth}\n\t}}\n"
            f"\timport {root}/releases/{release}/site.caddy\n}}\n"
        )

    # The form the deploy tool writes for production: names without a scheme,
    # so Caddy serves them over HTTPS (its local CA for .localhost) and
    # redirects HTTP, and a catch-all for every other name over HTTP.
    catch_all = "http:// {\n\theader X-Robots-Tag noindex\n\trespond 404\n}\n"
    write_host(hidden("stage.localhost", "stage", "two") + hidden("pv.preview.localhost", "preview", "pv") + catch_all)
    request("id-https")
    answered("id-https")

    def over_http(name):
        return client.succeed(f"curl -s -D - -o /tmp/body -H 'Host: {name}' http://gastrodili-web/")

    for name in ["stage.localhost", "pv.preview.localhost"]:
        head = over_http(name)
        assert head.startswith("HTTP/1.1 308") and f"Location: https://{name}/" in head, head
    basic = f"-u gastrodili:{password}"
    https = f"curl -sk {basic} --connect-to ::gastrodili-web:443"
    client.wait_until_succeeds(f"{https} https://stage.localhost/ | grep -qx second", timeout=60)
    client.wait_until_succeeds(f"{https} https://pv.preview.localhost/ | grep -qx preview", timeout=60)
    head = over_http("unknown.localhost")
    assert head.startswith("HTTP/1.1 404") and "X-Robots-Tag: noindex" in head, head
    client.succeed("test ! -s /tmp/body")
    # A removed Preview is an unknown name.
    write_host(hidden("stage.localhost", "stage", "two") + catch_all)
    request("id-unpreview")
    answered("id-unpreview")
    head = over_http("pv.preview.localhost")
    assert head.startswith("HTTP/1.1 404") and "X-Robots-Tag: noindex" in head, head
    # Go's HTTP server logs a failed TLS handshake with the client's address,
    # which the global log's exclude keeps out.
    client.execute("curl -sk --connect-to ::gastrodili-web:443 https://unknown.localhost/")
    client_ip = client.succeed("ip -4 -br addr show dev eth1").split()[2].split("/")[0]
    server.fail(f"journalctl -u caddy.service -o cat --no-pager | grep -F {client_ip}")
    write_host(stage_host("two"))
    request("id-plain")
    answered("id-plain")

with subtest("Caddy's lookup of an ACME challenge logs no requester address or user agent"):
    # With a file where the folder of ACME data belongs, the lookup of a
    # challenge for a public name fails with an error that certmagic logs at
    # WARN with the requester's address and user agent, as the gastrodili
    # rehearsal provokes it.
    storage = server.succeed("find /var/lib/caddy -type d -name pki -printf '%h\\n'").strip()
    assert storage.count("\n") == 0 and storage.startswith("/var/lib/caddy/"), storage
    server.succeed(f"test ! -e {storage}/acme && touch {storage}/acme")
    client.succeed(
        "curl -s -o /dev/null -H 'Host: probe.gastrodili.test' -H 'User-Agent: agent-secret-acme'"
        " http://gastrodili-web/.well-known/acme-challenge/probe-token"
    )
    lines = server.wait_until_succeeds(
        "journalctl -u caddy.service -o cat --no-pager | grep -F 'looking up info for HTTP challenge'", timeout=30
    )
    server.succeed(f"rm {storage}/acme")
    assert "probe-token" in lines, lines
    client_ip = client.succeed("ip -4 -br addr show dev eth1").split()[2].split("/")[0]
    for secret in ['"remote"', '"remote_addr"', '"user_agent"', '"ip"', client_ip, "agent-secret-acme"]:
        assert secret not in lines, f"{secret} in {lines}"

with subtest("the Caddyfile holds the contract's global options"):
    adapted = json.loads(as_deploy("caddy adapt --config /etc/caddy/caddy_config --adapter caddyfile"))
    assert adapted["admin"] == {"listen": "unix//run/caddy/admin.sock", "config": {"persist": False}}, adapted["admin"]
    default = adapted["logging"]["logs"]["default"]
    assert sorted(default["exclude"]) == ["http.log.access", "http.stdlib"], default
    assert default["encoder"]["format"] == "filter", default
    deleted = [
        "headers",
        "ip",
        "remote",
        "remote_addr",
        "remote_ip",
        "remote_port",
        "request>client_ip",
        "request>headers",
        "request>remote_ip",
        "request>remote_port",
        "request>tls",
        "user_agent",
    ]
    assert default["encoder"]["fields"] == {field: {"filter": "delete"} for field in deleted}, default
    assert "writer" not in default, default

with subtest("the reload unit writes only its two files and the log folder"):
    writable = server.succeed("systemctl show -P ReadWritePaths gastrodili-reload.service").split()
    assert sorted(writable) == sorted(f"-{root}/{path}" for path in ["reload-done", "reload-failed", "logs"]), writable

with subtest("the deploy user breaks only its own handshake, and root repairs it"):
    # A missing reload-failed keeps the unit from nothing.
    as_deploy("rm -f reload-failed")
    request("id-nofail")
    answered("id-nofail")
    # A FIFO in place of reload-done fails the run at once instead of blocking it.
    as_deploy("rm -f reload-done && mkfifo reload-done")
    request("id-fifo")
    server.wait_until_succeeds("systemctl is-failed gastrodili-reload.service", timeout=20)
    server.succeed(f"rm -f {root}/reload-done && systemd-tmpfiles --create --prefix={root}/reload-done --prefix={root}/reload-failed")
    for path in ["reload-done", "reload-failed"]:
        assert owners(f"{root}/{path}") == "caddy caddy 644", owners(f"{root}/{path}")
    request("id-repaired")
    answered("id-repaired")

with subtest("root's restore of the log folder follows no link the deploy user planted"):
    protected = "stat -c '%U %G %a %n' /etc /etc/passwd /etc/shadow"
    before = server.succeed(protected)
    as_deploy("rm -rf logs && ln -s /etc logs")
    server.execute("systemctl restart caddy.service")
    server.wait_until_succeeds("systemctl show -P ActiveState gastrodili-logs.service | grep -qx -e inactive -e failed")
    assert server.succeed(protected) == before, server.succeed(protected)
    as_deploy("rm logs && mkdir logs && ln -s /etc/passwd logs/access.log")
    server.execute("systemctl restart caddy.service")
    server.wait_until_succeeds("systemctl show -P ActiveState gastrodili-logs.service | grep -qx -e inactive -e failed")
    assert server.succeed(protected) == before, server.succeed(protected)
    as_deploy("rm -rf logs")
    server.succeed("systemctl restart caddy.service")
    server.wait_for_unit("caddy.service")
    assert owners(f"{root}/logs") == "gastrodili-deploy gastrodili-deploy 2770"
    assert owners(f"{root}/logs/access.log") == "caddy gastrodili-deploy 640"
    assert "second" in stage()

with subtest("public TCP 22 opens at the fallback timer's first run while Tailscale needs a login"):
    timers = server.succeed("systemctl show -P TimersMonotonic public-ssh-fallback.timer")
    assert "OnBootUSec=1min" in timers and "OnUnitActiveUSec=5min" in timers, timers
    server.wait_until_succeeds(f"test -e {fallback}/open", timeout=180)
    state = backend_state("NeedsLogin")
    assert state == "NeedsLogin", state
    public_ssh(open=True)

with subtest("the firewall lets in TCP 80 and 443 and IPv4 ping and drops other ports"):
    assert connect(80) == 0
    # Caddy listens on 443 only while a site uses HTTPS, which none does now,
    # and nothing listens on 8080. A port the firewall lets in refuses the
    # connection at once; one it drops leaves it to the timeout.
    assert connect(443) == 1, connect(443)
    assert connect(8080) == 124, connect(8080)
    client.succeed("ping -6 -c 1 -W 2 gastrodili-web")
    # allowPing covers IPv4 echo; NixOS accepts ICMPv6, echo included (RFC 4890).
    rules = server.succeed("iptables -S nixos-fw")
    assert "-A nixos-fw -p icmp -m icmp --icmp-type 8 -j nixos-fw-accept" in rules, rules
    client.succeed("ping -4 -c 1 -W 2 gastrodili-web")

with subtest("the nightly upgrade installs only a main that the validate workflow passed"):
    upstream = "git -C /var/lib/upstream -c user.name=test -c user.email=test@example.invalid"
    cache = "/var/lib/gastrodili-upgrade/repo.git"
    validated = f"git -C {cache} rev-parse --verify -q refs/heads/validated"

    def runs(sha, conclusion):
        run = {
            "head_sha": sha,
            "head_branch": "main",
            "conclusion": conclusion,
            "event": "push",
            "path": ".github/workflows/validate.yml",
        }
        server.succeed(f"printf '%s' {shlex.quote(json.dumps({'workflow_runs': [run]}))} > /var/lib/runs.json")

    def commit(message):
        server.succeed(f"{upstream} commit -q --allow-empty -m {message}")
        return server.succeed(f"{upstream} rev-parse main").strip()

    # A skipped night leaves the unit inactive; the repository here holds no
    # flake, so a night that the condition admits fails once the build reads
    # the validated commit. reset-failed keeps systemd's start limit away.
    def night(installs):
        server.execute("systemctl reset-failed nixos-upgrade.service")
        started = "systemctl show -P ExecMainStartTimestampMonotonic nixos-upgrade.service"
        before = server.succeed(started).strip()
        if installs:
            server.fail("systemctl start nixos-upgrade.service")
        else:
            server.succeed("systemctl start nixos-upgrade.service")
            assert server.succeed(started).strip() in ["0", before]
            assert server.succeed("systemctl show -P ActiveState nixos-upgrade.service").strip() == "inactive"

    def journal(text):
        server.succeed(f"journalctl -u nixos-upgrade.service | grep -qF {shlex.quote(text)}")

    server.succeed("git init -q -b main /var/lib/upstream")
    main = commit("one")
    for sha, conclusion in [("0" * 40, "success"), (main, "failure")]:
        runs(sha, conclusion)
        night(installs=False)
        server.fail(validated)
    journal(f"Waiting for successful validation of {main[:12]}")
    runs(main, "success")
    night(installs=True)
    assert server.succeed(validated).strip() == main
    journal(f"Installing main at {main[:12]}")
    start = server.succeed("systemctl show -P ExecStart nixos-upgrade.service").split("path=")[1].split()[0]
    server.succeed(f"grep -qF 'git+file:///var/lib/gastrodili-upgrade/repo.git?ref=validated#gastrodili-web' {start}")

with subtest("a killed, stalled or failed night of the upgrade does not block the next one"):
    assert server.succeed("systemctl show -P TimeoutStartUSec nixos-upgrade.service").strip() == "3h"
    # A killed fetch leaves a lock, and a killed clone a folder that is no
    # repository: the same night clones main again.
    for leftover in [f"touch {cache}/refs/heads/main.lock", f"rm -rf {cache} && mkdir {cache} {cache}.new"]:
        main = commit("next")
        runs(main, "success")
        server.succeed(leftover)
        night(installs=True)
        assert server.succeed(validated).strip() == main
    # A killed update-ref leaves its lock: the night skips without the cache,
    # and the next one clones main again.
    main = commit("locked")
    runs(main, "success")
    server.succeed(f"touch {cache}/refs/heads/validated.lock")
    night(installs=False)
    server.fail(f"test -e {cache}")
    journal("Recording the validated commit failed")
    night(installs=True)
    assert server.succeed(validated).strip() == main
    # An unreachable repository skips the night.
    main = commit("unreachable")
    runs(main, "success")
    server.succeed("mv /var/lib/upstream /var/lib/upstream.away")
    night(installs=False)
    journal("Fetching main failed")
    server.succeed("mv /var/lib/upstream.away /var/lib/upstream")
    night(installs=True)
    assert server.succeed(validated).strip() == main



with subtest("the journal keeps entries for one month"):
    server.succeed("grep -qx MaxRetentionSec=1month /etc/systemd/journald.conf")

with subtest("the deploy user gains no root and changes Caddy only through the request file"):
    deploy_fails("sudo -n true")
    deploy_fails("su -c true root < /dev/null")
    deploy_fails("echo '# x' >> /etc/caddy/caddy_config")
    deploy_fails("caddy reload --config /etc/caddy/caddy_config --adapter caddyfile --force")
    deploy_fails("systemctl reload caddy.service")
    deploy_fails("systemctl start gastrodili-reload.service")
    deploy_fails("printf x > reload-done")
    deploy_fails("printf x > reload-failed")
    server.fail("id -nG gastrodili-deploy | grep -qw wheel")

with subtest("the deploy user logs in with its key and gets no terminal"):
    client.succeed(f"install -m 600 {private_key} /tmp/key")
    client.succeed(f"{ssh} -i /tmp/key gastrodili-deploy@gastrodili-web 'command -v rsync caddy find sed sha256sum' | wc -l | grep -qx 5")
    output = ssh_refused("-i /tmp/key -tt gastrodili-deploy@gastrodili-web tty", "PTY allocation request failed")
    assert "/dev/pts" not in output, output
    ssh_refused("-i /tmp/key root@gastrodili-web true", "Permission denied (publickey)")
    ssh_refused(
        "-o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive"
        " gastrodili-deploy@gastrodili-web true",
        "Permission denied (publickey)",
    )

with subtest("the monitor user prints only the health report, and only from a tailnet address"):
    # Its key carries from= with Tailscale's address ranges, so both machines
    # get an address from 100.64.0.0/10 on the test network, and one outside
    # it for the refusal: sshd's PerSourcePenalties count per address, so the
    # refusal leaves the client's own address unpenalized for the tests below.
    for host, end in [(server, 1), (client, 2)]:
        host.succeed(f"ip addr add 100.100.0.{end}/24 dev eth1 && ip addr add 10.20.0.{end}/24 dev eth1")
    monitor_key = "-i /tmp/key -o IdentitiesOnly=yes"
    tailnet = "gastrodili-monitor@100.100.0.1"

    def report(options=""):
        lines = client.succeed(f"{ssh} {monitor_key} {options} -b 100.100.0.2 {tailnet} 'touch /tmp/monitor-wrote; id'").splitlines()
        assert lines[0] == "gastrodili-health 1" and lines[-1] == "end", lines
        facts = {}
        for line in lines[1:-1]:
            key, _, value = line.partition(" ")
            facts.setdefault(key, []).append(value)
        return facts

    # A test VM mounts no /boot, so df reads the folder's file system there.
    server.succeed("mkdir -p /boot")
    facts = report()
    assert set(facts) == {"time", "failed", "disk", "upgrade"}, facts
    assert [d.split()[0] for d in facts["disk"]] == ["/", "/boot"], facts
    assert all(d.split()[1].isdigit() for d in facts["disk"]), facts
    # No night has succeeded yet, so the system profile's time stands in.
    assert facts["upgrade"][0].split()[0] == "switch", facts
    server.fail("test -e /tmp/monitor-wrote")
    server.fail("test -e /var/lib/gastrodili-upgrade/installed")
    stamp = server.succeed("systemctl show -P ExecStartPost nixos-upgrade.service").split("path=")[1].split()[0]
    assert "gastrodili-upgrade-stamp" in stamp, stamp
    server.succeed(stamp)
    assert report()["upgrade"][0].split()[0] == "nightly"
    ssh_refused(f"{monitor_key} -tt -b 100.100.0.2 {tailnet} true", "PTY allocation request failed")
    server.execute("systemd-run --unit=health-report-test false")
    server.wait_until_succeeds("systemctl is-failed health-report-test.service")
    assert "health-report-test.service" in report()["failed"], report()
    server.succeed("systemctl reset-failed health-report-test.service")
    ssh_refused(
        f"{monitor_key} -o ExitOnForwardFailure=yes -R 9999:127.0.0.1:80 -b 100.100.0.2 {tailnet} true",
        "remote port forwarding failed",
    )
    ssh_refused(f"{monitor_key} -b 10.20.0.2 gastrodili-monitor@10.20.0.1 true", "Permission denied (publickey)")
    keys = server.succeed("cat /etc/ssh/authorized_keys.d/gastrodili-monitor")
    assert keys.startswith('restrict,from="100.64.0.0/10,fd7a:115c:a1e0::/48" '), keys
    shell = server.succeed("getent passwd gastrodili-monitor").strip().split(":")[6]
    assert shell.endswith("/bin/gastrodili-health-report"), shell
    assert server.succeed("runuser -l gastrodili-monitor").startswith("gastrodili-health 1\n")
    for host, end in [(server, 1), (client, 2)]:
        host.succeed(f"ip addr del 100.100.0.{end}/24 dev eth1 && ip addr del 10.20.0.{end}/24 dev eth1")

with subtest("sshd takes keys only and confines the deploy user's session"):
    def sshd(user):
        settings = {}
        for line in server.succeed(f"sshd -T -C user={user},host=client,addr=192.168.1.1").splitlines():
            key, _, value = line.partition(" ")
            settings.setdefault(key.lower(), []).append(value)
        return settings

    for user in ["root", "gastrodili-deploy", "gastrodili-monitor"]:
        settings = sshd(user)
        for key, value in [
            ("permitrootlogin", "prohibit-password"),
            ("passwordauthentication", "no"),
            ("kbdinteractiveauthentication", "no"),
            ("authenticationmethods", "publickey"),
            ("authorizedkeysfile", "/etc/ssh/authorized_keys.d/%u"),
        ]:
            assert settings[key] == [value], f"{user} {key}: {settings[key]}"
        assert sorted(" ".join(settings["allowusers"]).split()) == ["gastrodili-deploy", "gastrodili-monitor", "root"], settings["allowusers"]
    for user in ["gastrodili-deploy", "gastrodili-monitor"]:
        settings = sshd(user)
        for key in ["permittty", "allowtcpforwarding", "allowstreamlocalforwarding", "allowagentforwarding", "x11forwarding", "permittunnel", "permituserrc"]:
            assert settings[key] == ["no"], f"{user} {key}: {settings[key]}"
    settings = sshd("gastrodili-monitor")
    assert settings["disableforwarding"] == ["yes"], settings["disableforwarding"]
    assert settings["forcecommand"][0].endswith("/bin/gastrodili-health-report"), settings["forcecommand"]
    assert sshd("gastrodili-deploy").get("forcecommand", ["none"]) == ["none"]

with subtest("root takes only Omer's shared key"):
    comments = server.succeed("awk '{ print $NF }' /etc/ssh/authorized_keys.d/root").split()
    assert comments == ["omer-all-devices"], comments

with subtest("sshd limits a connection before login and has only an ed25519 host key"):
    settings = sshd("root")
    for key, value in [("logingracetime", "20"), ("maxauthtries", "3"), ("persourcemaxstartups", "4")]:
        assert settings[key] == [value], f"{key}: {settings[key]}"
    assert settings["hostkey"] == ["/etc/ssh/ssh_host_ed25519_key"], settings["hostkey"]
    host_keys = server.succeed("find /etc/ssh -maxdepth 1 -name 'ssh_host_*' -printf '%f\\n' | sort").split()
    assert host_keys == ["ssh_host_ed25519_key", "ssh_host_ed25519_key.pub"], host_keys

with subtest("sshd takes eight refused keys before the right one and ends the connection at the ninth"):
    # OpenSSH counts a refused key query against MaxAuthTries only after the
    # six of PubkeyAuthOptions max-pk-ok, so 3 ends the connection at the ninth.
    client.succeed("for k in 1 2 3 4 5 6 7 8 9; do ssh-keygen -q -t ed25519 -N '' -f /tmp/wrong-$k; done", timeout=120)
    eight = "-o IdentitiesOnly=yes " + " ".join(f"-i /tmp/wrong-{k}" for k in range(1, 9))
    client.succeed(f"{ssh} {eight} -i /tmp/key gastrodili-deploy@gastrodili-web true")
    ssh_refused(
        f"{eight} -i /tmp/wrong-9 -i /tmp/key gastrodili-deploy@gastrodili-web true",
        "Too many authentication failures",
    )

with subtest("the kernel hides its pointers, takes and sends no redirects, reboots after a panic and keeps a connection's window after a pause"):
    for key, value in [
        ("kernel.kptr_restrict", "2"),
        ("net.ipv4.conf.all.accept_redirects", "0"),
        ("net.ipv4.conf.default.accept_redirects", "0"),
        ("net.ipv6.conf.all.accept_redirects", "0"),
        ("net.ipv6.conf.default.accept_redirects", "0"),
        ("net.ipv4.conf.all.send_redirects", "0"),
        ("net.ipv4.conf.default.send_redirects", "0"),
        ("kernel.panic", "10"),
        ("net.ipv4.tcp_slow_start_after_idle", "0"),
    ]:
        actual = server.succeed(f"sysctl -n {key}").strip()
        assert actual == value, f"{key}: {actual}"

with subtest("Caddy takes a release's certificates only from Let's Encrypt's production CA"):
    write_host("www.example.com {\n" f"\timport {root}/releases/two/site.caddy\n}}\n" + hidden("stage.example.com", "stage", "two") + catch_all)
    adapted = json.loads(as_deploy("caddy adapt --config /etc/caddy/caddy_config --adapter caddyfile"))
    write_host(stage_host("two"))
    policies = adapted.get("apps", {}).get("tls", {}).get("automation", {}).get("policies", [])
    for name in ["www.example.com", "stage.example.com"]:
        assert any(name in policy.get("subjects", [name]) for policy in policies), f"{name}: {policies}"
    issuers = [policy.get("issuers") for policy in policies]
    letsencrypt = [{"module": "acme", "ca": "https://acme-v02.api.letsencrypt.org/directory"}]
    assert issuers and all(issuer == letsencrypt for issuer in issuers), policies

def tailscaled_set_started():
    return server.succeed("systemctl show -P ExecMainStartTimestampMonotonic tailscaled-set.service").strip()


def tailscaled_set_ran_after(started):
    server.wait_until_succeeds(
        f"[ $(systemctl show -P ExecMainStartTimestampMonotonic tailscaled-set.service) != {started} ]"
        " && systemctl show -P ActiveState tailscaled-set.service | grep -qx inactive",
        timeout=60,
    )
    assert server.succeed("systemctl show -P Result tailscaled-set.service").strip() == "success"


with subtest("tailscaled runs logged out with no automatic login"):
    server.wait_for_unit("tailscaled.service")
    tailscaled_set_ran_after("0")
    server.fail("systemctl cat tailscaled-autoconnect.service")
    # The VM never logs in, and the field name is pinned because Tailscale
    # marks the JSON format as subject to change.
    state = backend_state("NeedsLogin")
    assert state == "NeedsLogin", state

tailscaled_pid = server.succeed("systemctl show -P MainPID tailscaled.service").strip()
tailscaled_environment = server.succeed(f"tr '\\0' '\\n' < /proc/{tailscaled_pid}/environ").split()
for knob in ["TS_NO_LOGS_NO_SUPPORT=true", "TS_DISABLE_TAILDROP=true"]:
    with subtest(f"the running tailscaled has {knob}"):
        assert knob in tailscaled_environment, tailscaled_environment

with subtest("the running tailscaled reports its client logs off"):
    server.succeed(f"journalctl -o cat _PID={tailscaled_pid} | grep -qF 'You have disabled logging'")

with subtest("tailscaled-set runs again at every start of tailscaled"):
    started = tailscaled_set_started()
    server.succeed("systemctl restart tailscaled.service")
    tailscaled_set_ran_after(started)
    state = backend_state("NeedsLogin")
    assert state == "NeedsLogin", state

# Logged out, tailscaled keeps no prefs across its own restart, so the unit
# runs again against the running daemon after each feature is turned on.
with subtest("a feature turned on by hand stays on until tailscaled-set runs"):
    server.succeed("tailscale set --ssh --webclient --accept-routes --accept-dns --advertise-exit-node --advertise-routes=10.9.0.0/24")
    turned_on = json.loads(server.succeed("tailscale debug prefs"))
    assert turned_on["RunSSH"] and turned_on["RunWebClient"] and turned_on["RouteAll"] and turned_on["CorpDNS"], turned_on
    assert sorted(turned_on["AdvertiseRoutes"]) == ["0.0.0.0/0", "10.9.0.0/24", "::/0"], turned_on["AdvertiseRoutes"]
    started = tailscaled_set_started()
    server.succeed("systemctl start tailscaled-set.service")
    tailscaled_set_ran_after(started)

prefs = json.loads(server.succeed("tailscale debug prefs"))
routes = prefs["AdvertiseRoutes"] or []
for flag, off in [
    ("--ssh=false", prefs["RunSSH"] is False),
    ("--webclient=false", prefs["RunWebClient"] is False),
    ("--accept-routes=false", prefs["RouteAll"] is False),
    ("--accept-dns=false", prefs["CorpDNS"] is False),
    ("--advertise-exit-node=false", "0.0.0.0/0" not in routes and "::/0" not in routes),
    ("--advertise-routes=", "10.9.0.0/24" not in routes),
]:
    with subtest(f"tailscaled-set turns the feature off again with {flag}"):
        assert off, f"{flag}: {prefs}"

with subtest("the NixOS firewall has no rule for the tailscale interface or UDP 41641"):
    for iptables in ["iptables", "ip6tables"]:
        rules = server.succeed(f"{iptables} -S nixos-fw")
        assert "tailscale0" not in rules and "41641" not in rules, rules


# The fallback reads Tailscale's state through a stand-in script while one
# exists (ci/gastrodili-web.nix), and its record, the kind of state and the
# time it began, is aged by rewriting it, so the production thresholds run.
def tailscale_reports(script):
    if script is None:
        server.succeed(f"rm -f {stand_in}")
    else:
        server.succeed(f"printf '%s\\n' {shlex.quote(script)} > {stand_in}")


def backend_is(state):
    tailscale_reports(f"echo '{json.dumps({'BackendState': state})}'")


def record(kind, age):
    server.succeed(f"echo {kind} $(( $(date +%s) - {age} )) > {fallback}/state")


def fallback_runs():
    server.succeed("systemctl start public-ssh-fallback.service")
    assert server.succeed("systemctl show -P Result public-ssh-fallback.service").strip() == "success"


def boot_time():
    return int(server.succeed("echo $(( $(date +%s) - $(cut -d. -f1 /proc/uptime) ))"))


def recorded():
    kind, since = server.succeed(f"cat {fallback}/state").split()
    return kind, int(since)


def fallback_started():
    return server.succeed("systemctl show -P ExecMainStartTimestampMonotonic public-ssh-fallback.service").strip()


def close_public_ssh():
    backend_is("Running")
    record("up", 1800)
    fallback_runs()
    server.fail(f"test -e {fallback}/open || iptables -S nixos-fw | grep -qF -- '--dport 22 '")


with subtest("public TCP 22 stays open while Tailscale has been running for less than 30 minutes"):
    server.succeed("systemctl stop public-ssh-fallback.timer")
    backend_is("Running")
    fallback_runs()
    public_ssh(open=True)
    record("up", 1740)
    fallback_runs()
    public_ssh(open=True)

with subtest("public TCP 22 closes after 30 minutes of Running, for IPv4 and IPv6, while TCP 80 answers"):
    record("up", 1800)
    fallback_runs()
    public_ssh(open=False)

with subtest("a closed public TCP 22 stays closed across a firewall reload and restart"):
    for action in ["reload", "restart"]:
        server.succeed(f"systemctl {action} firewall.service")
        public_ssh(open=False)

with subtest("a state other than Running and the two login states opens public TCP 22 after 30 minutes"):
    backend_is("Starting")
    fallback_runs()
    public_ssh(open=False)
    record("down", 1740)
    fallback_runs()
    public_ssh(open=False)
    record("down", 1800)
    fallback_runs()
    public_ssh(open=True)

with subtest("the firewall itself keeps an open public TCP 22 across its reload and restart"):
    started = fallback_started()
    for action in ["reload", "restart"]:
        server.succeed(f"systemctl {action} firewall.service")
        public_ssh(open=True)
    assert fallback_started() == started

with subtest("public TCP 22 closes again after 30 minutes of Running"):
    backend_is("Running")
    fallback_runs()
    public_ssh(open=True)
    record("up", 1800)
    fallback_runs()
    public_ssh(open=False)

for state in ["NeedsLogin", "NeedsMachineAuth"]:
    with subtest(f"{state} opens public TCP 22 at once"):
        close_public_ssh()
        backend_is(state)
        fallback_runs()
        public_ssh(open=True)

for case, script, action in [
    ("tailscaled is stopped", None, "systemctl stop tailscaled.service"),
    ("the tailscale command cannot run", "exit 127", None),
    ("the tailscale command hangs", "exec sleep 600", None),
    ("the output is not JSON", "echo not-json", None),
    ("the JSON has no BackendState", "echo '{}'", None),
]:
    with subtest(f"Tailscale counts as not usable when {case}: public TCP 22 stays closed before 30 minutes and opens at 30"):
        close_public_ssh()
        tailscale_reports(script)
        if action:
            server.succeed(action)
        record("down", 1740)
        fallback_runs()
        public_ssh(open=False)
        record("down", 1800)
        fallback_runs()
        public_ssh(open=True)
server.succeed("systemctl start tailscaled.service")

with subtest("a missing record counts from the boot"):
    close_public_ssh()
    server.succeed(f"rm {fallback}/state")
    tailscale_reports("exit 127")
    fallback_runs()
    kind, since = recorded()
    assert kind == "down" and abs(since - boot_time()) <= 2, (kind, since)

for content in ["", "down", "down junk", "down 0900", "sideways 1000", "down 99999999999999999999"]:
    with subtest(f"a record holding {content!r} counts as missing, and the unit succeeds"):
        close_public_ssh()
        tailscale_reports("exit 127")
        server.succeed(f"printf '%s\\n' {shlex.quote(content)} > {fallback}/state")
        fallback_runs()
        kind, since = recorded()
        assert kind == "down" and abs(since - boot_time()) <= 2, (kind, since)

with subtest("a record whose time lies ahead of the clock counts as begun now"):
    close_public_ssh()
    tailscale_reports("exit 127")
    record("down", -3600)
    fallback_runs()
    kind, since = recorded()
    now = int(server.succeed("date +%s"))
    assert kind == "down" and now - 5 <= since <= now, (kind, since, now)
    public_ssh(open=False)
    record("down", 1800)
    fallback_runs()
    public_ssh(open=True)

with subtest("a due opening happens even when the record cannot be written, and the run reports the failure"):
    close_public_ssh()
    tailscale_reports("exit 127")
    record("down", 1800)
    server.succeed(f"mkdir {fallback}/state.new")
    server.fail("systemctl start public-ssh-fallback.service")
    server.succeed(f"rmdir {fallback}/state.new")
    public_ssh(open=True)

with subtest("root holds public TCP 22 open by hand while the timer is stopped, and the next run closes it"):
    close_public_ssh()
    server.succeed(f"touch {fallback}/open && systemctl reload firewall.service")
    public_ssh(open=True)
    server.succeed("systemctl start public-ssh-fallback.timer public-ssh-fallback.service")
    server.succeed("systemctl is-active public-ssh-fallback.timer")
    public_ssh(open=False)

# A switch starts every active target again (switch-to-configuration-ng,
# main.rs), timers.target among them, which starts a stopped timer.
with subtest("a switch's start of timers.target brings the stopped timer back, whose next run, 5 minutes after a failed one, closes a hand-opened port"):
    close_public_ssh()
    server.succeed("systemctl stop public-ssh-fallback.timer")
    server.succeed(f"mkdir {fallback}/state.new")
    server.fail("systemctl start public-ssh-fallback.service")
    server.succeed(f"rmdir {fallback}/state.new")
    failed = fallback_started()
    server.succeed(f"touch {fallback}/open && systemctl reload firewall.service")
    public_ssh(open=True)
    server.succeed("systemctl start timers.target")
    server.succeed("systemctl is-active public-ssh-fallback.timer")
    server.wait_until_succeeds(
        f"[ $(systemctl show -P ExecMainStartTimestampMonotonic public-ssh-fallback.service) != {failed} ]"
        " && systemctl show -P ActiveState public-ssh-fallback.service | grep -qx inactive",
        timeout=360,
    )
    delay = (int(fallback_started()) - int(failed)) / 1e6
    assert 295 <= delay <= 310, delay
    assert server.succeed("systemctl show -P Result public-ssh-fallback.service").strip() == "success"
    public_ssh(open=False)

with subtest("the real tailscale, logged out, opens public TCP 22 again"):
    tailscale_reports(None)
    state = backend_state("NeedsLogin")
    assert state == "NeedsLogin", state
    fallback_runs()
    public_ssh(open=True)

with subtest("the nightly upgrade runs under a memory ceiling"):
    for key, value in [("MemoryHigh", 1100 * 2**20), ("MemoryMax", 1200 * 2**20)]:
        actual = server.succeed(f"systemctl show -P {key} nixos-upgrade.service").strip()
        assert actual == str(value), f"{key}: {actual}"

with subtest("Caddy runs under a memory ceiling and always comes back"):
    for key, value in [("MemoryMax", 768 * 2**20), ("MemorySwapMax", 256 * 2**20), ("StartLimitIntervalUSec", 0)]:
        actual = server.succeed(f"systemctl show -P {key} caddy.service").strip()
        assert actual == str(value), f"{key}: {actual}"
    killed = server.succeed("systemctl show -P MainPID caddy.service").strip()
    server.succeed("systemctl kill --signal=KILL caddy.service")
    server.wait_until_succeeds(
        f"pid=$(systemctl show -P MainPID caddy.service) && [ $pid != 0 ] && [ $pid != {killed} ] && systemctl is-active caddy.service",
        timeout=60,
    )
    server.wait_for_open_port(80)

with subtest("the out-of-memory killer takes sshd and tailscaled last and Caddy late"):
    for unit, score in [("sshd", -900), ("tailscaled", -900), ("caddy", -500)]:
        actual = server.succeed(f"systemctl show -P OOMScoreAdjust {unit}.service").strip()
        assert actual == str(score), f"{unit}: {actual}"
    # OpenSSH moves its listener to -1000 by itself and gives each connection
    # the unit's value back.
    for unit, score in [("sshd", -1000), ("tailscaled", -900), ("caddy", -500)]:
        pid = server.succeed(f"systemctl show -P MainPID {unit}.service").strip()
        actual = server.succeed(f"cat /proc/{pid}/oom_score_adj").strip()
        assert actual == str(score), f"{unit} process: {actual}"

with subtest("the Nix daemon builds at idle priority and collects garbage before the disk fills"):
    server.succeed("systemctl start nix-daemon.service")
    pid = server.succeed("systemctl show -P MainPID nix-daemon.service").strip()
    policy = server.succeed(f"chrt -p {pid}")
    assert "SCHED_IDLE" in policy, policy
    assert server.succeed(f"ionice -p {pid}").strip() == "idle"
    for key, value in [("min-free", 2 * 2**30), ("max-free", 6 * 2**30)]:
        server.succeed(f"grep -qx '{key} = {value}' /etc/nix/nix.conf")
