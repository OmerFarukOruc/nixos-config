<div align="center">

<img src="https://raw.githubusercontent.com/NixOS/nixos-artwork/master/logo/nix-snowflake-colours.svg" width="96" alt="NixOS snowflake">

# nixos-config

**A NixOS desktop, two NixOS laptops and a server in one flake, deployed over Tailscale,<br>
with a CachyOS kernel that the PCs download ready-built.**

This is my own setup, not a framework. Read it and copy the parts you need.

[![NixOS unstable](https://img.shields.io/badge/NixOS-unstable-5277C3?style=flat-square&logo=nixos&logoColor=white)](https://github.com/NixOS/nixpkgs/tree/nixos-unstable)

[Hosts](#hosts) · [Stack](#stack) · [Highlights](#highlights) · [Gaming](#gaming) · [Layout](#layout) · [Everyday commands](#everyday-commands) · [Docs](#docs) · [Built on](#built-on)

<img src="assets/screenshots/nixos-rog-plasma-fastfetch.webp" width="90%" alt="nixos-rog running KDE Plasma with fastfetch in Ghostty">

<sub>nixos-rog · KDE Plasma with the Glass look · Ghostty · Warm Burnout Dark from Base16</sub>

</div>

<details>
<summary>Bare desktop</summary>
<br>
<img src="assets/screenshots/nixos-rog-plasma-desktop.webp" alt="nixos-rog Plasma desktop with the dock and the top panel">
</details>

## Hosts

| Host | Role | Machine | Login sessions | Kernel | Boot |
| --- | --- | --- | --- | --- | --- |
| `nixos-rog` | daily laptop | ASUS ROG Zephyrus G16 GA605WI, Ryzen AI 9 HX 370, RTX 4070 | Plasma · niri + Noctalia · niri + DMS | CachyOS LTO `zen4` | Limine, next to Windows |
| `nixos-desktop` | home desktop | MSI MAG B650 Tomahawk WiFi, Ryzen 7 7800X3D, RX 7900 XTX | Plasma | CachyOS LTO `zen4` | Limine, signed for Secure Boot, next to Windows |
| `nixos-latitude` | home lab box | Dell Latitude 3550 | niri + Noctalia | CachyOS LTO `x86_64-v3` | systemd-boot |
| `devbox` | dev server | netcup KVM guest, 2 TiB virtio disk | none | nixpkgs | Limine, BIOS (UEFI unverified) |
| `gastrodili-web` | web server of gastrodili | rented VPS, 1 vCPU, 2 GB RAM, 25 GB disk | none | nixpkgs | GRUB, BIOS |

`machines/inventory.nix` is the source of truth for this table, except the
`gastrodili-web` row: that host has no machine record
([docs/gastrodili-web.md](docs/gastrodili-web.md)).

## Stack

| Part | Choice |
| --- | --- |
| Kernel | CachyOS LTO from [nix-cachyos-kernel](https://github.com/xddxdd/nix-cachyos-kernel) and its cache on the three PCs, the nixpkgs kernel on devbox |
| Boot loader | Limine on nixos-rog, nixos-desktop (signed for Secure Boot) and devbox, systemd-boot on nixos-latitude |
| Login screen | SDDM with sddm-astronaut's Jake the dog theme |
| Desktops | KDE Plasma 6, and niri with Noctalia or DankMaterialShell |
| Plasma looks | Glass and Klassy on nixos-rog and nixos-desktop, switched with `plasma-look` |
| Launcher | Rofi and the macOS Tahoe launcher on nixos-rog, Rofi on nixos-desktop, Vicinae on nixos-latitude |
| Terminal | Ghostty |
| Login shell | zsh with oh-my-zsh and Starship |
| Editors | VS Code, and Neovim through nvf |
| Theme | Base16 through base16.nix, `warm-burnout-dark` by default, switched with `theme` |
| Secrets | sops-nix with age on nixos-desktop, nixos-rog and devbox |
| DNS | NextDNS through Tailscale's DNS settings, and Tailscale MagicDNS ([home network](docs/home-network.md#dns-design)) |
| DPI bypass | zapret2 for Discord, browser, app and voice, on nixos-desktop and nixos-rog ([DPI bypass](docs/architecture.md#dpi-bypass)) |
| Gaming | Steam with GE-Proton, Proton-CachyOS and Proton-Wineland, FSR 4, DLSS and a themed MangoHud on nixos-desktop and nixos-rog ([Gaming](#gaming)) |
| Per-app route abroad | IPTVnator through a network namespace whose Tailscale node exits at devbox, on nixos-desktop and nixos-rog ([Apps through devbox](docs/nixos-rog.md#apps-through-devbox)) |
| Remote access | Tailscale, and Sunshine and Moonlight on nixos-desktop and nixos-rog; on devbox an XFCE desktop through xrdp, which the workstations reach with Remmina |
| Binary cache | `cache.lantian.pub` for the PCs' kernel and `cache.numtide.com` |

## Highlights

- **🧊 A kernel the PCs download.** The three PCs follow the `release` branch
  of nix-cachyos-kernel, which moves only to kernels already in upstream's
  cache. So they download the CachyOS LTO kernel and compile only the modules built
  against it, such as the NVIDIA open module
  ([The kernel](docs/updates.md#the-kernel)).
- **🪟 Three login sessions, one theme.** nixos-rog offers Plasma, niri with Noctalia
  and niri with DankMaterialShell at the login screen. One Base16 scheme sets the
  colors, cursor, icons and wallpaper of all of them. The login screen plays Jake
  the dog, the Plasma lock screen shows a still of it, and the login form takes
  the scheme's colors.
  [`nixosModules/theme.nix`](nixosModules/theme.nix),
  [`home-manager/modules/theme.nix`](home-manager/modules/theme.nix)
- **🎨 Schemes and Plasma looks without a rebuild.** `theme catppuccin-mocha`
  switches the Base16 scheme and `plasma-look klassy` switches the Plasma look
  at run time. `theme` takes any tinted-theming or `assets/schemes` scheme from a theme pack that each
  deploy builds, and every look other than the default is a Home Manager
  specialisation of the same generation; both choices stay across deploys.
  The console and the Limine boot menu follow the scheme too, and so does the
  login screen for a dark scheme.
  A look sets the Plasma style, window decoration, Qt style and KWin effects
  that belong together; Glass and Klassy are the two looks.
  [`machines/variants.nix`](machines/variants.nix),
  [`nixosModules/hm-variants.nix`](nixosModules/hm-variants.nix),
  [`home-manager/modules/plasma-looks/`](home-manager/modules/plasma-looks)
- **🔥 One scheme for the editors too.** Every host starts on `warm-burnout-dark`,
  a Base16 scheme in [`assets/schemes`](assets/schemes). A `warm-burnout-*`
  scheme also installs Warm Burnout's own VS Code and Neovim themes, which color
  syntax beyond the 16 Base16 colors.
  [`home-manager/modules/theme.nix`](home-manager/modules/theme.nix)
- **🍎 A macOS Tahoe dock on an OLED screen.** Plasma takes its launcher and dock
  from the macOS Tahoe theme, with hover zoom and notification badges. To keep
  the top bar and the dock from burning in, the theme's pixel shift moves each
  panel by 2 px every 5 minutes, up to 8 px each way and back.
  [`home-manager/modules/plasma-panels.nix`](home-manager/modules/plasma-panels.nix),
  [`machines/nixos-rog/oled-care.nix`](machines/nixos-rog/oled-care.nix)
- **🛟 Deploys that roll themselves back.** `deploy.sh` builds on the target,
  activates under a 420 second rollback timer, then checks SSH, Tailscale and
  the user's running services. A deploy that breaks any of them restores the
  previous system, even when the connection drops.
  [`deploy.sh`](deploy.sh)
- **🔄 Updates without anyone at a keyboard.** Every 2 hours a GitHub workflow
  moves the apps and inputs, keeps the coding agents where they are until a
  cache holds their builds, keeps an app only when it builds, and pushes to
  `main` what passes the checks. Every hour each host checks the latest
  commit on `main` for a successful validation before trying a guarded
  install; gastrodili-web checks once a night. Manual `upgrade` bypasses that
  validation gate.
  [`.github/workflows/update.yml`](.github/workflows/update.yml),
  [`ci/update.sh`](ci/update.sh),
  [`nixosModules/auto-upgrade.nix`](nixosModules/auto-upgrade.nix)
- **🔐 Secrets bound to the machine.** sops-nix decrypts each host's sops
  files with that host's own keys. The files stay outside this public
  repository, and a reviewed lock binds each host's set to a revision
  ([Private secrets snapshot](secrets-snapshot/README.md)).
  [`machines/nixos-rog/configuration.nix`](machines/nixos-rog/configuration.nix)
- **🧭 Private DNS on every host.** Public names go to NextDNS through
  Tailscale's DNS settings, and tailnet names to Tailscale's MagicDNS. On
  nixos-desktop and nixos-rog, `captive-dns` switches to the network's own DNS
  by itself while a Wi-Fi sign-in page waits.
  [`nixosModules/nextdns.nix`](nixosModules/nextdns.nix)

## Gaming

<div align="center">

**🎮 Steam with three extra Proton builds on nixos-desktop and nixos-rog,<br>
each game on the right GPU, with a HUD in the desktop's colors.**

</div>

`features.gaming` in [`machines/inventory.nix`](machines/inventory.nix) turns it
on; [`nixosModules/gaming.nix`](nixosModules/gaming.nix),
[`machines/nixos-desktop/gaming.nix`](machines/nixos-desktop/gaming.nix),
[`machines/nixos-rog/gaming.nix`](machines/nixos-rog/gaming.nix) and
[`home-manager/modules/gaming.nix`](home-manager/modules/gaming.nix) hold it.

| | nixos-desktop · RX 7900 XTX | nixos-rog · RTX 4070 + Radeon 890M |
| --- | --- | --- |
| 🍷 **Proton** | GE-Proton, Proton-CachyOS and Proton-Wineland, with ntsync | the same |
| ✨ **Upscaling** | FSR 3.1 games upgraded to FSR 4 | DLSS upgraded in games on the RTX |
| 🎯 **GPU** | 399 W and -50 mV through LACT, VRAM at stock | Steam on the Radeon, so the RTX sleeps; `game-nvidia %command%` for the RTX |
| 📊 **HUD** | MangoHud on every Steam game | the same, pinned to the GPU the game runs on |
| ⚡ **CPU** | the scx_lavd scheduler in performance mode | scx_lavd, and the Performance profile while a `game-nvidia` game runs on AC |
| 🔍 **Scaling** | gamescope with FSR 1 | not set up |
| 📡 **Streaming** | Sunshine with Desktop and Steam Big Picture, and Moonlight | the same |

```text
nixos-rog   Steam ------------------> Radeon 890M   the RTX 4070 stays asleep
            game-nvidia %command% --> RTX 4070      DLSS upgrade, HUD on the RTX,
                                                    Performance profile on AC
```

- **🍷 Which Proton.** Proton-CachyOS suits most games. Proton-Wineland handles
  launchers, fullscreen and Alt+Tab better under Wayland. GE-Proton is the fallback,
  and games with anti-cheat stay on Valve's Proton. All three apply a new
  release's `wine.inf` to a prefix an older release made, a fix nixpkgs still
  lacks ([NixOS/nixpkgs#581490](https://github.com/NixOS/nixpkgs/pull/581490)).
- **📊 One HUD, three layouts.** MangoHud takes the Base16 scheme's colors and
  starts on full detail: frame times, GPU and CPU clocks, temperatures and
  power, ntsync, the EPP and the scheduler. Right Shift+F10 moves to the panel
  layout, then the compact one.
- **⚡ A game gets the fast profile.** On nixos-rog, `game-nvidia` holds the
  Performance profile while the game runs on AC, and power-profiles-daemon
  returns to the profile picked before it
  ([`overlays/power-profiles-daemon.nix`](overlays/power-profiles-daemon.nix)).
- **📡 The PCs stream to the phone.** Sunshine offers the desktop and Steam
  Big Picture over Tailscale to Moonlight
  ([`nixosModules/remote-desktop.nix`](nixosModules/remote-desktop.nix)).
  It does not start at login; start it from its Sunshine menu entry before a
  stream.

[Gaming](docs/workstations.md#gaming) lists the Steam launch options and the
HUD's files, and [nixos-desktop GPU](docs/architecture.md#nixos-desktop-gpu)
how the RX 7900 XTX tune is kept.

## Layout

```text
flake.nix              inputs; machines/inventory.nix builds the host configurations
machines/              the typed machine inventory and one folder per host
nixosModules/          shared NixOS policy: kernel, boot, desktop, login, theme, ...
home-manager/          the user layer, with one module per shell and app
niri/                  niri config shared by every niri session, with one file per shell
pkgs/  overlays/       apps that nixpkgs lacks, and fixes to nixpkgs packages
ci/                    the checks of the git hooks, the update workflow's script, and the VM tests of devbox's boot, of deploy.sh and of gastrodili-web
devenv.nix             the dev shell, its linters and the git hooks
devenv/                dev shell modules that other repositories import
scripts/               checks and builds, scripts that act on nixos-rog, update scripts and the post-deploy check
tooling.nix            the formatter (nix fmt) and its linters
deploy.sh              the deploy with build, confirm and rollback
secrets-snapshot/      the tools and the flake input for secrets kept outside this repository
secrets-toolchain/     age, sops and secretspec with their post-quantum check, for this and other repositories
.gitleaks.toml         the gitleaks rules of the local pre-push scan, with one for hybrid age identities
docs/                  operating guides and the architecture
assets/                screenshots and wallpapers
agents/                the rules, skills, hooks and Claude Code mods of the agent CLIs
.claude-plugin/        the plugin marketplace file; it lists the enhance mod (/plugin install enhance --marketplace OmerFarukOruc/nixos-config)
AGENTS.md  GLOSSARY.md agent rules; domain terms and SSH aliases
```

[docs/architecture.md](docs/architecture.md) explains how the inventory, the
login sessions, the theme and Home Manager connect.

## Everyday commands

Run these from nixos-desktop or nixos-rog. `deploy.sh` builds on the target.
The other scripts that run Nix run it on the host you run them on, and the
`*-on-rog.sh`, `*-nixos-rog.sh` and `thermal-test-rog.sh` scripts act on
nixos-rog and need it online. `move-inputs.sh`
and `update-release-tags.sh` run `nix flake update`, and `update-app.sh` runs
`nix hash convert` for Grok Bot and Amp desktop, so run them in a
checkout with Nix. `scripts/prepare-update.sh` runs them
([Update by hand](docs/updates.md#update-by-hand)).

| Command | What it does |
| --- | --- |
| `./deploy.sh nixos-rog` | build, activate, confirm and make it the boot default |
| `./deploy.sh nixos-rog test` | activate until the next reboot only |
| `upgrade` (on any host) | install the newest `main` on this host now |
| `devenv test` | run the pre-push checks, `ci/gate.sh` (the private-value scan, the public-ciphertext guard and the `agents/` checks of [agents/README.md](agents/README.md#checks), then `ci/checks.sh`), without a push |
| `devenv tasks run ci` | run those checks and build every host's system with `ci/build-hosts.sh` |
| `scripts/check.sh` | run `ci/gate.sh`, the checks of the pre-push hook, on a copy of the checkout and list each distinct evaluation warning; `--fix` formats |

<details>
<summary>More commands</summary>

| Command | What it does |
| --- | --- |
| `./deploy.sh nixos-rog boot` | set the boot default without activating |
| `./deploy.sh nixos-rog prune` | delete old release copies, keeping the five newest and any the host runs or boots |
| `scripts/eval.sh [--json] [--abort-on-warn] ATTRIBUTE` | print one value of nixos-rog's configuration, or of any flake attribute when it holds `#`; a value that is not a string needs `--json`, and `--abort-on-warn` stops at the first evaluation warning with its stack trace |
| `scripts/build.sh [ATTRIBUTE...]` | build from a copy of the checkout and print each output path; with no ATTRIBUTE, build nixos-rog's system; `.#checks.x86_64-linux.devbox-boot-bios` runs devbox's [boot test](docs/devbox.md#boot-test-in-a-vm), and `.#checks.x86_64-linux.deploy-script` runs [deploy.sh in a VM](docs/deploy.md#test-deploysh-in-a-vm) |
| `scripts/run-unit-on-rog.sh [--user] UNIT [SECONDS]` | run a service's script on nixos-rog for up to SECONDS (default 40) with only the unit's environment, or with `--user` a Home Manager user unit, before a deploy |
| `scripts/move-inputs.sh` | move inputs to their newest release, or to the head of the branch they follow, except llm-agents and inputs pinned to a commit |
| `scripts/update-release-tags.sh` | move release-pinned inputs to their newest tag |
| `scripts/update-app.sh NAME` | move `pkgs/NAME.nix` to the vendor's newest release |
| `scripts/upgrade-dashboard.sh` | check fleet events, rollbacks, lag and queued reports over SSH |
| `scripts/affected-hosts.sh [--running] [REV \| OLD..REV]` | list the hosts whose system a commit on `main`, or a push from OLD to REV, changes, or with `--running` the hosts whose running system differs from `main` or whose hourly install skips |
| `scripts/host-identity.sh [--expect ssh\|both\|identity] [DESTINATION]` | print the public age key a host made for itself, and which of its two keys, that one and the SSH host key, opens each of its encrypted files |
| `scripts/check-theme.sh [--host HOST] [--contrast] SCHEME...` | run `theme SCHEME` for each scheme on this host or on HOST, check that the colour files and a running tmux and Neovim follow it, then switch back; `--contrast` first checks the contrast of every scheme in the pack |
| `scripts/check-secrets.sh [FILE]` | on a host whose snapshot has a `<host>.yaml` (nixos-desktop, nixos-rog, devbox), decrypt that host's staged sops files (or FILE instead of `<host>.yaml`) with its host keys and compare their keys with the secrets the configuration declares |
| `scripts/deliver-secrets.sh [--offline-ok HOST]... FOLDER` | send each host its bundle of the encrypted secrets in the private FOLDER, then write the secrets lock to commit ([Delivery](secrets-snapshot/README.md#delivery)) |
| `scripts/install-host.sh HOST` | on a NixOS installer with the new disk at `/mnt`, build the host's system, check the secrets it was built with and install it with `nixos-install` |
| `scripts/verify-nixos-rog.sh` | check the running laptop and write a JSON report |
| `scripts/screenshot-nixos-rog.sh [--window] [--crop WxH+X+Y] OUTPUT.png` | take a screenshot of the Plasma session on nixos-rog, or of one area of it |
| `scripts/kwin-windows-on-rog.sh [--titles]` | print each window's class and name on nixos-rog as JSON, and its title with `--titles` |
| `scripts/panels-rebuild-on-rog.sh` | build the Plasma panels on nixos-rog as the next login would, without a logout |
| `scripts/vscode-cdp-on-rog.sh on\|off\|run STEPS_JSON` | drive VS Code on nixos-rog over the DevTools Protocol |
| `scripts/mic-ab-on-rog.sh level VOLUME...` or `ab` | record nixos-rog's microphone to pick its level, or to compare the raw microphone with both denoised sources; the script header lists the steps |
| `scripts/thermal-test-rog.sh PROFILE [OPTION...]` | load nixos-rog's CPU, GPU or both in a power profile and record temperature, power and fans; the script header lists the options |

</details>

`deploy.sh` takes a `HOST` (nixos-rog, nixos-desktop, nixos-latitude or devbox), `--allow-dirty` for a
dirty tree and `--replace` to drop a running release's files; [Deploy](docs/deploy.md)
says when to use either flag. Every deploy command can change boot or running
system state.

`scripts/check-exit-codes.sh`, `scripts/check-doc-contents.sh` and
`scripts/check-theme-drift.sh` run inside `nix fmt`, and `scripts/lib/` holds
helpers that other scripts source. Nobody runs these by hand.

Amp orbs run [`.agents/setup`](.agents/setup) once before snapshotting the
environment. It installs Nix, takes devenv and direnv from `devenv.lock`'s
nixpkgs revision, and caches the tools in `devenv.nix`. Login shells inside
the checkout load the full environment through direnv, including git hooks;
[`.agents/resume`](.agents/resume) checks it without installing anything.
Setup needs no host secrets and does not build or deploy the NixOS systems.
Host access and hardware checks still need the corresponding real machine.

A change commits straight to `main` once the git hooks of `devenv.nix` pass:
`nix fmt` before the commit, and `ci/gate.sh` before the push. [Check before
you deploy](docs/deploy.md#check-before-you-deploy) lists what they check.
GitHub runs only the `update` workflow, which moves the apps and inputs every 2
hours and runs the same checks, without the private-value scan, before it pushes
([Update inputs, apps and the kernel](docs/updates.md)), and Dependabot, which
opens a pull request when an action of that workflow has a new release
([Workflow actions](docs/updates.md#workflow-actions)). Run the update by hand
when someone needs a move now ([Update by hand](docs/updates.md#update-by-hand)).

## Docs

| Guide | Covers |
| --- | --- |
| [Architecture](docs/architecture.md) | the inventory, login sessions, theme, Home Manager and the desktop GPU |
| [Deploy](docs/deploy.md) | evaluation checks, the deploy and rollback steps, exit codes, release records |
| [Agent browsers](docs/box-browser.md) | the signed-in browsers coding agents drive: the box browsers on devbox and the PCs, Omer's Brave, the Grok Bot app on devbox, the `box-browser`, `box-view` and `login-code` commands, and their security model |
| [Updates](docs/updates.md) | the update by hand, the kernel, release-tagged inputs and app packages |
| [Recovery kits](pkgs/recovery-kit/README.md) | the offline USB kits and printed pages that open the encrypted files when every host is gone |
| [Recovery](docs/recovery.md) | rollback, older generations, the recovery kernel, bootloader repair, swap on nixos-latitude |
| [Secure Boot playbook](docs/secure-boot-playbook.md) | a procedure for a coding agent that turns Secure Boot on for a Linux and Windows dual boot on any distribution, with what was tested on nixos-desktop |
| [Workstations](docs/workstations.md) | the hourly updater and its failures, heavy commands, switching the scheme on every PC, dictation, and gaming |
| [nixos-rog](docs/nixos-rog.md) | secrets, DNS, apps through devbox, the Claude Code and Codex setup, Deskflow, keyboard keys, Plasma panels, power and heat, known faults, the checks of the running laptop and of a visual change, and how to drive VS Code |
| [Xiaomi TV Box S](docs/xiaomi-tv-box.md) | the Android TV box: reaching it over adb, its apps, the IPTV route through devbox, and how to change or undo it safely |
| [Home network](docs/home-network.md) | the home router's Discord bypass and DNS, the shared NextDNS profile, the NixOS hosts' resolver, and the Windows PC |
| [nixos-latitude](docs/nixos-latitude.md) | the hardware facts and measured dead ends |
| [devbox](docs/devbox.md) | the server host: disk, boot, access, secrets, web names, containers, agent runtime, streamed desktop, and its tests in a VM |
| [gastrodili-web](docs/gastrodili-web.md) | the gastrodili website's server: the deploy tool's server contract, its facts, the install and its VM test |
| [Install nixos-latitude](docs/install-nixos-latitude.md) | a first install from the NixOS ISO |
| [Install nixos-desktop](docs/install-nixos-desktop.md) | a first install from the NixOS ISO |
| [Home Manager](home-manager/README.md) | the user layer and the services a switch leaves running |
| [GLOSSARY.md](GLOSSARY.md) | the domain terms and each host's SSH alias |

## Built on

| Project | Used for |
| --- | --- |
| [nix-cachyos-kernel](https://github.com/xddxdd/nix-cachyos-kernel) | the CachyOS kernels |
| [home-manager](https://github.com/nix-community/home-manager) | the user layer |
| [plasma-manager](https://github.com/nix-community/plasma-manager) | Plasma settings and panels |
| [base16.nix](https://github.com/SenchoPens/base16.nix) | reading Base16 schemes |
| [tinted-theming/schemes](https://github.com/tinted-theming/schemes) | the Base16 schemes |
| [Warm Burnout](https://github.com/felipefdl/warm-burnout) | the VS Code and Neovim themes of the `warm-burnout-*` schemes |
| [sops-nix](https://github.com/Mic92/sops-nix) | secrets |
| [niri](https://github.com/YaLTeR/niri) | the scrolling Wayland compositor |
| [Noctalia](https://github.com/noctalia-dev/noctalia-shell) | a niri shell |
| [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) | a niri shell |
| [Glass](https://github.com/4v3ngR/Glass) | the Glass look's window decoration and Qt style |
| [kwin-effects-glass](https://github.com/4v3ngR/kwin-effects-glass) | the Glass look's KWin effect |
| [macos-tahoe-liquid-kde](https://github.com/lestercorderomurillo/macos-tahoe-liquid-kde) | the Plasma launcher, dock and OLED pixel shift |
| [sddm-astronaut-theme](https://github.com/Keyitdev/sddm-astronaut-theme) | the login screen |
| [nvf](https://github.com/NotAShelf/nvf) | Neovim |
| [vscode-vibrancy-continued](https://github.com/illixion/vscode-vibrancy-continued) | the see-through VS Code window |
| [spicetify-nix](https://github.com/Gerg-L/spicetify-nix) | themed Spotify |
| [hushmic-nix](https://github.com/Fovty/hushmic-nix) | the denoised microphone |
| [pods](https://github.com/superultrainc/pods) | AirPods control and the AirPods microphone on nixos-rog |
| [Superwhisper for Linux](https://github.com/superultrainc/superwhisper-linux-releases) | dictation into the focused app |
| [nix-index-database](https://github.com/nix-community/nix-index-database) | comma and command-not-found |
| [llm-agents.nix](https://github.com/numtide/llm-agents.nix) | coding agent CLIs |
| [GE-Proton](https://github.com/GloriousEggroll/proton-ge-custom) | the Proton fallback |
| [Proton-CachyOS](https://github.com/CachyOS/proton-cachyos) | the Proton for most games |
| [Proton-Wineland](https://github.com/nanomatters/proton-salkim) | the Proton for launchers and Wayland windows |
| [keenanweaver/nix-config](https://github.com/keenanweaver/nix-config) | the `wine.inf` fix of the Proton builds |
| [MangoHud](https://github.com/flightlessmango/MangoHud) | the game HUD |
| [LACT](https://github.com/ilya-zlobintsev/LACT) | the RX 7900 XTX's fan, power and clocks |
| [scx](https://github.com/sched-ext/scx) | the scx_lavd scheduler |
| [Sunshine](https://github.com/LizardByte/Sunshine) | streaming the PCs |
| [Moonlight](https://github.com/moonlight-stream/moonlight-qt) | the streaming client |
