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


start_all()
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
    # A stand-in for the release's job with the rights it needs: it reads the
    # rolled files through the group, deletes them and writes counts/.
    job = (
        'set -eu\n[ "$2" = 25 ]\nmkdir -p "$1/counts"\n'
        'for f in "$1"/logs/access-*.log; do\n'
        '\t[ -e "$f" ] || continue\n\tcat -- "$f" >>"$1/counts/stand-in.tsv"\n\trm -f -- "$f"\ndone\n'
    )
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
    ssh = "ssh -i /tmp/key -o StrictHostKeyChecking=no -o BatchMode=yes"
    client.succeed(f"{ssh} gastrodili-deploy@gastrodili-web 'command -v rsync caddy find sed sha256sum' | wc -l | grep -qx 5")
    client.fail(f"{ssh} -tt gastrodili-deploy@gastrodili-web tty | grep -q /dev/pts")
    client.fail(f"{ssh} root@gastrodili-web true")
