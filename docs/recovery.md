# Roll back or recover a host

- [A held host](#a-held-host)
- [A broken Nix Git cache](#a-broken-nix-git-cache)
- [Roll back a running host](#roll-back-a-running-host)
- [A host that does not boot](#a-host-that-does-not-boot)
- [A generation the boot menu does not list](#a-generation-the-boot-menu-does-not-list)
- [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
- [Boot the recovery entry](#boot-the-recovery-entry)
- [A host that lost its age identity](#a-host-that-lost-its-age-identity)
- [Repair the bootloader](#repair-the-bootloader)
- [Swap on nixos-latitude](#swap-on-nixos-latitude)
- [Out of memory](#out-of-memory)
- [nixos-rog](#nixos-rog)
- [nixos-desktop](#nixos-desktop)
- [devbox](#devbox)

Each host keeps the newest 5 system generations, the newest one of each
24-hour window in the last 3 days (windows count back from the daily cleanup,
and a window with no generation keeps none), the running one, and the booted one. `services.angrr` in
`nixosModules/common.nix` sets this. The boot menu lists only the newest 5,
and the other kept generations stay in the profile without a menu entry.
angrr deletes the generations it does not keep before the daily `nix-gc`. `nix-gc`
then deletes the unreachable store paths. angrr sees only generations with a
root in `/nix/var/nix/gcroots/auto`. The generation `nixos-install` made has
none, so it stays until someone deletes it by hand
([install-nixos-latitude.md](install-nixos-latitude.md), step 9).

nixos-latitude boots with systemd-boot, and nixos-rog, nixos-desktop and
devbox boot with Limine (`bootloader` in `machines/inventory.nix`).
Both boot the system whose boot entries were installed last, by
`switch-to-configuration boot` or `switch`, whatever generation is newest.
Limine's first entry, `NixOS`, points at that system and is the default
(the `upgrade-boot-check` VM test shows it,
[Test deploy.sh in a VM](deploy.md#test-deploysh-in-a-vm)); the
`Generation <number>` entries below it list the profile.
On nixos-desktop, read [Secure Boot](#secure-boot) before a rollback, because
an older generation's install can write Limine unsigned.

Every host installs `main` every hour on top of a generation you restored
([Updater](workstations.md#updater)), and that install makes a new newest
generation; gastrodili-web, which has its own nightly install, is not covered
here ([gastrodili-web](gastrodili-web.md#access-upgrades-and-logs)). So every rollback recipe below pauses `nixos-upgrade.timer` before
it changes the system profile, and resumes it once `main` holds a fix. The mask survives
reboot. A missed run can start as soon as you resume the timer. [Updater](workstations.md#updater) has the pause, the wait for a
running install, and the resume.

A host whose installers hold refuses the hourly install, `upgrade` and
`deploy.sh` until you recover it ([A held host](#a-held-host)).

## A held host

The hourly install and `deploy.sh` share the records in
`/var/lib/nixos-upgrade`. Any of these holds the host:

- `transaction`: an install or a deploy was cut off between its activation and
  its end. It lists the invocation, the previously active system, the candidate,
  the previous profile, the folder of markers a `--recover` moved aside and
  the boot it began in. While a hold remains and no install runs, it reads
  `hold - - - -`, so a system from before the `hold` record also refuses to
  install over it.
- `committing`: a boot entry install was cut off, so the boot entries may
  disagree with the profile. Check the ESP before a reboot.
- `hold`: a staged system failed its boot check, booted something else, or a
  deploy lost the result of its boot entry install. It names the `candidate`,
  the `target` it fell back to, and in `fallback` how far that went:
  `writing` (cut off), `installed` (the target is the verified boot default),
  `loader` (the loader fell back by itself), `deferred`
  (switch-to-configuration refused because an activation held its lock, before
  it wrote anything; the next check writes it, from `writing` again; a
  `writing` that fails after its rename is put back to the value before it,
  or stays and holds when that fails too; either failure leaves `check` as
  it was),
  `failed` (the fallback install failed; the boot default is unknown). `check` says whether the target passed
  its own check after it booted.
- `accepted`, `pending` or `hold` that does not start with `version=1` or
  lacks a field the installers need, such as the system of `accepted` or the
  boot of `pending`. `upgrade-metrics` reports such a record as a hold too.
- `pending` written in an earlier boot while `nixos-upgrade-accept.service`
  has not checked this one yet, or `unmarked`, or a boot of the accepted
  system whose counted entry (the file `LoaderBootCountPath` names or,
  without that variable, the entry `LoaderEntrySelected` names) still has
  its counter, which a deploy asks root about through `sudo -n`, holding
  when it cannot: a boot that counts tries has not been marked good yet. These
  holds end by themselves when the check passes, and are the only ones that
  send no failure report.

A boot check that finds `committing` exits 1 and neither marks the boot good
nor accepts it, because the boot entries may not be the ones it would check.
A failed check makes the fallback the boot default and reboots into it once:
`hold` records `reboot=used` before the reboot, and only the boot in which the
check failed can use it, so a later boot of the failed system does not reboot
again. The fallback gets that reboot also when only its userspace differs.

The installers print the hold. `upgrade` exits 1 and `deploy.sh` exits 83.
`accepted` names the last system that passed a check and the GC root
`/nix/var/nix/gcroots/upgrade-accepted` keeps it, but neither guarantees a
boot entry. To recover:

1. Read the records, `phase`, `failed-phase` and
   `journalctl -u nixos-upgrade.service -u nixos-upgrade-accept.service`.
2. Check the running system, access and the boot default
   (`/boot/limine/limine.conf` or `/boot/loader/loader.conf`). A system that
   does not reach userspace still needs the boot menu or provider console.
3. When `main` holds a fix, install it over the hold with `upgrade --recover`
   on the host, or `./deploy.sh --recover <host> switch`. Either moves the
   markers, and a `pending` or `unmarked` record, into `/var/lib/nixos-upgrade/recovered/<time>-<pid>/` and then
   installs as usual; `upgrade --recover` writes the boot entries again even
   when the candidate is staged already. The markers stay until the new install's own
   transaction is on disk, and they come back whenever that install ends
   without writing boot entries, so a failed `--recover` leaves the same
   hold.
   To keep the current system instead, restore it with a
   recipe below, then deploy it with `--recover`, or move the markers out of
   `/var/lib/nixos-upgrade` by hand.

## A broken Nix Git cache

Nix keeps the Git repositories it fetches in `/root/.cache/nix/gitv3` and does
not sync them to disk. A power cut while `upgrade` or the hourly install
evaluates can leave empty objects there. Every later evaluation of that
revision then fails with an error like this:

```text
error: getting Git object '<hash>': failed to parse loose object: invalid header
```

The folder is only a cache, so remove it on the host and install again:

```sh
sudo rm -rf /root/.cache/nix/gitv3
upgrade
```

The next evaluation fetches the repository again. Once a build finishes, the
lifecycle syncs the cache before it changes anything, so only a cut during
evaluation leaves it broken.

## Roll back a running host

1. Pause `nixos-upgrade.timer` on the host and wait for a running install to
   end ([Updater](workstations.md#updater)).
2. Switch the host back to its previous retained generation, here
   nixos-latitude:

   ```sh
   ssh -t nixos-latitude 'sudo nixos-rebuild switch --rollback'
   ```

   Both boot loaders then boot that generation by default. On nixos-desktop,
   check both copies of Limine before the next restart
   ([Secure Boot](#secure-boot)).
3. Resume the timer once `main` holds a fix.

## A host that does not boot

1. Use the local console; devbox has only the provider's
   ([devbox](#devbox)).
2. In the boot menu, select an older NixOS generation. In systemd-boot on
   nixos-latitude, select its entry. In Limine, open its `Generation <number>`
   entry and pick `Default`.
3. As soon as it starts, pause `nixos-upgrade.timer`
   ([Updater](workstations.md#updater)). The missed hourly run starts soon after
   boot and would install the broken `main` again.
4. Make the selected generation the next boot default:

   ```sh
   sudo /run/current-system/bin/switch-to-configuration boot
   ```

   On nixos-desktop, check both copies of Limine before the next restart
   ([Secure Boot](#secure-boot)).
5. Resume the timer once `main` holds a fix.

After a kernel panic, a watchdog reset or an unexplained stop on
nixos-latitude, read the files in
`/var/lib/systemd/pstore` when the platform kept them, then run
`journalctl -b -1`. See [nixos-latitude.md](nixos-latitude.md#an-unexplained-stop).

## A generation the boot menu does not list

To go back to a kept generation that the boot menu does not list, do these
steps:

1. Pause `nixos-upgrade.timer` first and wait for a running install to end
   ([Updater](workstations.md#updater)).

2. Run these commands. The first one lists the generations. The second one
   makes the generation you picked the current one, and the third one activates
   it. Use the number of the generation you picked.

   ```sh
   sudo nix-env -p /nix/var/nix/profiles/system --list-generations
   sudo nix-env -p /nix/var/nix/profiles/system --switch-generation <number>
   sudo /nix/var/nix/profiles/system/bin/switch-to-configuration switch
   ```

   The host now runs the picked generation, and both boot loaders boot it by
   default. On nixos-desktop, check both copies of Limine before the next
   restart ([Secure Boot](#secure-boot)).

3. Resume the timer once `main` holds a fix.

## Keep a generation on a Limine host

Limine's default entry, `NixOS`, boots the system whose boot entries were
installed last, so on nixos-rog, nixos-desktop and devbox a generation stays
the default until the next install:

1. Pause `nixos-upgrade.timer` and wait for a running install to end
   ([Updater](workstations.md#updater)). Otherwise the next install of `main`
   installs its own boot entries, and Limine boots that system.
2. Boot that generation from the Limine menu (its `Generation <number>` entry,
   then `Default`), and check that the timer is still masked, or activate it
   with `switch-generation` and `switch-to-configuration switch` as
   [A generation the boot menu does not list](#a-generation-the-boot-menu-does-not-list)
   describes.
3. Install the boot entries of the running system, the generation from
   step 2, so that `NixOS` points at it:

   ```sh
   sudo /run/current-system/bin/switch-to-configuration boot
   ```

   On nixos-desktop, check both copies of Limine before the next restart
   ([Secure Boot](#secure-boot)).

4. Resume the timer once `main` holds a fix.

## Boot the recovery entry

The normal generation uses the selected CachyOS kernel and the themed greeter.
The `recovery` specialisation of each generation boots the kernel set in
`oruc.recovery.kernelPackages` (the stock kernel by default) with the stock
greeter (`nixosModules/recovery.nix`). It clears
`services.displayManager.sddm.theme`, which `nixosModules/login.nix` sets, in
case the theme renders a blank screen. nixos-rog sets it to
`linuxPackages_latest`; see [nixos-rog](#nixos-rog). A runtime switch cannot
load a different kernel, so recovery needs a reboot:

1. Reboot.
2. In the boot menu of nixos-latitude, select the `recovery` specialisation
   for the generation that you need. On a Limine host, open the generation in
   the Limine menu and pick `recovery`.
3. Check the running kernel:

   ```sh
   uname -r
   ```

4. To stay on the recovery entry past the next hourly run, pause
   `nixos-upgrade.timer` ([Updater](workstations.md#updater)), because that run
   switches the host to `main`.

## A host that lost its age identity

A host decrypts its secrets with `/var/lib/sops-nix/key.txt`
([Secrets](architecture.md#secrets)). When that file is damaged, or is lost and the
new system needs it, the hourly install and `deploy.sh` refuse that system (exit 89).
The running system keeps its secrets in memory until it stops, so **do not restart
the host**, and do not run `switch-to-configuration` by hand: an activation makes a
new key that opens nothing.

1. Look at the file: `sudo ls -l /var/lib/sops-nix/key.txt`. If only its owner or
   mode is wrong, `sudo chown root:root` and `sudo chmod 600` repair it, and
   nothing below is needed.
2. Otherwise make a new identity on the running host. It prints the public key:

   ```sh
   sudo mv --update=none-fail /var/lib/sops-nix/key.txt /var/lib/sops-nix/key.damaged   # when it exists
   sudo install -d -m 0700 /var/lib/sops-nix
   sudo nix shell nixpkgs#age --command age-keygen -pq -o /var/lib/sops-nix/key.txt
   sudo nix shell nixpkgs#age --command age-keygen -y /var/lib/sops-nix/key.txt
   ```

   `age-keygen` makes the file readable by root alone and stops when it exists. The
   last command must print exactly one line, which starts with `age1pq1`.

3. In the private folder, name the new public key for the host in place of the lost
   one, and make the files follow. Deliver them, then commit and push
   `secrets-snapshot/lock.json` ([Delivery](../secrets-snapshot/README.md#delivery)).
4. Deploy: `./deploy.sh HOST switch`. `scripts/host-identity.sh HOST` then shows
   that the new identity opens each file.

When the host already restarted, it runs without its secrets. devbox then has no
network and no password. If the boot menu still lists a generation whose files the
SSH host key opens, start that one and go on with step 2. Otherwise boot a NixOS
installer, mount the host's file systems at `/mnt` without formatting them, move the
old `/mnt/var/lib/sops-nix/key.txt` aside, and follow
[A new host key](install-nixos-latitude.md#a-new-host-key). On devbox, Omer attaches
the installer in netcup's panel ([devbox](#devbox)).

### When the key check protects a host

Before an install changes anything, the check proves that the keys the host has
now open every sops file of the new system, and that an existing identity is usable
(exit 89). It runs in:

- `deploy.sh` and `scripts/install-host.sh`, from the checkout they run in.
- The hourly install, from the **running** system. The update that first brings the
  check to a host therefore runs without it.

It does not run in `nixos-rebuild`, in `switch-to-configuration` by hand, or when
you start an entry of the boot menu.

It does not prove that an activation can make an identity. On a host without one
whose SSH host key opens every file, the check passes and the activation makes the
key. If that fails, for example on a full disk, the activation fails after the
switch began. So make the first identity of a host by hand, with step 2 above,
before it gets its first system with `nixosModules/host-identity.nix`. The activation
then finds it and makes nothing.

## Repair the bootloader

When the bootloader of nixos-latitude needs repair, do these steps:

1. Boot the NixOS installer.
2. Mount the existing filesystems and reinstall the boot entries from the
   retained system profile:

   ```sh
   sudo -i
   mount /dev/disk/by-label/nixos /mnt
   mkdir -p /mnt/boot
   mount -o umask=077 /dev/disk/by-label/BOOT /mnt/boot
   nixos-enter --root /mnt
   NIXOS_INSTALL_BOOTLOADER=1 /nix/var/nix/profiles/system/bin/switch-to-configuration boot
   exit
   reboot
   ```

nixos-rog and nixos-desktop use different mounts. They are in
[nixos-rog](#nixos-rog) and [nixos-desktop](#nixos-desktop).

## Swap on nixos-latitude

The installed Latitude disk has one ext4 root partition and no disk-backed
swap. It keeps its existing zram swap until a non-destructive swap-file or
offline repartition plan is chosen.

Zswap waits for the same storage decision, because NixOS needs a physical swap
device and rejects zswap with zram.

## Out of memory

`nixosModules/memory.nix` sets the limits below. On 2026-10-24 a Ghostty tab
with about 6400 small python3 processes filled RAM and swap twice.
systemd-oomd did not act on memory pressure, and the kernel OOM killer picked
the biggest single process, Ghostty's main process, which closed every tab.
Since then, with swap and memory both above 90%, systemd-oomd kills the leaf
cgroup with the most swap under the user manager's `app.slice`
(`ManagedOOMSwap=kill`), such as that one tab, Brave or a `heavy` build scope.

On nixos-desktop, nixos-rog and devbox, Core runs its server and holders in
separate user services under `session.slice`. They have no shared Herdr
budget. Check `systemctl --user status 'hc-serve-*.service' 'hc-hold-*.service'`
and `cat /proc/<pid>/cgroup` before recovery. A holder can own live terminals
after the server exits. Leave those processes running. If the default socket
belongs to an unmanaged server, let the owner finish the work before cutover.
See [terminal and job limits](workstations.md#heavy-commands).

Each command that Claude Code starts in a tab or a Core terminal has a scope of
its own. The commands of all Ghostty tabs share the 20 GiB of RAM and 6 GiB of
swap of `app-jobs-agents.slice`, and the commands of each Core terminal have a
slice with the limits of one terminal
([Heavy commands](workstations.md#heavy-commands)). At the limit of a slice, the
kernel kills the biggest process in it. systemd-oomd does not decide this case:
the commands of the tabs can hold at most 6 GiB of the 30 GiB of swap, far from
its 90%. It still kills one leaf cgroup when pressure in a slice stays above 80%
for 30 seconds. `oom-report` names the killed processes and their scopes.

A running Claude Code session keeps `CLAUDE_CODE_SHELL_PREFIX` until it ends,
also after a switch that removes it. To turn the scopes off, remove that
line in `home-manager/modules/heavy.nix` and its assertion in
`ci/work-scopes.nix`, and keep `bin/agent-shell` in
`pkgs/work-scopes.nix` until every session that started with it has ended. After
a rollback to a generation without `agent-shell`, each command and hook of such
a session fails with exit code 127, and the guard hooks then block its commands
and edits. End those sessions and resume them with `claude --resume`.

Each Ghostty tab has its own 20 GiB RAM, 6 GiB swap and 4096 task limits.
It holds the shell, the agent, Codex and what Codex starts.
On 2026-10-24 a runaway tab reached 18.9 GiB of RAM and 23.8 GiB of swap,
so a memory limit alone would have missed it.

`memory-pressure-snapshot.service` writes every process with its parent and
command line, and each user cgroup's memory, to
`~/.local/state/oom-snapshots/` when memory pressure rises, at most once a
minute. The last snapshot before an OOM kill shows what held the memory. Its
trigger (300 ms of stall in a 2 s window) is a guess. A process line is at
most about 230 bytes, so a snapshot of 6000 processes is about 1.4 MB, and the
100 kept files take at most about 140 MB and cover the last 100 minutes under
steady pressure. The service's own 128M memory cap is a guess from a synthetic
snapshot of 6888 processes that peaked at 24 MiB RSS.

## nixos-rog

nixos-rog shares its ESP with Windows Boot Manager. Limine installs to
`\EFI\limine` with its own firmware boot entry. The install step also copies
the Limine binary to `\EFI\BOOT\BOOTX64.EFI`. So the same menu boots after the
firmware forgets its entries, for example after a BIOS update
(`nixosModules/bootloader.nix`).

The Limine menu lists Windows, the NixOS generations, and a `recovery`
specialisation for each generation. The recovery entry boots
`linuxPackages_latest`, because the stock kernel lacks the `asus-armoury`
driver this laptop needs. The recovery entry runs on the Radeon iGPU without
the NVIDIA driver. So a driver or kernel update never compiles the NVIDIA
module on the laptop for the recovery kernel.

To go back to an older generation, follow
[A host that does not boot](#a-host-that-does-not-boot) or
[Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host).
Pick `recovery` in a generation's Limine entry for the recovery kernel.

When the nixos-rog bootloader needs repair, boot the NixOS installer and mount
the filesystems before the `nixos-enter` lines in
[Repair the bootloader](#repair-the-bootloader). The installer has no checkout
of this repository. Read the btrfs UUID and the ESP UUID from
`machines/nixos-rog/hardware-configuration.nix` on another machine, or run
`lsblk -f` in the installer and take the btrfs partition that holds `@nixos`
and the vfat ESP:

```sh
mount -o subvol=@nixos /dev/disk/by-uuid/<btrfs uuid> /mnt
mkdir -p /mnt/nix /mnt/boot
mount -o subvol=@nixos-nix /dev/disk/by-uuid/<btrfs uuid> /mnt/nix
mount -o umask=077 /dev/disk/by-uuid/<ESP uuid> /mnt/boot
```

Then run the `nixos-enter`, `NIXOS_INSTALL_BOOTLOADER=1`, `exit` and `reboot`
lines. The Limine entries then come back after a BIOS update that cleared the
firmware boot entries.

The install ends with `oruc-theme-root --limine`, which rewrites only the ten
colour lines of `limine.conf` to the scheme stored in
`/var/lib/oruc/theme/scheme`. When it fails, it prints why and leaves the
record's colours; the install still succeeds.

The firmware GPU mode must be Hybrid mode (see `GLOSSARY.md`). In Integrated
mode the NVIDIA driver has no device.

## nixos-desktop

nixos-desktop uses Limine on its own ESP on the WD disk; Windows keeps the ESP
on the Samsung disk. Its Limine menu lists the NixOS generations, each with
its `recovery` specialisation, and a "Windows" entry. That entry sets the
firmware's `BootNext` to the firmware entry named "Windows Boot Manager" and
restarts, so the firmware starts Windows itself and Limine is not part of the
boot that a game's anti-cheat attests. When Limine prints "Failed to find boot
entry", the firmware entry lost that name or its place in `BootOrder`; F11 at
the MSI logo still starts Windows.

Roll back and keep a generation with
[Roll back a running host](#roll-back-a-running-host),
[A host that does not boot](#a-host-that-does-not-boot) and
[Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host).
When its bootloader needs repair, set Secure Boot to Disabled in the firmware
setup, because the firmware refuses the installer's USB stick while it is on.
Boot the NixOS installer, mount by partition name, then run the `nixos-enter`,
`NIXOS_INSTALL_BOOTLOADER=1`, `exit` and `reboot` lines of
[Repair the bootloader](#repair-the-bootloader):

```sh
mount -o subvol=@nixos /dev/disk/by-partlabel/nixos /mnt
mkdir -p /mnt/nix /mnt/boot
mount -o subvol=@nixos-nix /dev/disk/by-partlabel/nixos /mnt/nix
mount -o umask=077 /dev/disk/by-partlabel/nixos-esp /mnt/boot
```

The repair signs Limine with the key on the root subvolume, so Secure Boot
goes back on once NixOS boots.

### Secure Boot

The firmware enforces Secure Boot with its factory keys and one certificate of
ours in `db`, named "nixos-desktop Secure Boot"
([Secure Boot](install-nixos-desktop.md#secure-boot)). Every boot loader
install signs Limine with that certificate's key
([Inventory](architecture.md#inventory)). Limine holds no hash of
`limine.conf`, so with Secure Boot set to Disabled in the firmware setup (Del
at the MSI logo, Settings > Security > Secure Boot) the firmware starts any
Limine, signed or not. Set that first whenever the firmware refuses Limine.
The setting lifts the signature check and repairs no file, so a Limine that
is missing or damaged on the ESP still needs
[Repair the bootloader](#repair-the-bootloader).
Windows starts from F11 > Windows Boot Manager with Secure Boot on or off.

A refused Limine shows the dialog "Secure Boot Violation", with "Image
Certificate not found in Authorized database(db)!". After "Ok" the firmware
starts the next entry of its boot order. Print that order with
`nix shell nixpkgs#efibootmgr -c efibootmgr`: it is "Limine", then "UEFI OS",
the fallback copy, then "Windows Boot Manager", so a refused Limine ends in
Windows only when the fallback copy is refused too.
`sudo nix shell nixpkgs#efibootmgr -c efibootmgr -o 0001,0004,0000` sets that
order again, with the numbers the first command prints for the three entries.

Check both copies of Limine:

```sh
sudo sbverify --cert /var/lib/secure-boot/db.pem /boot/efi/limine/BOOTX64.EFI
sudo sbverify --cert /var/lib/secure-boot/db.pem /boot/efi/boot/BOOTX64.EFI
```

`sudo sign-installed-limine` signs `/boot/efi/limine/BOOTX64.EFI` when its
signature does not verify and copies it to the fallback path.
`limine-signature.service` runs that command at each boot and each shutdown.
A run that is killed, as by a power cut, leaves its folder
`/boot/efi/limine/signing.<random>`; the next run a day later or more removes
it. The fallback copy is the last signed duplicate of the same Limine and reads
the same `limine.conf` and kernels, so it boots after an install that left the
first copy unsigned, and it does not help against a Limine release that does
not boot.

- **An install failed after the installer wrote Limine.** The journal
  (`journalctl -u nixos-upgrade`) shows "Signing Limine failed" or an earlier
  installer error, such as a failed `efibootmgr`. The "Signing Limine failed"
  line names each file the run replaced before it failed.
  `/boot/efi/limine/BOOTX64.EFI` may be unsigned until the next shutdown signs
  it. `/boot/efi/boot/BOOTX64.EFI` is then the copy from the install before,
  which F11 > "UEFI OS" boots when the check above passes for it. Run
  `sudo sign-installed-limine`, fix what the journal names, then run
  `upgrade`.
- **An install did not start, with "cannot sign Limine".** The key or the
  certificate in `/var/lib/secure-boot` is missing or unreadable, and `/boot`
  is unchanged. Put them back, or make a new pair:

  ```sh
  sudo install -d -m 0700 /var/lib/secure-boot
  sudo openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 10950 \
    -subj '/CN=nixos-desktop Secure Boot/' \
    -keyout /var/lib/secure-boot/db.key -out /var/lib/secure-boot/db.pem
  ```

- **"its db lacks the certificate".** The firmware enforces Secure Boot and
  does not hold the certificate on disk, as after a new key pair. An install
  then does not start, and `sign-installed-limine` and
  `limine-signature.service` fail before they change a file, so a copy that
  the old key signed stays. Append the certificate
  ([Secure Boot](install-nixos-desktop.md#secure-boot)), then run `upgrade`.
  With Secure Boot off nothing looks at `db`, so append a new certificate
  before Secure Boot goes back on.
- **"its SecureBoot variable ... cannot be read".** The system booted through
  UEFI and `/sys/firmware/efi/efivars` does not show the variable, so the same
  three refuse to sign. `mount | grep efivarfs` shows whether the variables
  are mounted; `sudo mount -t efivarfs efivarfs /sys/firmware/efi/efivars`
  mounts them.
- **A switch to a generation that does not sign.** Its install writes both
  copies unsigned. A generation signs when
  `/nix/var/nix/profiles/system-<n>-link/sw/bin/sign-installed-limine` exists.
  What happens next depends on the route, while the system that runs is one
  that signs:

  | Route | After the install |
  | --- | --- |
  | `switch-to-configuration switch`, as `upgrade` and `nixos-rebuild switch` run it | signed again |
  | `switch-to-configuration boot` | unsigned until the shutdown |
  | `./deploy.sh nixos-desktop switch` or `boot` | refused, exit 81 |

  - `switch` installs the boot loader first and stops the units after, so the
    stop of `limine-signature.service` signs both copies again.
  - `boot` stops no unit, so both copies stay unsigned until the shutdown
    before the restart, where the same service signs them. A power cut before
    that leaves them unsigned.
  - `deploy.sh` activates first, which stops the service, and installs the
    boot loader after, so nothing would sign again. It therefore refuses such
    a system while the firmware enforces Secure Boot
    ([What the deploy does](deploy.md#what-the-deploy-does)).

  The service signs only when it started without an error, the key is in
  place and the ESP is writable, so check both copies after any of these. A
  running generation that does not sign has no such service: after an install
  there, run the `sign-installed-limine` of a generation that has it with
  `sudo`, or set Secure Boot to Disabled.
- **A deploy ends with "carries no signature".** After `deploy.sh` installed
  the boot entries, one of the two copies did not verify. The deploy then
  installs the boot entries of the previous generation again, which signs
  both copies when that generation signs, and exits 73. Its output says
  whether that install worked. Check both copies before a restart, then read
  `journalctl -u deploy-boot.service`.
- **After a BIOS update or a CMOS clear.** The firmware may drop our
  certificate, the preset and its boot entries. Boot NixOS with Secure Boot
  off, then repeat the firmware step of
  [Secure Boot](install-nixos-desktop.md#secure-boot); the certificate is still
  at `/boot/nixos-desktop-db.cer`.
- **A firmware update through fwupd.** `fwupdmgr update` starts the update
  from an EFI program that nothing signs here, so the firmware refuses it
  while Secure Boot is on. Set Secure Boot to Disabled for that restart.

## devbox

devbox has no keyboard or screen we reach, so its only console is the one in
netcup's Server Control Panel (SCP), a web page. Omer has used it, but no step
below has been checked since this section was written, so every step that names
an SCP button stays unverified. The agent that first runs one corrects it with
what it saw, in the same session.

**When to use it.** Only when devbox stays unreachable after a reboot or a
switch: `tailscale status | grep devbox` shows `offline` for more than about 6
minutes, and `timeout 10 ssh root@devbox true` fails. A shorter outage is a
reboot in progress ([Deploy to a server](deploy.md#deploy-to-a-server)).
Write down what you checked and when (`date -u +%FT%TZ`) before step 1.

**Ask before the reset.** Opening the SCP and reading the console need no
question. A reset cuts every process on the box, so neither an earlier yes nor
this section authorizes it. Ask with one question that names what is down,
since when, what the console shows, and the steps you will take, for example:
"devbox is offline since 02:14 UTC after the night reboot, and netcup's console
shows it hanging at boot. May I reset the box and pick the previous generation
in the Limine menu?" Never use SCP's reinstall, rescue system, image, snapshot
or disk options; those are Omer's to run.

**Steps.** Drive nixos-desktop's box browser with the agent-browser skill
(`box-browser` on nixos-desktop, [box-browser.md](box-browser.md#box-browser)),
because devbox's box browser is down with the box.
Save a screenshot of the console after each step under
`/tmp/agents/<task>-<session8>/console/`, and report each step and its
screenshot in the final message, so Omer can follow what was done.

1. Open `https://www.servercontrolpanel.de/` (unverified address). When it shows
   a login, sign in from the secret store as the agent-browser skill says; when
   no store holds the netcup login, ask Omer to sign in in that tab.
2. Pick the server whose name or IP matches devbox and open its console
   (noVNC). Read the screen before you press anything:
   - a login prompt on tty1 means the system runs, so the fault is the network,
     sshd or Tailscale. Log in only if Omer gives the password himself, then run
     `systemctl --failed` and `journalctl -b -p err`, and roll back with
     `/run/current-system/bin/switch-to-configuration` of the previous
     generation as in [Roll back a running host](#roll-back-a-running-host);
   - a kernel panic, an initrd emergency shell or a frozen boot means the new
     generation does not boot; go to step 3.
3. Reset the box from SCP (its reset or restart control, not power off and
   reinstall). Watch the console: Limine shows its menu for a few seconds.
   Press a key to stop the countdown, open the previous `Generation <number>`
   entry and pick `Default`. With agent-browser, send keys to the console with
   `press ArrowDown` and `press Enter` after a click on the console canvas.
4. Once SSH answers again, keep the box on that generation: pause
   `nixos-upgrade.timer` and install its boot entries as steps 1 and 3 of
   [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
   show, because the hourly install would build the broken `main` again and
   reboot into it in the next night window.
5. Open an issue with the broken `main` commit, the screenshots' findings and
   the first error of `journalctl -b -1 -p err`, and tell Omer the timer stays
   paused until a fixed `main` lands.
