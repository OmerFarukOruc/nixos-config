# Home Manager operator notes

Home Manager is integrated into the NixOS configuration of every host through
`nixosModules/home-manager.nix`. The machine record's `user` (`oruc`, or `omer` on devbox) gets `home-manager/common.nix` plus the
host layer in `machines/<host>/home.nix`. devbox gives `enes` the same layer without omer's own services ([Enes's account](../docs/devbox.md#eness-account)). root gets only
`home-manager/modules/shell.nix`, so `sudo -i` has the same shell and tools. A
NixOS rebuild activates the matching user environment, and rolling back to a
retained NixOS generation rolls back its Home Manager generation too.

## Adding a module

A module that belongs to one desktop, shell or launcher turns itself on with
`sessions.hasDesktop`, `sessions.hasShell` or `cfg.launcher`. Other modules,
such as `shell.nix` and `git.nix`, apply on every host. The
[login sessions](../docs/architecture.md#login-sessions) section of the
architecture doc explains how session units bind to a desktop.

To add a shell or a launcher, follow
[Add a host, launcher, shell or kernel profile](../docs/architecture.md#add-a-host-launcher-shell-or-kernel-profile).
A launcher module must give the four commands that
`home-manager/modules/launchers/helpers.nix` lists (app, command, ssh and file).

## First activation and history

When Home Manager adopts a path that already exists, it moves that path to a
timestamped sibling such as `.zshrc.hm-backup-20260920T120000Z`. It does not
scan or change unrelated files. The two mime files that Home Manager owns,
`~/.config/mimeapps.list` and `~/.local/share/applications/mimeapps.list`, follow
the same rule. Existing Home Manager symlinks stay.

Atuin is local-only: sync and update checks are disabled, and no account is
configured. Do not import native Zsh history; a machine without an Atuin
database starts with a fresh local database. An existing Atuin database is
left intact rather than deleted automatically. Native Zsh history remains
enabled and includes failed commands. Up, Down, Ctrl-P and Ctrl-N search it by
the text typed so far (`history-substring-search`), and `fc -l` lists it. Atuin
owns Ctrl-R and does not take Up.

## Updates

On a host with a niri session (nixos-latitude and nixos-rog), every switch,
manual or automatic, leaves the desktop shell, the keyring, the Bluetooth applet
and the idle service (swayidle) on their old version (`X-SwitchMethod = "keep-old"` in `home-manager/modules/session-scope.nix`),
so an update does not restart the panel while you work. The next login starts
the new version. Open apps keep their old version until you restart them, and a
new kernel runs after the next boot.

## Linear local coding worker

`home-manager/modules/linear-coding-worker.nix`, which `nixosModules/agents.nix`
gives the user on nixos-desktop, nixos-rog and devbox, installs Linear's local
coding worker (`pkgs/linear-coding-worker.nix`) and runs it as the user unit
`linear-local-coding-worker.service`, with the name, `ExecStart`, restart and
`KillMode` settings of the unit that Linear's `install.sh` writes. The worker
connects out to Linear and runs the coding chats that Linear's Workbench sends
to this device. The unit starts only when
`~/.linear/local-coding-worker/credentials` exists, which the Linear login
writes, so on a host without a login it is skipped and not failed.

It differs from an install through `install.sh` in four ways:

- The worker runs from the store and does not update itself, because it
  updates only as `install.sh`'s background service
  (`LINEAR_LOCAL_CODING_WORKER_SERVICE=1`), which this unit does not set.
  `update-app.sh` moves the package to the build of Linear's `prod` channel
  ([Apps](../docs/updates.md#apps)), and the switch that installs a new build
  restarts the worker. `KillMode=process` keeps the agents it started running
  through that restart.
- It runs with the user manager's `PATH`, which holds the user's and the
  system's profiles but not `~/.local/bin`; the background service of
  `install.sh` reads the login shell's `PATH` instead.
- It logs to the journal: `journalctl --user -u linear-local-coding-worker`.
- The executable is Linear's, unpatched, and loads its libraries through
  nix-ld, so the module asserts `programs.nix-ld.enable`.

Do not run `install.sh` or the worker's `installer` command on these hosts,
because they write a second unit of the same name and an app copy in the home
folder. The worker's `stop` and `uninstall` commands stop this unit too.

nixos-desktop, nixos-rog and devbox set `linger` for the user, so the worker
runs without a login session. The worker holds a `systemd-inhibit` sleep lock
while it runs. On devbox, where the user has no active session, polkit refuses
that lock, so each start logs `sleep prevention stopped unexpectedly`; devbox's
logind `IdleAction` is `ignore`, so nothing suspends it.

To connect a host, log in to Linear on it and start the unit. The login sends
the browser back to `localhost:47653` on the host, so from another machine
forward that port:

```sh
ssh -t -L 47653:localhost:47653 <host> linear-local-coding-worker login
ssh <host> systemctl --user start linear-local-coding-worker
ssh <host> linear-local-coding-worker workspaces status
```

The worker's folder on each host is `~/Desktop/workspace`, set with
`linear-local-coding-worker settings set /locations/folders '["~/Desktop/workspace"]' --confirmed`
and read back with `settings get /locations/folders`. The setting lives in
`~/.linear/local-coding-worker/config.json`, outside this repository. Workbench
then offers the folder under Code, the device, Destination, Directory, with the
repositories it found in it.

A chat runs the worker's own copy of Claude Code
(`~/.linear/local-coding-worker/agent-packages/`), not the one on `PATH`, with
`--permission-mode=auto`, in a worktree of the chosen folder under
`~/.linear/local-coding-worker/worktrees/` on a branch `linear/session/<id>`.
It loads the user's `~/.claude` settings. In a test chat on devbox (worker
631.1, its Claude Code 2.1.337, a Directory destination, 2026-12-10), the
transcript held `~/.claude/CLAUDE.md` as the user's instructions, and
`bash-guard.py` refused a `sed` command with its own reason. Asked for a code
change, the chat loaded the `worktrees` skill, made its worktree with `wt`
under `~/Desktop/workspace/worktrees/<repo>/<branch>`, committed there and ran
the `code-reviewer` agent. So a chat may change code under the same rules as a
Claude Code session. Nothing in the worker makes a chat read-only; the user's
rules and hooks hold it. The test started `claude` without
`--setting-sources`. For a Repository destination the worker's code passes
`--setting-sources user` instead, which also loads the user's settings; no test
covered that destination.

Archiving a chat in Workbench does not end it: in the test, the chat's `claude`
process still ran about 2 minutes after the archive, and its worktree and
`linear/session/<id>` branch stayed in the source repository. When a chat is
over, stop that process by its PID and remove its worktree and branch with
`git worktree remove` and `git branch -D`.

## Per-host credentials

Keep these steps outside the repository:

1. Copy Omer's shared key `~/.ssh/id_ed25519_omer` and its `.pub` from another
   of his devices over SSH, mode 0600. GitHub already lists its public key. The
   key has a password. Plasma starts no SSH agent, so a host with Plasma runs
   gcr's agent (`services.gnome.gcr-ssh-agent.enable` in
   `nixosModules/desktop.nix`). A host that also has niri already gets it
   through niri's gnome-keyring. Save the password in the host's KWallet, so the
   gcr ssh-agent unlocks the key on first use after each login. The agent looks
   the password up with the `xdg:schema` attribute too, so leave that attribute
   in:

   ```sh
   secret-tool store --label='Unlock password for: omer-all-devices' xdg:schema org.freedesktop.Secret.Generic unique ssh-store:$HOME/.ssh/id_ed25519_omer
   ```
2. Run `gh auth login --git-protocol ssh` interactively. Store the resulting
   credential in the session Secret Service; never add `hosts.yml` to Git.
   On nixos-desktop on 2026-10-22, KWallet served the `kdewallet` collection
   without the `default` alias, and gh fell back to `~/.config/gh/hosts.yml`.
   After the alias was set, gh stored the token in KWallet. Why the alias was
   missing is not known. Before the login, check that this prints the alias:

   ```sh
   busctl --user tree org.freedesktop.secrets | grep aliases/default
   ```

   When it prints nothing, set the alias, which KWallet also saves as
   `Default Wallet` in `~/.config/kwalletrc`:

   ```sh
   busctl --user call org.freedesktop.secrets /org/freedesktop/secrets org.freedesktop.Secret.Service SetAlias so default /org/freedesktop/secrets/collection/kdewallet
   ```
3. Enroll the shared public key as a GitHub signing key.
4. Put the host-local signing policy in `~/.config/git/local-signing.inc`:

   ```ini
   [gpg]
       format = ssh
   [user]
       signingKey = ~/.ssh/id_ed25519_omer.pub
   [commit]
       gpgSign = true
   ```

Do not commit private keys, Atuin keys/databases, GitHub credentials, or the
host-local signing include.

## Logins on a new laptop

Run the logins from another machine with `ssh -t <host>`. The host has no
browser over ssh, so you open the login page in the browser in front of you and
type the code there. gh, Codex and Claude Code each
need their own login. Behavior below was observed on nixos-rog on 2026-10-10.

- **gh.** Run `gh auth login --git-protocol ssh --web`. Over ssh the host has no
  clipboard tool and no display, so gh cannot copy its one-time code or open a
  browser. Type the code gh prints into your own browser, and ignore the
  browser launch error that follows. Over ssh, gh still stores the token in
  KWallet once the default alias exists (step 2 above; observed on
  nixos-desktop on 2026-10-22). `--insecure-storage` keeps it in
  `~/.config/gh/hosts.yml` instead.
- **gh SSH key.** Skip the key that gh offers to generate during login, because
  the shared key `~/.ssh/id_ed25519_omer` is already on GitHub.
- **Codex.** Run `codex login --device-auth`.
- **Claude Code.** `~/.claude` takes `claude auth login`. Log in each extra
  account that `accounts.json` lists with `claude-tools accounts login NAME`,
  which makes its folder, links the shared config and checks that the login
  got the organization `accounts.json` names.
  Do not copy a `.credentials.json` from another machine, because Claude Code
  rotates the refresh token on use and the first refresh on one machine logs
  the other out. The account folder layout is in `pkgs/claude-tools/README.md`.
