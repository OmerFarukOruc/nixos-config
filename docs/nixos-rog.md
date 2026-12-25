# nixos-rog

- [Secrets](#secrets)
- [DNS](#dns)
- [Apps through devbox](#apps-through-devbox)
- [Claude Code and Codex setup](#claude-code-and-codex-setup)
- [Inbox browser tests](#inbox-browser-tests)
- [Power and heat](#power-and-heat)
- [Microphone](#microphone)
- [Check the running laptop](#check-the-running-laptop)
- [Check a visual change](#check-a-visual-change)
- [Plasma panels](#plasma-panels)
- [Plasma looks](#plasma-looks)
- [Deskflow](#deskflow)
- [Keyboard keys](#keyboard-keys)
- [Known faults](#known-faults)
- [VS Code settings](#vs-code-settings)
- [Drive VS Code](#drive-vs-code)

Boot entries, generations and the GPU mode are in [recovery.md](recovery.md#nixos-rog).

A date in this guide marks a measurement or a reading of upstream source on that
day. Repeat the measurement before you rely on it.

## Secrets

`secrets/nixos-rog.yaml` in the private folder holds the NextDNS profile ID
(`nextdns-profile`), which no setting reads; checks compare against it. The
laptop's sops files stay in that folder, outside this public repository, and its
`policy.json` lists each file's recipients
([Private secrets snapshot](../secrets-snapshot/README.md)).

To replace a value, give the new one to the private folder's `replace-value.sh`,
which needs no administrator key when the file holds only that secret. To read or
edit a file, open it with an administrator key that `policy.json` names. The
folder's own README gives both commands. Commit the file there, run
`scripts/deliver-secrets.sh` and commit the `secrets-snapshot/lock.json` it
writes ([Delivery](../secrets-snapshot/README.md#delivery)).

After the delivery, run `scripts/check-secrets.sh` on nixos-rog; for
`secrets/nixos-desktop.yaml`, run it on nixos-desktop. It decrypts the host's staged
files with the host's keys, as the host does at boot, and fails when a secret the
configuration declares has no key in the file or the file holds a key no secret
declares. It prints key names only. With a path as its argument it checks that
file instead of `<host>.yaml`, such as the edited file before the delivery.

## DNS

Public names go to NextDNS through Tailscale's DNS, and tailnet names to
Tailscale's MagicDNS ([DNS design](home-network.md#dns-design)). With
`captive-dns` off, `https://test.nextdns.io` in a browser that uses the system
resolver prints `"protocol": "DOH"`, `"clientName": "tailscale"` and the host
name as `deviceName`.

The public names under `risoluto.dev`, such as `openchamber.risoluto.dev`, and
`signoz.statuslantern.com` point at Tailscale addresses. The NextDNS profile's DNS-rebinding protection answers those names
with `0.0.0.0`. So the NextDNS profile's Allowlist in the dashboard holds
`risoluto.dev` and `statuslantern.com`. Each entry also turns off NextDNS
filtering for that one domain. The rest of the profile, which every device at
home shares, is in [NextDNS profile](home-network.md#nextdns-profile).

Without the entries, OpenChamber and SigNoz fail to connect as if the
server were down. The `risoluto-dev-allowlisted` or
`statuslantern-com-allowlisted` check in `scripts/verify-nixos-rog.sh` also
fails.

A Wi-Fi sign-in page (hotel, cafe) blocks NextDNS until you log in, so
Tailscale's resolver cannot answer there and NetworkManager reports `limited`.
A NetworkManager dispatcher script in `nixosModules/nextdns.nix`,
`captive-dns-follow-portal`, handles this when the connectivity state
changes:

- `LIMITED`: when NextDNS does not answer a DoH query with a valid
  certificate (`dig +https +tls-ca` to its addresses), it runs `captive-dns on`. The browser then resolves the
  sign-in page, and NetworkManager's check reports `portal` when the page
  redirects it.
- `PORTAL`: `captive-dns on`.
- `FULL`: `captive-dns off` once NextDNS answers again, tried five times 3 s
  apart.
  A network that blocks NextDNS without a sign-in page therefore keeps its own
  DNS until the laptop leaves it.
- `NONE`: `captive-dns off`.

NetworkManager reports one state for all devices, so a working wired link
hides a sign-in page on Wi-Fi.

Not every sign-in page redirects the browser. If `http://neverssl.com` does
not show it, open the address the network names, such as the Starbucks page
`https://starbucks.wifiprofesyonel.com/`.

`captive-dns on` creates `/run/captive-dns` and runs
`tailscale set --accept-dns=false`, so systemd-resolved falls back to the
network's own DNS; `captive-dns off` removes the file and sets it back to
`true`. `tailscaled-set` applies `--accept-dns=true` each time `tailscaled`
starts, then runs `captive-dns reapply`, which turns it off again while the
file exists. Tailnet names stop resolving while it is on. To switch by hand:

```sh
sudo captive-dns on
sudo captive-dns off
```

A reboot also switches back, because `/run` starts empty, and so does the
dispatcher script as described above.

## Apps through devbox

On nixos-rog and nixos-desktop, `via-devbox COMMAND` runs one program with its
internet traffic leaving through devbox in Germany, while the rest of the PC
stays on the direct route. Traffic to tailnet addresses still goes straight
over the tailnet. The IPTVnator entry in the app menu starts IPTVnator this way
(`home-manager/modules/via-devbox-launchers.nix`), because the IPTV provider's
Cloudflare firewall refuses Turkish addresses, Cloudflare WARP's included
(observed 2026-10-31). The namespace carries all of IPTVnator's traffic, the
backend's portal requests and the player's stream requests, so it does not
depend on how each part honours proxy settings. The provider accepts the
`VLC/3.0.18` user agent that IPTVnator's backend sends with its portal requests
(measured 2026-11-29).

The account allows one stream at a time (`max_connections` in the provider's
`player_api.php` answer). A new stream from the same public address ends the
one already playing. A new stream from another address gets HTTP 401 while the
first one plays. The provider's portal has IPv6 addresses behind Cloudflare,
while the stream servers it redirects to have only IPv4 addresses. With IPv6 in
the namespace, the first stream was registered with devbox's IPv4 address and
the next channel's request reached the portal over IPv6, so every channel
change after the first got 401 (measured 2026-11-29). That is why the namespace
has IPv6 turned off.

The menu entry also passes `--disable-features=UseDnsHttpsSvcb`. The
provider's domain publishes a DNS HTTPS record, so Chromium, and with it
IPTVnator's HTML5 player, upgrades its `http://` stream links to `https://`,
where the provider's Cloudflare site answers 521 because its server serves no
HTTPS. A headless Chromium in the namespace sent a `file://` page's
`http://` fetch to `https://` without the flag and kept it on `http://` with
it (2026-10-31).

IPTVnator plays through mpv on both PCs, with these settings under Settings >
Playback: player MPV, Reuse MPV instance on, Stream format ts, and an empty
mpv path and mpv arguments. IPTVnator keeps them in its own IndexedDB store,
so set them once on each PC. mpv comes from `home-manager/modules/mpv.nix`,
and IPTVnator finds it on `PATH`. With reuse off, each channel opens another
player and the old one keeps its stream request, so the one-stream limit
stalls the old window. With Stream format auto, IPTVnator hands mpv the HLS
playlist, and mpv stopped 82 seconds in when the provider answered one
playlist reload with HTTP 502; the ts stream is one long connection and played
for 3 minutes without a break (2026-12-12).

ModernZ's `script-opts/modernz.conf` (`home-manager/modules/mpv.nix`) sets
`download_button=no`. With the button on, ModernZ runs `yt-dlp` on every
network address (http, https, ftp, rtmp, rtsp, mms) to show a file size, and
`yt-dlp` opened the stream twice more, so the provider ended mpv's own stream
2 seconds after it started (2026-12-12). IPTVnator's `--ytdl=no` does not
stop it, because ModernZ starts `yt-dlp` itself.

`nixosModules/via-devbox.nix` makes the `via-devbox` network namespace, a veth
pair to the host that NAT sends out of the PC's uplink, and a Tailscale node of
its own, `<host>-via-devbox`, that runs in the namespace with devbox as its exit
node. Each PC has its own node and depends only on devbox, so nixos-desktop
works while nixos-rog is off. The node uses the host's Tailscale package, so it
moves with every system update. The namespace has IPv6 turned off
(`disable_ipv6`), so its programs reach the internet and the tailnet only over
IPv4, and tailscaled logs `disabling tunneled IPv6 due to system IPv6 config:
disable_ipv6 is set`. The namespace has no `::1` either, so a local client or
listener there uses `127.0.0.1`. Programs in the namespace resolve names
through 1.1.1.1 and 9.9.9.9 over that exit node: the namespace's own
`nsswitch.conf` looks names up only in `/etc/hosts` and DNS, and `via-devbox`
hides the host's nscd socket, which would otherwise answer through the host's
DNS. An nftables rule
in the namespace lets only the node's own marked traffic out over the veth, so
while the node is logged out, stopped or restarting, the programs have no
network at all. The rule confines an ordinary program's traffic; a program that
runs `sudo` can change it. The unit keeps an existing namespace when it
restarts, so a running program keeps its route. Since NAT turns on IPv4
forwarding, the firewall filters forwarded traffic
(`networking.firewall.filterForward`) and accepts only the namespace's,
Docker's and Podman's bridges.

`via-devbox` enters the namespace through `sudo -n` and drops back to the
calling user with the caller's whole environment, so it needs passwordless
sudo. Electron apps keep one instance: quit a copy started outside
`via-devbox` before you start one through it, or the new launch only focuses
the old window.

Check the route and the node:

```sh
via-devbox curl -s https://ipinfo.io/country
via-devbox curl -6 -s --max-time 5 https://ipinfo.io/country
tailscale --socket=/run/tailscale-via-devbox/tailscaled.sock status
```

The first prints `DE`. The second must fail, because the namespace has no
IPv6. After a new install, or when the node's key expires, run
`via-devbox-login` and open the URL it prints. It logs the node in, restarts
it so the settings of its config file apply again, because a login resets
them, sets devbox as the exit node, and exits 1 when devbox does not come online
as the exit node within 15 seconds. The config file cannot name the exit node:
tailscaled stores a name there as a node ID without resolving it
(`ipn/conf.go` of tailscale v1.104.4), and an IP or node ID of the tailnet
does not belong in this public repository. Turn off key expiry for the node in
the Tailscale admin console, so it stays logged in.

## Claude Code and Codex setup

The Claude Code and Codex setup comes from this repository's `agents/` folder,
which Home Manager links into the agents' folders
([agents/README.md](../agents/README.md)). Home Manager also links
the Codex agent files (`home-manager/modules/agents.nix`) and writes the oracle
config (`home-manager/profiles/personal.nix`).

Home Manager also adds `~/.claude/skills/claude-code-home-manager`, a plugin
that lists the `nixos` MCP server from
`home-manager/modules/applications.nix`, on nixos-desktop, nixos-rog and
devbox the `refero` MCP server from `home-manager/modules/agents.nix`, and, on
nixos-desktop and nixos-rog, the `a11y` and `axe` MCP servers from
`home-manager/profiles/personal.nix`.
Claude Code names each one `plugin:hm:<name>`. Home Manager also puts a server
with `enabled = false` or `disabled = true` into the plugin, so
`home-manager/modules/agents.nix` adds `plugin:hm:<name>` to
`deniedMcpServers` in `~/.claude/settings.json` for each such server, and
Claude Code does not start it. Both modules read a server's flags from
`programs.mcp.servers` merged with `programs.claude-code.mcpServers`, where
an entry of the same name in `programs.claude-code.mcpServers` replaces the
shared one, flags included. The `nixos` server is off this way; agents look
Nix names up with `nix-search-tv` instead (`AGENTS.md`, Lookups). The `a11y`
and `axe` servers run accessibility audits in nixpkgs' Chromium and run
from the packages `pkgs/a11y-mcp.nix` and `pkgs/axe-mcp-server.nix`, which the
`update` workflow moves: `a11y` is the npm package `a11y-mcp`, and `axe` is
Deque's `axe-mcp-server`, which reads `AXE_API_KEY` from the folder `/axe-mcp`
of the Infisical project `personal-secrets` through `infisical run`. The
`refero` server is Refero's remote server for design references
(https://refero.design/mcp). At each connection Claude Code runs its
`headersHelper`, `home-manager/modules/refero-mcp-headers.sh`, which reads
`REFERO_API_KEY` from Infisical and prints the `Authorization` header. The PCs
read the folder `/refero-mcp` of `personal-secrets`, and devbox reads the copy in
`/harness/refero-mcp`, because its machine identity reads only `/harness/**`; a
new key goes into both. `~/.config/mcp/mcp.json` lists the host's other servers
of the plugin, where an off server carries `"enabled": false`, and leaves out
`refero`, because other clients do not run a `headersHelper`. The plugin also starts the `python` language server,
`ty server`, through the wrapper `ty-server` (`home-manager/modules/agents.nix`),
by its store path. It starts no TypeScript server: nixpkgs' server checks with
TypeScript 5 against projects on TypeScript 7, and Claude Code kept sending its
reports for files in removed worktrees. The wrapper runs
the `ty` of the session's project venv, `.devenv/state/venv/bin/ty` at the
Git root of the folder the session started in, when that path is an executable
regular file, no symlink leads to it, and Git answers that it does not track
it, so a project whose devenv shell installs ty, such as Status Lantern, gets
the version its lock pins and the rules its gate reads. Outside a Git
repository, when Git refuses the repository (`safe.directory`), or when a clone
ships that file, it runs nixpkgs' `ty`.
`agents/claude/settings.json` turns off the marketplace plugins
`typescript-lsp` and `pyright-lsp`, because they start bare commands that are not
on PATH.

`home-manager/modules/claude-tools.nix`, which `personal.nix` and devbox's `home.nix` import,
installs the `claude-tools` command of `pkgs/claude-tools` (its README describes
it) and the `claude` shell function. Its `claude-tools-usage.timer` runs
`claude-tools usage` every 10 minutes while sops-nix provides its account list,
the `claude-tools-accounts` key of `agents.yaml`. It writes each Claude Code
account's usage limits and login state to `~/.cache/claude-tools/usage.json`,
and reads the files of devbox and nixos-desktop over SSH. nixos-desktop's
everyday SSH key has a passphrase that no timer can type, so it reads this
host's file with a key of its own. `machines/nixos-rog/claude-tools-usage-read.nix`
allows that key only to print the file: its entry in `authorized_keys` forces
`cat .cache/claude-tools/usage.json` and sets `restrict`, which turns off the
terminal and every forwarding. The account list stays in sops, because it holds
account emails and this repository is public.
The Claude accounts widget in the top bar shows that file.
`oruc.plasma.claudeAccountsWidget` installs it from
`pkgs/claude-accounts-widget.nix` and puts it on the panel. Its Log in button
opens a Ghostty window that runs `claude-tools accounts login`. plasmashell keeps the
widget code it loaded, so a switch that installs a new widget package restarts
`plasma-plasmashell` once (`restartPlasmashellOnWidget` in
`home-manager/modules/plasma-panels.nix`), and the panels flicker.

`home-manager/modules/agent-cli.nix` installs worktrunk (`wt`) on nixos-desktop,
nixos-rog and devbox, with the worktree layout that the `worktrees`
skill (`agents/skills/worktrees`) gives every agent: `~/Desktop/workspace/worktrees/<repo>/<branch>`, with
each `/` in the branch name turned into `-`. A new worktree runs
`direnv allow` and loads its devenv shell, so the devenv git hooks exist before
the first commit. Removing one stops its `devenv up`. Its
`worktree-sweep.timer` runs `wt step prune` once a day in each repository under
`~/Desktop/workspace`. The prune removes each worktree and branch that is
merged into the default branch, has no uncommitted changes and is older than a
day. The sweep lists the worktrees it kept in
`/tmp/agents/worktree-sweep/report.md` and in its log, marking as stale an
entry whose folder is gone, such as one under `/tmp` that tmpfiles aged out;
`wt` keeps such an entry while its commits are not merged. When the sweep fails
in a repository, it still sweeps the others, then fails the unit, so
`systemctl --user --failed` shows it and each new shell prints a
`worktree-sweep:` line until a run succeeds
([what the marker covers](devbox.md#agent-runtime)); read
`journalctl --user -t worktree-sweep`.

`devenv-roots-sweep.timer` (same module) runs daily and cleans up what devenv
leaves in project folders. It frees Nix store paths that they keep alive. devenv and direnv pin each shell and each
`.devenv/machine-plans/plan-*` folder with a symlink into `/nix/store`, and
nothing removes those links, so the daily `nix-gc` cannot reclaim the paths. On
nixos-desktop in December 2026 they held about 39 GiB, 18.6 GiB of it in 27 old
machine plans of one repository. The sweep removes a plan folder that is at least 7
days old and not the newest plan of any machine it holds. It also removes the
store links under `.devenv` and `.direnv` (not `.devenv/state`) of a project
whose files, git index and `HEAD` have not changed for 30 days and in which no
process of omer runs; the next `direnv` or `devenv` entry evaluates the shell
again, which can rebuild or download packages. A project that is only entered, with
no file change, looks idle after 30 days. A folder the sweep cannot read counts as
active, and the run fails so the marker shows it.

In every project, active ones too, the sweep removes two more things under
`.devenv`. Each `devenv shell -- COMMAND` leaves a `shell-<hash>.sh` of about
130 KB under a new name, and those older than 60 minutes go; one checkout on
devbox held 38,000 of them in December 2026. A `nix-eval-cache.db` that fails
SQLite's `quick_check` goes too. devenv 2.4.0 replaces only a database it cannot
open, so with a corrupt one that still opens each shell start evaluates from
scratch and saves nothing: 18 s instead of 2 s in that checkout. The next start
creates a new database. A corrupt database that a process still has open after
60 seconds stays, as does one that is locked or unreadable, and the run fails.

The report is
`/tmp/agents/devenv-roots-sweep/report.md`; `devenv-roots-sweep --dry-run`
lists what a run would do, and `bash scripts/test-devenv-roots-sweep.sh` runs
it on a throwaway workspace. A failed run leaves the same failure marker as
`worktree-sweep`; read `journalctl --user -t devenv-roots-sweep`.

`nixosModules/codex-hooks.nix` writes `/etc/codex/hooks.json`, Codex's system
hook layer. Codex runs a system hook without the trust prompt that a hook in
`~/.codex/hooks.json` needs. The hook sends each `apply_patch` to
`guard-main-edit.py` (`agents/claude/hooks/`), which refuses an edit in a
repository's shared main checkout unless the repository opts out (the worktrees
skill names the two git config keys), as it does for Claude Code. A user
without that file in `~/.claude/hooks` edits freely.

## Inbox browser tests

`inbox-browser-tests.timer` (`machines/nixos-rog/inbox-browser-tests.nix`)
starts its service every hour. The service runs only on AC power, and it ends
at once with the result of today's run when it already ran the tests today, so
the tests run once a day, in the first hour the laptop is on AC power and
reaches GitHub. A run that could not fetch, that another run's lock refused
(exit 2) or that the 3 hour limit stopped does not count, and the next hour
tries again. An hour on battery
is skipped without a journal line under the unit's name; `systemctl --user
status inbox-browser-tests` shows the skipped condition.

A run fetches `origin/main` in `~/Desktop/workspace/inbox` and runs that
commit's `scripts/nightly-browser-tests.sh`, which runs the inbox's browser
tests in a detached worktree and removes the worktree afterwards. When the
tests fail, the script opens the issue "Browser tests fail on main" in
StatusLantern/inbox, or comments on it while it is open, and a passed run
closes it; the script posts as the signed-in `gh` account. A commit that
already passed is not run again. When the fetch fails, such as before the
first login after a boot, the service runs the script it kept from the last
run, which reports the failed fetch in the issue when `gh` works, and the next
hour tries again.

Any failed run also prints an `inbox-browser-tests:` line at each shell start
until a run succeeds. A run that waits for a gate slot and the tests for more
than 3 hours is stopped and leaves only that line, without an issue.

- **Start a run now:** `systemctl --user start --no-block inbox-browser-tests`.
  To run the tests a second time on one day, delete
  `~/.local/state/inbox-browser-tests/attempted` first.
- **Check:** `journalctl --user -u inbox-browser-tests -n 20`, and
  `~/.local/state/inbox-browser-tests/origin%2Fmain/run.log` for the tests' output.

## Power and heat

Seven services share the laptop's power settings. Each setting has one owner:

| Setting | Set in | Applied by |
|---|---|---|
| power profile, EPP, CPU boost | power-profiles-daemon's own profile rules; `nixosModules/peripherals.nix` only enables it | power-profiles-daemon |
| power limits, NVIDIA limits, fan curves | `machines/nixos-rog/asus.nix`, `machines/nixos-rog/fan-curves.json` | asusd, on each profile change |
| CPU temperature limit, top clock | `machines/nixos-rog/cpu-limits.nix` | `oruc-cpu-limits` |
| power profile picked in ROG Control Center or `asusctl profile set` | `machines/nixos-rog/profile-sync.nix` | `oruc-profile-sync`, which sets it in power-profiles-daemon |
| power-saver on low battery | `machines/nixos-rog/low-battery.nix` | `oruc-low-battery` |
| battery charge limit (80%) | `machines/nixos-rog/asus.nix` | asusd, when it starts |
| NVIDIA Dynamic Boost | `machines/nixos-rog/graphics.nix` | nvidia-powerd, which asusd runs on AC |
| scheduler power mode | `nixosModules/lavd-scheduler.nix` | scx_lavd, fixed at `--performance` |

Edit the fan curve numbers in `machines/nixos-rog/fan-curves.json`. `asus.nix`
only reads that file and hands each curve to asusd.

Facts that matter when you change or measure them:

- `powerprofilesctl set` over SSH needs `sudo`; polkit refuses it otherwise.
- power-profiles-daemon's `power-saver` is asusd's `quiet` profile.
  `thermal-test-rog.sh` takes `power-saver`, `balanced` or `performance`;
  `fan-curves.json` and `asusctl fan-curve` use `quiet`, `balanced` and
  `performance`.
- The profile you pick stays after a reboot, because power-profiles-daemon
  saves it in `/var/lib/power-profiles-daemon/state.ini` and starts in it.
  Without a saved profile, it starts in balanced. So the running profile is the
  one a reboot brings back, and the `ppd-profile-kept` check of
  `scripts/verify-nixos-rog.sh` compares the saved and the running profile.
- Every profile set, even to the current profile, makes asusd write that
  profile's power limits and fan curves again. Write a test override after
  the switch. In asusd's journal, the rewrite ended 75 ms after a profile set,
  and `thermal-test-rog.sh` waits 4 s before it writes its overrides.
- Nothing but `oruc-cpu-limits` sets a profile's CPU temperature limit or top
  clock. The unit writes both at start, after each power-profiles-daemon profile
  change, after a resume, and when the charger is plugged in or out.
- The CPU temperature limit lives in the SMU (the chip's power controller) and
  is lost at reboot. `oruc-cpu-limits` writes it with ryzenadj through
  `ryzen_smu` (`machines/nixos-rog/apps.nix`). It survives a profile switch and
  an asusd restart, but an s2idle resume resets it to 95 °C, and the unit sets it
  again after a resume through systemd. `rtcwake`, as in
  `verify-nixos-rog.sh --suspend`, skips systemd's sleep hooks and runs no
  resume command, so the unit also checks both limits every 30 s. Each check
  reads the current power profile again, so a missed profile signal cannot
  restore the previous profile's limits.
- Each profile's limits in `machines/nixos-rog/cpu-limits.nix` are 70 °C in
  power-saver, 80 °C with a 4.0 GHz top clock in balanced and 85 °C in
  performance. Power-saver and performance keep each core's own top clock.
- The kernel's ACPI processor driver keeps a second top clock for each CPU, the
  `thermal_req` of `drivers/acpi/processor_thermal.c`. Each time a `Processor`
  cooling device gets a state, even 0, the driver stores the policy's
  `cpuinfo_max_freq` of that moment, less 20 % for each cooling step, for every
  CPU of the package. With boost off, as in power-saver, state 0 stores the 2.0
  GHz base clock, and turning boost on later does not raise it, so the CPUs stay
  at 2.0 GHz in every profile until a cooling device gets a state again. On
  2026-11-01 the laptop resumed from suspend in power-saver at 09:54, switched
  to performance at 11:08 and stayed at 2.0 GHz; `scaling_max_freq` read
  2000000, and a write of the top clock read back 2000000. `oruc-cpu-limits`
  writes each `Processor` cooling device's state back to it before it sets the
  top clock, so the driver stores the current `cpuinfo_max_freq` with the step
  the device had when the unit read it.
- Tctl, the CPU temperature the limit acts on, is `k10temp` `temp1`; `acpitz`
  `temp1` shows the same value.
- The firmware takes the power limits in `machines/nixos-rog/asus.nix` only
  while every fan follows a custom curve. `fan-curves.json` maps each profile
  (quiet, balanced, performance) and each fan (CPU, GPU, MID) to 8 points of
  (°C, PWM 0 to 255). Neither value falls from left to right, and the `curveOk`
  assertion in `asus.nix` fails the evaluation when a curve breaks that rule,
  has another point count or leaves out a fan. The kernel sends each point as
  100 × PWM / 255 percent, rounded down. In a sweep on 2026-10-13 every fan
  started from stop at 1 % (PWM 3), and PWM 0 to 2 send 0 %, which stops the
  fan. The firmware also runs each fan at its first point's speed below that
  point's temperature. So the CPU and GPU fans start at PWM 3 and never stop.
  The MID fan starts at 0 and stops when cool, because at 1 % it turns at 3400
  to 4300 rpm, against about 2200 for the others. The CPU curve ends at 82 °C
  with PWM 104 in quiet, at 94 °C with 165 in balanced and at 86 °C with 200 in
  performance.
- asusd writes the asus-armoury limits and the fan curves of the platform
  profile on each profile change, and the firmware applies the `ppt_*` limits;
  `ryzenadj -i` shows them as its STAPM and PPT limits. The kernel keeps the
  curve it last sent to the firmware in the `asus_custom_fan_curve` hwmon, where
  `pwmN_enable` reads 1 while it applies. asus-wmi numbers the fans `pwm1` to
  `pwm3` as CPU, GPU and MID. `scripts/verify-nixos-rog.sh` switches to each
  profile and compares these files with the deployed config.
- The fans do not follow Tctl exactly. On 2026-10-13 the MID fan kept turning
  at a Tctl of 47 °C, under its first point (50, 55 or 52 °C in quiet, balanced
  and performance), and stopped at 44 °C. Judge a curve change by the fan speeds
  over a few minutes, not by one sample.
- ROG Control Center shows each curve point as PWM × 100 / 255, rounded down,
  and reads the curves from asusd. `asusctl fan-curve --mod-profile quiet`
  (or `balanced`, `performance`) prints the same curves without the app.
- `nvidia-smi` reports a 105 W power limit whatever asusd sets. It showed 105 W
  with `nv_tgp` at 70 and at 85 in a test; the deployed config uses 55 and 85.
  The limits asusd set are the `current_value` files under
  `/sys/class/firmware-attributes/asus-armoury/attributes/`. On AC
  on 2026-10-13, under the thermal test's `--load gpu`, the RTX 4070 drew
  about 80 W in balanced (`nv_tgp` 55, `nv_dynamic_boost` 5) and about 105 W
  in performance (85 and 20). With 2 CPU threads also loaded, it drew about
  60 W in balanced.

From nixos-desktop, in the repository root, run the thermal test to measure a
profile, or a change to its limits or fan curves before you commit it. It drives
nixos-rog over SSH, heats the laptop and runs the fans hard for several minutes,
and needs the charger plugged in:

```sh
scripts/thermal-test-rog.sh balanced
scripts/thermal-test-rog.sh performance --ppt 35,45,60 --seconds 120 --label perf-35
scripts/thermal-test-rog.sh performance --load gpu --seconds 120 --label gpu-perf
scripts/thermal-test-rog.sh balanced --fans 'CPU=40:0,45:40,50:60,55:80,60:100,65:140,70:180,75:255' --label cpu-fan-try
```

`--fans` takes one group per fan (`CPU`, `GPU` or `MID`) of 8 `TEMP:PWM` points,
and the example shows the CPU group. The override lasts for that run only, so
copy a curve you like into `fan-curves.json`.

The test measures heat, clock and fan speed under full load, on AC, with the
limits of the profile you name. It exits 2 on battery, so it cannot answer a
complaint about balanced mode on battery. The battery limits are `dcTunings` in
`machines/nixos-rog/asus.nix`, and balanced uses EPP `balance_power` on battery
(see [CPU and power profile](#cpu-and-power-profile)). Read the live values over
SSH with `powerprofilesctl get` and the asus-armoury `current_value` files
instead.

It prints the peak temperature, the clock over the last 40 s of load and the
highest CPU, GPU and MID fan speeds. When a load exits before its time is
over, the test stops with exit 4, prints the load's errors and removes that
run's samples.
`--load gpu` runs gpu-burn on the RTX 4070 instead of stress-ng on the CPU, and
`--load both` runs both; the summary then adds the RTX 4070's highest power draw
and temperature. The samples go to `~/.local/state/nixos-config-thermal/`, and
their first line names the script's git blob, so a run cited in a PR can be
matched to its commit. On exit it sets the original profile again and restarts
asusd and `oruc-cpu-limits`, which write that profile's own limits and curves.

The test builds stress-ng and gpu-burn from the release deployed on nixos-rog,
so it needs a prior deploy. It builds gpu-burn only for the RTX 4070's CUDA
architecture (sm_89), as `media.nix` does for whisper-cpp. It exits 75 when another thermal test runs there.

### CPU and power profile

- power-profiles-daemon 0.30 writes the governor, the energy preference (EPP,
  the CPU's hint for how fast to ramp up) and the `boost` file of every CPU
  policy. power-saver sets `powersave`, EPP `power` and boost off. Balanced sets
  `powersave`, boost on, and EPP `balance_performance` on AC or `balance_power`
  on battery. Performance sets `performance`, EPP `performance` and boost on.
  Source: `src/ppd-driver-amd-pstate.c` at tag 0.30, read 2026-10-13.
- power-profiles-daemon writes the per-policy `policy*/boost` files, and the
  global `cpufreq/boost` stays 1. It rewrites boost on every profile change and
  every switch between AC and battery, so a hand-written boost value does not
  last. `verify-nixos-rog.sh` reads the per-policy files.
- With the `performance` governor, the amd-pstate driver accepts only EPP
  `performance` and answers any other value with `-EBUSY` (upstream
  `drivers/cpufreq/amd-pstate.c`, read 2026-10-12). On the laptop in performance,
  `energy_performance_available_preferences` lists only `performance` (read
  2026-10-13).
- scx_lavd runs in its performance mode in every profile
  (`services.scx-loader` in `nixosModules/lavd-scheduler.nix`). Its balanced and
  powersave modes use core compaction (packing tasks onto as few cores as the
  load needs), and with `--autopower` the scheduler picked powersave in
  power-saver, where the pointer lagged. On 2026-10-18 in power-saver, a
  bpftrace probe of the wake-to-run delay of KWin's Mesa thread
  (`kwin_wayla:cs0`) over 20 s showed these worst delays:
  `--autopower` 101 ms with 14 delays over one 240 Hz frame (4.2 ms),
  `--balanced` 134 ms with 18, `--performance` 0.9 ms with none, and no
  sched_ext 0.05 ms with none. Mean SoC power (amdgpu `power1_input`, 30 s,
  desktop in use) was 15.0 to 16.9 W with `--autopower`, 13.6 W with
  `--performance` and 13.9 W with no sched_ext.
- Boost stays on in balanced because `oruc-cpu-limits` caps that profile's top
  clock at 4.0 GHz (`machines/nixos-rog/cpu-limits.nix`). One busy thread at
  5.1 GHz held the CPU at 74 °C and spun the fans up. At 4.0 GHz it stayed at
  56 °C with the fans at their floor. Power-saver needs no clock cap, because
  power-profiles-daemon turns boost off there. Boost off cuts
  all-core speed by about 45 % and one-core speed by about 60 %. In performance
  under full load on 2026-10-10, stress-ng fell from 45 406 to 24 959 operations
  per second on all cores and from 4 567 to 1 806 on one core, while Tctl fell
  from 95 to 67 °C and CPU power from 71 to 36 W. That run used the power
  settings of that day, not today's.
- The Zen 5c cores stop at 3.29 GHz, below any clock cap in `cpu-limits.nix`, so
  a cap changes only the Zen 5 cores.
- The same file sets balanced's CPU temperature limit to 80 °C. The balanced fan
  curve is a separate setting in `fan-curves.json`, applied by asusd. Its CPU
  points run from 55 to 94 °C, so the points above 80 °C matter only when Tctl
  passes the limit.
- `amd_pstate/prefcore` reads `disabled` by design. On this Zen 5 chip the
  `amd_hfi` driver ranks the cores instead, and scx_lavd reads that ranking from
  `cpufreq/amd_pstate_prefcore_ranking`. The 8 fast threads (4 Zen 5 cores)
  rank 196 to 208 and the 16 efficient threads (8 Zen 5c cores) rank 125
  (CachyOS 7.2.8 source and laptop, 2026-10-12;
  `amd_hfi` was still bound on 2026-10-13).
- The asus-armoury ranges on the GA605WI, read on AC on 2026-10-13:
  `ppt_pl1_spl` 15 to 80 W, `ppt_pl2_sppt` and `ppt_pl3_fppt` 35 to 80 W,
  `nv_tgp` 55 to 85 W, `nv_dynamic_boost` 5 to 20 W and `nv_temp_target` 75 to
  87 °C. Each value in `acTunings` and `dcTunings` (`machines/nixos-rog/asus.nix`)
  stays inside the GA605W range of the kernel's asus-armoury table. On battery
  the only GPU limit is the temperature target. Quiet takes each range's minimum
  and performance each GPU range's maximum; the other values trade speed for
  heat and fan noise. In a 4-minute all-thread stress-ng run on AC, the CPU
  peaked at 62 °C in quiet (boost off), 75 °C in balanced and 81 °C in
  performance. The fan curves' first points changed after that run, so rerun it
  with `scripts/thermal-test-rog.sh`. `cpu-limits.nix` caps each profile's CPU
  temperature.
- asusd writes `/sys/firmware/acpi/platform_profile` itself when you switch in
  ROG Control Center or with `asusctl profile set`. power-profiles-daemon
  missed that write: it kept its old profile, governor and EPP, and
  `oruc-cpu-limits` kept the old profile's limits. The daemon watches the file's
  directory inside its own sysfs mount, and that watch never fired.
  `oruc-profile-sync` (`machines/nixos-rog/profile-sync.nix`) watches the file
  itself in the host's mount and sets the profile in the daemon. When the daemon
  sets a profile, it writes the file before it answers D-Bus calls, so the unit
  then reads the same profile and sets nothing.

### RTX 4070 sleep

- The RTX 4070 sleeps only while nothing reads it. A program that shows its
  usage or temperature, such as a ksystemstats sensor or `nvidia-smi`, keeps it
  awake, so the kVitals panel widget shows only the Radeon (`gpuSelection` is
  `gpu1` in `home-manager/modules/plasma-panels.nix`). ksystemstats numbers GPUs
  in PCI address order. On nixos-rog, the only hybrid machine, the RTX 4070
  (`0000:65:00.0`) comes first, so `gpu1` is the Radeon 890M. A GPU ticked in
  the widget's own settings goes into its saved profile (`profileList`), which
  overrides `gpuSelection` at each load, so ticking the RTX there keeps the
  card awake again: on 2026-12-01, with `gpu1,gpu0` in the profile,
  ksystemstats ran `nvidia-smi dmon` and the card read `active`; with
  `gpu1` written into the profile and plasmashell restarted, `nvidia-smi`
  was gone and the card read `suspended`. KWin, niri and
  nvidia-powerd keep `/dev/nvidia0` open but do not keep it awake. A display
  on a connector it drives, such as its HDMI port, keeps it awake, and the `dgpu-runtime-suspended` check of
  `scripts/verify-nixos-rog.sh` then expects it active.
- A running `nvidia-smi dmon` under ksystemstats means some client still
  holds an RTX 4070 sensor. After a login on 2026-10-13 it kept running with
  no client, because ksystemstats kept sensors that a client had subscribed
  to twice, or had subscribed to as it left. `overlays/ksystemstats.nix`
  patches both.
- MangoHud 0.8.4 starts NVML for every NVIDIA GPU it finds, even when
  `pci_dev` names the Radeon, and NVML keeps the card awake for as long as the
  game runs. `overlays/mangohud.nix` skips an NVIDIA GPU that `pci_dev` does
  not name, when `gpu_list` is empty; other GPUs stay, so the CPU rows still
  read the Radeon APU. Two cases still start NVML: a config with `gpu_list`,
  and MangoHud's built-in preset 4, which it builds before it reads
  `pci_dev`. A config reload (Left Shift+F4) cannot switch the HUD to the RTX,
  because MangoHud lists the GPUs once, at the game's start. Measured
  2026-12-01 with `vkcube` on the Radeon and `MANGOHUD=1`, reading
  `runtime_status` once a second: the stock MangoHud kept the card `active`
  in 27 of 30 readings, and the patched one left it `suspended` in 40 of 40.
  Under `game-nvidia` the patched HUD still reads the RTX, and the card slept
  9 s after the game stopped.
- Starting Steam wakes the card for about 35 s while Steam probes the GPUs.
  It then sleeps while Steam idles: `suspended` in 50 of 50 readings on
  2026-12-01.
- The driver is the `stable` release of the nixpkgs that `nix-cachyos-kernel`
  locks, so it moves with that input. `machines/nixos-rog/graphics.nix` adds
  two patches to its open module, and the `patches` check of `ci/checks.sh`
  applies them, so a release that breaks one fails the check before the
  laptop builds it.
- On Linux 7.3 the stock driver 620.73.04 never lets the card sleep.
  `/proc/driver/nvidia/gpus/0000:65:00.0/power` then reads
  `Runtime D3 status: Not supported`, where a working setup reads
  `Enabled (fine-grained)`. Kernel threads start in an empty root since 7.3,
  so the driver's probe cannot open the card's sysfs `config` file and turns
  runtime power management off
  ([NVIDIA issue 1507](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1507)).
  Driver 620.85.02 no longer opens the file: `nv_pm_runtime_available` returns
  true whenever the kernel has runtime power management. Check the file after
  a driver update.
- To see whether it sleeps, read
  `/sys/bus/pci/devices/0000:65:00.0/power/runtime_status` once a second. It
  reads `suspended`, `resuming` or `active`. Never poll with `nvidia-smi`, which
  wakes the card. The Radeon is `0000:66:00.0`.
- On battery, the firmware sends the driver a power-limit notice (NVPCF) on
  every 1 % charge drop, which woke the sleeping card for 20 to 22 s. Measured
  2026-10-11 on driver 615.78.08, BIOS 316, idle on battery: 4 of 4 drops from
  100 to 96 % woke it with the stock driver, and 0 of 4 with the two patches of
  [NVIDIA pull request 1299](https://github.com/NVIDIA/open-gpu-kernel-modules/pull/1299)
  that `machines/nixos-rog/graphics.nix` adds to the open module. Both commits
  are kept in `machines/nixos-rog/nvidia-patches/`, so a rewritten pull request
  cannot break a rebuild.
  Repeat the count after a driver update, and drop the patches when a driver
  release includes that pull request.
- The patches do not cover unplugging the charger or switching the platform
  profile. Each still wakes the card once. In a 25-minute patched run on
  2026-10-12, those two wakes kept it awake for 44 s.
- The power cost of a wake is below about 5 W, the swing of the battery reading
  around one drop (19.6, 21.3 and 24.2 W before, during and after a wake).
  Measure idle draw from the charge difference over a whole run instead. On
  2026-10-11 the charge fell 0.208 Ah in 21
  minutes on battery, which is about 10 W. The real figure lies between 9 and 11
  W, because the battery reports charge in coarse steps.

## Microphone

Apps that record from the default source get HushMic's denoised internal
microphone, "HushMic". HushMic, from `machines/nixos-rog/hushmic.nix`, runs
Ceva's DPDFNet model on the raw microphone, not on EasyEffects' source, so no
audio is denoised twice. `mic-default-source.service`, in
`machines/nixos-rog/media.nix`, makes that source the default and sets the
microphone level after every HushMic start. While HushMic is not running,
WirePlumber falls back to an earlier default source it remembers, such as
"Easy Effects Source", or else to the raw microphone. While HushMic runs, a
WirePlumber hook in `media.nix` turns any choice of the raw microphone, or of
the AirPods' `pods_input.` source, as the default into "HushMic", so pick
another source, or stop `hushmic.service`, to record a raw microphone by
default. An app that names the raw microphone in its own settings skips the
denoising; set it to the default source or to "HushMic".

While a bud of the AirPods is in an ear, HushMic denoises the AirPods'
microphone instead of the internal one, so "HushMic" is the source to record
in both cases. pods adds the AirPods' microphone as a source whose node name
starts with `pods_input.`, without moving playback off A2DP.
`hushmic-follow-airpods.service`, in `machines/nixos-rog/hushmic.nix`, reads
`pods watch` and runs `hushmic config set mic` with that source while
`left.in_ear` or `right.in_ear` is true and `mic_source` names a source, and
with the internal microphone otherwise. It acts once the choice has held for
1 s, so adjusting a bud does not switch twice. Each switch restarts HushMic's
chain, but "HushMic" stays: HushMic serves it from a separate process
(`pipewire -c ~/.local/state/hushmic/source.conf`) that outlives the chain, so
an app that records it stays linked and gets silence for a moment. On
2026-12-04, when a bud went in and when it came out, the link from the chain
into "HushMic" was down for 149 and 157 ms (`pw-link -l` sampled about every
10 ms), and a `pw-record` of "HushMic" stayed linked through both.
The service also runs
`pods set microphone always`, which keeps the AirPods' microphone sending while
a bud is worn. With `auto`, a recording
waited 304 to 518 ms for the first audio (pods log, 2026-12-04), and the first
word could be lost. pods asks once per connection to make its source the
default, and the WirePlumber hook turns that choice into "HushMic".

HushMic's window, which `hushmic` opens, changes the same settings, but each
start of `hushmic.service` installs `config.toml` from `hushmic.nix` again, so
a change made there lasts until the next start. Leave "Start HushMic when you
log in" off: `hushmic.service` already starts HushMic, and the switch adds
`~/.config/autostart/hushmic.desktop`, a second launcher that races the unit
for HushMic's lock. The next time `hushmic.service` takes the lock, HushMic
reads `autostart = false` from the installed `config.toml` and deletes that
file.

HushMic runs its default strength, 100 dB, on both microphones. On 2026-12-04
the loudest 30 % of 50 ms slices of a spoken sentence through the AirPods lost
1.8 dB in the median at 100 dB and 1.1 dB at 24 dB. Only 100 dB turned the
background into silence, so it stays.

Superwhisper records the microphone its settings name. On this laptop that is
"HushMic", set in Superwhisper's settings window and kept in
`~/.config/superwhisper/preferences.json`, not in Nix. pods' README says
Superwhisper finds the `pods_input.` source by its name and its
`pods.device.id` property; which Superwhisper setting uses that is not tested
on nixos-rog.

`airpods-dictation-transparency.service`, in
`machines/nixos-rog/airpods-dictation-transparency.nix`, switches the AirPods to
Transparency while Superwhisper records, so the room stays audible while you
speak. It reads the `class` field of `superwhisper status --bar --follow`,
which is `recording` during a dictation. When the class changes, such as to
`transcribing`, it restores the earlier noise mode, unless the mode was changed
during the dictation; then it keeps that mode. A stop of the service during a
dictation, such as a restart or logout, also tries to restore it. It does
nothing when the mode is already Transparency. While a restore is owed, the mode
to restore is in `$XDG_RUNTIME_DIR/airpods-dictation-transparency`, and the next
event or start retries it, so a crash or a refused restore is repaired later in
the same login. Logout removes that folder, so a restore that pods refuses at
logout is lost. With the AirPods out of the ears pods refuses the switch, and
the service leaves the mode as it is. On 2026-12-09 the AirPods read
Transparency 0.13 s after `superwhisper start` was called (`pods status` polled
every 0.1 s). While the AirPods are disconnected the
mode is unknown, and the service neither switches nor restores. For a moment
after they connect, pods reports Off until the AirPods send their mode, so a
dictation that starts in that moment saves Off.

EasyEffects offers a second denoised source, "Easy Effects Source", made with
DeepFilterNet from `machines/nixos-rog/easyeffects.nix`. It also reads the raw
microphone, so pick one of the two sources in an app, never both. In the
2026-10-13 A/B take, HushMic cut silence and typing by 73 to 75 dB and
DeepFilterNet by 5 to 8 dB, and both kept speech within 1 dB.

EasyEffects' bypass switch resets to off at each start of
`easyeffects.service`, and the unit starts again after a quit from the tray or
the window. Leave bypass off. EasyEffects unlinks its input pipeline 10 s after
the last app stops recording, and with bypass on it does not link it again, so
the next app that records gets silence. Run `easyeffects -b 2` to turn bypass
off. EasyEffects has no output effects, so apps play to the speakers directly.

From nixos-desktop, in the repository root, compare the microphone level or the
two denoisers. Someone at the laptop follows the prompts:

```sh
scripts/mic-ab-on-rog.sh level 0.3 0.5 0.7
scripts/mic-ab-on-rog.sh ab
```

`micVolume` in `machines/nixos-rog/media.nix` is 0.20, the `wpctl` volume that
`mic-default-source.service` sets for the internal microphone. At 1.0 the codec
adds 60 dB (Capture +30 dB and Internal Mic Boost +30 dB), and speech clips. On
2026-10-13, `scripts/mic-ab-on-rog.sh` found that speech clipped 36726 samples
at 0.45 and peaked at -3.2 dBFS at 0.3 in its 60 s take. On 2026-12-04, 60 % of
the samples clipped at 1.0 and Superwhisper wrote words that were not said. The
same day one spoken sentence peaked at -10.9 dBFS at 0.20, -5.6 dBFS at 0.25 and
-1.8 dBFS at 0.30, with no clipped samples, and sat 31.7 dB above the background
at 0.20 and 26.5 to 28.4 dB at the other two. At 0.20 the peak is inside the -12
to -6 dBFS range that `scripts/mic-ab-on-rog.sh` aims for, with about 11 dB left
for louder speech. WirePlumber saves a level changed by hand, such as in
Plasma's volume applet, and keeps it until the next HushMic start.

Superwhisper types a dictation into the focused field through fcitx5, as
[Dictation](workstations.md#dictation) describes.

## Check the running laptop

After a deploy, check the running laptop from nixos-desktop:

```sh
scripts/verify-nixos-rog.sh
```

The script writes a JSON report under `~/.local/state/nixos-config-verify/` and
exits 1 when a check fails. It switches the laptop to each power profile in
turn, checks that the CPU limits, fan curves and asus-armoury limits there match
the deployed config, then sets the original profile again. It also checks that
the Plasma panel widgets are installed and that KWin loaded the effects the
config turns on. A running Plasma session keeps the plugins it loaded at login,
so a deploy or a `plasma-look` that drops or adds one shows only after the next
login. The `plasma-session` check shows as manual while plasmashell started
before the current system or the last `plasma-look`; log out and in, then
rerun. The `oled-care-state` check fails while a failed OLED shift has left a
guard that stops every later shift, until `oled-care.service` restores the
panels ([Plasma panels](#plasma-panels)).

`--suspend` adds three s2idle cycles. They darken the screen, so they do not
run, and the check fails, while someone uses the laptop (a local session that is
neither idle nor locked). Lock the screen first, or pass `--while-in-use`.

## Check a visual change

Glass draws only behind see-through pixels and at window edges, so a shot of a
maximized, opaque window shows none of it. To see the blur, the edge lighting
and the edges of a window, take the screenshot around a Ghostty window, whose
background is see-through:

```sh
scripts/screenshot-nixos-rog.sh --window /tmp/nixos-rog.png
```

The script opens the Ghostty window on the running session, takes the shot and
closes the window. Without `--window` it takes the screen as it is. Crop the
window's edges at full size before you judge them, with `--crop WxH+X+Y` in
the screen's pixels.

Text contrast in Ghostty depends on what shows through the blur, and a white
window behind it is the worst case. The default `background-opacity` is 0.9
(`home-manager/modules/applications.nix`). At 0.65, a white window behind turned
the background mid-gray, and the text fell to 3:1 contrast. At 0.90, the base04
gray keeps 5:1. The Glass look sets 0.66, and its contrast over a white window
is not measured. Before you judge a change to Ghostty's
opacity or colors, or to a terminal app's theme, ask Omer to put a white
window where the Ghostty window opens.

Glass's `WindowClasses` list is a blacklist. A window it names gets no blur,
and each entry must match the window's resource class or resource name exactly.
To read both for each open window in the Plasma session, run:

```sh
scripts/kwin-windows-on-rog.sh
```

## Plasma panels

plasma-manager builds the panels from `home-manager/modules/plasma-panels.nix`:
a floating top bar of three islands and the dock for the glass look, or a top
bar and the dock for the klassy look. In the floating bar, Panel Colorizer draws
each run of widgets that panel spacers separate on one background, so one
colorizer styles the whole bar. The dock's launchers are `oruc.plasma.dockLaunchers`:
the shared list in `home-manager/profiles/personal.nix`, which both PCs use, and
nixos-rog's ROG Control Center launcher appended last in
`machines/nixos-rog/home.nix`. The dock's task manager and
the glass look's launcher come from the macOS Tahoe theme (the `mac-tahoe`
flake input). The task manager is Plasma's own with notification badges and
hover zoom, whose `dockMagnification` key is a percentage from 100 to 150
(default 110). Whenever the layout changes, plasma-manager deletes `plasma-org.kde.plasma.desktop-appletsrc` at the next login and builds
the panels again. A panel or widget change made in Plasma's settings window
lasts only until then, so write a lasting change in the Nix file.
On nixos-desktop and nixos-rog, `oruc.plasma.claudeAccountsWidget` adds the
Claude accounts widget before kVitals in either top bar ([Claude Code and Codex
setup](#claude-code-and-codex-setup)).

- Every 5 minutes in a Plasma session, `oled-care.timer`
  (`machines/nixos-rog/oled-care.nix`) moves each panel by 2 px, up to 8 px,
  to spare the OLED panel. The top bar grows in height, which resizes
  maximized windows by the same amount, and the dock moves sideways.
  `mac-tahoe-oled-care status` prints each panel's base geometry and the
  current shift. To keep the panels at their base until the next login, run
  `systemctl --user stop oled-care.timer`, then `mac-tahoe-oled-care restore`.
  The `oled-care-timer` check of `scripts/verify-nixos-rog.sh` fails while the
  timer is stopped.
- A shift that fails can leave a guard file. While it exists, a shift does
  nothing and exits 0, and `mac-tahoe-oled-care status` prints `recovery
  pending` and exits 1. The next timer run then runs
  `mac-tahoe-oled-care restore`, which puts the panels back and clears the
  guard, before it shifts. When `restore` fails, `oled-care.service` fails on
  each run and the `oled-care-state` check of `scripts/verify-nixos-rog.sh`
  fails. A `restore` that cannot reach plasmashell or times out waiting for
  the lock keeps what it needs to put each panel back, so a later run can
  still succeed. When it fails otherwise, stop the timer and delete `oled-care.disabled` and `oled-care-transition.json` in
  `~/.local/state/mac-tahoe-liquid-kde/`. When its error was `uncertain
  geometry has no persisted panel bases`, no panel moved. After any other
  error, a panel may sit a few pixels off, and `scripts/panels-rebuild-on-rog.sh`
  puts it back at its size in the Nix file; that rebuild also drops panel
  changes made in Plasma's settings, so ask Omer first. Then start the timer.
- Panel Colorizer draws the blurred backgrounds. After a live change to dock
  height or style, check that the blur covers the whole dock after a fresh
  login. The running session can keep the old blur area.
- The floating top bar of the glass look has a widget spacing of 0. Before Plasma
  6.8.3, the panel looped forever when something was dragged between two widgets
  of a bar with that spacing. Plasma
  6.8.3 steps at least one pixel in `containments/panel/LayoutManager.js`, so
  spacing 0 is safe for a drag (https://bugs.kde.org/show_bug.cgi?id=528228). A
  script that adds a widget at a coordinate of 2^53 or more still loops there,
  and nothing in this repository does that.
- The title bar widget (`titleBar` in `home-manager/modules/plasma-panels.nix`)
  shows the active window's app icon and name. The widget's default leaves 10 px
  after the name. The top bar ends the title with a spacer, so it leaves none. In
  the floating bar's left island, a margin of 6 plus the island's end margin
  leaves as much space after the name as before the launcher icon (16 px each in
  a screenshot of nixos-rog).
- In the floating bar, the title bar fills the panel's height (36 px, read
  through plasmashell scripting) and the other widgets keep 4 px free above and
  below (28 px), so the vertical margins (4 px top and bottom) give every
  background the same height. With spacing 0 and side margins, the backgrounds
  of an island meet without a seam and leave 6 px inside each end.
- If logout stalls on a black screen with a cursor, check the user journal
  for a plasmashell stop timeout around logout. For a logout before a reboot,
  use `journalctl --user -b -1 -u plasma-plasmashell.service`.
- To build the panels from the Nix file as the next login would, without a
  logout, deploy and then run `scripts/panels-rebuild-on-rog.sh`. It backs up
  the panel files, restarts ksystemstats and plasmashell in login order, runs
  plasma-manager's panel script and prints the RTX 4070's power state. At a
  login ksystemstats starts before plasmashell. Check that
  kVitals updates after both services start. The
  script deletes plasma-manager's last-run record for the panel script so that
  it runs again, and waits up to 20 s for plasmashell's scripting interface
  first. Then run
  `scripts/verify-nixos-rog.sh`.
- To try a panel setting before you write it into the Nix file, run a script in
  the running plasmashell. A script's `writeConfig` reaches the panel file, but
  kVitals and Panel Colorizer read it only when plasmashell starts, so restart
  it with `systemctl --user restart plasma-plasmashell` to see the setting.
  First copy `~/.config/plasma-org.kde.plasma.desktop-appletsrc`
  and `~/.config/plasmashellrc` to a backup directory, such as
  `~/.local/state/dock-try`, so you can put them back:

  ```sh
  ssh nixos-rog 'export XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus; qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "print(panels().length)"'
  ```

- KWin reads an effect's `kwinrc` settings only when it loads the effect. A
  deploy reloads Glass only (`home.activation.reloadGlass` in
  `home-manager/modules/plasma-looks/glass.nix`). After a change to another effect,
  call `reconfigureEffect` in the Plasma session, as that activation does:
  `busctl --user call org.kde.KWin /Effects org.kde.kwin.Effects reconfigureEffect s <name>`.
- Glass settings are the `Effect-blurplus` keys in `plasma-looks/glass.nix`.
  Ghostty's opacity and blur are `programs.ghostty.settings` in
  `home-manager/modules/applications.nix`, and its colors are in `theme.nix`.
  The Glass look sets its own opacity and padding in `plasma-looks/glass.nix`.
  To read Glass's option names at the revision `flake.lock` pins, run this in
  the repository root:

  ```sh
  rev=$(jq -r '.nodes["kwin-effects-glass"].locked.rev' flake.lock)
  gh api "repos/4v3ngR/kwin-effects-glass/contents/src/blur.kcfg?ref=$rev" --jq .content | base64 -d
  ```

Prove a panel or effect change with `scripts/screenshot-nixos-rog.sh` before and
after it. For a change to the top bar, `--crop 2560x60+0+0` keeps only the
top 60 pixels, so the shot leaves out the windows below them.
[Check a visual change](#check-a-visual-change) says how to see the blur.

## Plasma looks

A Plasma look is the Plasma style, window decoration, Qt style, color scheme
and KWin blur that belong together. Each look is a file in
`home-manager/modules/plasma-looks/`, and `plasmaLookNames` in
`machines/selectors.nix` lists them. `theme.plasmaLook` in the machine record
names the default look. Every other look is a Home Manager specialisation of the
same generation (`machines/variants.nix`), which `plasma-look`
(`nixosModules/hm-variants.nix`) activates without a rebuild. A look writes its
keys only while it is active. The looks are:

- `glass`: the Glass decoration, Qt style and blur with the translucent Base16
  scheme, square corners and a floating top bar of three islands. The left
  island holds the macOS Tahoe theme's launcher and the active app, the
  middle one the clock, and the right one the song with a play/pause button
  while Spotify or Brave has a song loaded, then the system monitor, tray and
  show-desktop button. On nixos-rog, `oruc.plasma.musicSkipButtons` adds the
  previous and next track buttons beside play/pause; nixos-desktop hides them.
  Its Plasma style, `oruc-glass`
  (`pkgs/oruc-glass-plasma-theme.nix`), is Breeze with see-through popups. Breeze
  fills the background of menus, popups, notifications and KRunner with the
  window color at 85% opacity. This style fills it at 50%, the opacity of the top
  bar's widgets, so the Glass blur shows through. Plasma takes every element the
  style leaves out from Breeze, and the build fails when Breeze's dialog
  background no longer has a fill at 85%.

  While Glass is the active look, Ghostty gets the opacity (0.66) and
  padding (12 x 10 px) of the iglass Frosted theme in every session,
  niri included.
- `klassy`: Klassy's decoration, Qt style and Plasma style with the opaque
  Base16 scheme. Klassy's settings app changes its buttons and title bars.

To try another look without a rebuild, run this in the Plasma session on
nixos-rog, then log out and in:

```sh
plasma-look            # prints the active look and the others
plasma-look klassy
```

The color scheme, the panels, the Plasma style and the KWin effects load at
the next login. A live color scheme change can crash Electron apps such as
Vesktop, so neither `plasma-look` nor a deploy changes it; only
[`theme`](workstations.md#switch-the-scheme) does.
The choice lasts across deploys and reboots, because the Home Manager service
(`home-manager-oruc.service`) runs `theme --reapply` after it activates the
default look. When that step fails, the look can be half applied, and
`journalctl -u home-manager-oruc` shows the error; run `plasma-look <look>`
again. That failure does not fail the unit, because a failed unit makes the
deploy roll back the whole system.
`plasma-look glass` goes back to the default look.

Settings made in a look's own settings app, such as Klassy's, last until that
app changes them, because no look writes them.

To add a look:

1. Add its name, in lowercase letters and digits, to `plasmaLookNames` and create
   `home-manager/modules/plasma-looks/<name>.nix`, following `klassy.nix`. Add
   its KDE colour scheme, `OrucBase16` or `OrucBase16Glass`, and its Plasma
   style to `looks` in `plasma-looks/default.nix`. The file sets
   `oruc.plasma.widgetStyle` and the window decoration while it is active. A
   unit of the look that changes colors or styles runs once per login with
   `plasma-looks/once-per-login.nix`, because Home Manager starts it again at
   every switch.
2. Install its packages whenever Plasma runs, not only while the look is
   active, so each look installs its packages while any look is active. A look
   other than the default is a Home Manager specialisation, and a
   specialisation cannot install packages on this setup
   (`home-manager/modules/variants.nix`); the evaluation fails when it tries.
3. Write each KWin plugin switch the look owns as false while another look is
   active, because plasma-manager never removes a key that a look leaves out.
   `nixosModules/plasma-looks.nix` fails the evaluation while two looks write
   different `kwinrc` Plugins switches, and the error names the missing ones.

`scripts/verify-nixos-rog.sh` checks the widgets, KWin effects and panels of
the stored look.


## Deskflow

Deskflow shares one keyboard, mouse and clipboard between the two machines.
nixos-desktop is the server and nixos-rog is the client. They connect over
Tailscale, and both run the same Deskflow build from this flake.

On nixos-rog:

- The `app-org.deskflow.deskflow` user service of
  `home-manager/modules/deskflow.nix`, with `oruc.deskflow.role = "client"`,
  starts the client at a Plasma login only. Its name carries Deskflow's app ID,
  so Plasma's remote control notice names Deskflow instead of "An
  unidentifiable application". A Wayland client types through the remote desktop
  portal, which Plasma has and niri does not. The service exits 5 when another
  Deskflow already runs, such as a copy that Plasma's autostart or the menu
  started. The unit treats 5 as success and does not restart, because a restart
  would only raise that instance's window again.
- The unit sets `RefuseManualStart` and `RefuseManualStop`, so a deploy never
  starts a client you quit and never stops a running one. With
  `RefuseManualStart` alone, Home Manager's switch (sd-switch) stops a changed
  client and cannot start it again. If the cursor is on the laptop at that
  moment, the server keeps nixos-desktop's keyboard and mouse captured for a
  client that is gone. A login and a logout still start and stop the client,
  because the target's `Wants` and `PartOf` are not manual.
  `systemctl --user start` and `stop app-org.deskflow.deskflow` fail for the
  same reason; open Deskflow from the menu, and quit it from its window.
- `overlays/deskflow.nix` builds Deskflow against libportal 0.10.0 or newer.
  With an older libportal, Deskflow builds without clipboard code and the laptop
  never sends what you copy. The overlay's install check fails the build in that
  case.
  The overlay also runs Deskflow's unit tests one at a time, because
  `LoggerTests` and `ComputerTests` rewrite the same `tmp/test/Deskflow.conf`
  and fail when they run in parallel.
- Home Manager sets only `log.toFile` in `~/.config/Deskflow/Deskflow.conf`,
  because Deskflow rewrites that file. The server address and the TLS keys in it
  stay as you set them in the Deskflow window. Both machines write
  `~/deskflow.log`.

On nixos-desktop:

- The same user service, with `oruc.deskflow.role = "server"` in
  `machines/nixos-desktop/home.nix`, starts the server at a Plasma login, with
  the same `RefuseManualStart`, `RefuseManualStop` and exit 5 rules as the
  client. Deskflow on Wayland reads the keyboard and mouse through the input
  capture portal, so the server starts at a Plasma login, and the unit name
  gives the portal the app ID, as on nixos-rog.
- Home Manager writes the server mode, the screen links file (`layout`
  in `home-manager/modules/deskflow.nix`, which puts nixos-rog left of
  nixos-desktop's screen), the log setting and one `[computer_<name>]` group for
  each machine into `Deskflow.conf`.
  Deskflow 1.27 reads the computers from those groups and skips a `screens`
  section in the links file, so a computer missing there stops the server with
  `unknown computer name`.
- TLS is on, and each side checks the other's certificate. The server's
  `~/.config/Deskflow/tls/trusted-clients` holds the laptop's fingerprint, and
  the laptop's `tls/trusted-servers` holds the server's. Each line is
  `v2:sha256:` and the lowercase hex that
  `openssl x509 -in ~/.config/Deskflow/tls/deskflow.pem -noout -fingerprint -sha256`
  prints on the other machine, without colons. Keep the Network IP
  setting automatic, because a fixed Tailscale address would stop the server
  whenever Tailscale is not up yet.
- The server's screen for the laptop is named `nixos-rog`. When the laptop boots
  Windows, its Deskflow client calls itself `laptop-windows`, so `computers` in
  `home-manager/modules/deskflow.nix` gives `nixos-rog` that second name, and
  Home Manager writes it as `aliases=laptop-windows` in the
  `[computer_nixos-rog]` group. Deskflow 1.27 reads aliases only from that key
  ([`Config::addComputer`](https://github.com/deskflow/deskflow/blob/v1.27.0/src/lib/server/Config.cpp));
  it skips a `section: aliases` in the links file, as it skips `screens`. The
  server logs `unrecognised client name "<name>"` and drops a client whose name
  is neither a computer nor an alias.
- Do not press Regenerate certificate. It changes the server's fingerprint, and
  the laptop refuses the server until you accept the new one there. A
  fingerprint prompt on the laptop that you did not cause is suspicious, so
  decline it.

On Windows on the laptop:

- The Deskflow client connects to nixos-desktop's tailnet address, because
  nixos-desktop's firewall (`nixosModules/tailscale.nix`) accepts connections
  only on tailscale0. Keep the client's Network IP setting automatic. Deskflow
  1.27 binds each connection to the `interface=` address in
  `%APPDATA%\Deskflow\Deskflow.conf`
  ([`Client::bindNetworkInterface`](https://github.com/deskflow/deskflow/blob/v1.27.0/src/lib/client/Client.cpp)).
  With `interface=<lan-ip>`, the client logged
  `failed to connect to server: Timed out` every few seconds and the server
  logged no connection, while `Test-NetConnection <tailnet-ip> -Port 24800`
  succeeded. Clearing the setting let the client connect.

After a deploy that changes Deskflow, the running client stays on the old build
until you quit it and open it from the menu, or log in again. The new client
may make Plasma ask on the laptop to allow remote control with clipboard
access. Approve it with the laptop's own keyboard or touchpad.

To check the clipboard, move the cursor onto the laptop and copy there. Then
look for `computer "nixos-rog" updated clipboard 0` in `~/deskflow.log` on
nixos-desktop. Deskflow sends the laptop's clipboard only after the cursor has
been on the laptop, so a `wl-copy` over SSH while the cursor is on nixos-desktop
proves nothing.

## Keyboard keys

Fn lock is on, so the function row sends plain F1 to F12 and its special keys
need Fn. Fn+Esc toggles Fn lock. This table comes from `libinput debug-events`
on 2026-10-09, in the niri sessions:

| Keys | Sends | Effect |
| --- | --- | --- |
| Fn+F1 | `KEY_MUTE` | mute |
| Fn+F4 | `KEY_PROG3` (`XF86Launch3`) | next Aura effect; niri binds it in `machines/nixos-rog/asus.nix` and Plasma in `machines/nixos-rog/home.nix` |
| Fn+F5 | `KEY_PROG4` (`XF86Launch4`) | cycles the power profile in the niri shells and in Plasma |
| Fn+F6 | `Meta+Shift+S` | screenshot in niri; the laptop has no Print key |
| Fn+F7, Fn+F8 | `KEY_BRIGHTNESSDOWN`, `KEY_BRIGHTNESSUP` | brightness |
| Fn+F9 | `Meta+P` | Plasma's display switch; niri does not bind it |
| Fn+F10 | `KEY_F21` | nothing in this repository binds it |
| Fn+F11 | `KEY_SLEEP` | suspends the laptop |
| Fn+Left, Right, Up, Down | `Home`, `End`, `Page Up`, `Page Down` | navigation, not keyboard lighting |

Fn+F2, Fn+F3 and Fn+F12 sent nothing in that log.

`wev` cannot show a key that niri binds, because niri takes it before any window
sees it. To read the keycodes of every key, run this in a terminal on the
laptop. It asks for the sudo password:

```sh
sudo nix run nixpkgs#libinput -- debug-events --show-keycodes
```

## Known faults

- The MT7925 Bluetooth controller needs linux-firmware 20260916 or newer. Older
  firmware leaves `bluetoothctl list` empty and logs
  `hci0: Execution of wmt command timed out` after a restart from CachyOS. Keep
  the nixpkgs input at or above that release.
- asusd logs `Failed to set pwm3_enable to 1: No such device` at start. It does
  not change the fans, because `verify-nixos-rog.sh` compares every fan's curve,
  MID included, and passes with the message in the log.

## VS Code settings

`oruc.vscodeSettings` holds the VS Code settings this repository owns.
`home-manager/modules/vscode.nix` declares it and sets most keys, and
`home-manager/modules/theme.nix` adds the terminal's contrast key. Each switch
writes them into `~/.config/Code/User/settings.json` over the values there and
lists them in `settingsSync.ignoredSettings`, so Settings Sync keeps them off
Omer's other machines. An assertion in `vscode.nix` fails evaluation when a
setting reaches the file any other way. The color keys `workbench.colorTheme`,
`window.systemColorTheme` and `workbench.colorCustomizations` come from the
stored scheme instead: each switch and each `theme` run merge them from
`~/.config/oruc/vscode-colors.json`, and the ignore list holds them too. Every
other key in `settings.json` is Omer's. It
survives each switch, and Settings Sync uploads it.

- Add a setting that every host needs to `oruc.vscodeSettings`.
- When Omer asks why VS Code behaves a certain way, name the key that causes it
  and wait for his answer before you write a key outside `oruc.vscodeSettings`,
  because Settings Sync copies that key to his other machines.
- `settings.json` is a writable file. When a switch cannot parse it, such as
  after a hand edit that is not JSON5, the switch warns and keeps the file, and
  the declared settings apply at the next switch after it parses.
- A key removed from `oruc.vscodeSettings` stays in `settings.json` but leaves
  the ignore list, so Settings Sync uploads it. Delete it from the file too.
- The editor and terminal fonts come from Ghostty's `font-family` setting.

## Drive VS Code

nixos-rog is Omer's daily laptop. Before you click in VS Code, take a
screenshot with `scripts/screenshot-nixos-rog.sh`. When he is working in VS
Code, tell him what to click, or ask him to close it.

`scripts/vscode-cdp-on-rog.sh` drives VS Code from nixos-desktop over the
Chrome DevTools Protocol. `on` refuses while VS Code runs, because a stop
signal raises its quit dialogs and a forced stop loses the open window. Once
Omer has closed it, `on` starts VS Code with a debugging port on the laptop's
loopback and tunnels the port to `127.0.0.1:19229`:

```sh
scripts/vscode-cdp-on-rog.sh on
scripts/vscode-cdp-on-rog.sh run '[{"key":"F1"},{"text":"Help: About"},{"key":"Enter"},{"sleep":500},{"eval":"document.querySelector(\".monaco-dialog-box\")?.innerText"},{"key":"Escape"}]'
scripts/vscode-cdp-on-rog.sh run '[{"shot":"/tmp/vscode.png"}]'
scripts/vscode-cdp-on-rog.sh off
```

`run` runs the steps with the local Node, which needs the built-in
`fetch` and `WebSocket` globals; `node -e 'console.log(typeof WebSocket)'`
prints `function` when Node has them. It takes a JSON list of steps and prints
one JSON line for each:

| Step | What it does |
| --- | --- |
| `{"eval": "JS"}` | evaluates the expression in the window and prints its value |
| `{"key": "F1"}` | presses `F1`, `Enter`, `Escape`, `Tab`, `End`, `Home`, `ArrowUp` or `ArrowDown` |
| `{"text": "..."}` | types the text into the focused field |
| `{"click": [x, y]}` | clicks at window coordinates in CSS pixels |
| `{"shot": "FILE"}` | saves a PNG of the window |
| `{"sleep": 500}` | waits the given milliseconds |

`off` closes the tunnel. VS Code keeps its debugging port until Omer quits it.

- `window.dialogStyle` is `custom` in `home-manager/modules/vscode.nix`, so
  VS Code draws its dialogs inside the window, where `eval` and `click` reach
  them. File pickers stay native, outside the window.
- When Settings Sync is turned on and finds a conflict, it waits on its
  "Conflicts Detected" dialog. Resolve the conflict through that dialog's
  "Show Conflicts" button; a conflict resolved from the side bar leaves the
  dialog waiting and Sync stays in "Turning on...".
