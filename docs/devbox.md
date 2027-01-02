# devbox

- [What it is](#what-it-is)
- [Disk and boot](#disk-and-boot)
- [Access](#access)
- [Install](#install)
- [Network and secrets](#network-and-secrets)
- [Telemetry](#telemetry)
- [AWS certificate](#aws-certificate)
- [Deploys](#deploys)
- [Web names](#web-names)
- [Rex](#rex)
- [Containers](#containers)
- [Agent runtime](#agent-runtime)
- [Enes's account](#eness-account)
- [Factory run user](#factory-run-user)
- [Update fixer](#update-fixer)
- [Threadsift](#threadsift)
- [OpenSEO](#openseo)
- [Android phone](#android-phone)
- [gastrodili uptime check](#gastrodili-uptime-check)
- [gastrodili host health check](#gastrodili-host-health-check)
- [gastrodili runners](#gastrodili-runners)
- [Streamed desktop](#streamed-desktop)
- [Memory and logs](#memory-and-logs)
- [Boot test in a VM](#boot-test-in-a-vm)
- [What no test covers](#what-no-test-covers)
- [Streamed desktop CPU](#streamed-desktop-cpu)

## What it is

devbox is Omer's dev box, a netcup KVM guest with one 2 TiB virtio disk.
It is the first host with `kind = "server"` in `machines/inventory.nix`: no
login session, no workstation module, and the kernel from nixpkgs. Its files are
`machines/devbox/` (`account.nix`, `configuration.nix`, `disk.nix`,
`enes.nix`, `hardware-configuration.nix`, `home.nix`, `openchamber.nix`,
`openseo.nix`, `rex.nix`, `services.nix`, `threadsift.nix`, the files of
[Factory run user](#factory-run-user) and [Update fixer](#update-fixer), the
`enes/` folder of [Enes's account](#eness-account) and the `threadsift/` folder
of Omer's Threadsift containers) and `nixosModules/server-access.nix`.
The host imports four more modules for its services: `tailnet-web.nix`,
`rootless-containers.nix`, `agent-runtime.nix` and `envfs.nix`. Its record sets
`features.streamedDesktop`, which turns on `nixosModules/streamed-desktop.nix`
([Streamed desktop](#streamed-desktop)).

The box installs `main` by itself ([Deploys](#deploys)), and the deploy rule of AGENTS.md
reaches it like the workstations.

## Disk and boot

`disk.nix` is a disko layout for `/dev/vda`, a GPT disk: a 1 MiB BIOS boot
partition (type EF02, which Limine's BIOS stage needs), an ESP of 4 GiB at
`/boot` (masks 0077 like the other hosts), and one ext4 root on the rest. The
ESP is 4 GiB as on the other hosts, because every kept generation stores a
kernel and an initrd on it. The firmware of a UEFI boot needs the ESP, so the
layout fits either firmware (`oruc.machine.biosDevice`), and only the BIOS boot
is tested.

The box boots through BIOS today, and the firmware setting stays. The record
sets `biosDevice = "/dev/vda"`, so Limine installs its BIOS stage on the disk
beside its EFI binary. The disk is meant to boot under UEFI too, but the VM
test boots it under BIOS only, so a UEFI boot is unverified. BIOS has no EFI
variables to write, so `configuration.nix` sets
`boot.loader.efi.canTouchEfiVariables = false`. Limine then installs the EFI
binary at the firmware fallback path only. Any host that can boot through BIOS
sets it the same way.

## Access

`nixosModules/tailscale.nix` enables Tailscale on every host and keeps the
firewall closed except for tailscale0 and Tailscale's UDP port. A check fails the
evaluation when a host opens a port or trusts another interface. A server also
drops ping. Rootful Docker on a workstation forwards a published port with its
own nftables rules, which `networking.firewall` does not filter, so
`nixosModules/docker.nix` binds a published port to 127.0.0.1 unless the
container names an address, as `-p 0.0.0.0:8080:80` does. `ip` sets that for
the default bridge and `default-network-opts` for each user-defined network,
such as a Compose project's, made after the setting. A network made before it
keeps 0.0.0.0 until `docker compose down` or `docker network rm` removes it.

`nixosModules/server-access.nix` adds these to a server:

- Tailscale with its own SSH server (`--ssh`), an exit node, and IP forwarding
  (`useRoutingFeatures = "server"`).
- The machine's user as Tailscale's operator (`--operator`), so omer runs
  `tailscale serve`, `tailscale set` and `tailscale up` without root. Every process of
  omer can therefore change this node's Tailscale settings. `show`
  ([agent-tools README](../pkgs/agent-tools/README.md#read-remote-files)) uses it to
  publish a file, a folder or a local port as an https link on a port from 8900 to 8999.
- Tailscale MagicDNS (`--accept-dns=true`): tailscaled gives systemd-resolved the
  tailnet's names on `tailscale0`. The tailnet's DNS settings name NextDNS as the
  global nameserver with "Override DNS servers" on, so `tailscale0` is the
  default route of every lookup and public names reach NextDNS
  ([DNS design](home-network.md#dns-design)); the resolvers of the public
  network file ([Network and secrets](#network-and-secrets)) answer only while
  Tailscale's DNS is inactive on devbox.
- OpenSSH on port 2222, on every address, as the workstations run it with
  `openFirewall = false` (`nixosModules/ssh.nix`). The firewall drops port 2222
  on the public interface and accepts everything on tailscale0, so only the
  tailnet reaches sshd. Port 22 on the tailnet address belongs to Tailscale SSH.
- Root logs in by key, and only with the three keys in the module (Omer's shared
  key, the box's own key and the co-admin's) and the key of Enes's iPhone
  (`machines/devbox/enes.nix`). omer logs in with Omer's shared
  key. sshd also reads `~/.ssh/authorized_keys`, which omer does not have, so
  the Grok bots' key in Infisical `/risoluto-fleet` opens no OpenSSH login
  here. Tailscale SSH on port 22 does let the bots' tailnet device
  (`grokbot-user-…`) in as omer, with the tailnet's other member devices,
  because the tailnet policy, kept in the Tailscale admin console and not in
  this repository, admits them (both checked 2026-11-18).
  `AllowUsers` lists root, omer and enes ([Enes's account](#eness-account)).

## Install

sops-nix decrypts `devbox.yaml` and the `devbox-*.yaml` files of the box's
snapshot ([Private secrets snapshot](../secrets-snapshot/README.md)) while the
system activates, with the box's keys. The first boot needs those keys in
place, because the network file and both password hashes come from them.
`devbox.yaml` holds the network settings, and `devbox-services.yaml` the
Tailscale login that Rex admits and the Infisical Agent's client id and project
id. Every other file holds one secret and has its name: the password hashes of
root and omer, the Cloudflare token for the certificates (`devbox-acme.yaml`),
the OpenChamber and OpenCode server passwords, Ovis's token
(`devbox-herdr-web-token.yaml`), the Infisical Agent's client secret, and the
secrets of Threadsift (`devbox-threadsift-*.yaml`).
`machines/devbox/services.nix` and `machines/devbox/configuration.nix` declare
them. A change to any of them is made in the private folder and delivered
([Delivery](../secrets-snapshot/README.md#delivery)); `scripts/check-secrets.sh`
on the box then decrypts the staged files with the box's keys.
An install that makes new host keys boots with no address, no password and no
certificates. For a reinstall, keep the running box's own
`/etc/ssh/ssh_host_ed25519_key`: copy it to the new install before the first
boot, for example with `nixos-anywhere --copy-host-keys`, and check that
`nix run nixpkgs#ssh-to-age -- < ssh_host_ed25519_key.pub` prints the same key
as on the running box. The install also needs an age identity that the box's files name and the
box's bundle, and `nixos-anywhere` passes neither:
partition from a NixOS installer with
`machines/devbox/disk.nix`, mount the disk at `/mnt`, and continue with
[A new host key](install-nixos-latitude.md#a-new-host-key) and
`scripts/install-host.sh devbox`. `nixosModules/common.nix` lists the other hosts' keys in
`programs.ssh.knownHosts`; devbox's key is not in it, and adding it would change
every host's system. `scripts/check-secrets.sh` without an argument checks
the sops files; with a file argument it compares only the main file.

## Network and secrets

`devbox.yaml` is the box's main sops file. Its recipients are in the private
folder's `policy.json`, as for the other hosts. Edit it there and deliver it as
[Secrets](nixos-rog.md#secrets) describes. It holds the
public network: the IPv4 address with its prefix, the IPv4 gateway, the IPv6
address with its prefix, and three resolvers. The password hashes of root and
omer are in `devbox-root-password-hash.yaml` and `devbox-omer-password-hash.yaml`
(`neededForUsers`, so they exist before the users do). Passwords change only in
those two files, because `users.mutableUsers` is false and a `passwd` on the box
is lost at the next activation.

`configuration.nix` renders those values into a systemd-networkd `.network` file
with `sops.templates`, so no address is in this public repository. sops-nix
renders it while the system activates, which on a boot runs before systemd
starts networkd. A switch that changes the file restarts networkd. The IPv4
gateway is on-link (`GatewayOnLink`), the IPv6 gateway is `fe80::1`, and router
advertisements are off.

## Telemetry

`nixosModules/telemetry.nix` is for every server. `oruc.telemetry.enable` turns
it on, and the host passes its environment name and the endpoint
(`configuration.nix` does this for this box, with the environment `dev`, one of the
four names in Status Lantern's `docs/naming.md`, Environments).
The host name defaults to `networking.hostName`. The module holds no host value.

It runs one OpenTelemetry collector, the contrib build, as
`opentelemetry-collector.service`, plus `auditd`. The collector exports metrics
over gRPC to the central endpoint (SigNoz) without TLS (`insecure = true`),
because the gateway's receiver has none and WireGuard encrypts the traffic
between the tailnet nodes. Status Lantern's tailnet policy opens the gateway's
`tcp:4317` to this box through the grant from `tag://personal/infra-agent`
(Status Lantern `docs/observability.md`, Paths). The collector keeps its queue
under `/var/lib/opentelemetry-collector`. The exporter's queue holds at most
256 MiB on disk (`queue_size`, by bytes), so a restart or an outage loses
nothing that fits in it and in the retry window. While the export fails, a full
queue drops new records.

- **Metrics** every 60 s: CPU, disk, filesystem, load, memory, network (without
  `veth`, `br-` and `docker` interfaces), paging, processes and system, the
  collector's own metrics, and the `/tmp` mount when `filesystemMounts` names
  it. `/tmp` was not a mount on the Debian box (observed on 2026-10-27), so
  the Debian collector reported nothing for it. The VM test runs that
  receiver but does not check its output.
- **Certificates** every hour: `tlscheck.time_left` for each file in
  `certificates`. This box lists its IAM Roles Anywhere certificate,
  `~/.aws/rolesanywhere/leaf.pem` of omer, which the AWS profile
  `statuslantern` signs with. Status Lantern's SigNoz rule `devbox AWS
  certificate expiring or missing` (`signoz/rules/devbox-certificate.json` in
  that repository) posts to Slack when the certificate has under 30 days left
  or its metric is missing for 2 hours, with the renewal steps of [AWS
  certificate](#aws-certificate). systemd
  hands the collector a copy of each file (`LoadCredential`, with an empty
  `SetCredential` default), so a missing file only makes that receiver
  report a scrape error. `opentelemetry-collector-certificates.path` reloads
  the copies when a file changes, such as at a renewal, without a restart
  (`RefreshOnReload=credentials`). The VM test checks that the metric of its
  own test certificate reaches the sink.
- **OTLP** on `127.0.0.1:4318` (HTTP) for the metrics of host processes. Every
  metric carries `host.id`, `host.name` and `deployment.environment.name`.
- **Logs** do not leave the box. The module has no log pipeline, so the sshd
  lines, the audit records and every unit's lines stay in the journal, where
  `journalctl` reads them.
- The endpoint is a public DNS name that resolves to a tailnet address, so it
  answers only on the tailnet. It is a plain option and no secret.

The module also sets sshd's `LogLevel` to `VERBOSE`, which is what the Debian
box logged at. `Accepted publickey` carries the key's fingerprint at the default
level too.

**Audit rules** are in `security.audit.rules`. They keep the keys of the Debian
box, ported to NixOS paths:

| Key | Watches |
| --- | --- |
| `unit-change` | `/etc/systemd` |
| `sudo-change` | `/etc/sudoers` |
| `ssh-config` | `/etc/ssh` |
| `audit-config` | `/etc/audit` |
| `identity` | `/etc/passwd`, `/etc/shadow`, `/etc/group` |
| `etc-change` | `/etc`, by a login session only |
| `sudo-exec` | execution of the store `sudo` binary, which `/run/wrappers/bin/sudo` and `sudoedit` start |
| `credstore` | `/run/secrets.d` (sops-nix): writes, and reads by a user other than root |

The Debian watches of `/usr/lib/systemd/system`, `/etc/sudoers.d`,
`/etc/credstore.encrypted` and `/var/lib/systemd/credential.secret` are gone.
The first three paths do not exist on NixOS, and the fourth exists only after
something uses `systemd-creds` with the host key. A rule whose path does not
exist fails to load and stops the rules after it. A file
created in `/etc/sudoers.d` still logs as `etc-change`. The first matching rule
decides, so the specific rules come first and the three excludes (network,
promiscuous mode and BPF records of processes with no login session) come last.
The `sudo-exec` rule watches the store binary instead of the wrapper, because
each switch recreates `/run/wrappers` and the kernel drops a watch whose path
goes away.

The audit records reach the journal through auditd's syslog plugin
(`SYSLOG_IDENTIFIER=audisp-syslog`), and `systemd-journald-audit.socket` is off.

The Debian box ran two collectors; NixOS runs one. Health checks and
self-metrics use `127.0.0.1:13133` and `127.0.0.1:8888`.

The boot test covers it in `ci/server-boot/checks/10-telemetry.py`. Its module
`ci/server-boot/modules/telemetry.nix` points the collector at a second
collector on loopback (a sink that writes files). The check restarts
`suid-sgid-wrappers` and checks that the `sudo-exec` rule stays, that auditd
loads the rules, that sshd logs at `VERBOSE`, that the sink gets the host
metrics and the test certificate's `tlscheck.time_left`, that a journal line
with the audit identifier is not in the sink's log file 15 seconds later, and
that the collector's journal has no line at level `error`, `dpanic`, `panic` or
`fatal`, no `panic:`, `fatal error:` or `Error:` line, and at least one line at
level `debug`, `info` or `warn`, and that systemd never restarted the
collector. It reads the level and not the word `error`, because the collector
logs a retried export at level `info` with the text "error reading from
server". The check then reads the audit records with `journalctl -b -t
audisp-syslog -o cat` and checks that a `sudo` run by omer over ssh writes a
`sudo-exec` record and an `etc-change` record, both with omer's `auid`, that a
read attempt on a secret by `nobody` (denied, `exit=-13`) writes a `credstore`
record and a read by root writes none, and that the journal gains no
`NETFILTER_CFG`, `ANOM_PROMISCUOUS` or `BPF` record when root's test shell
changes the firewall, sets promiscuous mode and starts a unit with an IP deny
list. It reads only the lines that `audisp-syslog` itself wrote (`_COMM`),
joins them, and splits them again where each record starts
(`type=... msg=audit(`), because `audisp-syslog` can write one record as two
journal lines, cut inside `msg=audit(...)`. Journald drops the space at the end
of a line, so the check also finds a field that a cut after a space glued to the
field before it. It does not prove the real endpoint or delivery to SigNoz.

## AWS certificate

The AWS profile `statuslantern` signs with the IAM Roles Anywhere certificate
`~/.aws/rolesanywhere/leaf.pem` of omer. The role `statuslantern-agent-devbox` trusts only
the CN `devbox` from the trust anchor `statuslantern-agent-ca`; `arns.env` in
the same folder holds the trust anchor and profile ARNs. The SigNoz rule
`devbox AWS certificate expiring or missing` ([Telemetry](#telemetry)) posts to
Slack 30 days before the certificate expires, or when its metric stops for 2
hours. enes holds a certificate of his own in the same folder of his home, with
the same CN and the OU `enes`. It ends on 2027-12-24 and no rule watches it, so
renew it together with omer's.

To renew one, first put the CA key into the account's folder. It lives as
`AWS_AGENT_CA_KEY` in the `operator` profile of Status Lantern's sops
(StatusLantern/statuslantern `docs/secrets.md`), which the age keys of Omer's PCs
and of both accounts on the box open. When the authority itself was replaced
(StatusLantern/statuslantern `docs/aws.md`), first write its new certificate to
`ca.pem` in the same folder. Run this from a `statuslantern` checkout on the
box, in the account whose certificate you renew:

```bash
(umask 077; secretspec get AWS_AGENT_CA_KEY --profile operator --reason "renew the devbox AWS certificate" > ~/.aws/rolesanywhere/ca.key)
```

Then run this in the same account. It stops at the first failed step, replaces
`leaf.key` and `leaf.pem` only after the new certificate is valid and matches
the new key, and deletes the CA key on every exit:

```bash
(
  set -euo pipefail
  umask 077
  cd ~/.aws/rolesanywhere
  trap 'rm -f ca.key ca.srl leaf.key.new leaf.pem.new' EXIT
  openssl ecparam -name prime256v1 -genkey -noout -out leaf.key.new
  openssl req -new -sha256 -key leaf.key.new -config leaf.cnf |
    openssl x509 -req -sha256 -days 365 -CA ca.pem -CAkey ca.key -CAcreateserial \
      -extfile leaf.cnf -extensions v3_leaf -out leaf.pem.new
  openssl x509 -noout -checkend 0 -in leaf.pem.new
  cmp <(openssl pkey -in leaf.key.new -pubout) <(openssl x509 -in leaf.pem.new -pubkey -noout)
  mv leaf.key.new leaf.key
  mv leaf.pem.new leaf.pem
)
aws sts get-caller-identity --profile statuslantern
```

After a renewal of omer's certificate, open SigNoz and check that
`tlscheck.time_left` for devbox rises within an hour, because the collector
reads the certificate once an hour and reloads it when the file changes.

## Deploys

The box installs `main` every hour with `system.autoUpgrade`, as the PCs do
([Updater](workstations.md#updater)), and reboots at night when the new `main`
changes the kernel, the initrd or the kernel modules. After that reboot,
`nixos-upgrade-accept.service` checks the new boot against the accepted system
([Updater](workstations.md#updater)). When sshd, the network or a unit the
accepted system ran fails, it makes the accepted system the boot default again,
holds the host and reboots into it once in the same night window. A system
that never reaches userspace leaves only the provider's console. [Deploy to a server](deploy.md#deploy-to-a-server) has the
reboot, the failure signal and the root login.

A deploy from nixos-desktop or nixos-rog logs in as root, not as omer, because
omer's sudo asks for a password (`deployLogin` in the machine record). The release
records are in `/root/.local/state/nixos-config-deploy/`.
The long-running agent units of omer are in `oruc.deploy.sessionIgnore` in
`configuration.nix`. deploy.sh's session check leaves them out of a deploy as
omer. A deploy as root, which is every deploy from another host, checks only
root's own services. The Threadsift units belong to the user `threadsift`, and
no deploy checks that user's services.

## Web names

`nixosModules/tailnet-web.nix` serves the names of `oruc.tailnetWeb.sites` with
Caddy, for the tailnet. The host lists omer's OpenChamber on 127.0.0.1:3000,
Ovis on 127.0.0.1:7317 and [OpenSEO](#openseo) on 127.0.0.1:3011, and enes's on 3001 and 7318
([Enes's account](#eness-account)). Each name has a public, DNS-only A
record to the tailnet address, kept outside this repository, so it resolves
everywhere and connects from the tailnet only.

- `security.acme` issues one Let's Encrypt certificate per name with the
  Cloudflare DNS-01 challenge. The token is `cloudflare-acme-dns-token` in
  `devbox-acme.yaml`, a second sops file of the box's snapshot. lego skips the
  check against the host's recursive resolvers
  (`--dns.propagation.disable-rns`), since the resolvers can keep answering
  NXDOMAIN for the challenge record until lego's time limit.
- Caddy listens on every address, with the NixOS module's own unit, so it needs
  no DNS and no tailnet address to start. The firewall opens no port on the
  public interface and trusts tailscale0 only, so the names answer from the
  tailnet alone; the boot test proves that a connection through the public
  interface is dropped.
- Every site removes the `Tailscale-User-Login` header. A proxied client
  could supply that header on a request Caddy forwards over loopback. The Debian Caddyfile stripped it on the herdr site only;
  nothing behind the openchamber site reads it, so stripping it there changes
  no behaviour. Responses stream (`flush_interval -1`), and `grace_period 10s`
  (the Debian Caddyfile's value) keeps open event streams from holding a
  restart until systemd's stop timeout. A Caddy failure shows only in the
  journal; a config error exits with
  status 1, which the NixOS module never restarts.
- The admin API is off, so a change restarts Caddy and does not reload it.
- Caddy is ordered after the order units (`acme-order-renew-*`). Every
  order that installs a new certificate restarts Caddy (the module sets
  `reloadServices`), and the orders after the first run at the same time. An
  order that has copied its files but not yet run its `chmod` leaves a
  certificate and key that Caddy cannot read, so a restart in that window made
  Caddy exit with status 1 and stay down. A VM test with a test CA that held
  each order's `chmod` showed that exit in each run without this ordering; no
  check guards the ordering now. A failed order shows as `activating`, not in
  `systemctl --failed`, because its unit restarts after 15 minutes, and it
  leaves the self-signed certificate in place. A restart stops Caddy at once, and
  its start waits for the orders that run, so Caddy starts once they are done.
  The cost is that Caddy waits for the orders at boot, which begin after
  `network-online.target`, and is down while the last orders of a renewal
  finish. A deploy that restarts Caddy while an order runs waits for that
  order too, and `deploy.sh` rolls back a switch that takes longer than its
  420 second timer.
- NixOS retries a failed issuance every 15 minutes; the Debian box's lego
  timer ran daily. A wrong token fails at Cloudflare before Let's Encrypt
  validates anything, so the retries do not reach its limit for failed
  validations.

## Rex

[Rex](https://www.superlogical.com/rex/docs/) is a terminal multiplexer whose
server keeps the sessions; its iPhone app and its `rex` command connect to that
server. `machines/devbox/rex.nix` runs Rex's login server
(`rex-login-server.service`, a root process) from the `rex` flake input, which
packages the vendor's prebuilt release of the `preview` channel. The login
server asks the host's tailscaled who is calling, and hands the connection to a
Rex server that runs as the account its accounts file gives that caller. It
starts that server when none runs.

- The address is `http://rex.risoluto.dev:7297`. The listener
  (`tailnet://:7297`) binds the box's tailnet addresses only and speaks plain
  HTTP, which Tailscale encrypts. `rex.risoluto.dev` has a public, DNS-only A
  record to the tailnet address, kept outside this repository like the
  [web names](#web-names). `http://devbox.<tailnet-name>.ts.net:7297` reaches
  the same listener.
- Rex has no password and no key of its own: the Tailscale login of the caller
  is the login. The accounts file admits one Tailscale login and one tag,
  `tag:desktop-relay`, both as omer. The sops
  template `rex-accounts.jsonc` renders it from `rex-owner-login` in
  `devbox-services.yaml`, so the login stays out of this repository,
  and a changed secret reloads the login server (`reloadUnits`), which closes
  the connections that lost their access. A tagged device never matches a
  person's login, so nixos-desktop, the only device with `tag:desktop-relay`,
  comes in through the `tailscale:tag:desktop-relay` principal, which admits
  every device that carries that tag. The tailnet policy, in the Tailscale
  admin console, grants that tag TCP 7297 on the box, with an `accept` test
  for it; Omer's own devices reach the port through the grant that lets
  members reach every device. A caller that the accounts file does not list
  gets `server refused the connection: <principal> is not in the account
  policy`
  ([Accounts File](https://www.superlogical.com/rex/docs/linux/login-server#accounts-file)).
- Rex is not one of the web names. A request that Caddy forwards comes from
  loopback, so Rex could not tell the callers apart, and the login server
  admits such a caller only to an account that lists `anonymous`.
- The accounts file guards the network listener, not the sessions. The Rex
  server of omer is omer's own, so every process that runs as omer reaches it
  through its Unix socket, and so does everyone who logs in as omer
  ([Access](#access)).
- A client needs the tailnet policy's access to TCP 7297 on the box and a login
  or tag that the accounts file lists. The login server refuses any other
  caller that reaches the port.
- The login server exits with `this host has no tailnet addresses` when it
  starts before Tailscale has an address. The unit therefore runs
  `tailscale wait` first (`ExecStartPre`), which blocks until the address is
  there, for at most the unit's start timeout (systemd's default, 90 s). When
  Tailscale has no address by then, the unit fails and systemd starts it again
  5 s later, and a deploy whose switch meets that failure rolls back.
- The input moves with the other inputs ([updates.md](updates.md#other-inputs)).
  A deploy with a new Rex restarts the login server; omer's Rex server keeps its
  old version until its sessions end
  ([How It Works](https://www.superlogical.com/rex/docs/linux/login-server#how-it-works)).
- Clients: Rex for iOS on a phone on the tailnet. The app refuses
  `http://rex.risoluto.dev:7297` with "Couldn't establish a secure connection"
  and sends no request, and connects with the box's own tailnet address,
  `http://devbox.<tailnet-name>.ts.net:7297` or `http://<tailnet-ip>:7297`
  (2026-12-03, when the login server admitted the phone as node `rex-iphone`).
  Rex has no Linux app in testing, so
  nixos-desktop, nixos-rog and omer on the box get the `rex` command from
  `home-manager/modules/rex.nix`: Rex's Home Manager module, shell completion
  generated from `rex completion`, and, on a host without the login server,
  `REX_SERVER` set to the address, so `rex ls` there lists the sessions on
  the box.
- Agents: `rex skill setup`, run once in each account, writes the skill
  `rex` and a `SessionStart` hook. By default the skill goes into
  `~/.claude/skills` and `~/.agents/skills` and the hook into
  `~/.claude/settings.json` and `~/.codex/hooks.json`; `CLAUDE_CONFIG_DIR`
  and `CODEX_HOME` name other folders, and `rex skill setup --dry-run` prints
  the paths in use. The hook
  tells an agent which Rex session and terminal it runs in. Codex skips the
  hook until `/hooks` approves it. `rex skill status` shows what is installed.

To check it, run `rex whoami` on nixos-rog, which prints the caller's login
(on nixos-desktop `tag:desktop-relay`),
`over tailscale via tailnet/login-server` and `acting as omer`, and on the box
`systemctl status rex-login-server` and `ss -Hltn 'sport = :7297'`, which must
list the tailnet addresses only. While a client is connected,
`rex client ls --all` as omer on the box names its login in the `principal`
column; without `--all` the list leaves out command-line clients.

## Containers

`nixosModules/rootless-containers.nix` gives omer rootless Docker and rootless
Podman. omer is in no docker group. The ranges in `/etc/subuid` and
`/etc/subgid` come from `machines/devbox/configuration.nix` for omer and from
`machines/devbox/threadsift.nix` for `threadsift`
([Threadsift](#threadsift), Run user).

- Docker is the NixOS `virtualisation.docker.rootless` unit. The socket is
  `$XDG_RUNTIME_DIR/docker.sock`, and `DOCKER_HOST` points at it in omer's
  shells. The daemon settings are the builder's garbage collection at 80 GB.
  RootlessKit must be 3.0.0 or later: with 2.x, a connection to a published
  port could make the kernel kill dockerd and its containers. Docker picks the host port of a published container from
  32768-60999, and RootlessKit binds it on the host, where an outbound
  connection could already hold it. So `net.ipv4.ip_local_port_range` of the
  host is 61000-65535, which leaves 4536 ports per destination address and
  port for outbound connections. That this suffices is a guess; `ss -Htn state
  established | wc -l` on the Debian box printed 15 on 2026-10-27. The Debian
  box instead narrowed Docker's range with a wrapper script. A port that a
  container publishes without an address listens on every address, so tailnet
  peers reach it, and the firewall blocks the public interface. If
  `docker.service` (a user unit) fails three times in 60 s it stays failed.
  The failure shows in `systemctl --user --failed` and in the journal.
  RootlessKit gives dockerd a copy of `/etc` from the daemon's start, whose
  `/etc/static` link points at that generation's `/etc`. When nix-gc removes
  that `/etc`, dockerd loses its `resolv.conf` and CA bundle, and every pull
  fails with `lookup ... on [::1]:53`. So the unit's `ExecStartPre` makes the
  GC root `~/.local/state/docker-rootless/etc` for that generation's `/etc`,
  which moves at the next start of the daemon. The root holds that `/etc`'s
  whole closure, 18.3 GiB on 2026-11-11 (`nix path-info -S`), of which only
  the paths later generations no longer share take extra disk. A failed or
  hung `nix-store` in that step (60 s limit) leaves the daemon starting
  without the root. A restart of `docker.service` stops every container,
  Amp orbs included; Amp starts an orb's container again at its next job.
- Podman has no daemon; the user unit `podman.socket` answers on
  `$XDG_RUNTIME_DIR/podman/podman.sock`. `threadsift-up.sh` reaches it with
  `DOCKER_HOST`, the docker CLI and its Compose plugin. `podman.service`, which
  the socket starts for each client, stops after 5 s without a request
  (`podman system service --time` default) and has no start limit
  (`StartLimitIntervalSec=0`), so a burst of failures does not block the next
  client's start. Its lines are not shipped.
- The Debian box's CI runners were retired, so its rootful Docker, sysbox and
  iocost were not ported.

## Agent runtime

`nixosModules/agent-runtime.nix` holds what the agents run against.

- Playwright runs the nixpkgs browsers. `home-manager/modules/playwright.nix`
  sets `PLAYWRIGHT_BROWSERS_PATH` and `PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS`
  for omer, and the desktops import it too, so the browsers follow nixpkgs and
  nothing is pinned. A project's npm Playwright version must match
  `playwright-driver` in nixpkgs, as the
  [NixOS wiki](https://wiki.nixos.org/wiki/Playwright) says. A Chromium that
  Playwright downloads itself does not run on NixOS, so the agents must not
  call `playwright install`. The same module points Puppeteer at the nixpkgs
  Chromium through `PUPPETEER_EXECUTABLE_PATH`.
- The Grok Build worker's computer use drives XFCE on Xvnc, and the Amp runner
  drives labwc. The module installs both desktops with their NixOS modules, and
  the tools they call (tigervnc, xdotool, X utilities, ffmpeg, ImageMagick,
  wlr-randr, Chromium; Home Manager gives omer bubblewrap). Those two sessions
  start on demand, and the box has no login manager; xrdp starts a desktop for
  each RDP login ([Streamed desktop](#streamed-desktop)). The Amp runner
  streams its desktop with waymote-streamd, a prebuilt binary it downloads to
  `~/.amp/bin/waymote`, which runs through nix-ld with the Wayland and
  xkbcommon libraries the module adds; the runner's journal says "Desktop
  sharing is unavailable" when one is missing. The XFCE module
  also turns on udisks2, accounts-daemon, gvfs, tumbler, colord, polkit and
  gnome-keyring. XFCE's screensaver is off, because it would lock the Grok Build
  worker's session; the Debian box had none installed (`dpkg-query` for
  xfce4-screensaver, light-locker and xscreensaver on 2026-10-28). The boot
  test shows that these tools exist, not that an XFCE or labwc session starts.
- One gnome-keyring daemon serves omer's Secret Service, on the user bus that
  agents use. The Grok Build worker's desktop runs XFCE on a D-Bus session bus of
  its own, and the keyring daemon that its autostart entry starts would take
  the keyring control socket in `$XDG_RUNTIME_DIR/keyring`; a daemon that D-Bus
  activation then starts for the user bus would find that socket, hand off to
  the desktop's daemon and exit, so `org.freedesktop.secrets` would get no
  owner on the user bus. Home Manager's `gnome-keyring.service` therefore
  starts the daemon on the user bus at login, and `grok-worker.service` wants
  it and starts after it, and starts anyway when it fails. Every desktop on a
  bus of its own (the Grok Build worker's, each RDP desktop, the Amp runner's
  labwc) then has no Secret Service: its daemon hands off to the user bus's
  daemon and exits, and a Secret Service call there finds no owner and waits
  out D-Bus's default method timeout of 25 s. A deploy does not restart the worker
  (`X-SwitchMethod = "keep-old"`). When the desktop's daemon still holds the
  socket, `gnome-keyring.service` hands off to it and stops as `inactive`, not
  `failed`, so the failed-unit list stays empty while `timeout 5 busctl --user
  call org.freedesktop.secrets /org/freedesktop/secrets
  org.freedesktop.DBus.Peer Ping` on the user bus exits 124. Then run
  `systemctl --user restart grok-worker.service`: it stops that daemon with
  the desktop and starts the user bus's daemon first.
- The module masks `xfce4-notifyd.service` in the user manager. Chromium asks
  the user bus for `org.freedesktop.Notifications` when it starts, so a
  headless Chromium makes D-Bus activation start the unit, which exits with
  "cannot open display", because the user manager has no display. XFCE's
  autostart entry for notifyd runs `systemctl --user start
  xfce4-notifyd.service` and runs the binary itself when that fails, so each
  desktop on a bus of its own still gets its notification daemon; that bus also
  runs the binary from the D-Bus service file, because it does not use systemd
  activation.
- `features.boxBrowser` is on in the host record, so the box browser's two user
  units exist; agents drive it with `box-browser` from agent-tools
  ([box-browser.md](box-browser.md)).
- `features.grokBotBox` is on, so the Grok Bot app can run once for each of
  Omer's two accounts, each on a VNC display of its own. An app starts on its
  first use and stops after 30 minutes with no connection. Agents drive it with
  `box-browser --app`, and Omer opens it from a PC with `box-view --app`
  ([Grok Bot app](box-browser.md#grok-bot-app)).
- Home Manager gives omer the common layer and `home.nix`, which adds the
  Claude account tools of `pkgs/claude-tools` with their usage timer, and
  `claude-tools-limit-switch.timer` (next bullet).
- `claude-tools-limit-switch.timer` runs `claude-tools limit-switch scan` of
  `pkgs/claude-tools` every minute. The scanner follows the
  [managed recovery rules](../pkgs/claude-tools/README.md#limit-switch).
  Read `journalctl --user -u claude-tools-limit-switch.service` and
  `~/.local/state/claude-tools/limit-switch/default/events.log`.
- `update-fixer.timer` starts an agent that fixes what holds back an input of
  the `update` workflow, as a user of its own, and lands its commit
  ([Update fixer](#update-fixer)).
- `remote-control.nix` runs one `claude remote-control --spawn worktree` server
  for each folder in its `repos` list (gastrodili and nixos-config), as the user
  services `claude-remote-control-<repo>.service`. Through them a project on
  claude.ai, or the Claude app, starts a thread on the box while both PCs are
  off. The servers use omer's default Claude login (`~/.claude`, the `own-team`
  account), and only that account reaches them. Each thread runs as `omer` in a
  worktree of its own under `~/Desktop/workspace/worktrees/<repo>/`. The folder
  limits where a thread starts, not what it reaches: whoever controls that
  Claude account has omer's files and logins, so stop the servers with
  `systemctl --user stop 'claude-remote-control-*'` when the account may be
  compromised. To serve another folder, run `claude` in it once and trust it,
  then add it to `repos`. The units set `CLAUDE_CODE_EXPERIMENTAL_CODE_MODE=0`,
  because Remote Control does not work in Code Mode. A deploy leaves a running
  server alone (`X-SwitchMethod = "keep-old"`), so a new Claude Code version
  starts at its next restart. `systemctl --user restart` sends SIGINT: the server
  disconnects its threads, removes their clean worktrees, keeps those with
  uncommitted changes or commits, and connects the threads again after the start,
  each in its worktree. A crash can interrupt a thread.
  `checkout-pull.timer` pulls `main` into the served checkouts every hour,
  because a new thread starts from the local `main`; `agents-pull` does it for
  nixos-config. It only fast-forwards, and a checkout on another branch or with
  a conflicting change fails the run and leaves the failure marker below.
  Known limits:
  - After a network outage of several minutes a server can come back without
    its old threads
    ([claude-code#114050](https://github.com/anthropics/claude-code/issues/114050)).
    New threads work.
  - Users report that a project fails to start about a fifth thread on a
    computer, with "The connection to your device failed"
    ([claude-code#116679](https://github.com/anthropics/claude-code/issues/116679)).
    Ask the project to stop remote control in finished threads.
  - The daily `worktree-sweep` removes a thread's worktree after a day when it
    is clean and merged. Start a new thread then.
- `home.nix` also installs the agents' CLIs (`home-manager/modules/agent-cli.nix`,
  which brings worktrunk and the daily `worktree-sweep.timer` of
  [Claude Code and Codex setup](nixos-rog.md#claude-code-and-codex-setup),
  and the box's own list) and runs Omer's agent services as user services of
  omer: OpenChamber (`pkgs/openchamber-web.nix`, 127.0.0.1:3000), Ovis
  (`pkgs/ovis.nix`, 127.0.0.1:7317), the default Core session, the
  Amp runner, the Amp orb provider and the Grok Build worker. An update by hand
  moves those packages like the others ([updates.md](updates.md#apps)). A
  deploy leaves a running OpenChamber, Amp runner, Amp orb
  provider and Grok Build worker alone (`X-SwitchMethod = "keep-old"`), so the new
  version starts at their next restart; `openchamber-refresh.timer` below
  makes that restart for OpenChamber. Their secrets, except the orb
  provider's token and OpenChamber's provider keys below, come from
  `services.nix`; after a secret changes, restart the user service, because
  sops-nix restarts only system units.
  `configuration.nix` writes Amp's `/etc/ampcode/managed-settings.json`, which
  Amp reads above its user settings. It sets `amp.remoteThreadCreation.enabled`,
  so ampcode.com can open threads on the box, and `amp.updates.mode` to
  `auto`, which overrides the `"disabled"` in omer's
  `~/.config/amp/settings.json`. The Amp runner and the orb provider run
  Amp's own build of the CLI, `~/.amp/bin/amp`, first on their PATH, instead
  of the Nix one, because Amp's own build updates itself. The runner installs
  a new release within about an hour and restarts into it once no thread runs
  on it, at most once every 12 hours
  ([Keep a Runner Updated](https://ampcode.com/docs/cli/runners)); on
  2026-11-11 an older build logged "Updated to ...; restarting to apply (0
  threads running)" 6 s after its start. The provider logged "Update
  installed; restarting once no job is running" and restarted the same way.
  Amp relaunches only when the `amp` first on PATH is the build it installed,
  so both units put `~/.amp/bin` first. Each unit's `ExecStartPre` runs
  `machines/devbox/amp-install.sh`, which downloads the newest release when
  `~/.amp/bin/amp --version` fails and checks it against Amp's SHA-256. That
  build is not pinned: a Nix rollback does not move it back, and
  `rm ~/.amp/bin/amp` fetches the newest release again, not an older one. The
  Nix `amp` on omer's PATH sets `AMP_SKIP_UPDATE_CHECK` and moves with the
  llm-agents input. The runner serves its working directory
  `~/Desktop/workspace`, where a thread starts when its request names no
  directory. `--discover-dirs` adds every Git checkout up to two levels under
  it, and every worktree of those checkouts that sits beneath it. The runner
  watches the filesystem, so a new clone or worktree shows up in Amp's
  directory picker at once. `~/Desktop/workspace` is not a Git checkout, so a
  thread started there has no Changes tab; pick a repository in the picker, or
  pass `--runner-dir` with the path of a served checkout to `amp --executor
  runner:devbox`. Amp's New Directory and New Project create their folder in
  `~/Desktop/workspace`, and New Worktree puts the worktree beside its
  repository, in the same parent folder, as `<repo>-<name>`, outside the
  `worktrees/` layout. Threads get the Terminal, Desktop and Portal tabs
  (`--remote-control-terminal`, `--desktop`, `--remote-control-portals`).
  `--share` lets every Amp workspace member run commands as `omer`, with
  access to his files and logins. Runner portals stay within the workspace
  ([Runners](https://ampcode.com/docs/cli/runners)). `amp --help` does not
  list `--remote-control-portals`, but on 2026-11-11 `~/.amp/bin/amp --no-tui
  --runner-id probe --no-serve-cwd --remote-control-portals` started a runner,
  and an unknown flag exited with `unknown option`. The probe passes
  `--no-serve-cwd` so that it serves no directory and never registers with
  Amp; the unit leaves the flag out so that it serves its working directory. A
  changed flag reaches the running runner only after `systemctl --user restart
  amp-runner`, because a deploy keeps the old unit and Amp's self-update
  restart keeps the old flags.
  `amp-orb-provider.service` runs `amp orb provider` for Omer's personal orb
  provider `devbox`, the default orb for his new threads (Amp's Settings >
  Orbs). For each job it runs `machines/devbox/amp-orb-dispatch.sh`, which
  keeps each orb as a rootless Docker container named after the thread's orb
  ID (`amp-<thread id>`). Spawn and the daily `amp-orb-refresh` user timer
  fetch the approved linux/amd64 digest if absent. Amp republishes `latest`
  several times a day, so a changed upstream digest only logs a warning and
  keeps the pin; a failed fetch or a manifest without linux/amd64 fails the
  unit. To move the pin, read `journalctl --user -u amp-orb-refresh -p warning`,
  verify the candidate in isolation against the official Node release, then
  review `digest` and `node_sha` together in the script.
  A different Node hash also blocks existing orbs, so plan their individual
  upgrades before rotating it. The dispatcher checks `/usr/local/bin/node`
  before starting a container or saving a snapshot. On failure, preserve the
  stopped container and inspect it with its owner. A pause stops the
  container, so the orb's running processes, such as its Terminal and Desktop,
  end, and its files stay. When Amp asks for a project snapshot, the pause
  also commits the container as an image under that ID. New threads use it
  only if its layers extend the pinned base and its Node label matches.
  Otherwise they start from the pinned base. A thread's deletion removes its container but not
  the project's snapshot images, so remove those with `docker rmi` when
  `docker images` shows them piling up. Each container is limited to 4 CPUs and
  8 GB, with no swap of its own, so one orb cannot take this 16 CPU, 62 GB host
  from the runner and the OS. A container made before that limit gets it at its
  next spawn. `amp
  orb provider create devbox` stored the provider's token in
  `~/.local/share/amp/secrets.json`, where the provider reads it; run it again
  to get a new token. The unit runs the dispatch script through omer's
  profile, so a job always runs the current version, even while the provider
  itself keeps its old version after a deploy. The provider and dispatch log
  is `journalctl --user -u amp-orb-provider`. OpenChamber and OpenCode keep
  their own settings files, which they write themselves; nothing copies them
  elsewhere, so a reinstall starts them from their defaults.
  `openchamber.service` also reads `%t/infisical-agent/openchamber.env`, the
  Infisical folder `/harness/openchamber` as the Infisical Agent below writes
  it, so each record there is an environment variable of OpenChamber and of
  the OpenCode server it starts. The folder holds provider keys, such as
  `EXPLABS_API_KEY`, which an OpenCode provider names in the `env` list of
  its entry in OpenCode's own settings file. The unit reads the sops file
  after it, so a record named like one of the two passwords changes nothing.
  A value is one line without a quote or a backslash, because systemd would
  rewrite it. The unit wants the agent and starts after it, and starts without
  the file when the agent has not written it. systemd reads the file only when
  the unit starts, so a new or changed record reaches OpenCode at the next
  restart, which `openchamber-refresh.timer` below makes.
- `openchamber-refresh.timer` restarts OpenChamber into its installed version
  and environment. Every 10 minutes `machines/devbox/openchamber-refresh.sh`
  checks whether OpenChamber runs a store path other than its unit's, its
  OpenCode server one other than `.opencode2-wrapped`, the program that the
  wrapper named in `/etc/openchamber/policy.json` starts, or that server lacks a
  record of `%t/infisical-agent/openchamber.env` or holds another value for it. That
  comparison leaves out a name the run's own environment holds, which covers
  the sops file's two passwords, and a run that cannot read the file says so
  and skips the comparison. It
  restarts `openchamber.service` only when OpenCode's `/api/session/active`
  lists no session and no process in the unit has a terminal, which covers
  OpenChamber's terminal panes. It waits while OpenChamber reports its OpenCode
  server as not ready. The unit fails when OpenChamber or OpenCode does not
  answer as expected, and when OpenCode runs outside `openchamber.service`, as
  it does with OpenChamber's "Use shared OpenCode service" setting on, because
  a restart of the unit would not update it; keep that setting off. The check
  and the restart are not atomic, so a prompt sent in the second between them
  is cut off. A restart drops the clients'
  connections, which reconnect. `journalctl --user -u openchamber-refresh`
  shows each check. The policy file pins OpenChamber's OpenCode to omer's
  profile (`opencodeBinary`), so OpenChamber runs the same `opencode` as a
  shell, instead of the OpenCode server that its npm package bundles, and
  reports an OpenCode update as unsupported, because the update would install
  a copy in `~/.opencode/bin` that Nix never moves.
- OpenCode's background service is off on this host: each activation sets
  `disabled` in `~/.config/opencode/service.json`
  (`home.activation.opencodeServiceOff`), so `opencode models` or `opencode` in
  a shell starts a private server that ends with the command. The background
  server reads the same database as OpenChamber's OpenCode, and at its start it
  continues every chat without a finished reply, so a chat that OpenChamber was
  running ran twice. `opencode service start` and `opencode pair` start that
  server despite the setting, so run neither here; `opencode service stop` ends it.
- `vibe-proxy.service` runs [vibe-proxy](https://github.com/pinion05/vibe-proxy)
  (`pkgs/vibe-proxy.nix`, a commit of our fork for now, [Apps](updates.md#apps))
  on 127.0.0.1:8788. It forwards each request to
  `api.mistral.ai`, which the unit names in `VIBE_PROXY_UPSTREAM`, and gives a
  chat request the Vibe CLI's `User-Agent` and `metadata`,
  `call_source = "vibe_code"` included. OpenCode reaches it through the
  provider `vibe-proxy` in its own settings file, which uses the package
  `@opencode/ai/providers/openai-compatible`, the `baseURL`
  `http://127.0.0.1:8788/openai/v1` and an `env` list that names
  `MISTRAL_VIBE_API_KEY`, a record of `/harness/openchamber`. So OpenCode
  sends the key, and the proxy never adds one, because the unit points its key
  file at `/dev/null` (`VIBE_PROXY_KEY_FILE`). The provider's
  `discovery` entry (`{"format": "openai"}`) makes OpenCode read Mistral's model
  list through the proxy every 10 minutes, so a new model shows up in OpenCode and
  OpenChamber by itself, with its limits and reasoning levels from models.dev. An
  entry under `models` overrides what discovery finds, and stays in the list after
  Mistral retires the model, until someone deletes the entry. Mistral's list also
  holds aliases and models that do not chat, such as OCR and speech; an entry with
  `"disabled": true` hides each of those, and a new one needs the same. The unit runs `vibe-proxy run`
  and the binary is not on omer's PATH, because every other command of the
  proxy acts outside Nix: it writes a unit, the binary, the key file or the
  agents' settings files. `journalctl --user -u vibe-proxy` shows a line for a
  request, with its method, path, status and whether the metadata went in
  (`injected=1`), but not for every request: one leaves no line when the
  connection to upstream fails, or when the client closes its connection
  before the proxy's last write. Three requests from `opencode run` left two
  lines on 2026-12-03. Mistral's
  [billing page](https://docs.mistral.ai/admin/billing-usage/subscriptions)
  counts usage through non-Mistral products toward the API allowance, and
  which allowance a request through the proxy draws from is not measured, so
  keep pay-as-you-go off on the account. A deploy that changes the unit
  restarts the proxy and cuts the Mistral answers that stream through it. To
  remove the proxy, delete the unit and the package, the provider in
  OpenCode's settings file and the Infisical record.
- `stay-green.timer` starts a run every 4 minutes around the clock. A run keeps
  Omer's Teams status Available on weekdays from 09:00 to 18:00 Istanbul time
  with `pkgs/stay-green.nix`, built from the `stay-green` flake input, and does
  nothing outside that schedule. The sign-in is in `~/.local/state/stay-green`. A
  failed run usually means the sign-in expired or was revoked; sign in again
  from a workstation with `stay-green login devbox`. Read a run with
  `journalctl --user -u stay-green.service -n 20`.
- The Status Lantern factory's user units (`machines/devbox/home.nix`):
  `statuslantern-audit.timer` at 06:00 Istanbul, `statuslantern-factory-triage.timer`
  every 15 minutes, `statuslantern-factory-fixed.timer` every hour,
  `statuslantern-nightly.timer`,
  `statuslantern-gate-nightly.timer` at 03:17 UTC and
  `statuslantern-gate-stale.timer` at minute 47 of every hour, which start
  Status Lantern's `gate-night.yml` and `gate-reconcile.yml` with `gh workflow run`,
  `statuslantern-check-relay-watch.timer` every 10 minutes, which posts to
  Slack when the alert relay answers no webhook,
  and `statuslantern-factory-run.path`. The path starts a
  dispatcher that takes pending events as capacity opens. Each worker has a
  390-minute timeout. The triage unit runs Status Lantern's
  picker of Todo issues, which starts at most one run each time and holds at 3
  starts a UTC day. Its timer does not catch up after a boot. It
  runs inside `check-event`, so each run that reaches `check-event` queues one
  `check.run` record. These services write the failure marker below to
  `~/.local/state/<unit>/failed`, which each new shell prints until a run
  succeeds: the audit, the nightly run, `factory-run`, the triage unit and
  `factory-fixed`. SigNoz rules cover only part of these failures:
  - `audit-missed-run` fires when no `audit.run` log arrives.
  - `nightly-failed` fires when `nightly.run` reports the outcome `failed` or
    `held`, and `nightly-missed-run` when no `nightly.run` arrives.
  - `check-failed` fires when a triage run reports an outcome other than
    `success`.

  No rule fires on a triage timer that stops, because the picker has no
  missed-run rule, on a triage run whose `devenv shell` fails before
  `check-event` starts or whose record the gateway refuses, on a `factory-run`
  that fails without posting (an unhandled error, a timeout or a kill), or on
  a `factory-fixed` run that exits 1, so the marker shows those. If a worker
  fails, the dispatcher reports the failure when its remaining workers finish
  and the dispatcher exits. A founder's
  Stop and an error that the run posts to Linear end with exit 0 and clear the
  marker. Status Lantern's `docs/agents/factory.md` holds what each unit
  starts.
- `infisical-agent.service` (`machines/devbox/home.nix`) runs the
  [Infisical Agent](https://infisical.com/docs/integrations/platforms/infisical-agent)
  as omer, with the config that the sops template `infisical-agent.yaml` in
  `machines/devbox/services.nix` renders, so the project id stays out of this
  repository. It logs in with the machine identity's universal-auth client id
  and secret, keeps the access token in `$XDG_RUNTIME_DIR/infisical-agent/token`,
  and writes three folders as env files next to it,
  `/harness/openrouter-guardrail` as `openrouter-guardrail.env`,
  `/harness/openchamber` as `openchamber.env` and `/harness/openseo` as
  `openseo.env` (`harnessEnvFile` in
  `services.nix`), checking for changes every 5 minutes (the agent's default).
  The unit runs nixpkgs' `infisical` instead of `pkgs/infisical.nix`, so a new
  CLI release does not restart it.
  An empty folder gives an empty file. The config names these files relative
  to the unit's `WorkingDirectory`, which is that folder. The unit counts as
  started only once `openrouter-guardrail.env` holds a record
  (`ExecStartPost`, at most 60 s), so a unit ordered after it finds that
  file; `openchamber.env` is not part of that check, so a fault in its
  folder leaves the agent and the guardrail's file alone. The folder is mode 0700 and the files 0600
  (`RuntimeDirectoryMode`, `UMask`), and systemd deletes them when the unit
  stops. A change to the config restarts the unit (`X-Restart-Triggers`); a
  rotated client secret in sops needs `systemctl --user restart infisical-agent`.
  A one-off command reads a folder with that token, and must name the project,
  because a machine-identity token ignores `.infisical.json`:
  `INFISICAL_TOKEN=$(<"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/infisical-agent/token") infisical run
  --domain https://eu.infisical.com --projectId <project-id> --env secrets
  --path /harness/<folder> -- <command>`. Read the agent's log with
  `journalctl --user -u infisical-agent -n 20`.
- `openrouter-free-guardrail.timer` runs once a day
  (`home-manager/modules/openrouter-free-guardrail.nix`). A run reads OpenRouter's
  public model list, keeps the `:free` variants and `openrouter/free` whose
  prices are all 0 and that support structured outputs, and sets them as the
  allowed models of the `threadsift-free-only` guardrail through the management
  API, creating the guardrail when it is missing. It skips an alias such as
  `~z-ai/glm-latest:free`, because a policy takes only a model's fixed name and
  the model behind the alias has its own entry. OpenRouter refuses a whole policy
  when it does not know one of its models, so a run whose write is refused with
  `Invalid allowed_models: <models>` logs those models and writes the policy
  again without them. A run that fails before its write, or whose write
  OpenRouter refuses, leaves the stored list as it was. A write whose answer is
  lost leaves the outcome unknown until the next run reads the policy. A run
  refuses an empty list, because a guardrail with no allowed models allows every
  model, and it fails before any write when
  the account has no workspace or key it expects once (the workspace `default`
  and the key `threadsift-verify`) or two policies named `threadsift-free-only`.
  The update (a PUT) replaces only `allowed_models`. It sends back every other
  field of the policy's `config` that the API accepts when it writes a
  policy, such as `allowed_providers`, `enforce_zdr` or `ignored_models`, and
  the policy's members and opted-out lists, so a setting made in the
  OpenRouter dashboard survives. It adds `threadsift-verify` to the key
  assignment and removes no key, so a key added by hand stays assigned. The
  create call (a POST) is sent again only after such a refusal, because a retry
  after a server-side commit would create a second policy. The unit reads `OPENROUTER_MANAGEMENT_KEY`
  from `%t/infisical-agent/openrouter-guardrail.env`, which the Infisical Agent
  writes. It wants and starts after `infisical-agent.service`; a missing file
  leaves the key unset, and the script then fails with
  `OPENROUTER_MANAGEMENT_KEY is not set`. Each call times out after 30 s and retries for at most 60 s, so a
  run can take 33 calls of at most 90 s each (the 10 pages each of the
  workspace, key and policy lists, the model list, the policy read and the
  write) and one more write for each refusal, and the unit stops it after 1
  hour. `bash scripts/test-openrouter-free-guardrail.sh` runs the script against a
  stand-in for the API. A run that changes nothing logs
  `threadsift-free-only unchanged: <models>`; read a run with
  `journalctl --user -t openrouter-free-guardrail -n 20`, because journald
  can drop the unit fields from the last line of a process that exits at once,
  so `-u` missed the `updated` line of a run on 2026-11-07, and the unit sets
  `SyslogIdentifier=` to its name.
- The failure marker. Every unit built with
  `home-manager/modules/scheduled-unit.nix`, and each service that uses
  `failureMarker` in `machines/devbox/home.nix`, runs a marker command as
  `ExecStopPost=`, which systemd runs after every run with
  `$SERVICE_RESULT` set ([systemd.service(5)](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html)).
  The marker is `~/.local/state/<unit>/failed`. Any result except `success`
  writes it, including a non-zero exit, a kill by signal, a `TimeoutStartSec`
  stop, and a run without `openrouter-guardrail.env`. A
  successful run deletes it. Each new shell prints the marker's line until a
  run succeeds. A run that `systemctl --user stop` cuts short counts
  as a failure too (the result is `signal`).
- A run that a shutdown cuts short. `statuslantern-nightly` and
  `statuslantern-audit` use the marker's `rerun` form (`failure-marker.nix`):
  when a run ends without `success` while `systemctl is-system-running`
  prints `stopping`, the marker writes `~/.local/state/<unit>/rerun` instead
  of `failed`. Five minutes after the user manager starts again,
  `<unit>-rerun.timer` starts the unit once more and then deletes that file,
  so a night reboot that kills the nightly run restarts it after the boot. A
  run that succeeds deletes the file too.
  `statuslantern-factory-run` needs no rerun, because its run moves the event
  out of the inbox only at its end, and `statuslantern-factory-run.path`
  starts it again while the inbox holds an event.

## Enes's account

Enes, who runs Status Lantern with Omer, works on devbox as the Linux user
`enes` (uid 1101, `machines/devbox/enes.nix`), with a home, a Herdr Core, an
Ovis and an OpenChamber of his own account. Both accounts take their shell,
agent CLIs, instructions, skills and settings from the same modules:
`home-manager/common.nix`, `home-manager/modules/agents.nix` and
`machines/devbox/account.nix`. A change there reaches both. What only omer
runs, such as the Status Lantern factory and Amp's runner, stays in `home.nix`.

Enes has a separate tailnet and is not a member of Omer's (Omer, 2026-12-25).
Omer gives that tailnet access to devbox through Tailscale's declarative node
sharing. Like the rest of the tailnet policy, that is set in the Tailscale admin
console and not in this repository.
[nixos-hosts.md](../agents/reference/nixos-hosts.md#nixos-desktop) explains how
declarative node sharing works.

- **Login.** `ssh -p 2222 enes@devbox.<tailnet-name>.ts.net` with the key that
  `server-root-keys.nix` calls `co-admin`, or with the key of his iPhone. Both keys
  also open root on this host. omer's key does not open the account.
- **Root.** The account is in `wheel`. Its sudo password comes from
  `/var/lib/accounts/enes.password-hash`, which every activation reads again.
  Set or change it with `ssh -t -p 2222 root@devbox.<tailnet-name>.ts.net
  enes-sudo-password`, which asks for it and stores only the hash. Until then
  `sudo` refuses the account and root needs the SSH login above. The file is in
  no backup, so a reinstall needs the command again.
- **Web pages.** `https://herdr-enes.risoluto.dev` (Ovis, 127.0.0.1:7318) and
  `https://openchamber-enes.risoluto.dev` (OpenChamber, 127.0.0.1:3001). The
  first activation makes their passwords in `~/.local/state/web-logins`:
  `ovis-token`, and `OPENCHAMBER_UI_PASSWORD` in `openchamber.env`. To replace
  one, delete its file, run `sudo systemctl restart home-manager-enes` and
  restart the user service. The firewall lets only the owner of an Ovis, root
  and Caddy connect to its port.
- **Logins.** Every tool starts signed out. The account reads none of omer's
  secrets: it has no Infisical Agent, no `accounts.json` for `claude-tools`,
  and no Refero MCP server, whose key is omer's. `enes/instructions.md`, put
  ahead of `agents/shared/core.md`, tells the agents whose account this is.
- **Status Lantern hosts and AWS.** The account has an SSH key of its own,
  `enes@devbox`, which StatusLantern/statuslantern `nix/modules/base.nix` lets in
  as root on the hosts, and a copy of the read-only production key
  `~/.ssh/prod-ro`. It has its own AWS certificate too
  ([AWS certificate](#aws-certificate)), and a copy of the box's age key for
  Status Lantern's sops in `~/.config/sops/age/keys.txt`. A reinstall needs all
  four again.
- **Shared with omer.** The Nix store, Tailscale (whose operator is omer, so
  `show` and `tailscale serve` need root here), `/tmp/agents`, memory and CPU.
  The box browser, the Grok Bot app, Rex and the Android phone's adb server
  run for omer only, and the firewall keeps enes from the ports of the first,
  second and last (`oruc.ownerLoopbackPorts`). Unlike omer, enes is no trusted
  user of Nix, because that gives root without a password.
- **Updates.** A night reboot waits for the agents of both accounts:
  `reboot-work` probes each user of `oruc.autoUpgrade.agentUsers`, and the unit
  of [Update fixer](#update-fixer). An install
  without a reboot leaves the agents of both running, and the Core check, which
  runs once per user, refuses it while it would replace a Core that has work.

## Factory run user

The Status Lantern factory runs its agents as the user `sl-factory`
(`machines/devbox/configuration.nix`), so an agent that reads alert and audit
text holds none of omer's credentials. The user has its own group, a home with
mode 700, no `extraGroups` and no subordinate uid range, because it runs no
containers. `users.mutableUsers` is off, so the account comes only from this
repository. The user can still install packages with `nix profile install`,
because `nix.settings.allowed-users` is `*`. It is not in `trusted-users`.

- Packages: `devenv`, `git`, `jq`, `openssh`, Claude Code (`pkgs/claude-code.nix`),
  Codex (`pkgs/codex.nix`) and the Grok Build CLI (`pkgs/grok-build-cli.nix`),
  the same packages omer's profile takes, and from `pkgs/agent-tools`
  `codex-ask`, `wait-exit`, `sandbox-run`, `dryer`, `review-slices` and
  `removed-defs`, the commands the `code-reviewer` agent's definition calls,
  `claude-ask`, which the skill `model-consult` calls, and
  `path-claims`, `public-text-check` and `scratch-dir`, which
  `agents/shared/core.md` asks for. `public-text-check` finds only tokens
  there, because the user cannot read omer's list of private values.
  Codex is logged in, so the reviewer's second pass runs.
- Sudo: `omer` may run any command as `sl-factory` without a password. The rule
  gives no passwordless access as another user, and omer's wheel access still
  asks for his password. `sl-factory` cannot run `sudo` at all
  (`security.sudo.execWheelOnly`). `sudo -u sl-factory -i factory-pane
  <worktree> <account> <command> [args]` runs the command in a devenv
  shell in a factory worktree. `Defaults>sl-factory !use_pty` makes sudo share the
  caller's terminal for that run user only. A shell owned by omer waits for
  sudo so Core can identify its foreground process. Other sudo calls keep
  `use_pty`. A process of `sl-factory` that keeps the terminal
  open after its agent exits could read what omer types next in that pane, so
  `boot.kernel.sysctl."dev.tty.legacy_tiocsti"` is 0 explicitly, which stops it
  pushing keystrokes into omer's shell, and `factory-run` stops the agent's
  scope and closes its verified terminal when a run ends (Statuslantern
  `docs/agents/factory.md`, Run user). The boot check asserts the sysctl and the
  sudoers line.
- Claude Code configuration: `machines/devbox/factory-agent-files.nix`, with
  `run-user-agent-files.nix`, gives the user omer's Claude Code setup from the same sources as omer's Home Manager
  configuration. It links `settings.json`, `CLAUDE.md`, `rules`, `agents` and
  `skills` into `~/.claude` and into each account folder in its `accounts`
  list, and `shared`, `reference`, `hooks` and `infisical.md` into
  `~/.claude`. `settings.json` is `oruc.agents.claudeSettings`, the settings
  `home-manager/modules/agents.nix` writes for omer, without `statusLine` and
  without the `stop-sound.sh` and `rotate-on-limit` hooks, which belong to a
  desktop session. An evaluation assertion fails when no hook of omer runs one of
  those names any more, so a rename cannot slip a desktop hook through. `theme`
  is set, so a new account folder starts without the theme question.
  `CLAUDE_CODE_PLUGIN_DIRS` points at a store copy of `agents/claude/mods`,
  because the user cannot read omer's home. `skills` is `oruc.agents.claudeSkills`
  (`home-manager/modules/agent-skills/`), every skill omer's `~/.claude/skills`
  links, as store paths. The links point to read-only store paths, and tmpfiles
  puts a link back at the next boot or switch when a run replaces it. The
  settings keep omer's `enabledPlugins` and `extraKnownMarketplaces`, so Claude
  Code installs and updates those plugins from GitHub into each folder's
  writable `plugins` folder, where a run can also change them. An edit to these
  files reaches the user at devbox's next upgrade, unlike omer's live links
  (`agents/README.md`). `/tmp/agents` is mode 1733, owned by omer, with the
  default ACL `other::---`, so `sl-factory` can make its scratch folder there
  but cannot list the folder, and no folder that omer or `sl-factory` makes
  there is readable by the other users whatever their umask. Statuslantern's
  `factory-run` lands a fix only when the run's account folder holds
  `agents/code-reviewer.md` (`docs/agents/factory.md`). The boot check asserts
  that each entry is a store link, the settings without the desktop hooks, a run
  of `bash-guard.py` as the user, the commands, the scratch folder and that
  `sl-factory` cannot read a folder omer makes there.
- Logins: each account runs on a token from `claude setup-token`, stored in
  `~/.config/claude-tokens/<account>` (mode 600, in a folder of mode 700 that
  tmpfiles makes). The `factory-pane` launcher (below) exports it as
  `CLAUDE_CODE_OAUTH_TOKEN`. Claude Code 2.1.340's `setup-token` says such a
  token lasts a year and needs no refresh, while the five browser logins of
  `sl-factory` had refresh tokens that ended 3 to 26 days after the login
  (read from their `.credentials.json` metadata on 2026-12-09). The token
  cannot read the usage endpoint, so `factory-run` picks the account from
  omer's own cache, `claude-tools usage --order --cached`, because usage limits
  belong to the account, and skips an account without a usable token
  (Statuslantern `docs/agents/factory.md`, Run user).
- Lingering: `linger = true` keeps the user manager of `sl-factory` running
  without a login, because Statuslantern's `agent-start` runs each agent in its
  own user scope, `factory-agent-<agent name>.scope`, and stopping one scope
  leaves the other agents of the run user, such as the nightly agent, running.
  A running user manager also lets an agent start or enable user units outside
  its scope, which keep running across runs and reboots with the rights of
  `sl-factory` and behind the same network fence. Statuslantern's
  `docs/agents/factory.md`, Run user, records that residual. The boot check
  asserts `/var/lib/systemd/linger/sl-factory`.
- Network: `machines/devbox/run-user-fence.nix` adds the chain `sl-factory-out`
  for packets of `sl-factory`. It allows the resolvers `127.0.0.53` and
  `127.0.0.54` on port 53 and observability-1's tailnet address
  `100.127.140.73` on tcp 443, where `signoz.statuslantern.com` serves the
  SigNoz API. It rejects everything else sent out of `lo` and `tailscale0`,
  because omer's services on loopback, such as the box browser's DevTools, and
  the tailnet's SSH answer without a password. A process of `sl-factory` that
  needs another loopback port fails, so a new need adds an exception there.
  The fence assumes devbox uses no Tailscale exit node, so internet traffic
  leaves by `ens3`. It covers IP traffic only, so a Unix
  socket of omer, such as an X server's, needs its own access control.
  `machines/devbox/tailscale-socket.nix` gives tailscaled's socket one: only root,
  the group `wheel` and `gastrodili-health` can open the folder `/run/tailscale`.
  Add a service there that runs `tailscale` as another user. A reload
  never leaves `sl-factory` without the fence. The chain `sl-factory-out` and the
  owner-matched jump from `OUTPUT` stay in place, and `iptables-restore
  --noflush` and `ip6tables-restore --noflush` empty and refill the chain in one
  nf_tables commit, so a restore that fails keeps the old rules. A start adds
  the chain and the jump only when they are missing.
  `networking.firewall.extraStopCommands` is empty, so `systemctl stop firewall`
  keeps the fence as well. The boot check starts 64 loops of `sl-factory` that
  try port 2222, waits until they have written output, reloads the firewall three
  times and checks that the output grew across each reload, that no try got
  through, and after each reload the owner jump, the chain's two `REJECT` rules and
  `-A INPUT -j nixos-fw`. No test covers the first reload over a fence that an
  older configuration made on a live host; the `./deploy.sh devbox switch` after
  a change shows it.
- X displays: Xvnc of the box browser (`:20`) and the Grok Build worker's `Xtigervnc`
  (`nixosModules/agent-runtime.nix`) start with `-auth ~/.Xauthority`, so
  `sl-factory` cannot open them over the X socket. The `Xtigervnc` wrapper keeps
  one cookie in `~/.local/state/xtigervnc-cookie` and writes it for `:0` to `:9`,
  because the worker picks the display number itself. `grok-worker.service`
  sets `XAUTHORITY=%h/.Xauthority`, so its clients read the same file even when a
  desktop session puts another `XAUTHORITY` into the user manager's environment.
- `factory-pane` is a launcher that runs `<worktree>/nix/devenv/factory-pane.sh`
  from the statuslantern checkout, so that script changes with the repository.
  For an account other than `-`, it first exports the account's token as
  `CLAUDE_CODE_OAUTH_TOKEN` and refuses to start when the token file is missing,
  is no regular file or holds only white space, so an agent in a worktree at an
  older revision gets the token too, and a FIFO in its place cannot block the
  start. The script makes its mount namespace with slave propagation
  (`unshare --propagation slave`), so an agent session that is open across a
  switch receives the new envfs mount of `/usr/bin`
  (`nixosModules/envfs.nix`); in a private namespace every exec of `/bin/sh`
  fails with `ENOTCONN` once the switch has restarted that mount.
- The tokens, the clone and the SigNoz key of `sl-factory` are state, not
  configuration. Statuslantern's `docs/agents/factory.md`, Run user, lists them.

## Update fixer

`update-fixer.timer`, a user timer of omer, runs `update-fixer`
(`machines/devbox/update-fixer.sh`) every 15 minutes. It reads the open
`update-held` issues of nixos-config ([Update inputs](updates.md)) and starts one
agent for the first new warning. The agent runs as the user `update-fixer`
(`machines/devbox/update-fixer-agent.nix`) and only commits. The script, as omer,
checks the commit and pushes it.

- **Which warning.** `ci/update.sh` writes the line
  `<!-- update-held <kind> <input> <hash> -->`. The script takes the last one of an
  issue, only from the body or comments of the workflow's account or the
  repository's owner, only when the kind is `patch` (a patch no longer applies to
  the new input) or `eval` (a host does not evaluate with the new input), and only
  when the input is a root input of `flake.lock` and the hash has 16 hex digits.
  Each warning gets one run, `<issue>-<hash>`. An issue with a run that ended
  without a push or a `nothing to fix` result in the last 24 hours gets no new run,
  because each new upstream revision of the held input makes a new warning.
- **Brief.** It is made of `<kind>.md` and `land.md` from
  `machines/devbox/update-fixer-briefs/`. The agent reads the issue from
  `issue.md` in its folder, the post that holds the warning, because anyone can
  comment on the public issue. That post can end with the `## Triage` section of the
  `update` workflow, which the briefs tell the agent to check before it acts on it.
  The `patch` brief lets the agent write the patch again or delete it. When the
  named input moves cleanly but a move of every input still breaks the patch, the
  agent searches for the one input whose move alone breaks it and fixes that
  input's move instead, or ends with `RESULT: refused` when no single move breaks
  it. The `eval` brief lets it change only `flake.lock`, the input's `url` line in
  `flake.nix`, and the other `.nix` files that name the input outside `ci/`,
  `scripts/`, `.github/`, `agents/`, `tooling.nix` and
  `machines/devbox/update-fix*`. After one
  `code-reviewer` review on Opus 5.6 at `medium` effort, the agent commits the fix
  with the moved input in one commit, runs `devenv test` and reports
  `RESULT: ready`. Any other fix ends with a report and no push.
- **The agent's user.** It has no SSH key, no GitHub login, no Linux password and
  no `sudo`, and cannot read omer's home. Each run has the folder
  `/var/lib/update-fixer/runs/<issue>-<hash>/`, which is the agent's `HOME`: the
  brief, a clone of the public repository in `nixos-config`, the Claude Code files
  that `sl-factory` gets too (`run-user-agent-files.nix`), without plugins, and the
  output of Claude Code in `claude.log`.
- **Its unit.** The system unit `update-fixer-agent@<issue>-<hash>.service` runs
  `update-fixer-agent.sh`, which runs `claude -p` on Sonnet 5.6
  (`claude-sonnet-5-6`) at `high` effort in the devenv shell of the clone. Of the
  disk, only the run's folder and private `/tmp`, `/var/tmp` and `/dev/shm` are
  writable. `/home`, the rest of `/var/lib/update-fixer`, which holds the other
  runs and the tokens of every account, and all of `/run` except `current-system`
  and the resolver's files are hidden: the socket of `tailscaled` there connects
  whoever can open it to the tailnet past the firewall, and the D-Bus socket would let
  the agent start a user manager outside its unit. `/dev`, `/proc` and `/sys` keep
  their normal file permissions, and the unit sees no process but its own. The
  limits are those of a factory agent (32 GiB of memory, 8 GiB of swap, 4096
  tasks). The chain `update-fixer-out` keeps the user off loopback and the tailnet,
  except DNS, like `sl-factory-out` ([Factory run user](#factory-run-user));
  `run-user-fence.nix` writes both. A Nix build that uses the network runs as a Nix
  build user instead, and the chain `nix-build-out` of
  `nixosModules/gastrodili-runners.nix` keeps those off loopback and private
  networks, so an assertion refuses a devbox without `oruc.gastrodiliRunners`. A
  polkit rule lets omer start and stop this unit and `update-fixer-gate@` below
  without a password, and nothing else. A deploy leaves a running agent alone. A
  night reboot waits for it (`scripts/reboot-work.sh`), and no agent starts while a
  reboot or an update is under way.
- **What passes between the users.** omer may run any command as `update-fixer`
  without a password. The script uses that to write the brief and to read
  `report.md` (at most 8 KiB) and `commit.bundle` (at most 2 MiB), which
  `update-fixer-bundle.sh` makes when the unit stops, also at the deadline. A link,
  a folder or a file without read permission in their place counts as missing. The
  script never runs git in the clone: it fetches the bundle into omer's checkout,
  after a look at the bundle's first line and with git's object checks on, and
  refuses more than 16 MiB of new objects. Git, `update-fix-check` and the count of
  the tokens read what the agent wrote within 5 minutes and 2 GiB of memory each.
  So hooks and settings of the clone run as the agent alone.
- **Landing.** The script reads the report only after it stopped the unit and found
  no process of `update-fixer` left. It puts the one commit onto `main` without a
  checkout and runs `update-fix-check` (`machines/devbox/update-fix-check.sh`) on
  it, which reads from `main` and the issue what the run may change: one root input
  that moves to another revision of the same source, while the inputs below it keep
  their sources and refs and none is added, its `url` when it moves to a newer
  release tag, and the files of the kind above. A `patch` run may rewrite only
  the patch at which the issue's build log ends. When it deletes that patch, or
  `main` holds no copy of it because a `.nix` file fetches it, its overlay, the
  lines that name it in other `.nix` files, the entry of a deleted overlay in
  `ci/patches.nix`, the line of a skill patch in `SOURCES.md` and the guides in
  `docs/` that name a changed file may change too. Then `update-fix-source`
  (`machines/devbox/update-fix-source.sh`) checks each entry of `flake.lock` that
  `main` does not hold, those below the moved input too. GitHub must say that the
  revision is on the branch the input follows, or is its release, because GitHub
  serves a commit of a fork under the name of the repository too. A fresh download
  must have the content hash that the entry claims. An input pinned to a commit keeps
  it, and an entry that no input leads to is refused before any download. This also refuses an honest move
  when an input below the moved one names a commit that its upstream later took off
  the branch; the issue then says so, and Omer decides. A commit that changes
  anything else or fails that check, more than one commit and a conflict end the run
  without a push, and the branch `fix/update-held-<issue>-<hash>` in omer's checkout
  holds the commit.
  Otherwise the script gives the checked commit to the unit
  `update-fixer-gate@<issue>-<hash>.service` (`update-fixer-gate.sh`), which runs
  `ci/gate.sh` on it in a new clone under `/var/lib/update-fixer/gates/`, as
  `update-fixer` in the same sandbox, without a Claude token. That runs whatever
  the commit can change of the checks: the dev shell, the formatter, the
  evaluation of every host and the tools their systems name. When it passes, the
  script pushes the commit with omer's SSH key from a worktree of `main`, so the
  pre-push hook runs the code of `main`: it scans the pushed commit for private
  values and encrypted files, with omer's real list, and runs the other checks on
  `main`. So omer's user never checks out, evaluates or runs the commit. The script
  then posts the result and starts the `update` workflow. A workflow that does not
  start fails the timer run and is tried again at the next one, while another issue
  can start.
- **Tries to land.** Each timer run makes one try, so it stays within the
  150 minutes of `update-fixer.service`: the checks unit may take 60 of them. The
  counts are files in the script's folder of the run, and `push.log` there says what
  happened.

  | What happens | What follows |
  | --- | --- |
  | The checks reject the commit, or run into the 60 minutes | The run ends: the same commit would most likely do so again |
  | The checks did not begin (`checks-began` is missing), as when GitHub does not answer the clone, or the commit could not be checked, as when GitHub or a download does not answer | Another try after 30 and 60 minutes, 3 in all |
  | `main` moved meanwhile | Another try at the next timer run, 10 in all |
  | The timer run is cut off during these checks, the download included, or the push | Another try at the next timer run, 3 in all |
  | The hook of `main` or the push fails, and `main` did not move | The run ends |
- **What stays open.** Every host installs the commit once it is on `main`, and
  every later dev shell runs it. `update-fix-check` limits which files a commit
  changes, not what their lines say: an `eval` fix can write any Nix code into a
  file that names the input. `update-fix-source` proves that a moved input comes
  from its upstream, not that the upstream is honest, and for a tarball only that the
  address serves the claimed content now. It lets an input go back to an older
  commit of its branch, such as one with a known flaw. The code of the
  commit runs during its own checks, so a hostile commit can make them pass; the
  `validate` workflow checks `main` again on GitHub, and each host's hourly install
  takes only a commit that passed it. The agent can read the Claude token of its
  run and has internet access, so a misled agent can leak the token; revoke it on
  claude.ai then.
- **Claude login.** The agent signs in with a token from `claude setup-token`,
  which lasts a year, as the factory's accounts do. It is the file
  `/var/lib/update-fixer/.config/claude-tokens/<account>` (mode 600), named after
  the account in `claude-tools`. The script starts an agent on the first account
  that `claude-tools usage --order` lists for Sonnet 5.6 and that has a token here,
  or on any account with a token when the order cannot be read. The unit gets that
  one token as a systemd credential, through a link in
  `/var/lib/update-fixer/run-tokens/`. To add or renew a
  token, run `claude setup-token` with that account, then as omer on devbox run the
  command below, paste the token, and press Enter and Ctrl-D:

  ```sh
  sudo -n -u update-fixer bash -c 'umask 077; cat >/var/lib/update-fixer/.config/claude-tokens/work1'
  ```

  Without any token no agent starts: the issue says so, and each timer run fails
  until there is one. An expired token shows as an authentication error in
  `claude.log` and as runs that end without a report.
- **Attempts.** Without an account that has room, the run waits and tries the start
  again at each timer run for up to 24 hours, because an agent started without room
  does no work. Only an infrastructure failure uses up one of 3 attempts: a start
  that fails, a wait for an account that runs out, or an agent that ends without a
  report the script can read. The next attempt waits 30 minutes after the first
  failure and 60 minutes after the second (`retry-at`), and works in the same clone
  with the earlier commits and changes. These end the run for good:
  `RESULT: refused`, `RESULT: nothing to fix`, `RESULT: failed` and
  `RESULT: pushed`, a report whose first line is none of the results in the brief,
  and the 120-minute deadline. At the deadline the script stops the agent, and
  still lands a commit whose report says `RESULT: ready`; when the timer is off, the
  unit ends itself after 150 minutes.
- **The post on the issue.** The script writes the first `RESULT:` line itself and
  keeps it in `result` in its folder of the run, which alone decides whether the
  clone goes and whether the issue gets a new run within 24 hours. It posts the
  report below that line only when it holds no Claude token and `public-text-check`
  finds no other token and no private value in it. Otherwise, or when the list of
  private values is missing or empty, it posts the result alone, and `withheld.md`
  in its folder of the run holds the text.
- **One run at a time.** A run holds the one agent slot while it waits for an
  attempt, while its agent runs, while its commit lands and while a stop is
  unconfirmed. A stop that systemd refuses, a process of `update-fixer` that stays,
  or a failure of `sudo` makes the timer run exit with status 1 and is tried again
  at the next one. So does a failed final comment or worktree removal, but that
  holds back no other issue. A run's folder without a known `phase` also fails each
  timer run, until a person removes the folder, and holds back no other issue. An
  open run that the earlier update-fixer made, which started its agents in omer's
  Core, is not resumed and holds the slot: stop its agent and remove the folder.
- **Read a run.** The script's state, brief, copied report, logs and `usage.json`
  (result, minutes and tokens by model, subagents included) are in
  `~/.local/state/update-fixer/runs/<issue>-<hash>/` of omer. Read the agent's side
  with `sudo -n -u update-fixer cat`, such as `claude.log` or the transcripts under
  `.claude/projects/` in its folder of the run; a process of that user that stays
  open, such as a pager, holds back the next step of a run. The clone goes after a
  push or a `nothing to fix` result, and tmpfiles removes everything else in a run's
  folder after 30 days.

## Threadsift

`threadsift.service`, a user unit of the user `threadsift` in
`machines/devbox/threadsift.nix`, runs Omer's own
[Threadsift](https://github.com/KyaniteHQ/threadsift) Instance at
`https://my.threadsift.app`. It runs `machines/devbox/threadsift/threadsift-up.sh`,
which starts the compose stack of that folder on that user's rootless Podman,
through the docker CLI ([Containers](#containers)).

```
Browser -> Cloudflare (my.threadsift.app, behind Cloudflare Access)     -+
Token   -> Cloudflare (my-api.threadsift.app, three rules, no Access)   -+-> tunnel
  -> threadsift-cloudflared (connector, outbound only; /ready on 127.0.0.1:8089)
  -> http://threadsift:8080 (container threadsift, also on 127.0.0.1:8088)
```

- **Run user.** `machines/devbox/threadsift.nix` declares the user `threadsift`
  (uid 1100), and its Home Manager profile holds the three units, so a process
  that breaks out of the app holds none of omer's credentials and cannot read
  omer's home. The user has its own group, a home with mode 700,
  no `extraGroups`, the subordinate id range 200000-265535 for rootless Podman,
  and `linger`. omer may run any command as `threadsift` without a password,
  and `threadsift` cannot run `sudo`. Run the commands of this section in a
  shell of that user, so `~`, a redirect, `systemctl --user`,
  `journalctl --user` and `podman` all act on its home and its manager:
  `sudo -u threadsift env -C / HOME=/home/threadsift XDG_RUNTIME_DIR=/run/user/1100 bash`.
  Its Home
  Manager profile masks the rootless Docker unit with an empty
  `~/.config/systemd/user/docker.service`, because that unit starts for every
  user but root. `linger-users.service` wants and starts after
  `home-manager-threadsift.service`, so the mask exists before the user's
  manager first starts.
- **Keep a unit from starting.** Stop the Home Manager user unit, link
  `/dev/null` to its name in `~/.config/systemd/user.control` and run
  `systemctl --user daemon-reload`. To end it, unlink the name and reload
  again. `systemctl --user mask` fails on these units, and with `--runtime` the
  unit still starts.
- **Fence.** `networking.firewall.extraCommands` adds the chain
  `threadsift-out` for packets of uid 1100 and of its subordinate ids, built the
  way the chain of `sl-factory` is ([Factory run user](#factory-run-user)). It
  first returns packets in the reply direction of an established connection,
  because Podman's `rootlessport` holds the published ports under the user's
  uid, so every answer to a client on loopback is a packet of that user. It then
  allows the resolvers `127.0.0.53` and `127.0.0.54` on port 53 and the two
  published ports of `threadsift/env.public` on `127.0.0.1`, which the health
  checks of `threadsift-up.sh` call. It rejects everything else sent out of `lo`
  and `tailscale0`, and every packet to `100.64.0.0/10`, `169.254.0.0/16`,
  `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `fc00::/7` and `fe80::/10`.
  Podman's pasta opens a container's connections as host sockets of the user,
  so the fence covers the containers too. It limits no other internet traffic
  and no inbound connection. The drop-in `50-fence.conf` orders
  `user@1100.service` after `firewall.service` and checks the four jumps from
  `OUTPUT` as root before the manager starts (`ExecStartPre`), so a firewall
  that failed to start leaves the user's manager failed instead of running
  without the fence. The check runs at that start only; a jump deleted by hand
  later goes unnoticed.
- **Tunnel.** The box opens no port. The connector dials out to Cloudflare. The
  tunnel `threadsift-devbox` of the Cloudflare account `Threadsift` is remotely
  managed, with two public hostnames of the zone `threadsift.app`, both with the
  ingress `http://threadsift:8080`: `my.threadsift.app`, and
  `my-api.threadsift.app` with the origin setting HTTP Host Header
  `my.threadsift.app`. A proxied CNAME for each points at
  `<tunnel id>.cfargotunnel.com`. They live in Cloudflare, so no file here
  creates them. To rebuild the tunnel, first make the Access application and
  the three rules of the Addresses bullet below, then make the tunnel with that
  name, those hostnames and records, and put its connector token into
  `devbox-threadsift-connector-token.yaml`. To rotate the token,
  change it there the same way and apply it as the Secrets bullet below says.
- **Addresses.** `my.threadsift.app` is the library address, for the owner's
  browser. A Cloudflare Access application of the account's Zero Trust covers
  the whole hostname and lets in only the owner's login, so nobody else reaches
  the app's sign-in page. The application must exist before the tunnel gets
  the hostname. `my-api.threadsift.app` is the token address, for the
  Extension, the Threadsift bot and every agent, which send an agent token and
  cannot pass an Access login. Agents send the agent token in the Infisical
  record `/threadsift` `THREADSIFT_OWNER_AGENT_TOKEN`. The token address
  has no Access application. Three rules of the zone keep it to token
  requests, and the tunnel must not get the hostname before they exist. The condition of each rule starts with the hostname
  `my-api.threadsift.app` (`http.host`), because a rule of the zone without it
  also acts on the library address, where it would block the owner's browser:
  - A Single Redirect sends a request with no `Authorization: Bearer` header to
    the same path on the library address, with status 302, so a person who
    opens the token address in a browser lands behind Access. Cloudflare
    applies it before the next rule.
  - A WAF custom rule blocks every request whose path starts with
    `/api/session`, `/api/setup`, `/api/login`, `/api/owner-key` or
    `/api/password` (the password routes of images from before the owner key),
    so the owner's sign-in is not reachable there. Its condition also covers a
    request with no such header, so the address stays closed to those if the
    redirect is ever removed.
  - A Transform rule removes the `Cookie` header, so an owner session never
    works on the token address.
- **Container limits.** `compose.yml` runs both containers with
  `no-new-privileges`, no capability, a read-only root, and a memory and a task
  limit: 2 GiB and 512 tasks for the app, 256 MiB and 128 tasks for the
  connector. The limits are guesses above the peaks of a 2 hour run, 359 MB and
  14 tasks for the app and 63 MB and 15 tasks for the connector (`memory.peak`
  and `pids.peak`, 2026-11-27). The app writes to `/data`, and to `/tmp` and
  `/home/node`, which are tmpfs of 256 MiB each and empty at every start of
  the container; Podman also keeps `/run`, `/var/tmp` and `/dev/shm` writable. A write
  anywhere else in the image fails.
- **Secrets.** The connector token, `THREADSIFT_SECRET_KEY` (the 64-character hex
  key that seals stored provider secrets), `SETUP_CODE` (the one-time code the
  first owner setup asks for), `ANTHROPIC_API_KEY` and the endpoint and
  key pair of the backup bucket are in the `devbox-threadsift-*.yaml` files.
  sops-nix renders them into the environment
  file `threadsift.env`, which belongs to `threadsift` and which the unit
  reads. `env.public` holds the public
  values: the image to pull, the public origin, the two loopback ports and the
  name of the backup bucket. A
  changed value reaches the app in three steps: land the change on `main`
  (`env.public` for a public value; for a secret, the
  lock that a delivery of the sops file writes,
  [Delivery](../secrets-snapshot/README.md#delivery)),
  activate it on the box with `./deploy.sh devbox switch` (or wait for the box's
  hourly install of `main`), then run
  `systemctl --user restart threadsift.service`, because a restart before the
  activation reads the old `threadsift.env` and the old `env.public`.
- **Images.** The app image is pulled as `ghcr.io/kyanitehq/threadsift:main`, but
  the container runs the local tag `localhost/threadsift:<12 hex of the image id>`,
  and `~/.local/state/threadsift/good-image` holds the id of the image that last
  passed the check below. A start runs that image while it still exists, so a
  restart, a reboot or an update cut short runs no image that was pulled and
  not checked. When that image is gone, a start falls back to the pulled tag,
  pulling it when it is missing, and starts it before the check runs. The
  connector image is pinned by tag and digest in `compose.yml`, so it changes
  only when a commit changes it; Dependabot's `docker-compose` entry in
  `.github/dependabot.yml` opens a pull request for a new version, which lands
  like the action pins ([Workflow actions](updates.md#workflow-actions)).
- **Data.** `/home/threadsift/.local/state/threadsift/data` is the container's
  `/data`: the SQLite database, the stored files and the CLI logins. The
  container runs as uid 1000 with `keep-id`, so the files belong to
  `threadsift` on the host.
- **Backup.** The app itself puts a daily Export of the library in the private R2
  bucket that `env.public` names, in the Cloudflare account `Threadsift`. The key
  reads and writes that bucket only. The Infisical folder `/threadsift` holds
  the same values as `THREADSIFT_BACKUP_*`, so a copy can be read when the box
  is gone. A rebuilt box uploads an Export of its empty library as soon as it
  starts, so restore the newest zip made before that start.
- **Owner key.** The owner signs in with an owner key, which the Infisical
  record `/threadsift` `THREADSIFT_HOME_OWNER_KEY` holds. `compose.yml` passes no
  `OWNER_RESET_CODE`, so the running app has key reset off and its reset route
  answers 503 `reset-missing`. To reset a lost key, run the app once more with a
  reset code, in the `threadsift` shell:

  1. Stop the update timer, the update and the app, and wait until `podman ps`
     no longer lists `threadsift`, because the timer starts a stopped app and a
     second app on the same database claims its running jobs again:
     `systemctl --user stop threadsift-update.timer`, then
     `systemctl --user stop threadsift-update.service threadsift.service`.
  2. Write a reset code next to the two secrets the app needs and start the app
     image on the usual port. A code shorter than 32 characters stops the
     container at start.

     ```
     umask 077
     grep -E '^(THREADSIFT_SECRET_KEY|SETUP_CODE)=' /run/secrets/rendered/threadsift.env > "$XDG_RUNTIME_DIR/reset.env"
     printf 'OWNER_RESET_CODE=%s\n' "$(head -c 48 /dev/urandom | base64 | tr -dc A-Za-z0-9 | head -c 40)" >> "$XDG_RUNTIME_DIR/reset.env"
     podman run -d --rm --name threadsift-reset --userns keep-id:uid=1000,gid=1000 \
       --read-only --tmpfs /tmp --tmpfs /home/node --cap-drop ALL \
       --security-opt no-new-privileges:true -p 127.0.0.1:8088:8080 \
       -v ~/.local/state/threadsift/data:/data --env-file "$XDG_RUNTIME_DIR/reset.env" \
       "$(cat ~/.local/state/threadsift/good-image)"
     ```

  3. Once `curl -s http://127.0.0.1:8088/api/session` answers, ask for a key
     and activate it. The reset is done when the second command prints 204;
     until then the old key and sessions still work and the code is unspent.
     Activation ends every session of the owner; agent tokens keep working.

     ```
     jq -n --arg c "$(sed -n 's/^OWNER_RESET_CODE=//p' "$XDG_RUNTIME_DIR/reset.env")" '{code: $c}' \
       | curl -sS -H 'content-type: application/json' --data @- http://127.0.0.1:8088/api/owner-key/reset \
       | jq '{key: .ownerKey}' > "$XDG_RUNTIME_DIR/key.json"
     curl -sS -o /dev/null -w '%{http_code}\n' -H 'content-type: application/json' \
       --data @"$XDG_RUNTIME_DIR/key.json" http://127.0.0.1:8088/api/owner-key/activate
     ```

  4. Run `podman stop threadsift-reset`, delete `reset.env`, and run
     `systemctl --user start threadsift.service threadsift-update.timer`, also
     when a step failed. From omer's shell, put the `key` of
     `/run/user/1100/key.json` into the Infisical record, then delete the file.
- **Provider.** The Instance's Provider is "Claude Code on this server", signed in
  with `ANTHROPIC_API_KEY`, the API key `threadsift-home-server` of the owner's
  Claude Console organization, whose credit its calls spend. The Infisical record
  `/threadsift` `ANTHROPIC_API_KEY` is its source: a new key goes there first,
  then into `devbox-threadsift-anthropic-api-key.yaml` as `anthropic-api-key`,
  applied as the Secrets bullet says, and then the Provider's Verify in the
  Instance's Settings shows whether Claude Code accepts it. After Verify
  succeeds, delete the old key in the Console. To go back to the token of the
  Claude subscription, revert the commit "sign Threadsift's Claude Code in with
  an API key" here and "give Threadsift an API key in place of the subscription
  token" in the private folder, put the token of the Infisical record `/threadsift`
  `CLAUDE_CODE_OAUTH_TOKEN` into the file that comes back when it has changed
  since, and apply it as the Secrets bullet says. Claude Code lives in the `/data`
  volume, so a new image keeps it. To install it, as the Threadsift README's "Use
  Claude Code on the container" says, run
  `podman exec threadsift npm install --global @anthropic-ai/claude-code`, then
  `systemctl --user restart threadsift.service` so the app finds it, then in
  Settings choose "Claude Code on this server", press Save, and press Verify.
- **Claude Code and Codex.** Both live in the `/data` volume (`data/cli`), so a
  new image keeps them, and Codex keeps its login in `data/codex`. Once a day,
  at the first update run after 04:00 that finds the app well,
  `threadsift-up.sh update` compares both with the newest release on npm. When one is behind, it does this:

  1. It installs both into `data/cli.next` while the app runs. There
     `claude --version` must answer, and the app's own
     `src/targets/node/codex-check.ts` must accept the new Codex, because a
     Codex that lists a tool the app does not switch off gets no work. Neither
     calls a model.
  2. It stops the app, moves `data/cli` to `data/cli.old` and the new folder to
     `data/cli`, and starts the app, because the app reads Codex only at its
     start. The app must pass the check below, and then `cli.old` goes.
  3. When that check fails, it puts `cli.old` back and starts the app again. A
     `cli.old` that a power cut left does the same at the next start or update
     run.

  A failure is in `journalctl --user -u threadsift.service`, and the next day
  tries again. Versions that failed step 3 are in
  `~/.local/state/threadsift/rejected-clis` and wait for a newer release, so the
  app does not stop for them each night. To try at once, delete that file and
  `cli-day` beside it; the next update run then starts, when it is past 04:00.
  Whether a new Claude Code still writes Digests shows only in the app, because
  a trial would spend the API credit.
- **Check.** An image passes when `GET /api/session` answers 200 on
  `127.0.0.1:8088` and the connector's `/ready` answers 200 on `127.0.0.1:8089`
  within 120 s, and both still answer 3 times, 10 s apart, with no container
  restart. The check reads the connector's own readiness, not the public address,
  because a Cloudflare rule on the zone can answer before the tunnel does.
- **Update.** `threadsift-update.timer` reloads the unit every 5 minutes, and
  `threadsift-up.sh update` then does this:

  1. It starts the stack, as a start does, when the app is stopped.
  2. It pulls the image and, when the image id equals the running one, makes sure
     the stack runs and answers, and stops there.
  3. It stops the app and copies `threadsift.db` and every sidecar file of it
     (`threadsift.db-journal`) to `~/.local/state/threadsift/backups/<UTC time>/`,
     keeping the newest 7 folders. When the stop or the copy fails, the app starts
     again on the current image, the image is not marked as rejected and the
     script exits 1.
  4. It runs the new image and applies the check. On success it writes the
     image id to `good-image` and removes the local tags of all older images
     except the one before.
  5. On a failed check, or when the container does not start, it runs the previous
     image again, writes the failed image id to
     `~/.local/state/threadsift/rejected-image`, and exits 1. The journal names
     both image ids and digests: `journalctl --user -u threadsift.service`. When
     the previous image does not answer either, the message names the newest
     database copy.

  Later runs skip a rejected image and exit 1, so `threadsift-update.service`
  shows in `systemctl --user --failed` until `:main` moves. To try the same image
  again, for a failure the environment caused, run
  `rm ~/.local/state/threadsift/rejected-image`.

  The previous image reads the database that the new one migrated. A failed
  migration leaves the copy from step 3.
- **Back to a release.** Stop `threadsift-update.timer` (it stays stopped until
  the next login or Home Manager activation). Pull the release, write its image id
  to `good-image` and restart the unit:

  ```
  podman pull ghcr.io/kyanitehq/threadsift:sha-<sha>
  podman image inspect --format '{{.Id}}' ghcr.io/kyanitehq/threadsift:sha-<sha> > ~/.local/state/threadsift/good-image
  systemctl --user restart threadsift.service
  ```

  To restore a database copy, stop the unit, run
  `rm ~/.local/state/threadsift/data/threadsift.db*`, copy the files of the
  chosen `backups/<UTC time>/` folder into `data/` and start the unit.

## OpenSEO

`machines/devbox/openseo.nix` runs [OpenSEO](https://github.com/every-app/open-seo),
a search-data dashboard, for omer at `https://openseo.risoluto.dev`
([Web names](#web-names)). Its Compose file and backup script come from the
release's source, and its image is pinned by digest.

- **Stack.** `openseo.service` starts the Compose project `openseo-standalone` on
  omer's rootless Docker, and only its Nginx listens, on 127.0.0.1:3011. It
  needs about 1 GB of memory. `systemctl --user stop openseo` stops the
  containers and keeps the data, which is in Docker volumes.
- **Accounts.** The first visitor creates the administrator's account, and
  registration then closes. Others join through an invitation link, because
  OpenSEO sends no mail.
- **Secrets.** The records of the Infisical folder `/harness/openseo`, which the
  Infisical Agent writes to `openseo.env` ([Agent runtime](#agent-runtime)).
  `STORAGE_SECRET_KEY` must exist, or the unit fails. `TREG_API_TOKEN`,
  `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` are optional. Each value is one
  line without a quote or a backslash. A changed record reaches the app within
  about 7 minutes. The unit drops the variables of the
  paid features that stay off (`UnsetEnvironment`), whatever the folder holds.
- **Health.** `openseo-health.timer` asks `/api/health` every 2 minutes, because
  the runtime can get stuck and answer every request with 500 until it
  restarts ([open-seo#554](https://github.com/every-app/open-seo/issues/554)).
  After two failed checks in a row it writes the runtime's last log lines to the
  journal and restarts the runtime, at most 3 times in 6 hours. After that, and
  when `openseo.service` does not start, its runs fail and leave the
  [failure marker](#agent-runtime). `systemctl --user restart openseo` restarts
  the whole stack by hand. A start that fails is tried again every 2 minutes
  without a limit, and while one runs, a night reboot or an hourly install can
  wait, so repair it, or stop `openseo-health.timer` and `openseo`.
- **Backup.** `openseo-backup.timer` runs OpenSEO's backup script at about 02:10
  and keeps 7 days in `~/.local/state/openseo-backup/backups/<UTC time>/`. The
  app is down for about 45 seconds meanwhile. A backup holds credentials and
  exists on this box only.

To update, run these on the box as omer, with the new release's tag:

1. `systemctl --user start openseo-backup`. Migrations run at the first start of
   a new image, and an older image cannot undo them.
2. `docker buildx imagetools inspect ghcr.io/every-app/open-seo-standalone:v<version>`
   prints the digest. Before the push, `docker pull` that image by its digest and
   the RustFS and Nginx images that the new `compose.yaml` pins, because a
   switch fails when the unit takes more than 120 seconds to start.
3. In `openseo.nix` set `version`, `imageDigest` and the source's `hash`
   (`nix run nixpkgs#nurl -- --json https://github.com/every-app/open-seo v<version>`).
   Compare `deploy/standalone/compose.yaml` of both tags, and add the variable of
   a new paid feature to `UnsetEnvironment`.
4. Land the change and deploy it. The switch stops the old stack and starts the
   new one. `curl -s http://127.0.0.1:3011/api/health` names the new version.
   Then remove the old image with `docker image rm`.

To go back, revert the change, deploy, and restore the backup of step 1.

To restore, run this on the box as omer. The second command deletes the current
data, and a restore refuses a stack that still holds some:

```sh
systemctl --user stop openseo-health.timer openseo-health openseo
docker compose -p openseo-standalone down -v
systemctl --user start openseo-restore@<UTC time> &&
  systemctl --user start openseo openseo-health.timer
```

## Android phone

`machines/devbox/adb-phone.nix` gives every session of omer one adb server
and Omer's OnePlus 5T, the rooted phone the hurma repository uses, over
Tailscale.

- `android-tools` puts `adb` on omer's PATH, and `ANDROID_SERIAL` is
  `oneplus-5t:5555`, the phone's MagicDNS name and adbd's TCP port, so `adb`
  picks the phone without `-s` in every new shell. A session that started
  before the variable existed passes `-s oneplus-5t:5555`.
- The user unit `adb-server.service` runs `adb nodaemon server` on
  127.0.0.1:5037, after `adb kill-server` stops a server that a client started
  on its own. Every 10 s it reads the phone's state and runs
  `adb connect oneplus-5t:5555` while the phone is missing, with a 20 s limit,
  because a connect to a phone that Tailscale reports offline hangs for more
  than 30 s. It disconnects a phone that stays `offline` for 60 s, so the next
  connect starts a fresh session, and leaves an `unauthorized` one alone, so the
  phone's prompt stays up. It logs each state change, and the unit exits and
  restarts 5 s later when the server dies. Read it with
  `journalctl --user -u adb-server -n 20`.
- The phone needs the Tailscale app connected, USB debugging on, and adbd on
  TCP 5555 across reboots, which the root property `persist.adb.tcp.port`
  sets: `su -c 'setprop persist.adb.tcp.port 5555; setprop ctl.restart adbd'`
  in a shell on the phone. `adb tcpip 5555` over USB lasts only until
  the phone reboots. The first connect shows "Allow USB debugging?" with the
  fingerprint of `~/.android/adbkey.pub`; tick "Always allow from this
  computer" and tap Allow.
- The tailnet policy, in the Tailscale admin console, grants `tag:infra-agent`
  only `tcp:5555` on the phone's tailnet address, with an `accept` test for it
  (added 2026-11-28). Every process of omer can use the phone, including the
  Grok Bot bots that log in as omer over OpenSSH.

## gastrodili uptime check

`nixosModules/gastrodili-uptime.nix` checks the gastrodili website from this
box every five minutes and reports an outage as an issue in
`OmerFarukOruc/gastrodili`, whose `docs/runbooks/uptime.md` is the runbook for
whoever responds. This box sets `oruc.gastrodiliUptime.probe.enable`, and
nixos-desktop sets `oruc.gastrodiliUptime.staleCheck.enable`.

- `gastrodili-uptime.timer` runs `scripts/gastrodili-uptime.sh probe`. It
  requests `probe.target`, `https://gastrodili.com/`, over HTTPS with the user
  agent `gastrodili-uptime/1`, the header `X-Gastrodili-Tool: uptime`, which
  keeps its requests out of the site's page counts, a 20 s limit, the system's
  certificate authorities and at most 5 redirects.
  A run passes when the last redirect ends on `probe.expectedHost` over HTTPS,
  the status is 200 and the page holds `probe.marker`. A failure is checked
  again 20 s later. A second failure counts only when one of
  `probe.controlUrls` answers; otherwise the run records `monitor offline` and
  reports nothing, so a network fault of this box is not reported as site
  downtime. The failure kinds are `DNS`, `connection or timeout`,
  `certificate`, `redirect loop`, `wrong host` (also a redirect to another
  scheme), `wrong status` and `marker missing` (also a page over 10 MB).
- The first counted failure opens the issue "Site unavailable", assigned to the
  repository's owner, with the time, the failure kind and the target; later
  failures add nothing. The first passing run comments with the outage length
  and closes it. Nothing posted or logged holds the response body or headers.
  `/var/lib/gastrodili-uptime/state` keeps the open incident, `last_run` (the
  time of the last completed run) and `offline_since`, so a restart repeats
  and loses nothing. A run that finds the file new or lost looks once for an
  open issue with that title and takes it as the incident, closing it when the
  site loads. A line of the file that is not `key=value` is logged and skipped.
- Both units run as the system user `gastrodili-uptime`, with a sandbox that
  `systemd-analyze security` rates 1.5. The GitHub App `nixos-config-hosts`
  posts the issues with the ID and key that `nixosModules/install-reports.nix`
  decrypts and systemd passes to each run as credentials (`LoadCredential`), so
  only that user and root can read the key; a run mints one installation
  token. The App may write issues only, and only in the repositories its
  installation selects, so that installation must include
  `OmerFarukOruc/gastrodili`; it has since 2026-12-19. If the repository ever
  leaves the installation or the key changes, every run fails at its first
  GitHub call and `systemctl --failed` lists the unit; an outage then reaches
  no one. A failed post is tried again at the next run.
- `gastrodili-uptime-stale.timer` on nixos-desktop runs
  `scripts/gastrodili-uptime.sh stale`. It reads the probe's state with
  `ssh omer@devbox` over Tailscale SSH, which admits nixos-desktop's node
  whatever its local user, so the login needs no key; the unit trusts only
  devbox's host key in `staleCheck.monitorHostKey`. It keeps the issue "Uptime
  monitor stale" open while the last run is more than 20 minutes old, the
  probe has been `monitor offline` that long, or the file has been unreadable
  at every run for that long, so a reboot of devbox opens nothing.
  nixos-desktop can be off or in Windows, and a stale monitor goes unreported
  while it is. Tailscale SSH gives the unit a full shell as omer on devbox, the
  same reach every process on nixos-desktop has; the unit runs no listener and
  its sandbox keeps that reach remote.
- The pinned key is devbox's `/etc/ssh/ssh_host_ed25519_key.pub`, which
  Tailscale SSH presents and a reinstall keeps ([Install](#install)). When it
  changes, every read fails and "Uptime monitor stale" opens after 20 minutes.
  To rotate it, read the new key with
  `ssh root@devbox cat /etc/ssh/ssh_host_ed25519_key.pub`, check on
  nixos-desktop that `ssh-keyscan -t ed25519 devbox` prints the same key, set
  it as the default of `staleCheck.monitorHostKey` and deploy nixos-desktop.
- Each run logs its result, `result: up` for a pass:
  `ssh root@devbox journalctl -u gastrodili-uptime -o cat -n 20`.
- Suspend the check with `ssh root@devbox touch /var/lib/gastrodili-uptime/suspended`
  and restore it with `ssh root@devbox rm /var/lib/gastrodili-uptime/suspended`.
  A suspended run requests and reports nothing but still records `last_run`,
  so the stale check stays quiet, and the suspension outlasts reboots and
  deploys. The check has been suspended since 2026-12-22 and stays so until the
  site is launched (its `docs/runbooks/uptime.md`, Start the check at launch).

## gastrodili host health check

`nixosModules/gastrodili-health.nix` checks the server gastrodili-web
([gastrodili-web.md](gastrodili-web.md)) from this box once an hour, at ten
past, for what the [uptime check](#gastrodili-uptime-check) cannot see from
outside: a failed unit, a full disk and a nightly upgrade that stopped
installing. This box sets `oruc.gastrodiliHealth.enable`.

- `gastrodili-health.timer` runs `scripts/gastrodili-health.sh` as the
  system user `gastrodili-health`. It logs in with `ssh` as
  `gastrodili-monitor@gastrodili-web` (`serverLogin`), over the tailnet by
  the server's MagicDNS name, with batch mode, a 10-second connect timeout,
  a one-minute limit, only its own key and only the server's host key in
  `serverHostKey`. That user's forced command prints the server's health
  report whatever the client asks: the names of failed units, the used
  percentage of `/` and `/boot`, the time of the last successful nightly
  upgrade and the server's clock ([Health
  report](gastrodili-web.md#access-upgrades-and-logs)).
- A run fails when a unit has failed, `/` is `rootLimit` (85) or `/boot`
  `bootLimit` (85) percent full or more, the last successful upgrade is more than
  `upgradeHours` (72) hours old by the server's own clock, or the report
  cannot be read: a missing first or last line, a line or value outside the
  format, or the report program's own failure. Before the server's first
  successful night the report gives the time its running system was
  installed instead, and the issue says so.
- When ssh cannot connect or log in, or takes more than a minute, the run
  tries once more 30 s later. When that fails too, it asks whether this box
  is the one cut off: if this box's Tailscale is not `Running`
  (`tailscale status --json --peers=false`) or none of `controlUrls` (the
  uptime check's control addresses) answers, the run logs `result: monitor
  offline` and changes nothing, neither the count nor the issue nor the
  state file. Otherwise it counts as unreachable, and the second unreachable
  run in a row is a failure, because the server reboots itself at night for
  a new kernel. Any run that reaches the server ends the count.
- The first failing run opens the issue "Server needs attention" in
  `OmerFarukOruc/gastrodili`, the repository of the uptime check, assigned to
  its owner and posted by the same GitHub App, whose ID and key systemd passes
  as credentials. It names the time and each failed condition with its value:
  the unit names, the percentage, the hours since the upgrade, why the
  report could not be read, or the last ssh failure (`no connection`,
  `timeout`, `login refused` or `host key mismatch`). It holds no address,
  tailnet name, key or line of the report. A later failing run comments only
  when the set of failed conditions changes: another unit, another disk, the
  upgrade, an unreadable report or an unreachable server; a percentage or the
  hours moving does not count. The first passing run comments with the time
  and closes it. `scripts/lib/github-issue.sh` holds the token and issue code
  that this check and the uptime check share.
- `/var/lib/gastrodili-health/state` keeps the open issue (`issue`), the
  failed conditions it last reported (`conditions`), the count of unreachable
  runs (`unreachable`), `last_run` and `last_result` (`passing`,
  `failing` or `unreachable`), so a restart or a reboot neither repeats nor
  loses the issue. A run that finds the file new or lost takes an open issue
  with that title as its own, as the uptime check does.
- The key is `/var/lib/gastrodili-health/id_ed25519`, made on this box with
  `ssh-keygen -t ed25519 -N ''` on 2026-12-21 and never in the repository.
  Its public half is `monitorKeys` in `machines/gastrodili-web/configuration.nix`.
  The folder is 0700. At a start that finds the folder not owned by
  `gastrodili-health`, systemd gives it and everything in it to that user
  (`StateDirectory=`), so the key made as root before the user existed
  became the user's at the first start; once the folder is the user's, a file
  root adds there stays root's. A run without the key, or with a key it cannot
  read, fails with a message that says how to make one and makes none itself,
  because the server would not know a new one. To rotate it, as root here:
  `ssh-keygen -t ed25519 -N '' -C gastrodili-health@devbox -f
  /var/lib/gastrodili-health/id_ed25519` over the old one, then `chown
  gastrodili-health:gastrodili-health /var/lib/gastrodili-health/id_ed25519
  /var/lib/gastrodili-health/id_ed25519.pub` and `chmod 600
  /var/lib/gastrodili-health/id_ed25519`, put the new public key in
  `monitorKeys` and switch the server before the next run; the run in
  between fails with `login refused`.
- The pinned host key is the server's `/etc/ssh/ssh_host_ed25519_key.pub`. A
  reinstall makes a new one; set it as the default of `serverHostKey` and
  deploy this box, or every run fails with `host key mismatch`.
- Each run logs what it saw and `result: <result>`:
  `ssh root@devbox journalctl -u gastrodili-health -o cat -n 30`; the state:
  `ssh root@devbox cat /var/lib/gastrodili-health/state`; the next run:
  `ssh root@devbox systemctl list-timers gastrodili-health.timer`.

What to do for each failure, as root on the server over the tailnet:

- **Failed units.** `systemctl --failed` and `journalctl -u <unit> -n 50`.
  Fix the cause, then `systemctl reset-failed <unit>` or a successful start
  of the unit clears it. Until the site's first deploy there is no release,
  so `gastrodili-count-views.service` fails at 00:15 every night
  ([The daily page-count job](gastrodili-web.md#the-server-contract)), and
  the check reports it: the issue opens with `Failed units:
  gastrodili-count-views.service` and stays open until the first deploy,
  because `systemctl reset-failed` clears it only until the next night.
  The first passing run after the deploy closes it.
- **A full disk.** `df -h / /boot`. On `/`, the Nix store is the usual
  cause: `nix-collect-garbage --delete-older-than 14d` does what the weekly
  collection does; `journalctl --disk-usage` shows the journal, which holds
  at most 512 MB. `/boot` holds GRUB's entries, at most 10.
- **An old upgrade.** `journalctl -u nixos-upgrade -n 50` shows the last
  night: `Waiting for successful validation of <commit>` means `main`'s tip
  has not passed `validate`, which the `validate` runs of nixos-config show;
  `Fetching main failed` a network or GitHub fault; a failed build or
  switch also lists `nixos-upgrade.service` as failed
  ([Upgrades](gastrodili-web.md#access-upgrades-and-logs)).
- **An unreadable report.** `runuser -l gastrodili-monitor` prints the
  report as the check reads it, because the user's login shell is the
  report. A server and a check from different commits can disagree on the
  format; the next switch of the one behind ends that.
- **Unreachable.** `login refused` means the server does not hold the key in
  `monitorKeys`, as before the server's switch that adds it; `host key
  mismatch` a new host key, as after a reinstall; `no connection` and
  `timeout` a server that is down, cut off the tailnet or still rebooting.
  The uptime check shows whether readers still reach the site, and
  [The SSH fallback](gastrodili-web.md#the-ssh-fallback) how to get in when
  Tailscale fails.

## gastrodili runners

`nixosModules/gastrodili-runners.nix` runs two GitHub Actions runners for
`OmerFarukOruc/gastrodili` on this box, which sets
`oruc.gastrodiliRunners.enable`. The workflows and their runbook,
`docs/runbooks/deploy.md`, are in that repository.

- `gastrodili-ci` runs the code of every branch: the gate and the builds.
  `gastrodili-publish` takes only workflows of `main` and holds the key that
  may change what gastrodili-web serves. A build runs a branch's code, so no
  build runs beside the key.
- Each is an entry of nixpkgs' `services.github-runners`, is `ephemeral` and
  takes one job at a time. Its only label is its name. After a job the unit
  ends. Its next start empties `/var/lib/<runner>/work`, which is also its home
  folder, and registers again, so a job starts with none of the files of the
  one before it, except Nix's cache of `gastrodili-ci`. The next start follows
  2 seconds after a job ends, passed or failed, and 15 when the runner itself
  failed to start or was killed. The runner's own logs stay 14 days in
  `/var/log/github-runner/<runner>`, which a job can write, and store paths
  stay until Nix's garbage collection.
- **`gastrodili-ci` keeps Nix's cache between jobs** in
  `/var/cache/gastrodili-ci/nix`, which `NIX_CACHE_HOME` names. Without it each
  job fetched the inputs of its devenv shell again: the first shell of a job
  took 17.2 s, with 33.8 s of CPU time, and 4.2 s and 3.7 s with it (simulated
  on this box, 2026-12-29). A job can write this folder, so a branch could
  change what a later gate runs, and make it pass. Nix 2.35.6 takes a changed
  entry for a locked input whose store path is gone, without an error. So the
  build of a release, which runs here too, gets an empty cache from
  `publish.yml`, and `gastrodili-publish` keeps none, because its jobs hold the
  passphrase of the deploy key. To empty the cache while no job runs:
  `ssh root@devbox 'systemctl stop github-runner-gastrodili-ci; systemctl clean
  --what=cache github-runner-gastrodili-ci; systemctl start
  github-runner-gastrodili-ci'`.
- The GitHub App `gastrodili-runners` registers them. Its installation covers
  that repository alone, with Administration, which GitHub asks for to add a
  runner. Root mints the token before the runner's user starts, and that user
  cannot read the App's key. nixpkgs' module would show the tokens in the
  process list, so `nixosModules/gastrodili-runners-registration.sh` and the
  configure step beside it take its place. When a runner fails to register
  after an update, compare them with `ExecStartPre` in nixpkgs'
  `github-runner/service.nix`.
- **What the runners reach.** Each has a network namespace of its own, so this
  box's loopback, with its browsers and agent servers, is not there. They
  leave through NAT. The raw table drops their packets to the tailnet, private
  networks and link-local addresses, because Tailscale puts its rules first
  in `FORWARD`, and `IPAddressDeny` of the unit refuses the same networks a
  second time. A job may use the Nix daemon. A build with a fixed output
  runs outside the namespaces as a user of the group `nixbld`, so the chain
  `nix-build-out` refuses the same networks and the loopback, except the
  resolver, to every Nix build on this box.
  `gastrodili-runners-network.service` makes the namespaces, the links and the
  chains and takes them away when it stops, so a rollback to a system without
  the runners leaves none of them. `ci/server-boot/checks/40-gastrodili-runners.py`
  covers that; the test machine starts neither runner.
- **What `gastrodili-publish` accepts.** GitHub cannot limit a repository's
  runner to one branch, so `ACTIONS_RUNNER_HOOK_JOB_STARTED` names a script
  that compares `GITHUB_WORKFLOW_REF` before the first step. A failed hook
  still lets steps with `if: always()` run, so a refusal kills every process
  of that user. GitHub then reports a lost runner, the journal has the line
  `Refused: gastrodili-publish runs only workflows of main`, and the unit
  starts again. Until GitHub gives the refused job up, after about 10 minutes,
  the new runner logs `A session for this runner already exists` and takes no
  job, so a publish waits that long.
- **The passphrase of the deploy key.** The runner also goes on with a job
  when it cannot start the hook, for example on a full disk. So the key on
  this box has a passphrase, which is the secret `DEPLOY_KEY_PASSPHRASE` of the
  GitHub environment `web-server`. That environment admits only `main`, so a
  job of another branch that gets past the hook holds a key it cannot open.
  It could still write to the backups folder.
- **The way to the web server.** `gastrodili-publish` reaches no tailnet
  address itself. `gastrodili-web-ssh.socket` gives its user, and nobody else,
  a socket that leads to port 22 of gastrodili-web, and the ssh configuration
  uses it.
- **root on this box can publish.** root reads the App's key and every job's
  memory, so whoever has root here could change the site or the repository.
  DECISION, Omer's to change: he accepts this for everyone who has root here,
  Enes included (2026-12-25), so do not ask him about it again.
- **`main` is the trust boundary.** The passphrase and the hook admit whatever
  stands on `main`, so a job's `GITHUB_TOKEN` must not write there. The ruleset
  `main takes changes from admins` of the repository sees to that
  (`gh api repos/OmerFarukOruc/gastrodili/rulesets`).
- Jobs of `gastrodili-publish` find these variables:
  `GASTRODILI_SSH_CONFIG`, an ssh configuration with the host
  `gastrodili-vps`, and `GASTRODILI_BACKUPS`,
  `/var/lib/gastrodili-publish/backups`, which stays between jobs. It holds
  the archive of each release published from here, about 42 MB each, and
  nothing deletes one.
- The App's key and the deploy key are the files `devbox-gastrodili-*.yaml` of
  nixos-secrets.
- To replace the App's key, lost or leaked, generate a new one under Private
  keys on the settings page of the GitHub App `gastrodili-runners`, because
  GitHub refuses to delete an app's only key. Delete a leaked one right then:
  until it is gone it can add runners and deploy keys and change the rulesets,
  so look at all three in the repository afterwards. Put the new key in its
  file of nixos-secrets, deliver it, switch devbox, restart both runners while
  no job runs (below), and see that both register again. Delete an old key that
  did not leak only then.
- To replace the deploy key, make a new pair with a new random passphrase, put
  the private half in its file of nixos-secrets, the passphrase in the
  environment (`gh secret set DEPLOY_KEY_PASSPHRASE --env web-server`, from
  stdin) and the public half in `publishKey` of
  `machines/gastrodili-web/configuration.nix`, and switch both hosts.
- On 2026-12-25 a gate took 6 to 8 minutes, the 8 at a load of 30 to 68 from
  a Nix build beside it, and at most 9.2 GiB, about half of it page cache.
  With a quota of 8 cores it was throttled in most periods (`cpu.stat`), also
  on an idle box, so the quota is 12 of the 16 cores.
- A switch restarts neither a runner nor its network, because that would end a
  job. A runner follows the new system after its next job, and the network after
  a boot. To apply both at once, run
  `ssh root@devbox systemctl restart gastrodili-runners-network` while no job
  runs, which also restarts both runners.
- `ssh root@devbox journalctl -u github-runner-gastrodili-ci -n 50` shows its
  jobs, and `gh api repos/OmerFarukOruc/gastrodili/actions/runners --jq
  '.runners[] | [.name, .status, .busy]'` whether GitHub sees both.

## Streamed desktop

`features.streamedDesktop` of the record turns on
`nixosModules/streamed-desktop.nix`: a light XFCE desktop for omer, which Omer
reaches from another machine over the tailnet through xrdp. A server with this
feature has no login session in its record; `sessions.hasGraphicalUser` (`machines/sessions.nix`) tells the modules
that give a graphical user fonts, a browser and the keyboard layout to apply
([Inventory](architecture.md#inventory)).

- **xrdp.** Each RDP login of omer starts a desktop of its own on an X server
  with the xorgxrdp driver, and a reconnect finds the same session again
  (sesman keeps a disconnected session). Nothing runs before the first login:
  the box has no display manager, and the netcup console keeps its login on
  tty1. `overlays/xrdp.nix` builds xrdp with x264, because nixpkgs builds it
  without an H.264 encoder; xrdp's own `gfx.toml` then prefers H.264, and a
  client that asks for it (FreeRDP's `/gfx:AVC420`) gets it.
- **Keyboard.** The session takes the keyboard layout that the client sends
  with the login. Since 0.10.7, xrdp maps the Turkish Q layout (RDP layout
  0x041F) to X's `tr`.
- **Session bus.** The session runs under `dbus-run-session`. sesman starts a
  second session for omer when a client asks for another color depth
  (`Policy=Default` in its `sesman.ini`), and a second `xfce4-session` on
  omer's systemd user bus ends at once. The Grok Build worker and the Amp runner
  start their own XFCE and labwc sessions, each on a session bus of its own
  (`dbus-launch` and `dbus-run-session`, read from the Debian box on
  2026-10-27).
- **Nothing on the public interface.** xrdp opens no firewall port. It answers
  on tailscale0, which the firewall trusts, and the assertion of
  `nixosModules/tailscale.nix` fails the evaluation when a port gets opened.
  xrdp listens on every address, as sshd does, so the firewall is the only
  guard.
- **First use.** The workstations have Remmina
  (`home-manager/profiles/workstation.nix`): open its `devbox` profile and log
  in as omer with omer's password, the one `sudo` asks for on devbox (the hash
  is in `devbox-omer-password-hash.yaml`). Turn on Save password at that login, and
  Remmina keeps the password in the session's Secret Service and connects
  without asking from then on. It does so only when the Secret Service has the
  `default` alias, which step 2 of `home-manager/README.md` checks; without
  it, Remmina keeps the password in the profile file, and the next Home
  Manager switch replaces it. A Home Manager step writes the profile with
  `password=.`, the value that tells Remmina to read the Secret Service, so a
  profile the step writes anew still finds a password stored earlier. The
  step also turns on dynamic resolution, so the desktop follows the window
  size. Without it, a quick connect from nixos-desktop on 2026-10-30 kept the
  size Remmina read from its window before the window mapped, 644x480. The
  profile shares the PC's home folder, which appears on devbox under
  `~/thinclient_drives` while the session runs, where devbox's agents can read
  and write it too, and asks for the session's sound (the Audio bullet below).
  The step also sets Remmina's RDP keyboard layout to Turkish Q. Remmina's
  default colour depth ("Automatic") gets H.264 from xrdp.
- **Scale.** Remmina on Wayland is drawn at a whole-number scale that KWin
  resamples to a fractional Plasma scale, so devbox's desktop looks soft.
  Under Plasma, Remmina's wrapper starts it on X11 at the whole-number scale
  nearest to Xft.dpi divided by 96, and sets `GDK_DPI_SCALE` so its own text
  keeps Plasma's size. nixos-desktop (1.7) gets 2: a maximized window gave a
  1876x979 desktop on 2026-10-30, and Omer found it sharper than the Wayland
  window. nixos-rog (1.25) gets 1, so Remmina's icons and devbox's desktop
  draw at 80% of Plasma's size, one remote pixel per screen pixel. Under niri
  Remmina stays on Wayland. Setting `GDK_BACKEND` before the start skips the
  wrapper. Remmina runs one instance, so a running Remmina keeps its backend;
  quit it (`remmina --quit`) before a start that should change it.
- **Network.** The tailnet policy, in the Tailscale admin console, grants TCP
  3389 on devbox to nixos-desktop (`tag:desktop-relay`); nixos-rog and
  nixos-latitude reach it as Omer's own devices, through the grant that lets
  members reach every device.
- **Remmina check.** A run in a NixOS VM on 2026-10-28 with
  Remmina 1.4.43 as the client showed the `tr` layout, H.264, ı, ş and ğ, and
  pointer moves that reach the desktop at once. sesman refuses root logins,
  which it allows by default. The XFCE screensaver is off, because it would
  lock the Grok Build worker's session, and xrdp checks the password at every
  login and reconnect.
- **Logs.** xrdp's logs go to the journal, where the NixOS module sends them to
  `/dev/null`, so a failed xrdp unit shows in `systemctl --failed`.
- **Audio.** PipeWire runs on the box, because `programs.labwc` of the agent
  runtime turns on nixpkgs' `services.graphical-desktop`, which turns PipeWire
  on. nixpkgs' `services.xrdp.audio` loads only a PulseAudio module, so
  `pkgs/pipewire-module-xrdp.nix` packages xrdp's PipeWire module, and
  `/etc/xdg/autostart/pipewire-xrdp.desktop` runs its `load_pw_modules.sh`
  when XFCE starts in an xrdp session. The script ends the `pw-cli` process
  that held the module for the previous login, starts a new one that adds the
  `xrdp-sink` and `xrdp-source` nodes, and makes them the defaults. It also
  forces a PipeWire quantum of 2048 samples. That `pw-cli`, the default nodes
  and the quantum stay after a logout until the next login or a PipeWire
  restart, and they apply to every PipeWire client of omer. A client hears the
  sound when it asks for it, as Remmina's `devbox` profile does
  (`sound=local`). During a session,
  `wpctl inspect @DEFAULT_AUDIO_SINK@ | grep node.name` on the box prints
  `xrdp-sink`.
- **Why not Sunshine.** Sunshine with Moonlight was the other route. In the
  NixOS VM test of 2026-10-27 that measured both, on 4 cores of nixos-desktop, the whole VM used 0.99
  cores on an idle desktop with Moonlight connected and 0.08 with an RDP
  client, and 1.62 and 0.84 while playing a 1080p video. Sunshine also needs an
  X session logged in as omer from boot, with no screen lock.

## Memory and logs

The host sets zram swap of 16 GiB, `vm.swappiness` 100 and journald's cap at 2
GiB, each over the shared value. The host has no systemd-oomd swap kill,
because `nixosModules/memory.nix` sets it on `app.slice` of the workstations
only. The same module's memory-pressure kill does run here: systemd-oomd
watches the slices of omer's user manager, and
`memory-pressure-snapshot.service` writes a process snapshot to
`~/.local/state/oom-snapshots/` when pressure rises
([Out of memory](recovery.md#out-of-memory)). `/tmp` stays on the disk, loses
files untouched for 7 days, and keeps `/tmp/tmux-*`, `/tmp/.X11-unix` and `/tmp/.ICE-unix`.
Under `/tmp/agents`, where agents keep scratch folders, only the modification
time counts (`mM:7d`): a file goes 7 days after its last write, however often
it is read, because one recursive `grep` over the folder used to refresh every
access time and nothing expired. A file copied with an old modification time,
such as one from `tar -x` or `cp -p`, can go the next night. What must last
longer belongs under `~/`; a process that holds `flock` on a folder keeps
tmpfiles out of it for that long.

## Boot test in a VM

The flake check `devbox-boot-bios` boots the host's own configuration
with NixOS's VM test driver (`ci/server-boot.nix`, disko's `makeDiskoTest`)
under SeaBIOS, the firmware the netcup box boots with (it has no
`/sys/firmware/efi`). The builder needs the Nix system feature `kvm`. For a
faster boot test, run locally on a host with working KVM acceleration. Without
it, as on devbox itself, the driver's limit of 3600 s ends the run before the
last check: on 2026-12-23 the checks of `30-enes.py` alone took 2297 s there.

```sh
scripts/build.sh .#checks.x86_64-linux.devbox-boot-bios
```

The test installs the host's disk layout (`disk.nix`) and system from an
installer VM, including Limine's BIOS stage. It then reboots from that disk
without QEMU's kernel loader, so the firmware and Limine start the system. The
Python checks of `ci/server-boot/checks/` run last. They wait for sshd,
tailscaled, systemd-networkd, getty, Caddy and the telemetry units, and cover the
address and routes from the sops template, the sshd listeners and settings, the
users, the firewall, the sysctls, the disk layout, and the swap, journal and
/tmp settings. The telemetry check ([Telemetry](#telemetry)) covers the
collector and auditd. A connection from outside the VM to port 2222 must get no
answer, and must get sshd's banner once the test opens that port. A failed
build prints the end of the driver's log, and `nix log <derivation>` on that
host prints all of it. Nix caches a pass until the host or the test changes,
and `ci/checks.sh` only checks that the flake still names the test.

To add a check, put Python in a new file of `ci/server-boot/checks/`. The files
run in path order on `machine` (the booted host), and all files share one
Python namespace, so give a variable or a function a name that only your file
uses. Test values for a new sops key go in `ci/server-boot/secrets.yaml`, under
the key the host reads. `ci/server-boot/modules/sops.nix` points every secret
that names its own `sopsFile` on the host at the test file, so a new key needs
nothing else. It also compares the first part of each `key` of the host's
`sops.secrets` (all but `binary` secrets and whole-file reads) with the keys of
that file and the two password hashes the build adds (`omer-password-hash`,
`root-password-hash`) when Nix evaluates the check, and stops with the names of the missing keys; the VM
would otherwise time out 900 s after boot, because sops-install-secrets
installs no secret when one key is missing, and the network template then gets
no address. A NixOS module that only the test machine loads, such as a stub of
an external service, goes in `ci/server-boot/modules/`. The test machine has no
tailnet address, so `ci/server-boot/modules/services.nix` starts
[Rex](#rex)'s login server without its tailnet listener, and the checks wait
for the unit and compare the accounts file that the sops template renders with
the test login.

`ci/server-boot/modules/sops.nix` gives the test machine a sops file with test
values under the real key names, encrypted for an SSH key that the build makes,
so sops-nix's real activation runs. The installer's disk is 16 GiB instead of
the box's 2 TiB, and the root partition takes the rest.

`ci/server-boot/modules/services.nix` and `ci/server-boot/checks/20-services.py`
cover the web names, the containers and the agent runtime. Caddy starts with
its config and answers the host's names with test certificates, and the
firewall drops a connection to port 443 from outside. A forged
`Tailscale-User-Login` does not reach any backend. Docker and Podman answer as
omer through their user sockets, a port that Docker publishes lies outside the
host's outbound range and answers, to a client on loopback and to a client at
the host's own global address, and a busybox image that the build puts on
the disk runs under both. The second client stands for a tailnet peer. RootlessKit 3
tries to keep the source address of a client that is not on loopback
(`--source-ip-transparent`, on by default), and never tries it for a loopback
client. `box-browser status` passes, and the Chromium of
nixpkgs' Playwright, found through omer's session variables, loads a local page
headless. `ci/server-boot/checks/30-enes.py` covers enes's login settings, sudo
password, web passwords, instructions and the owner rule of both Ovis ports; it
starts no Core, Ovis or OpenChamber. `ci/server-boot/checks/35-update-fixer.py`
starts and stops the units of [Update fixer](#update-fixer) as omer, with probes
in place of the agent and the checks that try what those must not reach.

The test shows that the layout installs, that Limine boots from it under BIOS,
that the units start, and that the template and the user
settings work with sops-nix's real activation. It does not show that the box's
own host key opens the real secrets files, that the netcup network works, that
Tailscale logs in, that a tailnet peer reaches sshd, that Threadsift, OpenSEO and
stay-green start (they need a registry, a Cloudflare tunnel or a Teams sign-in,
so the test turns them off and checks only the rendered secrets of Threadsift),
that Let's Encrypt issues the host's certificates with the real Cloudflare token, or that the BIOS stage installs from the kexec
installer. The cutover proves the real certificates and the tailnet address. It also does
not cover the VGA console. QEMU gives the test only a serial console and no
guest agent channel, so `qemu-guest-agent` does not start. The VM has 1 GiB of RAM instead of 62 GiB,
and a 9p `/nix/store`, which is disko's test wrapper.

`configuration.nix` sets `services.smartd.enable = false`, because smartd
failed to start in a VM test (`smartd.service: Failed with result 'exit-code'`)
on a virtio disk, the kind this host has, and `nixosModules/monitoring.nix`
enables smartd unless a host says otherwise.

## What no test covers

A deploy rolls back when a system unit fails during the switch or root's
session check fails ([Deploys](#deploys)). After a deploy, run `systemctl
--failed`, `systemctl --user -M omer@ --failed`, the same for `enes@` as root, and
`sudo -u threadsift env XDG_RUNTIME_DIR=/run/user/1100 systemctl --user --failed`
on the box, and `timeout 5
busctl --user call org.freedesktop.secrets /org/freedesktop/secrets
org.freedesktop.DBus.Peer Ping` as omer, because a keyring daemon that hands
off to a desktop's daemon stops as `inactive` and leaves both lists empty
([Agent runtime](#agent-runtime)). These show only in daily use:

- **The run user's isolation.** The boot check covers the empty subordinate
  uid range, the sysctl, the sudoers line, the firewall rules, one loopback
  connection each way and a probe that `sl-factory` runs through three firewall
  reloads. No check covers the first reload over the fence of an older
  configuration on a live host, the terminal sharing, Core's foreground identity
  behind sudo, or the reach of `sl-factory` on the real tailnet. The
  fence lets `sl-factory` ask the local resolver, which forwards tailnet names
  to Tailscale as root's own process, so `sl-factory` can resolve a peer's name
  and still cannot connect to it.
- **The fence of `threadsift`.** The boot check asserts nothing about the
  chain `threadsift-out`, its jumps or the start check of `user@1100.service`.
  After a deploy, `iptables -S OUTPUT` and `ip6tables -S OUTPUT` each list two
  jumps to it, and `sudo -u threadsift curl -m 3 http://127.0.0.1:2222` is
  refused while `sudo -u threadsift curl -m 5 https://example.com` answers. No
  run has sent a packet to one of the rejected private ranges.
- **MagicDNS.** The boot VM's tailscaled is logged out and pushes no DNS
  configuration. After a deploy, `tailscale debug prefs | jq .CorpDNS` prints
  `true`, `resolvectl status tailscale0` lists the tailnet's suffix, and
  `getent hosts github.com` still answers.
- **The Grok Bot units.** The boot VM turns `features.grokBotBox` off, because
  its 1024 MB cannot hold the two apps. After a deploy, `box-browser --app
  <account> start` starts an account's units, and `box-browser --app
  <account> status` then checks the three units and DevTools
  ([Grok Bot app](box-browser.md#grok-bot-app)).
- **omer's and threadsift's user units.** A root deploy checks only root's
  own services, so a failed Home Manager unit of omer, such as stay-green, or of
  `threadsift` rolls nothing back. As root,
  `systemctl --user -M threadsift@ --failed` lists the second user's.
- **Units that keep their old version.** OpenChamber, the Amp runner,
  the Amp orb provider, the Grok Build worker and the Claude Remote Control
  servers set `X-SwitchMethod = "keep-old"` in `machines/devbox/`, so a deploy
  does not start their new version. `openchamber-refresh.timer` restarts
  OpenChamber later, the Amp runner and the orb provider restart into Amp's
  own update, and the Grok Build worker and the Remote Control servers run their
  old version until they restart.
- **Amp's own build.** No check covers the first download of
  `~/.amp/bin/amp` or the self-update restart of the Amp runner and the orb
  provider; `journalctl --user -u amp-runner -u amp-orb-provider` shows both.
- **Quoted environment values.** stay-green's schedule is quoted in
  `machines/devbox/home.nix`; without the quotes systemd splits the value at a
  space, and no unit fails.
- **ACME orders.** A failed order shows as `activating`
  ([Web names](#web-names)), and nothing checks that Caddy starts after the
  orders; Caddy down after a renewal shows it.
- **The streamed desktop.** H.264 from xrdp (`overlays/xrdp.nix`), the `tr`
  layout, the reconnect to the same session, and the desktop that starts only
  at the first login show at the next RDP login.
- **The gastrodili host health check's unit.** `scripts/test-gastrodili-health.sh`,
  which `ci/gate.sh` and the `validate` workflow run, drives the script
  against stand-ins for ssh, GitHub, Tailscale and the control addresses, and
  the gastrodili-web VM test covers the server's side. The unit's sandbox, the
  hand-off of the root-made key to `gastrodili-health`, `tailscale status`
  as that user and the login over the real tailnet show at its first run
  after a deploy: `journalctl -u gastrodili-health -o cat -n 30` ends with
  `result: passing`.
- **The hourly install.** `nixos-upgrade.service` switches with no rollback
  timer, session check or SSH check, so a unit that fails after its switch
  stays failed.
- **Rex's tailnet listener.** The test machine's tailscaled is logged out, so
  the VM starts the login server without the listener on port 7297, and so
  without `tailscale wait`. After a deploy, `ss -Hltn 'sport = :7297'` on the
  box and a `rex ls` from nixos-rog show that the listener answers
  ([Rex](#rex)).
- **A unit that fails only at boot.** The `upgrade-boot-check` VM check
  proves the fallback after a failed boot check on a UEFI Limine VM, not on
  devbox's BIOS boot.
- **The night reboot.** Only the fallback reboot of `upgrade-boot-check`
  runs in a VM, at a clock set to 04:00. No test reboots for a kernel change;
  the assertion in `nixosModules/auto-upgrade.nix` only ties the window to the
  time zone.
- **deploy.sh's own checks on devbox.** The `deploy-script` VM check runs the
  rollback, the session check's ignore list and the boot entries on a VM that
  deploys to itself ([Test deploy.sh in a VM](deploy.md#test-deploysh-in-a-vm)).
  No test deploys to devbox over SSH as root, and nothing checks that omer's
  sudo asks for a password.

## Streamed desktop CPU

A NixOS VM test on nixos-desktop measured the streamed desktop on 2026-10-28.
These are VM numbers: the VM had 4 cores of nixos-desktop's CPU, not the netcup
box's. Each cell is the average busy cores over 30 seconds, from
`/proc/stat`. The load ran in the VM itself as
omer, in the RDP session: Chromium on a 20000-line text page that a script scrolls,
and Chromium on a 20 s looping 1080p VP9 video, a synthetic test pattern that
Chromium decodes in software on a host with no GPU. The client asks for H.264 at
1920x1080 (`/gfx:AVC420`) and gets x264 from xrdp.

| Load | whole VM | `xrdp` process | `Xorg` of the session |
| ---- | -------- | -------------- | --------------------- |
| idle desktop | 0.06 | under 0.01 | under 0.01 |
| scrolling page | 0.83 | 0.18 | 0.13 |
| video 1080p | 0.75 | 0.15 | 0.07 |

The measurement listed the six busiest processes, and on the idle desktop neither
`xrdp` nor `Xorg` was among them, behind processes at 0.00. Chromium itself
used 0.37 cores while scrolling and 0.42 while playing video.
The host's steal time (CPU that the host took from the VM) was at most 0.01
cores in that run; a busy host gives other numbers.
