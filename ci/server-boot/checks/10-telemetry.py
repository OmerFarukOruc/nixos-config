
import json as tel_json
import re
import shlex as tel_shlex

tel_dir = "/var/lib/telemetry-sink"
# Seconds after which a request or a login that hangs fails its check, instead
# of holding the test until the driver's one-hour limit.
tel_limit = 120
tel_curl = f"curl --max-time {tel_limit}"

for unit in ["opentelemetry-collector", "telemetry-sink", "auditd", "audit-rules-nixos"]:
    machine.wait_for_unit(f"{unit}.service")

machine.fail("systemctl is-active --quiet systemd-journald-audit.socket")
tel_status = machine.succeed("auditctl -s")
assert re.search(r"^enabled 1$", tel_status, re.MULTILINE), "the kernel does not audit"
assert re.search(r"^backlog_limit 8192$", tel_status, re.MULTILINE), "the audit backlog is not 8192"

tel_rules = machine.succeed("auditctl -l")
for tel_key in [
    "unit-change",
    "sudo-change",
    "ssh-config",
    "audit-config",
    "identity",
    "etc-change",
    "sudo-exec",
    "credstore",
]:
    assert f"key={tel_key}" in tel_rules, f"auditctl lists no rule with the key {tel_key}"
assert re.search(r"path=/nix/store/[^ ]+-sudo-[^ ]+/bin/sudo .*key=sudo-exec", tel_rules), "the sudo rule does not watch the sudo binary"
machine.succeed("systemctl restart suid-sgid-wrappers.service")
assert "key=sudo-exec" in machine.succeed("auditctl -l"), "recreating /run/wrappers dropped the sudo rule"

machine.succeed(f"sshd -T -C user={BOX_USER},host=x,addr=127.0.0.1 | grep -Fix 'loglevel verbose'")

machine.wait_until_succeeds(f"{tel_curl} -sf http://127.0.0.1:13133")
tel_log = "journalctl -u opentelemetry-collector.service -b --no-pager -o cat"
machine.succeed(f"{tel_log} | grep -F 'Everything is ready'")
tel_levelled_lines = r"grep -P '^\S+\t(debug|info|warn)\t'"
tel_failure_lines = r"grep -P '^(\S+\t(error|dpanic|panic|fatal)\t|panic:|fatal error:|Error:)'"
machine.succeed(f"{tel_log} | {tel_levelled_lines}")
machine.fail(f"{tel_log} | {tel_failure_lines}")

machine.succeed(r"ss -Htln | grep -E '127\.0\.0\.1:4318 '")
machine.fail(r"ss -Htln | grep -E '(0\.0\.0\.0|\*|\[::\]):4318 '")
tel_status_code = machine.succeed(
    f"{tel_curl} -s -o /dev/null -w '%{{http_code}}' -X POST -H 'Content-Type: application/json' "
    "-d '{}' http://127.0.0.1:4318/v1/metrics"
)
assert tel_status_code == "200", f"the local OTLP HTTP port answered {tel_status_code}"
for tel_signal in ["traces", "logs"]:
    tel_status_code = machine.succeed(
        f"{tel_curl} -s -o /dev/null -w '%{{http_code}}' -X POST -H 'Content-Type: application/json' "
        f"-d '{{}}' http://127.0.0.1:4318/v1/{tel_signal}"
    )
    assert tel_status_code == "404", f"the local OTLP HTTP port answered {tel_status_code} for {tel_signal}"


def tel_wait(file, text):
    machine.wait_until_succeeds(f"grep -q -- {tel_shlex.quote(text)} {tel_dir}/{file}")


def tel_count(file, pattern):
    return int(machine.succeed(f"{{ grep -o -- {tel_shlex.quote(pattern)} {tel_dir}/{file} || true; }} | wc -l"))


def tel_attr(file, key, value):
    return tel_count(file, f'"key":"{key}","value":{{"stringValue":"{value}"}}')


def tel_batches(file):
    batches = []
    out = ""

    def tel_whole(_last_try):
        nonlocal out
        out = machine.succeed(f"cat {tel_dir}/{file}")
        return out.endswith("\n")

    retry(tel_whole)
    for line in out.splitlines():
        try:
            batch = tel_json.loads(line)
        except tel_json.JSONDecodeError as err:
            raise AssertionError(
                f"{file} holds a line that is not JSON ({err.msg} at character {err.pos} of a"
                f" {len(line)}-character line, {len(out)} characters in the file):"
                f" {line[max(0, err.pos - 200):err.pos + 200]!r}"
            ) from err
        batches.append(batch)
    return batches


tel_wait("metrics.json", "system.memory.usage")
tel_wait("metrics.json", "tlscheck.time_left")
tel_time_left = [
    int(point.get("asInt", point.get("asDouble", 0)))
    for batch in tel_batches("metrics.json")
    for resource_metrics in batch.get("resourceMetrics", [])
    for scope_metrics in resource_metrics["scopeMetrics"]
    for metric in scope_metrics["metrics"]
    if metric["name"] == "tlscheck.time_left"
    for point in metric["gauge"]["dataPoints"]
]
assert tel_time_left and all(0 < seconds <= 3650 * 86400 for seconds in tel_time_left), (
    f"tlscheck.time_left of the 3650-day test certificate: {tel_time_left}"
)

machine.succeed("logger -t audisp-syslog telemetry-no-ship-probe")
machine.sleep(15)
machine.succeed(f"test ! -s {tel_dir}/logs.json")

