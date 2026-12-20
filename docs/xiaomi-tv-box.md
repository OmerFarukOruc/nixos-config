# Xiaomi TV Box S

The TV box is a Xiaomi TV Box S (2nd gen), an Android TV box this repository does not
build or deploy. It is managed from nixos-desktop over adb. This page records its state as set up on
2026-12-20, how to reach it, and what bites when you change it. Read it before you touch the box.

- [Facts](#facts)
- [Reach the box](#reach-the-box)
- [Apps](#apps)
- [Tailscale and IPTV routing](#tailscale-and-iptv-routing)
- [Change the box safely](#change-the-box-safely)
- [Undo](#undo)
- [Firmware](#firmware)
- [Open items](#open-items)
- [Sources](#sources)

## Facts

| Item | Value |
| --- | --- |
| Model | `MiTV-AFKR0`, device `jaws`, Amlogic, 2 GB RAM, 32-bit userland (`armeabi-v7a`) |
| System | Google TV on Android 14 (SDK 34), build `UKG3.250107.001.V816.0.1.0.UZFAABX`, security patch 2026-09-01, Turkish UI |
| Network | Wi-Fi only, DHCP address `<tv-lan-ip>` on the home LAN |
| Tailscale | node `xiaomi-tv-box`, `tag:tv`, key expiry off |
| Google account | one, signed in |
| adb | USB debugging on; Xiaomi's network adb setting opens TCP 5555 at every boot (`service.adb.tcp.port=5555`); `ro.adb.secure=1`, so only an approved key connects |
| Approved key | nixos-desktop's `~/.android/adbkey`; another machine gets the "Allow USB debugging?" prompt on the TV, which someone must accept with the remote |

## Reach the box

1. `adb connect xiaomi-tv-box:5555`, then `adb -s xiaomi-tv-box:5555 shell getprop ro.product.model` prints `MiTV-AFKR0`.
2. If the tailnet path fails, find the box on the LAN with `nmap -n -Pn -p 5555 --open <lan-subnet>` and connect to `<tv-lan-ip>:5555`. `tailscale ping xiaomi-tv-box` tells a Tailscale fault from an adb fault.

Run these from nixos-desktop, the one host with an approved key. No service keeps the connection open; connect when you need it. Both paths came back after a restart without anyone at the TV; a long standby is untested ([Open items](#open-items)).

Drive the screen with `adb shell input tap X Y` and `input keyevent`, and look with `adb exec-out screencap -p > shot.png`. Native screens, such as Tailscale's, show their elements in `uiautomator dump`; IPTVnator is a WebView, so find its buttons from a screenshot.

## Apps

Installed on purpose:

| App | Package | Source | Updates |
| --- | --- | --- | --- |
| IPTVnator TV | `org.tvshell.iptvnator` | `iptvnator-tv-shell-*.apk` from the [IPTVnator release](https://github.com/4gray/iptvnator/releases/latest); check the asset's sha256 digest before `adb install -r` | by hand |
| Tailscale | `com.tailscale.ipn` | Play Store | Play Store |
| X-plore File Manager | `com.lonelycatgames.Xplore` | Play Store | Play Store |
| TV Bro | `com.phlox.tvwebbrowser` | Play Store | Play Store |

Open a Play Store page on the TV with `adb shell am start -a android.intent.action.VIEW -d 'market://details?id=<package>'`; Install has focus, so `input keyevent KEYCODE_DPAD_CENTER` installs it.

Disabled for user 0 (`pm disable-user --user 0`), from [CleanYourTV's list for this box](https://github.com/Gathin23/cleanyourtv/blob/main/examples/xiaomi-mi-box-s-2nd-gen/debloat.txt):

- Telemetry: `com.miui.tv.analytics`, `com.xiaomi.statistic`, `com.google.android.feedback`, `com.google.android.partnersetup`
- Ad and promo rows: `com.mitv.tvhome.oemtab`, `com.mitv.tvhome.michannel`, `com.mitv.tvhome.mitvplus`, `com.mitv.tvhome.atv`, `com.xm.webcontent`
- Apps Omer does not use: `com.netflix.ninja`, `com.netflix.tokenmanager`, `com.amazon.amazonvideo.livingroom`, `com.google.android.youtube.tvmusic`, `com.xiaomi.mimusic2`, `com.google.android.play.games`, `com.android.printspooler`

Kept enabled on purpose:

- `com.google.android.apps.tv.launcherx` (Home) and `com.google.android.tungsten.setupwraith` (setup wizard): disabling either without a replacement launcher leaves Home on a black recovery screen, and the wizard owns a saved Wi-Fi network that Android deletes when it is disabled.
- `com.xiaomi.mitv.updateservice`: the official firmware updater.
- YouTube, Google Assistant (`com.google.android.katniss`), Chromecast, the Play Store and Play Services, Bluetooth and the remote's services.

The remote's Netflix and Prime buttons do nothing, because their apps are off.

## Tailscale and IPTV routing

The IPTV provider refuses Turkish addresses, so IPTVnator's traffic leaves through devbox, as it does on the PCs ([Apps through devbox](nixos-rog.md#apps-through-devbox)). Every other app uses the home connection directly.

- Always-on VPN: `settings put secure always_on_vpn_app com.tailscale.ipn` and `always_on_vpn_lockdown 0`. Lockdown stays off because it would cut every app outside the tunnel off the internet.
- App split tunneling (Tailscale app, profile icon, App split tunneling, ⋮, Switch to including) includes two apps: IPTVnator, and `com.android.shell` ("Kabuk"). adbd runs as the shell UID; without it in the tunnel, adb over the tailnet connects and then hangs, because its replies leave outside the tunnel.
- Exit node: devbox; Allow LAN access off.
- Tailnet policy, edited in the Tailscale admin console and not in this repository: `tag:tv` is owned by Omer; one grant lets `tag:desktop-relay` reach `tag:tv` on `tcp:5555`; one grant lets `tag:tv` reach `autogroup:internet` and nothing on the tailnet; tests accept the adb port and deny `tag:tv` the other devices. Keep the box tagged: as an untagged device of Omer's, the "members reach every device" grant would let it reach every machine.
- The provider allows one stream per account: the TV and a PC cannot play at once.
- IPTVnator's Xtream source on the TV holds the same account as nixos-desktop's IPTVnator, whose `~/.iptvnator/databases/iptvnator.db` table `playlists` stores it. To enter it again, pipe each `input text` command into `adb shell` through stdin, so the secret never sits on a command line, and move between fields with `KEYCODE_TAB`: a tap opens the on-screen keyboard, which keeps focus and also learns what was typed. `pm clear com.google.android.inputmethod.latin` erases what it learned.

## Change the box safely

- Wait at least 15 seconds after a `pm disable-user`, `pm enable` or `settings put`, or run `adb shell sync`, before a restart. Android writes package state to disk about ten seconds after a change, so an immediate `adb reboot` boots with the old state and looks like the firmware re-enabling packages. Restart with `adb shell svc power reboot`.
- A restart stops a stream, so ask Omer before one unless he is away from the TV.
- Disable packages with CleanYourTV's `tools/disable.sh` (`TV_ADB_BINARY=adb TV_HOST=xiaomi-tv-box:5555 tools/disable.sh <list>` in a clone of [CleanYourTV](https://github.com/Gathin23/cleanyourtv) with its venv: `git clone https://github.com/Gathin23/cleanyourtv`, `python3 -m venv tools/venv`, `tools/venv/bin/pip install -r tools/requirements.txt`). A list is a text file with one package per line and `#` comments; a list of one package is fine. It refuses core packages, guards Home and the wizard's Wi-Fi network, and writes an undo record to `~/.cleanyourtv/` before the first change. Work in small batches; after each, restart and check that Home, Wi-Fi and adb come back and that `pm list packages -d --user 0` still lists the batch. Then open the Tailscale app and check that it shows Connected with devbox as the exit node.
- Record every package you disable or re-enable in [Apps](#apps), so this page stays the state of the box.
- CleanYourTV's lists were validated on this model's Android 11 builds only; this box runs Android 14, so read a list against `pm list packages` before applying it.
- `tools/privacy.py` in the same clone audits voice, telemetry and ACR packages read-only. On 2026-12-20 it left Google Assistant and `com.android.tv.feedbackconsent` enabled.
- A firmware update can turn disabled packages back on; compare `pm list packages -d --user 0` with the list above afterwards.
- While USB debugging is on, the box may cut power to its USB port, so a USB stick or adapter there can stop working.

## Undo

- One package: `adb shell pm enable <package>`, or Settings, Apps on the TV.
- Everything disabled above: `pm enable` each package in the list, then `settings delete secure always_on_vpn_app` and `settings delete secure always_on_vpn_lockdown` (both were unset before), wait 15 seconds and restart. CleanYourTV's `tools/restore.sh <list>` replays the records in `~/.cleanyourtv/` on nixos-desktop.
- Last resort: factory reset from the TV's recovery menu. It wipes the Google sign-in, Tailscale and the apps, and needs the remote.

## Firmware

The box runs the newest build Xiaomi's updater offers, the same one the third-party tracker [xmfirmwareupdater](https://xmfirmwareupdater.com/androidtv/jaws/) lists as newest. Update only through Settings, System, System update. No first-party image or recovery procedure for a failed manual flash is published for this model; forum reports describe the Amlogic USB Burning Tool, which needs an image of unknown provenance. Plan any manual flashing as its own task.

## Open items

- A long standby has not been tested: after a night, check that `adb connect xiaomi-tv-box:5555` works and that the Tailscale app still shows devbox as the exit node.
- The IPv4/IPv6 mix that gave HTTP 401 on the PCs ([Apps through devbox](nixos-rog.md#apps-through-devbox)) did not show in the first playback test; devbox forwards IPv6, so it can still appear on a channel change.

## Sources

- CleanYourTV: [README](https://github.com/Gathin23/cleanyourtv#readme), [PROMPT.md](https://github.com/Gathin23/cleanyourtv/blob/main/PROMPT.md), [this model's notes](https://github.com/Gathin23/cleanyourtv/blob/main/examples/xiaomi-mi-box-s-2nd-gen/README.md), [owner report #1459](https://github.com/Gathin23/cleanyourtv/discussions/1459)
- [Tailscale on Android TV](https://tailscale.com/kb/1079/install-android), [app split tunneling](https://tailscale.com/docs/features/client/android-app-split-tunneling), [exit nodes](https://tailscale.com/docs/features/exit-nodes/use)
- [adb over Wi-Fi](https://developer.android.com/tools/adb)
