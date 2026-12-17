# First install of nixos-latitude

Run on nixos-latitude from the NixOS minimal ISO. Before you start, push the
commit to install to GitHub. The ISO downloads it over HTTPS in step 5, because
the repository is public and nixos-desktop and nixos-rog accept nothing from
the LAN. Once `secrets-snapshot/lock.json` exists, the host also needs the key
that opens its secrets and its secrets bundle on the new disk before step 5
([A new host key](#a-new-host-key)).

1. Open the BIOS setup with F2 at the Dell logo. Disable Secure Boot, and set the
   boot mode to UEFI. nixos-latitude uses systemd-boot
   (`boot.loader.systemd-boot` in `nixosModules/bootloader.nix`), which needs
   Secure Boot off in the firmware.
2. Boot the USB stick. F12 at the Dell logo picks the boot device.
3. Connect to Wi-Fi. The ISO uses NetworkManager, and `nmtui` does the same
   interactively:

   ```
   sudo -i
   nmcli device wifi connect 'SSID' password 'PASSWORD'
   ping -c 2 github.com
   ```

4. Partition the internal disk. Check the device name first with `lsblk`.

   ```
   DISK=/dev/nvme0n1
   parted "$DISK" -- mklabel gpt
   parted "$DISK" -- mkpart ESP fat32 1MiB 4097MiB
   parted "$DISK" -- set 1 esp on
   parted "$DISK" -- mkpart root ext4 4097MiB 100%
   mkfs.fat -F 32 -n BOOT "${DISK}p1"
   mkfs.ext4 -L nixos "${DISK}p2"
   mount /dev/disk/by-label/nixos /mnt
   mkdir -p /mnt/boot
   mount -o umask=077 /dev/disk/by-label/BOOT /mnt/boot
   ```

   The ESP is 4 GiB because every kept generation stores a kernel and an
   initrd on it. `keep-latest-n` in `nixosModules/common.nix` sets the count
   (5), and `nixosModules/bootloader.nix` applies it. `docs/recovery.md` mounts the
   labels `BOOT` and `nixos`. For a SATA disk, set `DISK=/dev/sda` and use
   `"${DISK}1"` and `"${DISK}2"` in the two `mkfs` lines.

5. Download this repository, replace its
   `machines/nixos-latitude/hardware-configuration.nix` with one generated for
   this disk, and install. The ISO
   enables neither flakes nor this repository's binary caches. `NIX_CONFIG`
   turns both on, so the CachyOS kernel downloads instead of compiling on the
   live system. The keys are copies of the ones in `nixosModules/kernel.nix`
   and `nixosModules/common.nix`, and `ci/checks.sh` fails when a copy differs.

   ```
   export NIX_CONFIG='experimental-features = nix-command flakes
   extra-substituters = https://cache.lantian.pub/lantian https://cache.numtide.com
   extra-trusted-public-keys = lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ= niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g='
   mkdir -p /mnt/etc/nixos
   curl -L https://github.com/OmerFarukOruc/nixos-config/archive/<commit>.tar.gz | tar xz -C /mnt/etc/nixos --strip-components=1
   nixos-generate-config --root /mnt --show-hardware-config > /mnt/etc/nixos/machines/nixos-latitude/hardware-configuration.nix
   /mnt/etc/nixos/scripts/install-host.sh nixos-latitude
   ```

   `scripts/install-host.sh` builds the system on the new disk and installs it
   with `nixos-install`, which asks for the root password at the end. With a
   secrets lock it installs nothing without the bundle, when the system was built
   with other secrets than the lock names (exit 86), or when the keys on the new
   disk do not open them (exit 89).

6. Set the user password, reboot, and remove the USB stick:

   ```
   nixos-enter --root /mnt -c 'passwd oruc'
   reboot
   ```

7. After first boot, log in at the console as oruc:

   ```
   nmcli device wifi connect 'SSID' password 'PASSWORD'
   sudo tailscale up --ssh=false
   ```

   Open the printed URL on any device and approve the machine.
   From then on nixos-desktop and nixos-rog reach it as `nixos-latitude` over
   Tailscale.

8. Keep the generated disk ids in the repository. In the nixos-config checkout
   on nixos-desktop or nixos-rog, copy the file the install generated:

   ```
   scp nixos-latitude:/etc/nixos/machines/nixos-latitude/hardware-configuration.nix machines/nixos-latitude/hardware-configuration.nix
   ```

   Commit it and deploy as [deploy.md](deploy.md#deploy) describes. `deploy.sh`
   ships this checkout, and step 4 gave the disks new UUIDs. The committed file
   still holds the old UUIDs, so the next generation could not mount root at
   the next boot.

   The header of this file points to `/etc/nixos/configuration.nix`. Ignore it.
   Host changes go in `machines/nixos-latitude/configuration.nix` and ship with
   `deploy.sh`.

9. After the laptop boots the deployed generation, delete the generation that
   `nixos-install` made:

   ```
   ssh -t nixos-latitude 'sudo nix-env -p /nix/var/nix/profiles/system --delete-generations 1'
   ```

   `nixos-install` registers that generation's GC root under `/mnt`, so the
   root goes stale after the first boot. angrr, which deletes old generations
   before each `nix-gc`, never sees it, and it would stay on disk for good.

   Then move the install copy of the repository out of `/etc/nixos`, so
   nothing builds that stale copy again
   ([Upgrade a host to main](deploy.md#upgrade-a-host-to-main)):

   ```
   ssh -t nixos-latitude 'sudo mv /etc/nixos /etc/nixos.install-copy'
   ```

Hardware facts and measured dead ends for this laptop are in
[nixos-latitude.md](nixos-latitude.md).

## A new host key

A host decrypts its secrets with its age identity, `/var/lib/sops-nix/key.txt`.
With a secrets lock, a reinstalled host needs an identity that the files name and
its bundle under `/mnt` before `scripts/install-host.sh` runs. A new identity is
the normal way, because the old one never leaves the old disk. The SSH host key
says who the host is to other machines. It opens secrets only while the files
still name the recipient derived from it. These steps are the same for every
host, after its disk is mounted.

1. On the ISO, make the identity. It prints `Public key: age1pq1...`:

   ```
   export NIX_CONFIG='experimental-features = nix-command flakes'
   mkdir -p /mnt/var/lib
   install -d -m 0700 /mnt/var/lib/sops-nix
   nix shell nixpkgs#age --command age-keygen -pq -o /mnt/var/lib/sops-nix/key.txt
   ```

   `age-keygen` stops when the file exists. Keep the private half on this disk.
   With the old disk still at hand, you can copy its `key.txt` here instead, as
   root and with mode 0600, and skip the recipient in step 4.
2. On the ISO, give the host its SSH host key. Copy the old one to
   `/mnt/etc/ssh/` when you have it. Otherwise make one and print its public half:

   ```
   mkdir -p /mnt/etc/ssh
   ssh-keygen -q -t ed25519 -N '' -C root@<host> -f /mnt/etc/ssh/ssh_host_ed25519_key
   cat /mnt/etc/ssh/ssh_host_ed25519_key.pub
   ```

   On the PC, put a new public half in `programs.ssh.knownHosts`
   (`nixosModules/common.nix`) when the host is listed there.
3. On the ISO, let the PC in over SSH with a temporary root password:

   ```
   passwd
   systemctl start sshd
   ip -4 -br addr
   ```

4. In the private folder, put the public key of step 1 in `policy.json` as the
   host's only recipient, make the files follow it as the folder's README says,
   and commit.
5. From an up-to-date checkout on the PC, deliver the bundle to the new disk:

   ```
   scripts/deliver-secrets.sh --installer <host>=root@<installer-ip> <private folder>
   ```

   A file that several hosts share changes their bundles too, so the command
   delivers those as well. While another host is off, add `--offline-ok` with its
   name, once for each. Without it the command writes no lock (exit 3).

   The command must exit 0. Then the digest that the lock names is the one of the
   bundle on the new disk. The first command runs on the PC, the second on the ISO:

   ```
   jq -r '.hosts["<host>"]' secrets-snapshot/lock.json
   ls /mnt/var/lib/secrets-snapshot/inbox
   ```
6. Commit `secrets-snapshot/lock.json` with the change of step 2, push it, and
   install that commit.

The installed host keeps the bundle in `/var/lib/secrets-snapshot/inbox`, so its
next update finds it there.