for tel_attribute in ["host.name", "host.id"]:
    assert tel_attr("metrics.json", tel_attribute, BOX_HOST) > 0, f"the sink lacks {tel_attribute} in metrics.json"
assert tel_attr("metrics.json", "deployment.environment.name", "dev") > 0, "the sink lacks the environment on metrics"

tel_run = "journalctl _SYSTEMD_INVOCATION_ID=$(systemctl show -p InvocationID --value opentelemetry-collector.service) --no-pager -o cat"
machine.succeed(f"{tel_run} | grep -F 'Everything is ready'")
machine.succeed(f"{tel_run} | {tel_levelled_lines}")
machine.fail(f"{tel_run} | {tel_failure_lines}")
machine.succeed("systemctl show -p NRestarts --value opentelemetry-collector.service | grep -Fx 0")


def tel_audit_records():
    journal = machine.succeed("journalctl -b -t audisp-syslog _COMM=audisp-syslog -o cat --no-pager")
    return re.split(r"(?=type=[A-Z0-9_]+(?:\[\d+\])? ?msg=audit\()", journal.replace("\n", ""))


def tel_audit_type(record):
    header = re.match(r"type=([A-Z0-9_]+(?:\[\d+\])?)", record)
    return header and header.group(1)


def tel_audit_field(record, name, value):
    return re.search(rf"(?<![A-Za-z_]){name}={value}(?![0-9])", record)


def tel_audit_syscalls(key, comm):
    return [
        record
        for record in tel_audit_records()
        if tel_audit_type(record) == "SYSCALL"
        and tel_audit_field(record, "comm", f'"{re.escape(comm)}"')
        and tel_audit_field(record, "key", f'"{re.escape(key)}"')
    ]


def tel_audit_count(record_type):
    return sum(tel_audit_type(record) == record_type for record in tel_audit_records())


def tel_expect(message, condition):
    for _ in range(60):
        if condition():
            return
        machine.sleep(1)
    raise AssertionError(message)


machine.succeed(f"mkdir -p /home/{BOX_USER}")
machine.succeed(f"install -d -m 0700 -o {BOX_USER} -g {BOX_USER} /home/{BOX_USER}/.ssh")
machine.succeed("ssh-keygen -q -t ed25519 -N '' -f /tmp/probe_key")
machine.succeed(f"install -m 0600 -o {BOX_USER} -g {BOX_USER} /tmp/probe_key.pub /home/{BOX_USER}/.ssh/authorized_keys")
tel_box_uid = machine.succeed(f"id -u {BOX_USER}").strip()
tel_probes = [("sudo-exec", "sudo"), ("etc-change", "touch")]


def tel_box_records(key, comm):
    return [record for record in tel_audit_syscalls(key, comm) if tel_audit_field(record, "auid", tel_box_uid)]


tel_probe_seen = {probe: len(tel_box_records(*probe)) for probe in tel_probes}
machine.succeed(
    f"printf test | timeout -k 10 {tel_limit} ssh -o ConnectTimeout=60 -p 2222 -i /tmp/probe_key -o StrictHostKeyChecking=no "
    f"-o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR {BOX_USER}@127.0.0.1 "
    "'/run/wrappers/bin/sudo -S -p sudo: touch /etc/telemetry-probe'"
)
machine.succeed("rm -f /etc/telemetry-probe")
for tel_key, tel_comm in tel_probes:
    tel_expect(
        f"the ssh probe wrote no {tel_key} record of {tel_comm} with the auid {tel_box_uid} of {BOX_USER}",
        lambda key=tel_key, comm=tel_comm: len(tel_box_records(key, comm)) > tel_probe_seen[(key, comm)],
    )


def tel_credstore_read_recorded(user):
    uid = machine.succeed(f"id -u {user}").strip()
    seen = len(tel_audit_syscalls("credstore", "cat"))
    status, _ = machine.execute(f"runuser -u {user} -- cat /run/secrets/network-dns-1")
    assert status != 0, f"{user} could read /run/secrets/network-dns-1"
    tel_expect(
        f"no credstore record of a read by {user} that the kernel refused with EACCES",
        lambda: any(
            tel_audit_field(record, "exit", "-13") and tel_audit_field(record, "uid", uid)
            for record in tel_audit_syscalls("credstore", "cat")[seen:]
        ),
    )


machine.succeed("cat /run/secrets/network-dns-1 >/dev/null")
tel_credstore_read_recorded("nobody")
tel_credstore_reads = tel_audit_syscalls("credstore", "cat")
assert any(tel_audit_field(record, "uid", "65534") for record in tel_credstore_reads), "the credstore record is not of nobody"
assert not any(tel_audit_field(record, "uid", "0") for record in tel_credstore_reads), "a read by root wrote a credstore record"

tel_excluded = ["NETFILTER_CFG", "ANOM_PROMISCUOUS", "BPF"]
tel_before = {record_type: tel_audit_count(record_type) for record_type in tel_excluded}
machine.succeed("iptables -N tel-probe && iptables -X tel-probe")
machine.succeed("ip link set lo promisc on && ip link set lo promisc off")
machine.succeed("systemd-run --wait -p IPAddressDeny=any true")
tel_credstore_read_recorded("nobody")
for tel_type in tel_excluded:
    assert tel_audit_count(tel_type) == tel_before[tel_type], f"the journal got {tel_type} records of system processes"
