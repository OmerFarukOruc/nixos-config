# Roll back or recover a host

- [Roll back a running host](#roll-back-a-running-host)
- [A host that does not boot](#a-host-that-does-not-boot)
- [A generation the boot menu does not list](#a-generation-the-boot-menu-does-not-list)
- [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
- [Boot the recovery entry](#boot-the-recovery-entry)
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
systemd-boot boots the generation that `switch-to-configuration boot` made the
default last. Limine always boots the newest generation of the system profile,
whatever generation runs, so a generation stays only after
[Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host).
On nixos-desktop, read [Secure Boot](#secure-boot) before a rollback, because
an older generation's install can write Limine unsigned.

Every host installs `main` every hour on top of a generation you restored
([Updater](workstations.md#updater)), and that install makes a new newest
generation. So every rollback recipe below pauses `nixos-upgrade.timer` before
it changes the system profile, and resumes it once `main` holds a fix. The mask survives
reboot. A missed run can start as soon as you resume the timer. [Updater](workstations.md#updater) has the pause, the wait for a
running install, and the resume.

An interrupted hourly transaction leaves `transaction` or `committing`
in `/var/lib/nixos-upgrade`. Even `upgrade` waits for operator recovery.
Pause the timer and inspect `phase`, `failed-phase`, `transaction` and the
unit journal. The transaction lists the invocation, previous active system,
candidate and previous profile. A remaining `committing` means the boot
entries may disagree with the profile. Check the ESP before rebooting.
Use the appropriate restore below. The GC root
`/nix/var/nix/gcroots/upgrade-healthy` can still point to a usable closure
after profile cleanup. It does not guarantee that a boot entry exists.
After verifying the active system, access and boot default, archive both
markers outside this directory before resuming the timer. A system that
does not reach userspace still needs the boot menu or provider console.

## Roll back a running host

1. Pause `nixos-upgrade.timer` on the host and wait for a running install to
   end ([Updater](workstations.md#updater)).
2. Switch the host back to its previous retained generation, here
   nixos-latitude:

   ```sh
   ssh -t nixos-latitude 'sudo nixos-rebuild switch --rollback'
   ```

   On nixos-latitude, systemd-boot then boots that generation by default, as
   long as the menu lists it. On a Limine host the rollback lasts only until
   the next reboot; to keep it, follow
   [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host).
   On nixos-desktop, check both copies of Limine before the next restart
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
4. Make the selected generation the next boot default. On nixos-latitude, run:

   ```sh
   sudo /run/current-system/bin/switch-to-configuration boot
   ```

   On a Limine host, follow
   [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
   from step 3.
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

   The host now runs the picked generation. On a Limine host, a reboot boots
   the newest generation again. To keep the picked generation there, follow
   [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
   from step 3. On nixos-desktop, check both copies of Limine before the next
   restart ([Secure Boot](#secure-boot)).

3. Resume the timer once `main` holds a fix.

## Keep a generation on a Limine host

Limine makes the newest generation of the system profile the default, so on
nixos-rog, nixos-desktop and devbox a generation stays the default only after
the newer ones are gone:

1. Pause `nixos-upgrade.timer` and wait for a running install to end
   ([Updater](workstations.md#updater)). Otherwise the next install of `main`
   makes a new newest generation, and Limine boots that one.
2. Boot that generation from the Limine menu (its `Generation <number>` entry,
   then `Default`), and check that the timer is still masked, or activate it
   with `switch-generation` and `switch-to-configuration switch` as
   [A generation the boot menu does not list](#a-generation-the-boot-menu-does-not-list)
   describes.
3. Drop the newer generations and reinstall the boot entries. The running
   system is the generation from step 2, so this command writes its boot
   entries:

   ```sh
   sudo nix-env -p /nix/var/nix/profiles/system --list-generations
   sudo nix-env -p /nix/var/nix/profiles/system --switch-generation <good>
   sudo nix-env -p /nix/var/nix/profiles/system --delete-generations <newer...>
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

For the current [terminal and job limits](workstations.md#heavy-commands)
on nixos-desktop, nixos-rog and devbox, check the scope of the affected
process with `cat /proc/<pid>/cgroup`. These hosts set no shared limit on
`herdr-default.service`. Only nixos-latitude runs plain Zsh with a shared
service limit, set in `machines/nixos-latitude/home.nix`.

On 2026-10-31 that kill picked the Ghostty tab that ran the herdr server, which
held 5.8 GiB of swap, and every agent in herdr died with it. The herdr server
now runs as `herdr-default.service` (`home-manager/modules/herdr.nix`) in
`session.slice`, outside `app.slice`, so the swap kill never picks it. oomd
ignores `ManagedOOMPreference=avoid` for swap on a cgroup a user owns
(systemd.resource-control(5)), so moving the server out of the watched slice is
the only protection. For memory pressure, oomd watches each slice of the user
manager and honors herdr's `avoid` there, because the user owns both cgroups.
The root-owned `user.slice` has no pressure kill for that reason, so login and
SSH session scopes outside the user manager have no oomd kill.

Each Ghostty tab is a transient scope with `TasksMax=4096`, `MemoryMax=20G`
and `MemorySwapMax=6G`. On 2026-10-24 the busiest normal tab peaked at 2494
tasks, 16.2 GiB of RAM and 1.7 GiB of swap, and the runaway tab at 18.9 GiB of
RAM and 23.8 GiB of swap, so `MemoryMax` alone would have missed it. The values
sit above the normal peaks observed in that sample. The limits apply
separately to each tab.

A herdr server started from a terminal, before the service ran, still lives in
that tab's scope. The service skips its start while any herdr server runs. To
move a running server into the service, stop it from a terminal outside herdr,
which ends its agents: `herdr server stop && systemctl --user start
herdr-default.service`.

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
netcup's Server Control Panel (SCP), a web page. No one has used it on this box
yet, so every step below that names an SCP button is unverified. The agent that
first runs it corrects this section with what it saw, in the same session.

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
   `nixos-upgrade.timer` and drop the newer generations as steps 2 and 3 of
   [Keep a generation on a Limine host](#keep-a-generation-on-a-limine-host)
   show, because Limine always boots the
   newest generation and the hourly install would build the broken `main`
   again and reboot into it in the next night window.
5. Open an issue with the broken `main` commit, the screenshots' findings and
   the first error of `journalctl -b -1 -p err`, and tell Omer the timer stays
   paused until a fixed `main` lands.
