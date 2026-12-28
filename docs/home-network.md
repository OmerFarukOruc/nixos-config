# Home network

How the home line reaches Discord and NextDNS: the router's DPI bypass and DNS,
the NextDNS profile every device shares, where each device gets its DNS, and
the Windows installations. Read it before you change DNS, NextDNS, zapret2 or anything on the
router, or when Discord or a site stops working at home.

A date in this guide marks a measurement or a reading of a setting on that day.

- [Layout](#layout)
- [DNS design](#dns-design)
- [How to check](#how-to-check)
- [Diagnose](#diagnose)
- [Router](#router)
- [Router bypass](#router-bypass)
- [Router DNS](#router-dns)
- [NextDNS profile](#nextdns-profile)
- [Tailnet names](#tailnet-names)
- [NixOS hosts](#nixos-hosts)
- [Windows PC](#windows-pc)
- [Decisions](#decisions)

## Layout

The line is Türk Telekom PPPoE (`ppp1` on the router, a CGNAT address, IPv4
only in practice). Its DPI resets TLS connections to Discord by SNI, and its
plain DNS answers `discord.com` with a block page (`195.175.254.2`).

```
LAN device ──► router ── nfqws2 bypass on ppp1 ──► ISP ──► Discord
   │              └── DNS proxy ── DoT/DoH ──► NextDNS (one profile)
   │
tailnet device ── Tailscale DNS (100.100.100.100) ── DoH ──► NextDNS (same profile)

nixos-rog, nixos-desktop: own zapret2 on their uplink, DNS from Tailscale
Windows on the laptop:    DNS from the router, own winws2 bypass stopped
Windows on the PC:        own NextDNS DoH until its next boot, winws2 stopped
iPhone:                   its own NextDNS DNS profile, always
```

Every LAN device goes through the router's bypass. The NixOS hosts' own
zapret2 is in [DPI bypass](architecture.md#dpi-bypass).

## DNS design

The NextDNS profile ID is set in two places, and devices inherit it. The
iPhone keeps its own copy on purpose: Omer does not keep Tailscale connected
on it, and only a setting on the phone filters it on mobile data
([Tailnet names](#tailnet-names)). The Windows installation on nixos-desktop's
second SSD still holds a copy until its next boot ([Windows PC](#windows-pc)). Blocklists, the Allowlist and every other filter setting live in the
profile itself ([NextDNS profile](#nextdns-profile)).

The target, with the exceptions above:

| Source | Serves | Set in |
|---|---|---|
| Router DNS proxy | every device on the home LAN that does not take Tailscale's DNS: guests, the TV, both Windows installations | `dns-proxy` upstreams ([Router DNS](#router-dns)) |
| Tailscale's global nameserver | every device that takes Tailscale's DNS, at home and away: nixos-desktop, nixos-rog, nixos-latitude, devbox | the tailnet's DNS page in the admin console ([Tailnet names](#tailnet-names)) |

Two is the least that covers every device: a device that never runs Tailscale
can only inherit from the network, and a device that leaves home needs a
setting that travels with it. Tailscale's setting reaches each tailnet device
without a setting on the device, gives it tailnet names, and passes its
Tailscale name to NextDNS (`device_name=` in the DoH address), so the Logs tab
names it.

| Device | Public names go to | When Tailscale DNS is off |
|---|---|---|
| nixos-desktop, nixos-rog, nixos-latitude | Tailscale (`--accept-dns=true`, `nixosModules/connectivity.nix`) | the network's DNS: the router at home |
| devbox | Tailscale (`nixosModules/server-access.nix`) | netcup's resolvers |
| Windows on the ROG laptop (`windows-rog`) | the router, over DHCP | the network's DNS, without NextDNS, away from home |
| Windows on nixos-desktop's second SSD | its own NextDNS DoH, until its next boot ([Windows PC](#windows-pc)) | — |
| iPhone | its own NextDNS DNS profile, at home and away, which also overrides Tailscale's DNS ([Tailnet names](#tailnet-names)) | the same profile |

Until 2026-12-17 the NixOS hosts also sent DNS over TLS straight to the
profile, and Windows carried the profile in its adapter DoH settings. On the
NixOS hosts both routes carried the routing domain `~.`, so
systemd-resolved sent each lookup down both. The NixOS hosts and windows-rog
no longer configure NextDNS; nixos-desktop and nixos-rog keep the ID in sops
for checks only.

Trade-offs:

- A NixOS host's public lookups depend on `tailscaled`. When it stops,
  Tailscale removes its DNS settings and the network's DNS answers: the router
  at home, which still reaches NextDNS, and an unfiltered resolver elsewhere.
  On nixos-desktop and nixos-rog a Wi-Fi sign-in page turns Tailscale's DNS off
  by itself ([DNS](nixos-rog.md#dns)).
- Tailscale's resolver fails on Windows, so Windows keeps
  `--accept-dns=false` and has no NextDNS away from home. On 2026-12-17, on
  windows-rog (Windows 11, Tailscale 1.106.6, home Wi-Fi), with
  `--accept-dns=true` `tailscale dns query example.com A` returned
  `RCodeServerFailure` after 5 s and every public name failed. tailscaled's
  connections to `45.90.28.0:443` piled up in `LAST_ACK`, while curl
  (Schannel) got 200 from the same DoH endpoint and nixos-rog on the same
  laptop and Wi-Fi resolved through Tailscale. A Tailscale service restart and
  unloading WinDivert changed nothing; the cause is unknown. To try again, run
  the toggle in [Windows PC](#windows-pc). Short names such as `devbox` work
  without it through the DNS suffix on the Tailscale adapter.

## How to check

Each check fetches `https://x<random>.test.nextdns.io/`, which answers with
`"status": "ok"` when the lookup reached the profile and
`"status": "unconfigured"` when it did not. Never paste the output anywhere
public: it holds the public IP.

| Device | Command | Expect |
|---|---|---|
| NixOS host | `curl -s "https://x$(date +%s%N).test.nextdns.io/" \| jq '{status,protocol,clientName,deviceName,profile}'` | `ok`, `DOH`, `tailscale`, the host name, and the profile fingerprint |
| devbox, or another tailnet device | the same, over `ssh omer@devbox` | `ok`, `DOH`, `tailscale`, `devbox` |
| The router, as any LAN device sees it | the `kdig` command in [Router](#router), from a NixOS host | `ok`, `DOT` or `DOH`, and the same `profile` as the line above |
| windows-rog | `windows-rog`, then in PowerShell `$h = 'x' + [guid]::NewGuid().ToString('N').Substring(0,12) + '.test.nextdns.io'; curl.exe -s "https://$h/"` | `ok`, `DOT` or `DOH`, `unknown-dot` or `unknown-doh` (the router) |
| iPhone | Safari on `https://test.nextdns.io`, on Wi-Fi and on mobile data | `ok` both times |

Tailnet short names:

| Device | Command | Expect |
|---|---|---|
| NixOS host | `getent hosts devbox` | a `100.x` address |
| windows-rog | `[Net.Dns]::GetHostAddresses('devbox')` in PowerShell | a `100.x` address |

The sources themselves: `tailscale dns status` on a NixOS host lists
`https://dns.nextdns.io/<profile-id>?…` under "Resolvers", and
`resolvectl domain tailscale0` prints `~.`; on the router,
`ndmc -c "show dns-proxy" | grep dns_server` lists the three upstreams of
[Router DNS](#router-dns). Compare a profile ID against the sops secret with
`sudo grep -q` ([NextDNS profile](#nextdns-profile)).

## Diagnose

### Several unrelated sites fail

Check the route before changing DNS or restarting equipment. On nixos-desktop,
Ethernet and home Wi-Fi normally share one fiber line. A phone hotspot gives
an independent comparison. A connected hotspot alone says nothing about
which connection carried a request.

```sh
nmcli -f DEVICE,STATE,CONNECTION device
ip -4 route get 1.1.1.1
resolvectl query example.com
for dev in enp14s0 wlp15s0; do
  curl -q -4 --noproxy '*' --interface "$dev" --max-time 6 -sS -o /dev/null -w "$dev %{http_code} %{time_connect} %{time_appconnect}\n" https://1.1.1.1/
done
```

Test only connected interfaces. The last check skips DNS and prints the
HTTP status and seconds to TCP and TLS completion. A redirect counts as
a response. Repeat with a second destination and record the time. A ping
can succeed while new TCP connections fail. A rejection before TCP connects
cannot be explained by the lookup for that request. ICMP type 3 code 13
reports a filtering decision. It does not identify the policy or prove a
CGNAT fault.

If only name lookups fail, compare `resolvectl domain`, `tailscale dns status`
and the router's `show dns-proxy` locally. Test a public name and a tailnet
name separately. Record the current settings and change one client at a time.
Turning off DNS acceptance on one client also affects MagicDNS there.
Changing the global override affects other clients too.

### Desktop connection preferences

NetworkManager stores the saved Wi-Fi profiles on the desktop. After a
reinstall or a profile change, check them with
`nmcli -f NAME,AUTOCONNECT,ACTIVE connection show`. Home Wi-Fi should
reconnect automatically. The phone hotspot should require manual selection.
To repair existing profiles, substitute the saved connection names below.

```sh
nmcli connection modify '<hotspot>' connection.autoconnect no
nmcli connection modify '<home-wifi>' connection.autoconnect yes
```

With both home links healthy, check that `ip -4 route get 1.1.1.1` selects
Ethernet. The lower route metric wins. NetworkManager can temporarily add
20000 to a route's metric when its connectivity check fails. Wi-Fi
autoconnect priority only selects among candidates for the Wi-Fi device.

### The netcup panel times out

The netcup panel and API (`www.servercontrolpanel.de`) can fail from home while
other sites load. On 2026-12-28 at 18:14 UTC the connection opened and the TLS
handshake timed out on nixos-rog and nixos-desktop, while devbox reached it. At
20:00 UTC both PCs loaded it again. The cause is unknown. While it fails, go
through devbox, with the second command in another terminal. Its new profile
folder makes Chromium start apart from an open window, which would ignore the
proxy.

```sh
ssh -N -D 127.0.0.1:18080 devbox
chromium --user-data-dir="$(mktemp -d)" --proxy-server=socks5://127.0.0.1:18080 https://www.servercontrolpanel.de/scp-ui/
```

### DNS and Discord

For a problem specific to Discord or a DNS profile, work through these steps.

1. DNS reaches NextDNS: run the device's check in [How to check](#how-to-check).
   `"status": "unconfigured"` means the device left NextDNS.
2. The router bypass runs: `/opt/etc/init.d/S51nfqws2 status` on the router.
3. Discord connects through the router. Test from a client with no bypass of
   its own: the Windows PC with `winws2` stopped, or a NixOS host with its own
   bypass stopped for the test. A NixOS host with `nfqws2@default` running
   passes without the router too, so it proves nothing about the router.

   ```sh
   sudo systemctl stop nfqws2@default
   for h in discord.com gateway.discord.gg cdn.discordapp.com discord.gg updates.discord.com; do
     printf '%-24s %s\n' "$h" "$(curl -s -o /dev/null -w '%{http_code} %{errormsg}' --max-time 6 "https://$h")"
   done
   sudo systemctl start nfqws2@default && systemctl is-active nfqws2@default
   ```

   An HTTP response such as 403 or 404 confirms TLS completed. For `000`,
   check curl's error. A reset alone does not identify its source.
   Run the loop several times, because a strategy that works
   only in part fails some runs. The step is done when the last command prints
   `active`. curl with OpenSSL 3.5 sends a post-quantum key share, which makes
   the ClientHello as large as a browser's; `--curves X25519` gives the small
   one. A strategy can pass one size and fail the other.
4. Match the symptom:

| Symptom | Likely cause | Go to |
|---|---|---|
| Discord hosts reset on every device | router bypass stopped, or the ISP changed its DPI | [Router bypass](#router-bypass) |
| Discord hosts resolve to `195.175.254.2` or time out | DNS left NextDNS, or a device cached the block page | [Router DNS](#router-dns) |
| Text works, voice does not connect | voice rule no longer effective | [Router bypass](#router-bypass) |
| A name resolves to `0.0.0.0` on every device | a NextDNS list blocks it; Logs shows the blocked query | [NextDNS profile](#nextdns-profile) |
| A name resolves, but TLS fails or resets on every device | the router's auto-list treats a healthy host | [Router bypass](#router-bypass) |
| `test.nextdns.io` passes, but a browser shows "no profile" | the browser resolves names itself | [Windows PC](#windows-pc) |
| A site breaks only on a NixOS host | zapret2's auto-list on that host | [DPI bypass](architecture.md#dpi-bypass) |
| A game refuses to start on the Windows PC | WinDivert loaded | [Windows PC](#windows-pc) |

## Router

Keenetic Hopper DSL (KN-3610), KeeneticOS 5.1.8, EN7516 dual-core 900 MHz
(Entware architecture `mips`), 256 MB RAM, with Entware on its internal
storage. Its address is the default gateway (`ip route show default`), written
`<router-ip>` below. The web panel is `http://<router-ip>`, its command line is
`http://<router-ip>/a`.

Entware's SSH server (dropbear) listens on port 222 for `root`. The router
web login and Entware login are separate. Check that the current Windows
account has the expected key before relying on SSH. Verify the host key
against a trusted record before accepting a new fingerprint.

```powershell
$key = Join-Path $HOME '.ssh\keenetic_entware'
if (Test-Path -LiteralPath $key -PathType Leaf) {
  ssh -i $key -p 222 -o BatchMode=yes -o IdentitiesOnly=yes 'root@<router-ip>' /opt/etc/init.d/S51nfqws2 status
}
```

Without the key, search for `nfqws2` in the web CLI's `show processes`.
That confirms the process exists. Keep the full output private. Before a
router change, save `startup-config` under General System Settings → System
Files. Back up the Entware files separately. Verify access to the backup
before disabling anything. Disabling OPKG also stops Entware SSH.

The public key is in `/opt/etc/dropbear/authorized_keys`, with a copy in
`/opt/root/.ssh/authorized_keys`. Agents never type the router's passwords:
Omer logs in, and an agent reads pages or puts a command in the web command
line for him to send. `show running-config` prints the PPPoE login and the
NextDNS account token, so filter it with `grep` or `sed` and never copy it.

Without a router key, an agent on a NixOS host still sees which profile and
protocol the router's DNS uses:

```sh
h="x$(date +%s%N).test.nextdns.io"
ip=$(nix shell nixpkgs#knot-dns -c kdig +short @<router-ip> "$h" A | tail -1)
curl -s --resolve "$h:443:$ip" "https://$h/" | grep -oE '"(status|protocol|profile)": *"[^"]*"'
```

On 2026-11-18, before and after a router reboot, this printed
`"protocol": "DOH"` and the same `"profile"` fingerprint as a query from
nixos-rog.

## Router bypass

`nfqws2-keenetic` 1.3.3 (nfqws2 1.0.7) from its opkg feed.

| Path | Purpose |
|---|---|
| `/opt/etc/nfqws2/nfqws2.conf` | live config (`.orig` beside it is the package default) |
| `/opt/etc/nfqws2/lists/user.list` | always-treated domains (Discord) |
| `/opt/etc/nfqws2/lists/auto.list` | domains nfqws2 added itself |
| `/opt/etc/nfqws2/lists/exclude.list` | never treated, even when on another list |
| `/opt/var/log/nfqws2.log` | auto-list decisions |
| `/opt/etc/init.d/S51nfqws2` | `start`, `stop`, `restart`, `reload`, `status` |

The original Windows installation kept copies of the config and lists in
`C:\zapret\user\router\`. Verify they exist and match the router before
using them for recovery.

In force:

- Interface `ppp1`, IPv4 only, `MODE_AUTO`.
- TCP 443, TLS only: `--payload=tls_client_hello --lua-desync=multidisorder:pos=2:seqovl=1`.
- QUIC off (`NFQWS_ARGS_QUIC=""`, 443 not in `UDP_PORTS`). QUIC to Discord is
  not blocked on this line.
- Discord voice on UDP `19294-19344,50000-50099`:
  `--filter-l7=stun,discord --payload=stun,discord_ip_discovery --lua-desync=fake:blob=0x00000000000000000000000000000000:repeats=2`.
  Discord voice stayed up through the router while Call of Duty ran on the
  Windows PC (Omer, 2026-11-18).
- IP-list profiles off (`NFQWS_ARGS_IPSET=""`).
- The package's iptables rules queue the first 15 packets of each connection
  in both directions, so the auto-list sees replies.
- No Keenetic access policy named `nfqws` exists, so every LAN device is
  processed. To limit it, create that policy in the router UI and put devices
  in it.
- The package default is Russia-oriented: YouTube and Google lists, rotating
  strategies, and a UDP rule on ports 49152-65535 that would touch game
  traffic. Do not restore it blindly.

Operations, over SSH:

```
/opt/etc/init.d/S51nfqws2 status
/opt/etc/init.d/S51nfqws2 restart
cat /opt/etc/nfqws2/lists/auto.list
tail -30 /opt/var/log/nfqws2.log
opkg update && opkg upgrade nfqws2-keenetic
```

Lists:

- A site broke after the auto-list added it: delete its line from `auto.list`
  and add the domain to `exclude.list`.
- Force a site to be treated: add it to `user.list`.
- Keep Microsoft domains excluded; they break when treated. `com.tr`,
  `gov.tr` and `edu.tr` are excluded as whole zones, so unblocking one
  `.com.tr` site needs the `com.tr` line replaced by specific domains.
- The strategy is tuned for Discord. An auto-added site that needs another
  strategy needs its own profile with its own list.

To try another strategy, edit `NFQWS_ARGS`, `restart`, and repeat step 3 of
[Diagnose](#diagnose). The PC's repeat-tester starts `winws2` locally, so it
cannot score a router strategy. It scored these on the Windows PC, on this
line, on 2026-11-18:

| Strategy | Small ClientHello | Large ClientHello |
|---|---|---|
| `multidisorder:pos=2:seqovl=1` (in use) | 36/36 | 36/36 |
| `fake:blob=fake_default_tls:tcp_md5:repeats=1` (the NixOS hosts) | 36/36 | 36/36 |
| `fake:blob=0x00000000:tcp_md5:repeats=1` | 36/36 | 36/36 |
| `fake ... tcp_md5` + `multidisorder:pos=1,midsld` | 36/36 | 36/36 |
| `hostfakesplit:tcp_md5:repeats=1` | 24/24 | 24/24 |
| `fakedsplit:pos=midsld:tcp_md5` | 24/24 | 24/24 |
| `multisplit:pos=1` and other split-only or disorder-only variants | 9 to 14 of 24 | 24/24 |

Split-only strategies pass the scanner, which uses the large ClientHello, and
fail about half the time for the small one. The strategy in use is also the
Türk Telekom preset of `cagritaskn/SplitWire-Turkey` (`presets2.txt`) and
`alimali54/zapret-win-turkey`.

Voice has no automated test: join a voice channel. When voice fails while text
works, compare the voice rule with the last profile of upstream
`preset2_example.cmd` in `bol-van/zapret-win-bundle`, or try `repeats=6`.

Install facts: the router already had OPKG, Netfilter modules, Xtables-addons,
Traffic Control and the SSH server. Entware's `opkg` fetched its HTTPS feed only
after the busybox `wget` link at `/opt/usr/bin/wget`, which shadowed
`/opt/bin/wget` (wget-ssl), was removed. Keep internal storage mounted and
intact when troubleshooting. Erasing it destroys the Entware installation.
Verified after a router reboot (2026-11-18, reported by Omer; router uptime
and `S51nfqws2 status` were not read): from nixos-rog with its own bypass
stopped, requests to `discord.com`, `gateway.discord.gg` and
`cdn.discordapp.com` passed in 3 rounds (9 of 9), so the router bypass ran
without a manual start.

## Router DNS

The router's DNS proxy is the NextDNS source for every LAN device that does
not take Tailscale's DNS ([DNS design](#dns-design)). It forwards to NextDNS
(running and startup config, read 2026-12-17):

```
dns-proxy
    tls upstream 45.90.28.0 853 sni <profile-id>.dns.nextdns.io
    tls upstream 45.90.30.0 853 sni <profile-id>.dns.nextdns.io
    https upstream https://dns.nextdns.io/<profile-id> dnsm
```

With encrypted upstreams present, KeeneticOS stops using the ISP's servers.
Keenetic's built-in NextDNS component is linked and assigned to the Home
segment with its content filter off; do not turn it on over these upstreams
without testing.

Check, over SSH: `ndmc -c "show dns-proxy" | grep dns_server` lists forwarders
on `127.0.0.1:405xx`, and `nslookup discord.com 127.0.0.1` returns
`162.159.x.x`. Undo with `ndmc -c "no dns-proxy tls upstream 45.90.28.0 853"`,
the same for `45.90.30.0` and for the `https` upstream, then
`ndmc -c "system configuration save"`.

A device can keep the block-page address cached after a DNS change: turn its
Wi-Fi off and on, then reopen the app. To find a device on the router,
`ip neigh show dev br0` and `ndmc -c "show ip hotspot"`; iPhones use a private
MAC and may have no host name.

## NextDNS profile

One profile serves every device, through the router and through Tailscale's
DNS ([DNS design](#dns-design)). Its ID is the sops secret `nextdns-profile`
(`/run/secrets/nextdns-profile` on nixos-rog and nixos-desktop); compare
against it with `sudo grep -q`, never print it, and write `<profile-id>` in
this repository. The dashboard is `https://my.nextdns.io/<profile-id>/` and
needs Omer's login, which his Brave and a PC's box browser hold and devbox's box browser does not.

Tailscale passes each device's Tailscale name in the DoH address
(`device_name=`), so the Logs tab names nixos-desktop, nixos-rog and devbox.
The iPhone's DNS profile names it separately. Devices behind the router share its upstreams, so NextDNS cannot
tell them apart.

Settings, read from the dashboard on 2026-11-18. Every setting not named here
was off.

| Tab | On |
|---|---|
| Security | Threat Intelligence Feeds, Dynamic DNS Hostnames, DNS Payload Delivery, Local Network Addresses, Decentralized Web Gateways, Parked Domains, Child Sexual Abuse Material |
| Privacy | blocklist HaGeZi Multi PRO (the only list), Block Rotating Ad Domains, Allow Tracking Links |
| Parental Control | nothing |
| Denylist | empty |
| Settings | Logs (1 day, Switzerland, domains logged, client IPs not logged), Anonymized EDNS Client Subnet, Cache Boost, Bypass Age Verification |

Why some stay off:

- Algorithmically Generated Domains: Discord's voice server names look
  random, such as `c-otp01-01124a0c` in Vesktop's voice details on 2026-11-18.
- Tunneling Endpoints: `yokoffing/NextDNS-Config` warns that it breaks remote
  home access and hosting; nothing tested it here.
- Newly Registered Domains, High-Risk TLDs and TLD blocks: the same guide
  advises against them for a setup nobody watches.
- Native Tracking: HaGeZi's tiers already carry the native trackers that break
  nothing (HaGeZi README, Native Tracker), and the guide's Windows and Xbox
  allowlist entries exist because that list blocks them.

The Allowlist holds 24 domains:

```
risoluto.dev  statuslantern.com  <tailnet-name>.ts.net  sentry.io  web.plaud.ai  nextdns.io
graph.facebook.com  graph.instagram.com  i.instagram.com  b-graph.facebook.com
connect.facebook.com  connect.facebook.net  graph-fallback.facebook.com
z-m-graph.facebook.com  graph-fallback.instagram.com
xp.apple.com  smoot.apple.com  amp-api-edge.apps.apple.com  amp-api-search-edge.apps.apple.com
settings-win.data.microsoft.com  v10.events.data.microsoft.com  v20.events.data.microsoft.com
s.youtube.com  js.media-lab.ai
```

`risoluto.dev`, `statuslantern.com` and `<tailnet-name>.ts.net` stay because
the rebinding protection (Local Network Addresses) answers their Tailscale
addresses with `0.0.0.0` ([DNS](nixos-rog.md#dns),
[Tailnet names](#tailnet-names)). `sentry.io` and `web.plaud.ai` are there
because HaGeZi Multi PRO blocks them and Omer uses both. The rest come from
`yokoffing/NextDNS-Config`'s Allowlist section.

The HaGeZi wildcard lists of 2026-11-18
(`https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/<tier>.txt`)
contained none of `discord.com`, `discord.gg`, `discord.media`,
`discordapp.com`, `discordapp.net`, the Steam, Call of Duty and Battle.net
domains, `api.anthropic.com`, `chatgpt.com`, `github.com` or
`tailscale.com` in any tier up to PRO++; `ultimate.txt` lists
`log.tailscale.io`. A domain is in a list when it, or a parent domain, has a
`*.<domain>` line.

When a name resolves to `0.0.0.0` on every device, open the Logs tab, find the
blocked query within the day, and add the domain to the Allowlist. On nixos-rog,
`scripts/verify-nixos-rog.sh` fails its `discord-com-resolves`,
`gateway-discord-gg-resolves` or `cdn-discordapp-com-resolves` check when a
list blocks Discord.

## Tailnet names

NextDNS's public servers cannot answer a tailnet name such as
`devbox.<tailnet-name>.ts.net`, because only Tailscale's resolver
(`100.100.100.100`) knows it. Tailscale's DNS settings answer both kinds of
name:

- **Tailscale forwards to NextDNS.** The personal tailnet's DNS page in the
  Tailscale admin console lists NextDNS as its only global nameserver, with
  the endpoint `https://dns.nextdns.io/<profile-id>`, **Override DNS servers**
  on and **Use with exit node** on (set 2026-12-12). Every device that takes
  Tailscale's DNS gets `*.ts.net` names from Tailscale and sends every other
  name to the profile over DoH. This is the source for every tailnet device
  ([DNS design](#dns-design)). On 2026-12-17 nixos-desktop, nixos-rog and
  devbox each answered `test.nextdns.io` with `"status": "ok"`,
  `"protocol": "DOH"`, `"clientName": "tailscale"` and their own
  `"deviceName"`.
- **Windows takes only the names.** Windows keeps `--accept-dns=false`
  ([DNS design](#dns-design)), and the Tailscale adapter carries
  `<tailnet-name>.ts.net` as its connection-specific DNS suffix, so a short
  name such as `devbox` resolves (set 2026-12-17; it stayed after a
  Tailscale service restart).
- **The iPhone's DNS profile.** The iPhone keeps the NextDNS DNS profile
  (Settings → General → VPN & Device Management → DNS), so it filters at home
  and on mobile data whether or not Tailscale runs. That profile overrides
  Tailscale's DNS, and tailnet names then failed with "server
  can't be found" in Safari and `ERR_NAME_NOT_RESOLVED` in Brave, so the
  profile's Settings → Rewrites maps `devbox.<tailnet-name>.ts.net` to
  devbox's Tailscale address, and the Allowlist holds `<tailnet-name>.ts.net`
  so the rebinding protection lets the `100.x` answer through. Another
  tailnet host the iPhone should open needs its own Rewrite; the Allowlist
  entry already covers it. Two more Rewrites, `stage.gastrodili.com` and
  `preview.gastrodili.com`, name the Tailscale address of `gastrodili-web`,
  and `gastrodili.com` is on the Allowlist for them
  ([gastrodili-web](gastrodili-web.md)). The profile's ID never changes, so the copy needs
  no upkeep unless the profile itself is replaced.

## NixOS hosts

nixos-desktop, nixos-rog and nixos-latitude run Tailscale with
`--accept-dns=true` (`nixosModules/connectivity.nix`). No host setting names
NextDNS. On nixos-desktop and nixos-rog, which run systemd-resolved,
`tailscale0` carries `100.100.100.100` with the routing domain `~.`, so every
lookup goes there; when `tailscaled` stops or Tailscale's DNS is off, the
link's own DNS from DHCP answers, which is the router at home. That needs the
NetworkManager profile to accept the network's DNS: a profile with
`ipv4.ignore-auto-dns yes` leaves the link without servers, and
systemd-resolved then falls back to its public fallback servers, outside
NextDNS. On 2026-12-17 nixos-rog's `Oruc` profile had it set and was changed
to `no`; one other saved profile there, for a network away from home, still
has it. Check with
`nmcli -f NAME,TYPE connection show` and
`nmcli -g ipv4.ignore-auto-dns connection show '<name>'`. nixos-latitude
runs no systemd-resolved, so Tailscale writes its DNS settings without it;
nobody has read that host's DNS since this design (it was offline on
2026-12-17).

`nixosModules/nextdns.nix`, on nixos-desktop and nixos-rog, holds
`captive-dns`, which turns Tailscale's DNS off while a Wi-Fi sign-in page
waits ([DNS](nixos-rog.md#dns)), and keeps the sops secret `nextdns-profile`
for checks.

## Windows PC

Windows 11 Pro (ReviOS build), Secure Boot on. Do not turn off Secure Boot or
change other security settings without asking Omer. The PC's own playbook,
`C:\Users\Oruc\Documents\zapret-PLAYBOOK.md`, and `C:\zapret` exist only on
that PC.

This PC boots from nixos-desktop's second SSD. Its DNS is still NextDNS over
native Windows DoH on the `Ethernet` and `Wi-Fi` adapters, the copy the
design removes ([DNS design](#dns-design)). At its next boot, in an elevated
PowerShell, record the old values, then hand DNS to the router:

```powershell
Get-DnsClientServerAddress | Where-Object ServerAddresses | Format-Table InterfaceAlias,AddressFamily,ServerAddresses
Get-DnsClientDohServerAddress | Where-Object DohTemplate -like '*nextdns*' | Format-Table ServerAddress,AllowFallbackToUdp,AutoUpgrade
foreach ($a in 'Ethernet','Wi-Fi') { Set-DnsClientServerAddress -InterfaceAlias $a -ResetServerAddresses }
Get-DnsClientDohServerAddress | Where-Object DohTemplate -like '*nextdns*' | ForEach-Object { Remove-DnsClientDohServerAddress -ServerAddress $_.ServerAddress }
Clear-DnsClientCache
```

Then run the windows-rog check of [How to check](#how-to-check) there. A
Chromium browser (Brave, Opera) set to secure DNS "Custom" with the profile's
address keeps its own copy: set it to "Off" or "Automatic", which use the
system resolver while that is the router.

The PC's own bypass, zapret2 `winws2` from `bol-van/zapret-win-bundle` in
`C:\zapret`, is installed, stopped and set to Manual. Call of Duty (Ricochet
anti-cheat) exits 6 to 16 s after start while the WinDivert driver is loaded,
which is why the bypass moved to the router. Never run `winws2` while the
router bypass runs. Its configuration is `C:\zapret\user\winws2.conf`, with its
lists beside it; its auto-list uses `--hostlist-auto-retrans-threshold=10`,
`--hostlist-auto-retrans-maxseq=1800` and `--hostlist-auto-retrans-reset=0`,
because the defaults added healthy hosts such as the Steam CDN and
`api.anthropic.com`.

To use it as a fallback, stop the router service
(`/opt/etc/init.d/S51nfqws2 stop`), then `net start winws2`; Call of Duty will
not start in that state. To go back, run `C:\zapret\user\zapret-stop.cmd`,
which stops the service and unloads the driver, or
`net stop winws2; sc.exe stop windivert`, then
`/opt/etc/init.d/S51nfqws2 start` on the router and step 3 of
[Diagnose](#diagnose) from the PC. When the driver is stuck,
`sc.exe stop windivert; sc.exe delete windivert`; `winws2` installs it again on
its next start.

### Windows on the ROG laptop

`windows-rog` on nixos-desktop (`~/.local/bin/windows-rog`) opens PowerShell
on it over SSH, by key, from nixos-desktop's Tailscale address only. Its own
bypass is `zapret-discord` (`C:\ProgramData\Zapret\winws2.exe`), stopped and
set to Manual; `sc.exe stop windivert` unloads the driver it leaves loaded.

DNS comes from the router over DHCP (since 2026-12-17; the old values are in
`~/Backups/home-network/` on nixos-desktop), and Brave's secure DNS is off.
Tailscale runs with `--accept-dns=false`, and the Tailscale adapter carries
the tailnet suffix ([Tailnet names](#tailnet-names)). To test Tailscale's
resolver again, from nixos-desktop:

```sh
windows-rog 'powershell -NoProfile -Command "tailscale set --accept-dns=true; Start-Sleep 4; tailscale dns query example.com A; tailscale set --accept-dns=false"'
```

`RCodeSuccess` means it works: set `--accept-dns=true` for good, check with
[How to check](#how-to-check), and move Windows to the Tailscale row of
[DNS design](#dns-design).

## Decisions

| Decision | Detail |
|---|---|
| Tool | zapret2 from the official `bol-van` repositories; community forks are reference only |
| Scope | Discord in browser, app and voice, plus an auto-list. Keep Microsoft, banks, payment sites, `gov.tr` and the work domain excluded. Verify both layers. The NixOS module explicitly excludes only `microsoft.com` and `microsoftonline.com`. |
| DNS | Omer's NextDNS profile, set on the router and in Tailscale's DNS settings, which devices inherit; the iPhone keeps its own DNS profile so it filters without Tailscale ([DNS design](#dns-design)) |
| Updates | by hand only |
| VPN | Cloudflare WARP or another VPN is not a workaround for Discord; a broken strategy gets a new strategy |
| Anti-cheat | never disguise or hide WinDivert from an anti-cheat |
| Security settings | Secure Boot and other security settings change only with Omer's yes |
