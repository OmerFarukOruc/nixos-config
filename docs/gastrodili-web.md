# gastrodili-web

- [What it is](#what-it-is)
- [The server contract](#the-server-contract)
- [Access, upgrades and logs](#access-upgrades-and-logs)
- [Facts](#facts)
- [Before the install](#before-the-install)
- [Install](#install)
- [After the first boot](#after-the-first-boot)
- [Tests](#tests)
- [What no test covers](#what-no-test-covers)

## What it is

gastrodili-web is the server of the gastrodili website, a rented VPS with
1 vCPU, 2 GB of RAM and a 25 GB disk that does not exist yet. Caddy serves
the site's releases, and the deploy tool of the gastrodili repository
(`scripts/deploy/`, run from Omer's PCs) uploads them over SSH. Its files
are `machines/gastrodili-web/configuration.nix`, `machines/gastrodili-web/facts.nix`
and `nixosModules/gastrodili-web.nix` (`oruc.gastrodiliWeb`).

It is not one of the hosts of [Inventory](architecture.md#inventory). It has no
machine record and imports none of `nixosModules/default.nix`: that list
brings Tailscale with a firewall that may open no port, Home Manager with the
agent tools, and the hourly installer, which skips a host with less than
10 GiB of free memory. This server has 2 GB and answers the public on ports
80 and 443. `machines/inventory.nix` builds it as
`pendingConfigurations.gastrodili-web`, outside `nixosConfigurations`
([Before the install](#before-the-install)).

The site's Caddy rules, the hosts it answers and the deploy commands stay in
the gastrodili repository and ship with each release, so this repository holds
the machine only: no address, no account, no password and no site rule.

## The server contract

`docs/runbooks/deploy.md`, Server contract, in the gastrodili repository names
what the server provides. `nixosModules/gastrodili-web.nix` provides it and
nothing of the site:

- **Site root.** `oruc.gastrodiliWeb.siteRoot`, `/srv/gastrodili` by default.
  tmpfiles.d makes it (0750) and its folders `releases`, `previews`,
  `preview-builds`, `incoming`, `host-files` (0755) and `auth` (0750), all
  owned by `gastrodili-deploy`. It also makes an empty `host.caddy` owned by
  the deploy user and an empty `reload-done` owned by `caddy` (mode 644)
  before Caddy first starts; an `f` line leaves an existing file alone.
- **Deploy user.** `gastrodili-deploy`, a system user with its own group, logs
  in with the keys in `oruc.gastrodiliWeb.deployKeys` (Omer's shared key) and
  no password. sshd gives it no terminal, no forwarding of any kind and no
  `~/.ssh/authorized_keys`. Its shell is bash, because the tool runs `sh -c`
  scripts and `rsync --server` through the login shell. Its packages are the
  contract's programs: coreutils, findutils, sed, rsync and Caddy. sudo is
  turned off and no user has a password, so only root changes user.
- **Caddy.** Caddy from nixpkgs runs as `caddy`, which is in the group
  `gastrodili-deploy` to read `auth/*` (640). The Caddyfile holds the global
  options `admin unix//run/caddy/admin.sock`, `persist_config off` and
  `grace_period 10s`, nixpkgs' error-level log, and `import <site
  root>/host.caddy`. The admin socket has Caddy's default mode 0200 in a
  0700 runtime folder, so only `caddy` and root can open it.
- **Confinement.** Caddy keeps only `CAP_NET_BIND_SERVICE` (the upstream
  unit also grants `CAP_NET_ADMIN`) and may bind only TCP 80 and 443 and UDP
  443 (`SocketBindAllow=`, `SocketBindDeny=any`). It sees the file system
  read-only (`ProtectSystem=strict`), no home folder (`ProtectHome=true`), and
  an empty `/var` and `/srv` (`TemporaryFileSystem=`) except the site root
  (read-only) and its own state, `/var/lib/caddy`, which `StateDirectory=`
  binds in and keeps writable. The contract names `InaccessiblePaths=` for
  other services' data, but systemd refuses to nest `ReadWritePaths=` or a
  bind inside an inaccessible path, so an empty `/var` with two binds does
  the same job.
- **Reload.** `gastrodili-reload.path` watches `<site root>/reload-request`
  with `PathChanged=` and starts `gastrodili-reload.service`. The service runs
  as `caddy` under the same confinement, with `reload-done` as its only
  writable path and Unix sockets as its only network. It reads the id, accepts
  only letters, digits and `-`, runs `caddy validate` on the Caddyfile and
  `caddy reload` through the admin socket, and only then writes the id to
  `reload-done`, with `dd oflag=nofollow` so a symlink there is refused.
  A failed validation or reload writes nothing, so the tool reports its
  timeout. A request written while a run answers the one before it is answered
  in the same run, because a start of a running unit starts nothing.
  `caddy validate` gets a throwaway data folder in the unit's private `/tmp`,
  because a local CA saves its root while it is validated. The service has no
  start limit: one deploy reloads several times within seconds, and systemd's
  default of 5 starts in 10 seconds failed the path unit in the VM test, which
  then stopped watching.

The contract's trust boundary holds: whoever has the deploy key decides what
Caddy serves, and Caddy can serve only the site root and its own state, which
includes its certificate keys.

## Access, upgrades and logs

- **SSH.** OpenSSH on port 22 with the settings every host shares
  (`nixosModules/ssh.nix`: public keys only, no password or keyboard login).
  `AllowUsers` lists root and `gastrodili-deploy`. Root logs in by key only
  (`PermitRootLogin prohibit-password`), with the keys of
  `nixosModules/server-root-keys.nix` that devbox also takes, read only from
  `/etc/ssh/authorized_keys.d`. nixos-anywhere and later rebuilds log in as
  root. `users.mutableUsers` is false and no user has a password, so a
  console login needs the provider's rescue system.
- **Firewall.** TCP 22, 80 and 443 and UDP 443 (HTTP/3, which Caddy offers by
  default); ping gets no answer.
- **Upgrades.** nixpkgs' `system.autoUpgrade` builds
  `github:OmerFarukOruc/nixos-config#gastrodili-web` from `main` at 04:00
  Istanbul time, up to 30 minutes later, and switches to it. When the new
  system has another kernel, initrd or kernel modules, it reboots instead, and
  only between 03:00 and 07:00: the window devbox uses, when the site has the
  fewest readers. The evaluation of the host took 0.7 GB on nixos-rog
  (2026-12-19), well inside 2 GB. The run does not wait for the `validate`
  workflow, does not test the new system first and has no rollback; a broken
  `main` reaches the server the next night. `nix.gc` deletes generations
  older than 14 days each week, and GRUB keeps 10 entries.
- **Time and logs.** systemd-timesyncd keeps the clock. The journal is
  persistent and holds at most 512 MB. The server Caddyfile turns on no
  access log, and nixpkgs keeps Caddy's own log at errors.

## Facts

`machines/gastrodili-web/facts.nix` holds what only the rented server
decides, each value marked `FACT`. Read them in the provider's rescue system
or its first boot, and replace each placeholder before the install:

| Fact | Placeholder | How to read it |
| --- | --- | --- |
| Disk | `/dev/disk/by-id/FACT-disk` | `ls -l /dev/disk/by-id`, `lsblk` |
| Boot mode | GPT with a BIOS boot partition and an ESP; GRUB installs both stages | `[ -d /sys/firmware/efi ] && echo UEFI \|\| echo BIOS` |
| CPU architecture | `x86_64-linux` | `uname -m` |
| Hypervisor | KVM guest (`profiles/qemu-guest.nix`) | `systemd-detect-virt`, `lsblk -o NAME,TRAN` |
| Network | DHCP through systemd-networkd | the provider's panel; `ip -br addr`, `ip route` |
| NixOS release of the first install | `27.05` (`system.stateVersion`) | `nixos-version` of the installer that nixos-anywhere boots |
| Host key | made at the first boot | [After the first boot](#after-the-first-boot) |

The layout boots under either firmware, so the boot mode only needs a check;
a UEFI-only server can drop the 1 MiB BIOS partition. A static address cannot
go in this public repository. If the provider gives no DHCP, one way is a
`.network` file that nixos-anywhere's `--extra-files` puts in
`/etc/systemd/network/`, which NixOS leaves alone because it writes only its
own files there; that path has not run.

## Before the install

Every host in `nixosConfigurations` reads its secrets from a snapshot, and
`ci/checks.sh`, `scripts/affected-hosts.sh` and `deploy.sh` rely on it and on
the machine record ([Secrets](architecture.md#secrets)). gastrodili-web reads
no secret, and the public fixtures cannot hold a snapshot without files,
because Git keeps no empty folder. So before nixos-anywhere can name
`.#gastrodili-web`, one of these has to be chosen:

- Teach `ci/checks.sh` and `scripts/lib/host-systems.sh` a host that imports
  no secrets module, give the host a machine record for `deployLogin`, and
  move it to `nixosConfigurations`. Its own nightly upgrade then keeps
  working.
- Or give it a secret, such as a root password hash for the console, and
  join the snapshot model like devbox. Its evaluation then needs the staged
  snapshot, which nixpkgs' installer cannot pass, so the nightly upgrade
  above would have to go, and nixos-anywhere would need `--store-paths` with
  a system built on a PC.

## Install

Once the facts are in `facts.nix` and the host is in `nixosConfigurations`:

1. Run the tests ([Tests](#tests)).
2. Boot the VPS into the provider's rescue system with root SSH, and check
   that Omer's key logs in.
3. From a PC, run
   `nix run github:nix-community/nixos-anywhere/<release> -- --flake .#gastrodili-web --target-host root@<vps-address>`.
   It boots a NixOS installer with kexec, partitions the disk with disko, which
   erases it, installs the system and reboots.

## After the first boot

1. On the provider's console, `ssh-keygen -l -f /etc/ssh/ssh_host_ed25519_key`,
   then pin the key on each PC that deploys as the gastrodili runbook says
   (When the VPS exists, step 3).
2. As root: `systemctl --failed` prints nothing; `systemctl is-active caddy
   gastrodili-reload.path nixos-upgrade.timer`; `stat -c '%U %G %a %n'
   /srv/gastrodili /srv/gastrodili/*` matches [The server contract](#the-server-contract);
   `iptables -S nixos-fw` accepts only TCP 22, 80, 443 and UDP 443;
   `sshd -T | grep -iE '^(permitrootlogin|passwordauthentication|allowusers) '`;
   `timedatectl show -p NTPSynchronized` prints `yes`; `journalctl --disk-usage`.
3. The gastrodili runbook's `set-password stage`, the first `deploy`, and
   `journalctl -u caddy` for the certificate orders of the stage host.

Later changes reach the server at night, or at once with
`nixos-rebuild switch --flake .#gastrodili-web --target-host root@<vps-address>`
from a PC. `deploy.sh` does not serve this host: it needs Tailscale, a
machine record and the installer of [Updater](workstations.md#updater).

## Tests

The flake check `gastrodili-web` (`ci/gastrodili-web.nix`,
`ci/gastrodili-web/test.py`) boots `configuration.nix` in a NixOS VM test
with a client VM and the test key of nixpkgs. It checks the owners and modes
of the site root, a request answered only after Caddy loaded the new
`host.caddy`, a `host.caddy` that fails validation left unloaded with the
old site still served, a site on port 8081 refused, what Caddy's namespace
shows, a site whose rules point outside the site root serving nothing from
there, that the deploy user has no sudo, no `su`, no write to the Caddyfile
or `reload-done`, no admin socket and no `systemctl` reload, and its SSH
login without a terminal. `gastrodili-web-system` builds the system with the
placeholder facts.

```sh
scripts/build.sh .#checks.x86_64-linux.gastrodili-web .#checks.x86_64-linux.gastrodili-web-system
```

The deploy tool itself ran against the host's own system in a VM on
nixos-rog on 2026-12-19: `set-password` for both hosts, two deploys, an
upload killed midway, two rollbacks, and a Preview added and removed, over
SSH, with plain HTTP under `.localhost` names. Such a run needs the VM's SSH
port and key in an ssh wrapper first on `PATH`, because the tool takes no
port, and the VM's Caddy as HTTP proxy (`NODE_USE_ENV_PROXY=1`,
`HTTP_PROXY=http://127.0.0.1:<forwarded port>`), because a port in the tool's
host settings becomes the port Caddy binds, which the confinement refuses.

## What no test covers

- Certificates from Let's Encrypt and HTTP/3 on the real names. The VM ran
  plain HTTP and one site with Caddy's local CA.
- The provider's disk, firmware and network, nixos-anywhere, GRUB and the
  first boot.
- The nightly upgrade and its reboot.
- A `host.caddy` that failed validation stays on disk until the tool writes
  the next one, and a Caddy restart in between, such as a reboot, fails to
  load it.
- A request for a name Caddy does not serve over plain HTTP, such as a removed
  Preview, gets Caddy's empty `200`.
