# gastrodili-web

- [What it is](#what-it-is)
- [The server contract](#the-server-contract)
- [Access, upgrades and logs](#access-upgrades-and-logs)
- [Tailscale](#tailscale)
- [Decisions](#decisions)
- [Facts](#facts)
- [How the repository's tools treat it](#how-the-repositorys-tools-treat-it)
- [Install](#install)
- [After the first boot](#after-the-first-boot)
- [Tests](#tests)
- [What no test covers](#what-no-test-covers)

## What it is

gastrodili-web is the server of the gastrodili website, a rented VPS with
1 vCPU, 2 GB of RAM and a 25 GB disk, installed on 2026-12-20. Caddy serves
the site's releases, and the deploy tool of the gastrodili repository
(`scripts/deploy/`, run from Omer's PCs) uploads them over SSH. Its files
are `machines/gastrodili-web/configuration.nix`, `machines/gastrodili-web/facts.nix`
and `nixosModules/gastrodili-web.nix` (`oruc.gastrodiliWeb`).

It is a host of `nixosConfigurations` unlike the others of
[Inventory](architecture.md#inventory). It has no machine record and imports
none of `nixosModules/default.nix`: that list brings Tailscale with a
firewall that may open no port, Home Manager with the agent tools, and the
hourly installer, which skips a host with less than 10 GiB of free memory.
This server has 2 GB and answers the public on ports 80 and 443, and it
sets up Tailscale itself ([Tailscale](#tailscale)). It imports
no secrets module either ([How the repository's tools treat
it](#how-the-repositorys-tools-treat-it)).

The site's Caddy rules, the hosts it answers and the deploy commands stay in
the gastrodili repository and ship with each release, so this repository holds
the machine only: no address, no account, no password and no site rule.

## The server contract

`docs/runbooks/deploy.md`, Server contract, in the gastrodili repository names
what the server provides; this host follows it as of gastrodili commit
`f8496a3` (2026-12-19), with `docs/runbooks/page-counts.md` of the same
commit. `nixosModules/gastrodili-web.nix` provides it and nothing of the site:

- **Site root.** `oruc.gastrodiliWeb.siteRoot`, `/srv/gastrodili` by default.
  tmpfiles.d makes it (0750) and its folders `releases`, `previews`,
  `preview-builds`, `incoming`, `host-files` (0755), `auth` (0750) and
  `logs` (2770), all owned by `gastrodili-deploy`. It also makes, before
  Caddy first starts, an empty `host.caddy` owned by the deploy user,
  empty `reload-done` and `reload-failed` owned by `caddy` (mode 644), and
  an empty `logs/access.log` owned by `caddy` with the group
  `gastrodili-deploy` (mode 640). An `f` line leaves an existing file's
  content alone. The daily job makes `counts/` itself.
- **Deploy user.** `gastrodili-deploy`, a system user with its own group, logs
  in with the keys in `oruc.gastrodiliWeb.deployKeys` (Omer's shared key,
  the key of `omer` on devbox and the key of the runner that publishes) and no password. sshd gives it no terminal, no forwarding of any kind and no
  `~/.ssh/authorized_keys`. Its shell is bash, because the tool runs `sh -c`
  scripts and `rsync --server` through the login shell. Its packages are the
  contract's programs: coreutils, findutils, sed, awk (gawk), `flock`
  (util-linux), rsync and Caddy. sudo is
  turned off and no user has a password, so only root changes user.
- **Caddy.** Caddy from nixpkgs runs as `caddy`, which is in the group
  `gastrodili-deploy` to read the site and to write into `logs/`. The
  Caddyfile holds the global options `admin unix//run/caddy/admin.sock`,
  `persist_config off`, so a restart starts from the Caddyfile, and
  `acme_ca` ([Certificates](#access-upgrades-and-logs)); the contract's
  `log` block in place of nixpkgs' `level ERROR`
  (`services.caddy.logFormat`); and `import <site root>/host.caddy`. Caddy's
  default grace period applies: a reload waits for the old connections to
  end. That block deletes the client's address, port, headers and TLS details
  from every line, and the top-level `remote`, `remote_addr`, `user_agent`
  and `ip`, which Caddy's certificate library writes when it answers or looks
  up an ACME challenge and its TLS matcher writes on an error. It keeps access
  entries and Go's HTTP server messages out, and has no output, so Caddy's own
  log goes to the journal at Caddy's default level, INFO lines included. What
  can remain is the host name and path a request asked for, the name of a
  header Caddy dropped, and text inside a message. The admin socket has
  Caddy's default mode
  0200 in a 0700 runtime folder, so only `caddy` and root can open it.
- **Host configuration.** The tool writes `host.caddy.new`, renames it over
  `host.caddy` only after `caddy validate` passes, and keeps the previous
  file as the hard link `host.caddy.previous`, all in the site root it owns;
  Caddy imports only `host.caddy`. `host.caddy` ends with the catch-all
  `http:// { header X-Robots-Tag noindex; respond 404 }`, which needs port 80,
  so an unknown name gets 404 over HTTP while the served names keep Caddy's
  redirect to HTTPS. The tool's `caddy validate` runs as the deploy user,
  whose home is not writable, so a configuration with Caddy's local CA
  (`tls internal`, `local_certs`) is refused there; the tool writes
  neither.
- **Confinement.** Caddy keeps only `CAP_NET_BIND_SERVICE` (the upstream
  unit also grants `CAP_NET_ADMIN`) and may bind only TCP 80 and 443 and UDP
  443 (`SocketBindAllow=`, `SocketBindDeny=any`). It sees the file system
  read-only (`ProtectSystem=strict`), no home folder (`ProtectHome=true`), and
  an empty `/var` and `/srv` (`TemporaryFileSystem=`) except the site root
  (read-only) and its own state, `/var/lib/caddy`, which `StateDirectory=`
  binds in and keeps writable, and `logs/` (`ReadWritePaths=`), the only
  writable folder of the site root. `/etc`, `/run` and the installed
  programs stay readable.
- **Memory and restarts.** Caddy may use 768 MB of memory (`MemoryMax=`),
  which is what the nightly upgrade's ceiling leaves of the 2 GB, and 256 MB
  of swap (`MemorySwapMax=`). Caddy reads the ceiling at its start and tells
  Go to free memory harder near 90% of it. Past the ceiling the kernel stops
  Caddy alone, and systemd starts it again after 5 seconds. These are first
  values to revisit with `systemctl show -P MemoryPeak caddy`. The unit has
  no start limit, where nixpkgs' module gives up after 10 starts in 4 hours.
  Its `RestartPreventExitStatus=1` stays, so a Caddy that refuses its
  configuration at the start waits for a new start by hand.
- **The page-count log.** Caddy refuses to start when it cannot open
  `logs/access.log`, so `gastrodili-logs.service`, a oneshot that Caddy
  wants and that runs before it, applies the tmpfiles.d lines of `logs/` as
  root (`systemd-tmpfiles --create --prefix=<site root>/logs`). It may write
  only the site root and keeps only `CAP_CHOWN`, `CAP_FOWNER`,
  `CAP_DAC_OVERRIDE` and `CAP_FSETID`, because it works in a folder the
  deploy user owns; a link the deploy user puts in place of `logs` or
  `access.log` changes no file outside it (VM test). It runs again
  at every start of Caddy, so a deleted folder or file comes back and a
  folder's owner and mode are reset. It has no start limit: with systemd's
  default of 5 starts in 10 seconds, the sixth restart of Caddy in that time
  ran without it and left a deleted `logs/` missing (VM test, 2026-12-20).
  Caddy starts even when it fails, and its
  `ReadWritePaths=` entry is `-`, ignored while the folder is missing. A
  separate service is needed because systemd 262 runs even a `+` command of
  Caddy's own unit in its mount namespace, where `/srv` is read-only (VM
  test, 2026-12-19).
- **Reload.** `gastrodili-reload.path` watches `<site root>/reload-request`
  with `PathChanged=` and starts `gastrodili-reload.service`. The service runs
  as `caddy` under the same confinement, with `reload-done`, `reload-failed`
  and `logs/` as its only writable paths and Unix sockets as its only network.
  It reads the id, accepts only letters, digits and `-`, runs `caddy validate`
  on the Caddyfile and `caddy reload` through the admin socket, and only then
  writes the id to `reload-done`, with `dd oflag=nofollow,nonblock` so a
  symlink or a FIFO there fails the run at once instead of being followed or
  waited on. A failed validation or reload writes the id as the first line of
  `reload-failed` and Caddy's output below it, and nothing to `reload-done`;
  the tool then stops at once with that error. `logs/` is writable here
  because `caddy validate` opens the page-count log that a site names:
  without it every configuration with the log fails with `open <site
  root>/logs/access.log: read-only file system`, and the tool leaves the log
  out. A request written while a run answers the one before it is answered
  in the same run, because a start of a running unit starts nothing.
  `caddy validate` gets a throwaway data folder in the unit's private `/tmp`,
  because a local CA saves its root while it is validated. The service has no
  start limit: one deploy reloads several times within seconds, and systemd's
  default of 5 starts in 10 seconds failed the path unit in the VM test, which
  then stopped watching. Its writable paths carry `-`, so a missing file does
  not keep it from starting.
- **A broken handshake.** The deploy user owns the site root, so it can
  delete or replace `reload-done` and `reload-failed`, which only root can
  restore. The reload service still starts, but an answer that needs a
  missing or replaced file fails at once, and the tool reports the 60-second
  timeout. With `reload-done` gone, Caddy may already have taken the new
  configuration and only the answer failed. As root, remove a replaced file
  (a link, a FIFO or another file) and run `systemd-tmpfiles --create
  --prefix=/srv/gastrodili/reload-done --prefix=/srv/gastrodili/reload-failed`;
  a reboot restores a deleted one. A `logs/` that the deploy user deletes
  while Caddy runs comes back with the tool's `mkdir` before its next
  reload, and the reload passes, but Caddy keeps writing the deleted file, so
  page views are lost, and its hourly roll fails with `read-only file
  system` in `journalctl -u caddy`, until `systemctl restart caddy`, which
  runs `gastrodili-logs.service` and binds the new folder writable (VM
  test).

- **The daily page-count job.** `gastrodili-count-views.timer` starts
  `gastrodili-count-views.service` at `*-*-* 00:15:00 Europe/Istanbul`, with
  `Persistent=true`, so a run missed while the server was off runs at the next
  boot. The service runs `sh <site root>/current/count-views.sh <site root>
  <months>` as `gastrodili-deploy`, the script of the release that `current`
  names, with `oruc.gastrodiliWeb.pageCountMonths` (25) as the months of daily
  totals it keeps. It sees the file system read-only except the site root, and
  has no network. A run that cannot read or delete a file exits 1, and the unit
  shows as failed. Before the first deploy there is no `current`, so the job
  fails each night and `systemctl --failed` lists it; the contract wants a
  missing or withdrawn release to show as a failure, so the unit has no
  condition that would hide it.

The contract's trust boundary holds: whoever has the deploy key decides what
Caddy serves, and Caddy can serve any file the `caddy` user can read. Under
`/var` and `/srv` that is only the site root and Caddy's own state, which
includes its certificate keys; `/etc`, `/run` and the installed programs
stay readable.

## Access, upgrades and logs

- **SSH.** OpenSSH on port 22 with the settings every host shares
  (`nixosModules/ssh.nix`: public keys only, no password or keyboard login).
  It answers over the tailnet, and on the public address only while the SSH
  fallback holds TCP 22 open ([The SSH fallback](#the-ssh-fallback)).
  `AllowUsers` lists root, `gastrodili-deploy` and `gastrodili-monitor`
  ([Health report](#access-upgrades-and-logs)). Before a login, sshd
  gives a connection 20 seconds (`LoginGraceTime`), three tries
  (`MaxAuthTries`) and one address four connections at a time
  (`PerSourceMaxStartups`). A key that the client offers and sshd refuses
  is free for the first six (`PubkeyAuthOptions` `max-pk-ok`, default 6),
  and each one after that counts against `MaxAuthTries`, so sshd ends a
  connection at the ninth refused key: a client may offer eight keys before
  the right one (VM test). A client with more than eight other keys in its
  agent, or whose key is only a file that ssh tries after more than eight
  of the agent's keys, is refused, and
  each refused connection adds to sshd's penalty for its address
  (`PerSourcePenalties`). So every login to this host pins one key with
  `IdentitiesOnly` and an identity file, as the commands below do, written
  with `<Omer's key file>` for the path of Omer's shared private key. The
  deploy tool does the same when it is given the key file (gastrodili
  repository, `docs/runbooks/deploy.md`, One SSH key). The only host key is
  ed25519; NixOS's default RSA and ML-DSA-44/ed25519 keys are not made. Root logs in by key only
  (`PermitRootLogin prohibit-password`), read only from
  `/etc/ssh/authorized_keys.d`. DECISION, Omer's to change: root takes only
  Omer's shared key (`omer-all-devices`) of
  `nixosModules/server-root-keys.nix`, not devbox's key nor the co-admin's,
  which devbox and the other servers take; `configuration.nix` selects it by
  its comment and fails the evaluation unless the selection is exactly the
  shared key that `deployKeys` also holds.
  nixos-anywhere and later rebuilds log in as root. `users.mutableUsers` is
  false and no user has a password, so a console login needs the provider's
  rescue system.
- **The deploy key.** DECISION, Omer's to change: `deployKeys` holds
  Omer's shared key, which is also root's key, so whoever holds it is root
  here too, beyond the deploy user of the contract's trust boundary. That
  changes nothing while the key stays on Omer's PCs. Any other machine,
  runner or person that publishes gets a key of its own in `deployKeys`,
  `"ssh-ed25519 <new public key> <holder>-deploy"`, and never the shared key.
  Since 2026-12-20 `deployKeys` also holds the key of `omer` on devbox
  (`~/.ssh/id_ed25519` there, comment `omer@devbox-deploy` here), so agents
  on devbox can deploy the site over the tailnet. That key is the deploy
  user's only: whoever holds devbox decides what the site serves and is
  not root here. Checked on the server on 2026-12-20: from devbox the key
  logs in as the deploy user, and root refuses it.
  Since 2026-12-25 it also holds `publishKey`, the key of the runner
  `gastrodili-publish` on devbox ([gastrodili runners](devbox.md#gastrodili-runners)).
  `from=` limits it to tailnet addresses.
- **Health report.** `gastrodili-monitor`, a system user with its own
  group, lets devbox's hourly health check read three facts and nothing
  else ([gastrodili host health check](devbox.md#gastrodili-host-health-check)).
  It logs in only with the keys in `oruc.gastrodiliWeb.monitorKeys`: the
  check's own key, made on devbox in `/var/lib/gastrodili-health` and
  commented `gastrodili-health@devbox` here, not the deploy key and not a
  root key. Each key is written with `restrict`, which turns off a
  terminal, forwarding of every kind and `~/.ssh/rc`, and with
  `from="100.64.0.0/10,fd7a:115c:a1e0::/48"`, Tailscale's address ranges,
  so it works over the tailnet only, also while the SSH fallback holds
  public TCP 22 open (sshd(8), AUTHORIZED_KEYS FILE FORMAT). Its `Match
  User` block reads keys only from `/etc/ssh/authorized_keys.d`, refuses a
  terminal and every forwarding (`DisableForwarding` and the deploy user's
  settings) and forces one command, `ForceCommand` with the report program
  `gastrodili-health-report` (sshd_config(5)). Its login shell is the same
  program, because sshd runs a forced command through the user's shell with
  `-c`: the program ignores its arguments, so whatever the client asks to
  run, and a console or `runuser` login, prints the report and nothing
  else. It has no password, no sudo (sudo is off on this host), no group
  beyond its own and owns no file, and the report writes nothing. The
  report is version 1, one fact per line, with no address, user data or log
  line:

  ```text
  gastrodili-health 1
  time <the server's clock, Unix seconds>
  failed <unit>          (one line per failed unit, or "failed none")
  disk / <used percent>
  disk /boot <used percent>
  upgrade nightly <Unix seconds of the last successful night>
  end
  ```

  The units are `systemctl list-units --state=failed`, which any user may
  read, and the percentages `df --output=pcent`, which works on `/boot`
  although its folder is 0700, because `statfs` needs no access to the
  folder itself (both checked as `nobody` on the server on 2026-12-21).
  The last successful night is `/var/lib/gastrodili-upgrade/installed`
  ([Upgrades](#access-upgrades-and-logs)). Until a night has written it,
  the line reads `upgrade switch <time>` with the time of the system
  profile link, which every switch or boot entry sets, a manual one too:
  the link moved on the night of 2026-12-21, which installed the system it
  already ran. A fact the program cannot read, such as a failing `df` or
  `systemctl`, ends it with an error before `end`, and the check reports
  the report as unreadable.
- **Firewall.** TCP 80 and 443, UDP 443 and IPv4 ping, plus the ICMPv6
  and DHCPv6 rules NixOS adds, and TCP 22 only while the SSH fallback holds
  it open ([The SSH fallback](#the-ssh-fallback)). DECISION, Omer's to
  change: UDP 443 stays open for HTTP/3, which Caddy offers by default;
  dropping it leaves TCP 443 only. DECISION, Omer's to change:
  `allowPing = true`, so IPv4 ping gets an
  answer, which makes a first diagnosis and the provider's monitoring easier
  and shows little an attacker could not find otherwise; `false` drops it.
  NixOS answers IPv6 ping either way, because its firewall accepts ICMPv6 as
  RFC 4890 asks. Once the node is logged in, tailscaled's own chain, ahead
  of this firewall, also accepts UDP 41641 from anywhere and all traffic from
  the tailnet ([Tailscale](#tailscale)).
- **Kernel.** `kernel.kptr_restrict` 2 hides kernel addresses from every
  user, root included (NixOS sets 1). ICMP redirects are not accepted, for
  IPv4 and IPv6, nor sent, for IPv4, on all interfaces and new ones
  (`accept_redirects`, `send_redirects`, `all` and `default`).
  `kernel.panic` 10 reboots 10 seconds after a kernel panic instead of
  hanging; systemd-sysctl sets it after the initrd, so a panic before that
  still hangs. Nothing else of the hardened profile that NixOS 26.05 removed
  is set: `lockKernelModules` would stop the firewall and tailscaled from
  loading modules after a switch, and `protectKernelImage` would block
  nixos-anywhere's kexec.
  `net.ipv4.tcp_slow_start_after_idle` 0 lets an open connection keep its
  congestion window while a reader pauses between two pages, which can save
  the next page a round trip or more; the price is that the first answer
  after a pause can leave in one large burst.
- **Certificates.** DECISION, Omer's to change: the global option
  `acme_ca https://acme-v02.api.letsencrypt.org/directory` pins every
  site's certificates to Let's Encrypt. Without it Caddy falls back to
  ZeroSSL when Let's Encrypt fails, a party the privacy notice does not
  list. A release's site blocks adapt to one automation policy, with no
  subjects so it covers every name, whose only issuer is ACME with that
  directory (VM test); names Caddy takes no public certificate for, such as
  `.localhost`, keep its local CA. During a Let's Encrypt outage no other CA
  steps in; Caddy renews well before expiry and retries.
- **Upgrades.** nixpkgs' `system.autoUpgrade` runs at 04:00 Istanbul time, up
  to 30 minutes later, and installs only what the other hosts would install:
  its `ExecCondition` fetches `main` into
  `/var/lib/gastrodili-upgrade/repo.git` and asks GitHub's API whether the
  `validate` workflow succeeded for the commit at its tip, the rule
  `scripts/upgrade-condition.sh` applies on the other hosts. Only then does it
  move the local branch `validated` to the commit, which the run builds as
  `git+file:///var/lib/gastrodili-upgrade/repo.git?ref=validated#gastrodili-web`
  and switches to. A run whose `ExecStart=` succeeded writes its time in
  Unix seconds to
  `/var/lib/gastrodili-upgrade/installed` (`ExecStartPost=`, which systemd
  runs only after a successful `ExecStart=`, systemd.service(5)); a skipped
  or failed night leaves it. The health report reads that file, and a
  failed write fails the unit. That is a run that switched, or one that
  installed a new kernel as the next boot entry and either scheduled the
  reboot or, outside 03:00 to 07:00, skipped it with `Outside of configured
  reboot window, skipping.`, so the time can stand for a system that is
  installed but not yet running. Only the tip counts: a night whose tip has not passed
  `validate` yet, for example after a push at 03:50, installs nothing, and the
  next try is the next night, where the other hosts try again within the
  hour. A skipped night leaves the unit inactive, not failed, so
  `systemctl --failed` shows nothing; `journalctl -u nixos-upgrade` says
  `Waiting for successful validation of <commit>`, `Fetching main failed` or
  `Recording the validated commit failed`. The clone is only a cache. Every
  git call has a 5-minute limit and curl one of 20 seconds, and the run as a
  whole is stopped after 3 hours (`TimeoutStartSec=`, a failed unit), so a
  stalled night cannot keep the timer from starting the next one. When a
  fetch fails, as after a run killed midway, the same night clones `main`
  again; when that fails too, or recording `validated` fails, the cache is
  removed and the next night clones it. `validate` runs this host's VM test
  and system build for a commit that changes one of the paths in
  `ci/gastrodili-web-paths.txt`, `flake.lock` included ([Tests](#tests)).
  So every move of `flake.lock` by the `update` workflow runs them, but only
  on GitHub after the push, because the workflow's own gate before the push
  skips them. A move that breaks them fails that `validate` run, and then no
  host, this one included, installs until a fix or revert lands on `main`.
  The evaluation of the host took 0.7 GB on nixos-rog
  (2026-12-19); zram swap gives the 2 GB some room. Only root may use the Nix
  daemon. `nix.gc` deletes generations older than 14 days each week, and
  GRUB keeps 10 entries.
- **Memory and disk during an upgrade.** The run's own processes, which
  evaluate the system, are slowed past 1100 MB (`MemoryHigh=`) and stopped
  at 1200 MB (`MemoryMax=`): the night then fails as a failed unit, and the
  kernel's out-of-memory killer does not take Caddy or sshd. These are first
  values to revisit: after the first real nights, read the memory peak that
  systemd logs when the run ends (`journalctl -u nixos-upgrade | grep 'memory
  peak'`), and raise them if a night failed with `oom-kill` or the peak
  comes near 1200 MB, keeping room for Caddy and sshd. That peak counts the
  page cache of the run's own reads and writes, which the kernel gives back
  under `MemoryHigh=`, so a peak at 1100 MB alone does not show that the
  ceiling is too low. The first run on the server (2026-12-20) installed a
  new system in 42 seconds with a peak of 1102 MiB and no swap, and an
  evaluation of the same system alone, sampled from `memory.stat`, held
  698 MiB of memory that cannot be given back (`anon`), about 450 MiB
  under the ceiling. Builds and downloads
  run in the Nix daemon, outside that limit, at idle CPU and I/O priority
  (`nix.daemonCPUSchedPolicy`, `nix.daemonIOSchedClass`), so Caddy and sshd
  come first. When a build leaves less than 2 GiB free, Nix collects garbage
  until 6 GiB are free (`min-free`, `max-free`). If memory runs out anyway,
  the out-of-memory killer takes sshd and tailscaled last
  (`OOMScoreAdjust=-900`) and Caddy late (`-500`). OpenSSH moves its
  listening process to -1000 by itself, and each connection, with whatever it
  starts, gets the unit's -900.
- **Reboots.** DECISION, Omer's to change: when the new system has another
  kernel, initrd or kernel modules, the run reboots instead of switching, and
  only between 03:00 and 07:00, the window devbox uses, when the site has the
  fewest readers. There is no boot counting or rollback, so a validated
  system that does not boot here needs the provider's rescue system. With
  `system.autoUpgrade.allowReboot = false` the run only switches, which
  cannot leave the machine unbootable, and a kernel move then needs a reboot
  by hand.
- **Time and logs.** systemd-timesyncd keeps the clock. The journal is
  persistent and holds at most 512 MB. It keeps entries for one month
  (`MaxRetentionSec=1month` in `configuration.nix`). That length is a
  decision, not a fact: Caddy's own log, which holds no client data, keeps the
  journal's retention, and Omer can change it there.

## Tailscale

DECISION, Omer's to change: the server joins Omer's tailnet as a node tagged
`tag:gastrodili-web`, and admin SSH and the deploy tool reach it over the
tailnet. This is stage 2, built: public TCP 22 is closed while Tailscale
works and opens by itself while it does not ([The SSH
fallback](#the-ssh-fallback)). The ordinary OpenSSH server, with this host's
`sshd_config`, is the only SSH server on either path. Stage 1, from the
install on 2026-12-20, kept public TCP 22 open, and the plan was to close it
after about two weeks; Omer decided on 2026-12-20 to close it at once. The
deploy tool's host settings, in the gastrodili repository, name the node's
tailnet name, with its host key pinned for that name. A server that comes
from stage 1 needs root and the deploy user proven over the tailnet before
this stage reaches `main`, because the nightly upgrade installs `main` by
itself.

- **No key.** `services.tailscale` has no `authKeyFile`, so nothing runs
  `tailscale up` at boot and no auth key exists anywhere; a person enrols
  the node once after the install ([Join the tailnet](#join-the-tailnet)).
  `extraUpFlags` stays empty, because the module applies it only with a key.
- **Features off.** `tailscaled-set.service` runs `tailscale set` with the
  module's `extraSetFlags` at every start of tailscaled: `--ssh=false` (no
  Tailscale SSH, which would ignore `sshd_config` and the deploy user's
  restrictions), `--accept-dns=false`, `--accept-routes=false`,
  `--advertise-exit-node=false`, `--advertise-routes=` (none) and
  `--webclient=false`. `disableTaildrop` turns file transfer off.
  `useRoutingFeatures` stays `none`, so IP forwarding stays off. The host
  imports neither `nixosModules/server-access.nix`, which turns on Tailscale
  SSH and the exit node, nor `nixosModules/tailscale.nix`, and does not add
  the tailscale interface to `trustedInterfaces`.
- **No client logs.** `disableUpstreamLogging` keeps tailscaled from sending
  its logs, with the open and close of each tailnet connection, to Tailscale,
  and gives up Tailscale's support for this node. A node with this setting
  takes itself offline in a tailnet that has network flow logs on, so they
  must stay off.
- **Firewall.** Tailscale's netfilter mode stays at its default, `on`. In
  this mode tailscaled puts its chain `ts-input` at the start of `INPUT`,
  ahead of the NixOS firewall's `nixos-fw`, and that chain accepts all
  traffic from `tailscale0` and Tailscale's UDP port 41641. So the NixOS
  firewall does not filter tailnet traffic; the tailnet policy, which each
  node enforces for its incoming connections, does. That is the chosen
  design, and it is why SSH over the tailnet works while TCP 22 is closed in
  the NixOS firewall. `services.tailscale.openFirewall` and a rule for the
  interface (`networking.firewall.interfaces.tailscale0`) would change
  nothing in this mode, so neither is set. A policy file without an access
  section allows everything, so the policy comes before the login.
- **Memory.** tailscaled's `OOMScoreAdjust` is -900, as sshd's.
- **State.** `/var/lib/tailscale/tailscaled.state` holds the node's keys and
  survives switches and reboots; a reinstall erases it ([Before a
  reinstall](#before-a-reinstall)).

Readers never pass through Tailscale: they reach Caddy on the public address.

### The SSH fallback

No user has a password, so the provider's console cannot log in. With public
TCP 22 closed and Tailscale down, only the provider's rescue system or a
reinstall would get back in. So `public-ssh-fallback.service`, a root
oneshot that `public-ssh-fallback.timer` starts 1 minute after boot and 5
minutes after each run, opens public TCP 22 while Tailscale is not usable,
for IPv4 and IPv6. Its worst case is stage 1: key-only public SSH with the
sshd settings of [Access](#access-upgrades-and-logs), which is accepted.

- **The rule.** DECISION, Omer's to change. The unit reads `BackendState`
  from `tailscale status --json --peers=false`, which it stops after 20
  seconds. `Running` counts as usable. Everything else counts as not
  usable: `Starting`, `Stopped`, `NoState`, a stopped tailscaled, and a
  command that fails, hangs or prints no JSON with a `BackendState` (VM
  test).
  - `NeedsLogin` and `NeedsMachineAuth` open the port at once. A fresh
    install, a logged-out node and a node removed in the admin console wait
    in `NeedsLogin`, a node waiting for device approval in
    `NeedsMachineAuth`, and in both a person needs public SSH to finish the
    login.
  - Any other state that is not usable opens it once it has lasted 30
    minutes.
  - 30 minutes of `Running` close it again.

  In between the port keeps its state, so a short drop neither opens nor
  closes it. The 30 minutes and the 5-minute timer are those the hardening
  research of 2026-12-19 proposed (gastrodili repository at `dfc32a5`,
  `docs/research/2026-12-19-hardening.md`, C2).
- **Its record.** `/run/public-ssh-fallback/state` holds `up` or `down`
  and the time, in seconds since 1970, since which Tailscale has been in a
  state of that kind; `/run/public-ssh-fallback/open` exists while the
  port is open. A boot empties `/run`, so the port is closed after a boot
  until the first run, and a missing record counts from the boot. With a
  tailscaled that never comes up, the port opens about 31 minutes after the
  boot, at the first run past 30 minutes. A record on disk would keep an
  open port open across a reboot, but would bring a time from before the
  boot into the next one; in `/run` the rule starts afresh at each boot.
  A record the unit did not write, such as one that is empty, holds an
  unknown kind, or a time that is not a number or starts with 0, counts as
  missing. The times come from the system clock. A time ahead of the clock,
  as after the clock was set back, counts as now, so no wait is longer than
  30 minutes; a clock set forward shortens the wait once by that much. Each
  run sets the port first and writes the record after, so a failed write
  cannot hold back a due opening; the run then fails, and `systemctl
  --failed` lists it (VM test).
- **Firewall reloads.** A reload or restart of the firewall, which a switch
  can do, rebuilds `nixos-fw` and drops inserted rules. The firewall's
  `extraCommands` add the accept for TCP 22 whenever the marker exists, so
  the reload itself keeps an open port open and a closed one closed (VM
  test). Between reloads the unit inserts or deletes the same rule itself.
  A module assertion keeps the firewall's backend at `iptables`, the only
  one that runs `extraCommands`.
- **Confinement.** The unit runs as root with `CAP_NET_ADMIN` alone, Unix
  and netlink sockets, and a read-only file system except its folder in
  `/run`.
- **What it cannot see.** A tailnet policy edit that drops the grant, or a
  tag change that takes the node out of it, leaves `BackendState` at
  `Running`, so the port stays closed while SSH over the tailnet is
  blocked. The way back is the admin console: edit the policy back under
  Access controls. During an outage of Tailscale's coordination server,
  connections inside the tailnet mostly keep working, and `Online`, not
  `BackendState`, shows the lost connection ([Join the
  tailnet](#join-the-tailnet), the three states); that the node stays
  `Running` then is not verified.
- **Read its state.** As root over the tailnet: `systemctl list-timers
  public-ssh-fallback.timer`; `journalctl -u public-ssh-fallback`, which
  logs each change of kind as `Tailscale is <state>.` and each change of
  the port as `Public TCP 22 opens: Tailscale is <state>.` or `Public TCP
  22 closes: Tailscale has been Running for 30 minutes.`; `cat
  /run/public-ssh-fallback/state`, whose time `date -d @<time>` reads;
  `ls /run/public-ssh-fallback/open`; and `iptables -S nixos-fw | grep --
  '--dport 22'` and the same with `ip6tables`.
- **Open it by hand.** Before work that may cut the tailnet connection, as
  root over the tailnet:

  ```sh
  systemctl stop public-ssh-fallback.timer
  touch /run/public-ssh-fallback/open
  systemctl reload firewall
  ```

  The port stays open until `systemctl start public-ssh-fallback.timer
  public-ssh-fallback.service`, whose run closes it again when Tailscale
  has been `Running` for 30 minutes, or until the next switch or boot,
  whichever comes first. A switch, the nightly upgrade's included, starts
  every active target again (switch-to-configuration-ng in nixpkgs), and
  `timers.target` then starts the stopped timer, whose next run, within 5
  minutes, closes the port the same way; a boot empties `/run`. The VM test shows the switch's part by starting `timers.target`
  by hand. So hold the port open by hand only outside the night's 04:00 to
  04:30 upgrade, or stop `nixos-upgrade.timer` too while you need it. An
  SSH connection that is already open survives the close, because the
  firewall accepts the packets of established connections.

## Decisions

Each is marked DECISION, Omer's to change, in the code:

- **Kept:** the automatic reboot for a new kernel ([Reboots](#access-upgrades-and-logs)),
  UDP 443 for HTTP/3 and the deploy key shared with root, and the journal's
  one-month retention.
- **Changed:** IPv4 ping is answered, where it was dropped, root takes
  only Omer's shared key, so the co-admin's key and devbox's key of the
  servers' list no longer log in here, while the key of `omer` on devbox
  logs in as the deploy user only, and public TCP 22 is closed while Tailscale works.
- **New:** Tailscale, stage 2 with the SSH fallback and its rule
  ([Tailscale](#tailscale)), and the certificate authority pinned to Let's
  Encrypt ([Certificates](#access-upgrades-and-logs)).

## Facts

`machines/gastrodili-web/facts.nix` holds what only the rented server
decides, each value marked `FACT`, read on the server's first boot from the
provider's Debian 13 image on 2026-12-20. A new or reinstalled server needs
them read again before the install:

| Fact | Value | How to read it |
| --- | --- | --- |
| Disk | `/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi0`, 25 GB | `ls -l /dev/disk/by-id`, `lsblk` |
| Boot mode | BIOS; the layout is GPT with a BIOS boot partition and an ESP, and GRUB installs both stages | `[ -d /sys/firmware/efi ] && echo UEFI \|\| echo BIOS` |
| CPU architecture | `x86_64-linux` | `uname -m` |
| Hypervisor | KVM guest (`profiles/qemu-guest.nix`) | `systemd-detect-virt`, `lsblk -o NAME,TRAN` |
| Network | one static IPv4 address and no DHCP; no global IPv6 address seen on 2026-12-20 | `ip -br addr`, `ip route`, `/etc/netplan/50-cloud-init.yaml` |
| NixOS release of the first install | `27.05` (`system.stateVersion`) | `nixos-version` of the installer that nixos-anywhere boots |
| Host key | made at the first boot | [After the first boot](#after-the-first-boot) |

The layout boots under either firmware, so the boot mode only needs a check;
a UEFI-only server can drop the 1 MiB BIOS partition. The disk's by-id name
holds the hypervisor's drive slot, not a serial number.

The provider answers no DHCP request (`dhcpcd -T -4` on the Debian image got
no lease), and a static address cannot go in this public repository. So the
address lives only on the server, in
`/etc/systemd/network/10-gastrodili-web.network`, which nixos-anywhere's
`--extra-files` put there at the install:

```ini
[Match]
MACAddress=<the interface's MAC address>

[Network]
Address=<address>/<prefix length>
Gateway=<gateway>
DNS=<first resolver>
DNS=<second resolver>
```

NixOS writes only its own files into that folder, each a link into the
store, and leaves this one alone, and the file sorts before
`99-ethernet-default-dhcp.network`, so systemd-networkd uses it for the
interface. It matches by MAC address because the interface is `eth0` on the
provider's image and `ens18` on NixOS. systemd-resolved takes the resolvers
from it. No generation holds the file: a rollback keeps it, a reinstall must
bring it again, and deleting it takes the server off the network until the
provider's rescue system or a reinstall. The gastrodili repository's
`docs/runbooks/secrets.md` names the record that holds the file's values.

## How the repository's tools treat it

gastrodili-web imports no secrets module, so it has no secrets snapshot, and
neither `secrets-snapshot/lock.json` nor `ci/secrets-fixtures/lock.json`
names it. The tools tell such a host by the missing options
`oruc.secretFiles` and `sops` (`secrets` in `HOST_SYSTEM_EXPR` of
`scripts/lib/host-systems.sh`), so a host that declares sops secrets
without the repository's module does not pass as one:

- `ci/checks.sh` evaluates and checks it like every host, without the
  fixture marker and the sops manifests, and fails when a lock names it or
  cannot be read, so a host that loses the module while it still has secrets
  does not pass. `scripts/test-workload.sh` covers this, the `secrets` field
  in `valid_host_systems` and the `unmanaged` status.
- `scripts/affected-hosts.sh` lists it as affected or unchanged. With
  `--running` it prints `unmanaged`: the host has no machine record, so the
  script cannot reach it, and it installs validated `main` by itself.
- `scripts/deliver-secrets.sh` leaves it out.
- `deploy.sh` does not serve it ([After the first boot](#after-the-first-boot)).

## Install

The first install ran on 2026-12-20 with nixos-anywhere 1.14.0 from the
provider's Debian 13 image, without a rescue system. `main` must hold the
server's real `facts.nix` before its first night, because the nightly
upgrade builds `main` and installs GRUB on the disk named there. For a
reinstall:

1. Run the tests ([Tests](#tests)).
2. Start from the provider's Debian image, or its rescue system, with root
   SSH. The provider's order form did not put the chosen SSH key on the
   server: the first login used the root password its panel shows, to add
   Omer's key to `/root/.ssh/authorized_keys`. Check that the key logs in:
   `ssh -o IdentitiesOnly=yes -i <Omer's key file> root@<vps-address> true`.
   Read the facts above again.
3. Make a folder that holds only
   `etc/systemd/network/10-gastrodili-web.network` with the values of
   [Facts](#facts), outside every repository. nixos-anywhere keeps the
   modes, so make the folders inside it 755 and the file 644:
   systemd-networkd runs as its own user and must read the file.
4. From a PC, run
   `nix run github:nix-community/nixos-anywhere/<release> -- --flake .#gastrodili-web --target-host root@<vps-address> --ssh-option IdentityFile=<Omer's public key file> --ssh-option IdentitiesOnly=yes --extra-files <that folder>`.
   It boots a NixOS installer with kexec, which keeps the running system's
   addresses and routes, partitions the disk with disko, which erases it,
   installs the system, copies the folder's files to `/` as root's, and
   reboots. `--ssh-option` passes one ssh option (nixos-anywhere's
   reference); the public key file as `IdentityFile` selects that key from
   the ssh agent. nixos-anywhere's `-i` copies the private key file and
   uses the copy; with a key that has a passphrase the run of 2026-12-20
   stopped with `incorrect passphrase supplied to decrypt private key`.
5. After the reboot, public TCP 22 is closed until the SSH fallback's first
   run, a minute after boot, opens it because the new node waits for its
   login ([The SSH fallback](#the-ssh-fallback)); until then a connection
   times out. sshd counts connections that close before a login against
   their address (`PerSourcePenalties`), so a loop of `ssh-keyscan` while
   the server reboots gets `Connection closed by remote host` for a minute
   or two after the port opens. `ping` shows when the server is back.

## After the first boot

1. Pin the host key on each PC that deploys as the gastrodili runbook says
   (`docs/runbooks/deploy.md`, The server's host key). No user has a
   password, so the provider's console cannot show the fingerprint
   (`ssh-keygen -l -f /etc/ssh/ssh_host_ed25519_key`) to compare: the key
   is trusted on its first use, read with `ssh-keyscan` right after the
   install.
2. As root, logged in with
   `ssh -o IdentitiesOnly=yes -i <Omer's key file> root@<vps-address>`:
   `systemctl --failed` prints nothing, or before the first deploy
   only `gastrodili-count-views.service`; `systemctl is-active caddy
   gastrodili-reload.path nixos-upgrade.timer`; `stat -c '%U %G %a %n'
   /srv/gastrodili /srv/gastrodili/*` matches [The server contract](#the-server-contract);
   `iptables -S nixos-fw` accepts only TCP 80, 443, UDP 443 and ICMP echo
   requests, and `ip6tables -S nixos-fw` TCP 80, 443, UDP 443, ICMPv6 and
   DHCPv6, each with TCP 22 too while the node waits for its login;
   `systemctl list-timers public-ssh-fallback.timer` shows the next run;
   `sshd -T | grep -iE '^(permitrootlogin|passwordauthentication|allowusers|logingracetime|maxauthtries|persourcemaxstartups|hostkey) '`;
   `cat /etc/ssh/authorized_keys.d/root` holds only `omer-all-devices`;
   `systemctl is-active tailscaled` and `systemctl show -P Result
   tailscaled-set` prints `success`;
   `timedatectl show -p NTPSynchronized` prints `yes`; `journalctl --disk-usage`;
   `systemctl list-timers gastrodili-count-views.timer` shows the next run at
   00:15 Istanbul time.
3. Join the tailnet, below, before the first deploy: the deploy tool reaches
   the server by its tailnet name.
4. The first `deploy` of the gastrodili runbook, and `journalctl -u caddy` for
   the certificate orders of the stage host.
5. Before the first night, run one upgrade by hand as root,
   `systemctl start nixos-upgrade`, which does what a night does, then
   `journalctl -u nixos-upgrade | grep 'memory peak'`. A peak near 1200 MB,
   or a run that failed with `oom-kill`, means the ceiling must rise
   before the nights can install anything ([Memory and disk during an
   upgrade](#access-upgrades-and-logs)). A run that only prints `Waiting for
   successful validation of` measured nothing; run it again once `validate`
   has passed. The run does what a night does, reboot included: when the
   new system has another kernel, initrd or kernel modules, a run inside
   03:00 to 07:00 reboots a minute later (`shutdown -r +1`), and one outside
   that window installs the system for the next boot, logs `Outside of
   configured reboot window, skipping.` and leaves the switch to the next
   night. So start it outside 03:00 to 07:00, or cancel a reboot it
   scheduled with `shutdown -c`.
6. After the first nights, the runbook's checks of the page counts (First
   hours and first night after the launch, where a Caddy restart restores
   `access.log` through `gastrodili-logs.service`),
   `journalctl -u caddy | grep -cE
   'remote_ip|remote_port|client_ip|"(headers|tls|remote|remote_addr|user_agent|ip)":'`
   prints `0`, and `journalctl -u nixos-upgrade` shows one of `Installing
   main at`, `Waiting for successful validation of`, `Fetching main failed`
   or `Recording the validated commit failed` for each night, and
   `journalctl -u nixos-upgrade | grep 'memory peak'` shows how close each
   night came to the 1200 MB ceiling ([Memory and disk during an
   upgrade](#access-upgrades-and-logs)).

Later changes reach the server at night, or as soon as `validate` has passed
for the tip of `main`, with
`ssh -o IdentitiesOnly=yes -i <key file> root@<tailnet name of the server> systemctl start nixos-upgrade`,
where `<key file>` is the path of Omer's shared private key. Step 5 above
says what such a run does. The `nixos-rebuild` of the PCs refuses every host
but its own, and `deploy.sh` does not serve this host: it needs a machine
record and the installer of [Updater](workstations.md#updater).

### Join the tailnet

Once, after the first boot, with root's SSH over the public address. The SSH
fallback opens it a minute after boot, because a new node waits for its
login in `NeedsLogin`, and keeps it open through device approval
(`NeedsMachineAuth`) and for 30 minutes of `Running` after the login
([The SSH fallback](#the-ssh-fallback)). The 30 minutes start at the first
`Running` after the login, approval and signing of steps 3 to 5, so finish
steps 6 and 7 in them, or open the port by hand first: step 7 is the proof
that SSH over the tailnet works. Whether a node that waits for a Tailnet
Lock signature reports `Running` was not checked; if it does, its 30
minutes run from the login, so sign it at once.

1. In Tailscale's admin console, before the policy edit:
   - Read the live policy file under Access controls. It must have an
     access section, `grants` or `acls`; without one Tailscale allows
     everything. No grant or ACL may allow everything (`*` as source and
     destination). No rule's `src` may cover the new tag: `*`,
     `autogroup:tagged`, the tag itself or a tag that owns it. Otherwise the
     server reaches the other devices, which trust the tailscale interface
     completely. Only Omer's login may reach every device. Any other rule
     may open TCP 22 or 443 of the tag at most, and no `ssh` rule's `dst`
     may cover the tag.
   - Under Logs, network flow logs must be off, or the node takes itself
     offline ([Tailscale](#tailscale), No client logs).
2. Add the tag, the three grants and their tests to the policy, merged into
   the sections that exist, with the real values in place of the three
   placeholders, and save. Tailscale runs the tests at the save and refuses
   a file that fails one.

   ```json
   "tagOwners": {
     "tag:gastrodili-web": ["autogroup:admin"]
   },
   "grants": [
     { "src": ["<Omer's login>"], "dst": ["tag:gastrodili-web"], "ip": ["tcp:22", "tcp:443"] },
     { "src": ["<devbox's tag>"], "dst": ["tag:gastrodili-web"], "ip": ["tcp:22"] },
     { "src": ["<nixos-desktop's tag>"], "dst": ["tag:gastrodili-web"], "ip": ["tcp:22", "tcp:443"] }
   ],
   "tests": [
     { "src": "<Omer's login>", "proto": "tcp", "accept": ["tag:gastrodili-web:22", "tag:gastrodili-web:443"] },
     { "src": "<devbox's tag>", "proto": "tcp", "accept": ["tag:gastrodili-web:22"], "deny": ["tag:gastrodili-web:443"] },
     { "src": "<nixos-desktop's tag>", "proto": "tcp", "accept": ["tag:gastrodili-web:22", "tag:gastrodili-web:443"] },
     { "src": "tag:gastrodili-web", "deny": ["<Omer's login>:22", "<devbox's tag>:22"] }
   ]
   ```

   No grant names `tag:gastrodili-web` as a source, so the server reaches no
   other device; the `deny` test holds that for the two sources. devbox
   holds no key that root takes here. Its grant carries the deploys that
   agents on devbox run as the deploy user with the key of `omer` there,
   so dropping the grant stops those deploys. Since 2026-12-20 the policy
   also lets nixos-desktop's tag reach `tag:gastrodili-web` on TCP 22,
   because that PC joins the tailnet with a tag and not as Omer's login.
   TCP 443 carries the stage host and the Previews, which Caddy serves only
   to tailnet addresses since 2026-12-25. devbox stays out, because Enes has
   an account there. Omer's NextDNS profile rewrites both names to the
   server's tailnet address ([home network](home-network.md)), so a node that
   gets a new address needs both rewrites changed.
3. On the server, as root:

   ```sh
   tailscale up --advertise-tags=tag:gastrodili-web --ssh=false --accept-dns=false --accept-routes=false --advertise-exit-node=false --advertise-routes=
   ```

   It prints a login URL. Open it and sign in as Omer, or another Owner,
   Admin or Network admin, since `autogroup:admin` owns the tag. The tag at
   the login turns key expiry off. The other flags repeat the module's
   `extraSetFlags`, because a later `tailscale up` must repeat every
   setting that differs from its default; `--webclient` is a `tailscale
   set` flag only. The netfilter mode stays at its default. Then
   `iptables -S INPUT` lists `-j ts-input` before `-j nixos-fw`, the
   order that lets the tailnet policy, not the NixOS firewall, filter
   tailnet traffic ([Tailscale](#tailscale), Firewall).
4. If device approval is on, approve the machine on the Machines page;
   until then it sends and receives nothing on the tailnet.
5. If Tailnet Lock is on, sign the node from a signing device, with
   `tailscale lock sign` or Sign machine in the console.
6. On the Machines page, the machine shows `tag:gastrodili-web` and key
   expiry disabled. A machine that joined untagged and was tagged in the
   console keeps expiry on: run the command of step 3 again with
   `--force-reauth` over the public address, because the tailnet
   connection can drop; once the 30 minutes have passed, open that port by
   hand before you run it ([The SSH fallback](#the-ssh-fallback)). Or choose
   Disable key expiry.
7. From a PC,
   `ssh -o IdentitiesOnly=yes -i <Omer's key file> root@<tailnet name of the server>`
   logs in. ssh meets the same host key under a new name and asks to trust
   it: accept only when the fingerprint it shows is the one step 1 of
   [After the first boot](#after-the-first-boot) pinned.

Three states, from the narrowest:

- **Process running:** `systemctl is-active tailscaled`.
- **Logged in and up:** `tailscale status --json --peers=false | grep
  '"BackendState"'` shows `Running`; before the login it shows
  `NeedsLogin` (VM test). The JSON form exits 0 in every state. The plain
  `tailscale status` exits 0 for `Starting` as for `Running`, so its exit
  code cannot tell them apart.
- **Connected to Tailscale's coordination server:** `"Online": true` in
  `Self` of the same JSON. While that server is down, connections inside
  the tailnet mostly keep working, so `false` alone does not mean that SSH
  over the tailnet is down.

### Before a reinstall

Remove the old machine on the Machines page, which revokes its node key at
once and frees its name. After the install, run steps 3 to 7 of [Join the
tailnet](#join-the-tailnet) again; the policy stays.

## Tests

The flake check `gastrodili-web` (`ci/gastrodili-web.nix`,
`ci/gastrodili-web/test.py`) boots `configuration.nix` in a NixOS VM test
with a client VM and the test key of nixpkgs. It checks the owners and modes
of the site root, a request answered only after Caddy loaded the new
`host.caddy`, a `host.caddy` that fails validation left unloaded with the
old site still served, a refused reload's id and error in `reload-failed`
and nothing in `reload-done`, a site on port 8081 refused, what Caddy's
namespace shows, a site whose rules point outside the site root serving
nothing from there, Caddy writing and rolling a page-count log that the
deploy user reads and deletes, the timer's calendar and a run of the job as
the deploy user (with a stand-in `count-views.sh`, because this repository
holds no site code, that uses `flock`, `awk` and `date -f` with
`TZ=Europe/Istanbul`), `logs/` and `access.log` restored at a start of
Caddy after they were deleted or locked, a `logs/` deleted while Caddy runs
written again only after a restart, a Caddy error line with no client
address, header or TLS detail, a WARN line of a failed ACME challenge
lookup, provoked with a file in place of Caddy's ACME storage folder as the
gastrodili rehearsal does, with no requester address or user agent, a
`host.caddy` of the production form (stage
and a Preview over HTTPS with Caddy's local CA, the `http://` catch-all)
redirecting served names and answering unknown and removed names with 404 and
noindex, no client address in Caddy's journal after a failed TLS handshake,
the adapted global options (`admin`, `persist_config`, the log's filter and
excludes), the reload unit's writable paths, a handshake that survives a
deleted `reload-failed` and fails at once on a FIFO, root's tmpfiles run
leaving `/etc` alone when `logs` or `access.log` is a link, the firewall
(TCP 80 and 443 and IPv4 ping in, other ports dropped), the gate of the
nightly upgrade against a local repository and a file in place of GitHub's
list of runs, its recovery from a stale lock, a folder that is no
repository, a failed `update-ref` and an unreachable repository, its
3-hour limit, the journal's retention, that the deploy user has no sudo, no
`su`, no write to the Caddyfile, `reload-done` or `reload-failed`, no admin
socket and no `systemctl` reload, its SSH login without a terminal and
without a password, and sshd's effective settings for root, the deploy user
and the monitor user. The monitor user, from an address in Tailscale's
range that the test adds to both machines, gets the report whatever command
it asks for, with `upgrade switch` before and `upgrade nightly` after the
stamp program of the upgrade's `ExecStartPost=` ran, a failed unit listed,
no file written, no terminal, no remote forward, and a refusal from an
address outside that range; its key line starts with `restrict` and `from=`, its login
shell and `runuser -l` give the report, and sshd forces the report and turns
off every forwarding for it. It also checks that root takes only the key with the comment
`omer-all-devices`, sshd's limits before a login and its only host key, the
kernel settings, that a release's site blocks adapt to Let's Encrypt's
production directory as the only issuer, tailscaled active and logged out
(`BackendState` `NeedsLogin`) with no `tailscaled-autoconnect`, client logs
and Taildrop off in the running daemon's environment, client logs off in
its own log,
`tailscaled-set` run again at every start of tailscaled and turning each
feature off again after `tailscale set` turned it on (logged out,
tailscaled keeps no settings across its own restart, so the test runs the
unit against the running daemon), sshd taking eight refused keys and ending
the connection at the ninth, no firewall rule for the tailscale interface or
UDP 41641, the SSH fallback (below), the memory limits of the upgrade and
of Caddy, Caddy back after a kill and without a start limit, the
out-of-memory scores of sshd, tailscaled and Caddy, and the Nix daemon's
idle priority and `min-free` and `max-free`. `gastrodili-web-system`
builds the system with the server's facts.

For the SSH fallback, the VM's tailscaled never logs in, so the test node
gives the unit a `tailscale` that runs a stand-in script while the test has
put one at `/run/tailscale-stand-in`, and the real command otherwise. The
test ages the unit's record by rewriting its time, so the production 30
minutes and 5-minute timer run unchanged. It checks no TCP 22 rule after
boot before the unit's first run, and, from the client VM over IPv4 and
IPv6, with TCP 80 answering each time: public TCP 22 open at the timer's
first run while the real tailscaled is `NeedsLogin`; open after 1,740
seconds of `Running` and closed after 1,800; a closed port closed and an
open one open after a reload and a restart of the firewall, without a run of
the unit; `Starting` keeping the port closed for 1,740 seconds and opening
it at 1,800; `NeedsLogin` and `NeedsMachineAuth` from the stand-in opening
it at once; a stopped tailscaled and a `tailscale` command that exits 127,
hangs, prints no JSON or JSON without `BackendState` each counting as not
usable, closed at 1,740 seconds and open at 1,800, with the unit
succeeding; a missing record, and a record that is empty, lacks its time,
holds text, a leading 0, an unknown kind or a 20-digit time, each counting
from the boot; a time an hour ahead of the clock counting as now; a due
opening despite a record that cannot be written, with the run failing; the
hand steps of [The SSH fallback](#the-ssh-fallback) and their undo;
`timers.target` starting the stopped timer again, which runs the unit 5
minutes after a failed run and closes a port held open by hand; and the
real logged-out tailscaled opening the port again.

`ci/gate.sh` runs both before a push, and the `deploy-vm` job of the
`validate` workflow runs both on GitHub, for a commit that changes a path in
`ci/gastrodili-web-paths.txt`: this host's files, the shared modules it
imports, `flake.nix`, `flake.lock` and the workflow. `ci/checks.sh` fails
when an entry of that list matches no tracked file, as after a rename.

```sh
scripts/build.sh .#checks.x86_64-linux.gastrodili-web .#checks.x86_64-linux.gastrodili-web-system
```

The deploy tool itself ran against the host's own system in a VM on
nixos-rog on 2026-12-19: `set-password` for both hosts, two deploys, an
upload killed midway, two rollbacks, and a Preview added and removed, over
SSH, with plain HTTP under `.localhost` names. A second run deployed a
release with the page-count log on the canonical host, had a reload refused,
and ran the release's own `count-views.sh` from the timer's service on an
hourly roll that Caddy wrote. A third run, with the tool at gastrodili
`69f31de`, set both passwords, deployed to the launched canonical and stage
hosts, added a Preview, had a reload refused and saw the tool put
`host.caddy.previous` back byte for byte, removed the Preview, and got 404
with noindex and an empty body for the removed and an unknown name. Such a
run gives the tool the VM's SSH port, key and pinned host key with
`--ssh-config <file>`, and the VM's Caddy as HTTP proxy
(`NODE_USE_ENV_PROXY=1`, `HTTP_PROXY=http://127.0.0.1:<forwarded port>`),
because a port in the tool's host settings becomes the port Caddy binds, which
the confinement refuses.

## What no test covers

- Certificates from Let's Encrypt and HTTP/3 on the real names. The VM ran
  plain HTTP and one site with Caddy's local CA.
- The provider's disk, firmware and network, nixos-anywhere, GRUB and the
  first boot.
- The nightly upgrade against GitHub, its build and switch, and its reboot.
  The VM test shows the gate and the `git+file` reference the build reads,
  not a build of this flake on the host.
- UDP 443; the firewall test connects over TCP only.
- Caddy's INFO line with `remote` when it answers a real ACME challenge, and
  the TLS matcher's ERROR line with `ip`. The VM test checks that the log
  deletes both fields, not a line that holds them.
- A git call of the nightly upgrade that stalls on the network. Its 5-minute
  limit was shown outside the VM test, against a server that never answers.
- The health check's login over the real tailnet, from devbox's tailnet
  address with the key made there, and a stamp written by a real night. The
  VM test uses the test key from an address it adds in Tailscale's range,
  and runs the stamp program by hand after nights that fail at their build.
- A root login by key. Root's only key is Omer's shared key, whose private
  half the VM lacks; the test checks root's key file and sshd's settings for
  root, and logs in by key as the deploy user.
- Tailscale's login, the tagged node, the tailnet policy and SSH over the
  tailnet, and the order of tailscaled's chain and the NixOS firewall in
  `INPUT`, on which SSH over the tailnet with public TCP 22 closed depends.
  The VM has no internet, so its tailscaled stays logged out, and the SSH
  fallback reads `Running` and the other states from a stand-in; after the
  login, `iptables -S INPUT` on the server shows the order. Seen on the
  server on 2026-12-20, with the node `Running` and public TCP 22 closed:
  root and the deploy user logged in over the tailnet, a connection to the
  public address on port 22 timed out, and `INPUT` listed `ts-input` before
  `nixos-fw`.
- The SSH fallback across a real reboot, and its first run on a server that
  has been up for longer than the timer's 1 minute, as at the switch that
  adds it: systemd starts a new timer whose `OnBootSec=` has passed at once
  (systemd.timer(5)). The VM test removes the record instead of rebooting,
  and starts `timers.target` by hand in place of a whole switch. Seen on the
  server on 2026-12-20: the switch that added the timer ran the unit within
  10 seconds, and after a reboot the unit ran 56 seconds after boot and
  again 5 minutes later, each time leaving the port closed, with both logins
  working over the tailnet. Not seen on the server: Tailscale not usable, so
  the port opening.
- Whether 1200 MB holds a real night's evaluation, and which process the
  out-of-memory killer takes. The VM test checks the settings; a NixOS test
  VM panics on out-of-memory instead of killing.
- A certificate order against Let's Encrypt with the pinned CA. The VM test
  checks the adapted issuer, not an order.
