# Host context

nixos-latitude access: SSH alias `nixos-latitude`, key `~/.ssh/id_ed25519_omer`.

nixos-rog access: SSH alias `nixos-rog`, key `~/.ssh/id_ed25519_omer`.

nixos-desktop access: SSH alias `nixos-desktop`, key `~/.ssh/id_ed25519_omer`.

devbox access: `ssh root@devbox` over Tailscale SSH; Omer and his agents work there as `omer` (`ssh omer@devbox`).

Omer uses one SSH key, `~/.ssh/id_ed25519_omer`, on every device he works from. Each host's `authorizedKeys` and GitHub name its public key. The key has a password. On nixos-desktop and nixos-rog the gcr ssh-agent loads it with the password from KWallet, and an SSH command reaches that agent because `home-manager/modules/oruc-shell.nix` sets `SSH_AUTH_SOCK`. A program that reads the key file itself instead of asking the agent, such as sops, asks for the password on a terminal.

`sudo -n` works over SSH for `oruc` on nixos-desktop, nixos-latitude and nixos-rog (`security.sudo.wheelNeedsPassword` is off while `features.remoteAccess` is on, `nixosModules/connectivity.nix`). An SSH command there already has `XDG_RUNTIME_DIR` and `DBUS_SESSION_BUS_ADDRESS` set, so `systemctl --user` works; a Wayland client also needs `WAYLAND_DISPLAY`. The login session exports it to the user's systemd manager, so `systemctl --user show-environment | grep ^WAYLAND_DISPLAY=` prints the socket name, such as `wayland-1`. Do not guess it from the files in `$XDG_RUNTIME_DIR`, where leftover sockets stay.

## Language

**This PC**:
the host Omer is working on, nixos-desktop or nixos-rog. An agent runs on either; `hostname` names the agent's host, which need not be Omer's. When the conversation does not show which host Omer means, name the host in the answer, such as "nixos-rog (the laptop) builds ...".
_Avoid_: the desktop

**The laptop**:
nixos-rog, Omer's daily ASUS ROG. nixos-latitude is also a laptop, so name it by its host name; it is the home lab box.

**Login session**:
A desktop with its shell, offered by the display manager. A machine's first session is its default session.
_Avoid_: desktop (for the pair), profile

**Hybrid mode**:
The GA605WI firmware GPU mode in which the RTX 4070 is on the PCI bus and the Radeon 890M drives the panel (`dgpu_disable` 0, `gpu_mux_mode` 1).

**Integrated mode**:
The GA605WI firmware GPU mode in which the RTX 4070 is powered off and absent from the PCI bus (`dgpu_disable` 1).
_Avoid_: Eco mode

**Scheme**:
One Base16 colour scheme, a YAML file in tinted-theming or `assets/schemes`, named by its file name, such as `tokyo-night-dark`.
_Avoid_: theme, palette

**Record scheme**:
The scheme in `theme.scheme` of a machine's record. A deploy builds it. The console and the Limine boot menu use it until `theme` stores another scheme, and so does the login screen until `theme` stores a dark one.
_Avoid_: default theme

**Theme pack**:
The store path in a Home Manager generation that holds the colour files of each scheme, which `theme` points the files in `$HOME` at. A workstation user's pack holds every scheme; root's and a server's hold only the record scheme.
_Avoid_: theme bundle
