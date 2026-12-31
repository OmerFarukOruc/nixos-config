# Check and deploy a change

- [Check before you deploy](#check-before-you-deploy)
- [Deploy](#deploy)
- [Deploy a change on main](#deploy-a-change-on-main)
- [Upgrade a host to main](#upgrade-a-host-to-main)
- [Deploy to a server](#deploy-to-a-server)
- [What the deploy does](#what-the-deploy-does)
- [Exit codes](#exit-codes)
- [Test deploy.sh in a VM](#test-deploysh-in-a-vm)
- [One deploy at a time](#one-deploy-at-a-time)
- [Dirty trees and other checkouts](#dirty-trees-and-other-checkouts)
- [Release records and cleanup](#release-records-and-cleanup)
- [When a deploy fails](#when-a-deploy-fails)

Run deploy commands from nixos-desktop or nixos-rog. `deploy.sh` builds on the
target; a deploy of a host from that host runs locally. The SSH alias of each
host in `~/.ssh/config` selects the target and its SSH key. [GLOSSARY.md](../GLOSSARY.md)
lists the aliases. A server is the exception, because its deploys log in as
root ([Deploy to a server](#deploy-to-a-server)).

Every deploy command in this guide can change boot or running system state.
Omer's request for a change also approves its deploy. Every host tries to
install `main` by itself every hour, unless a skip reason of
[Updater](workstations.md#updater) holds, such as battery power, so a change on
`main` needs a deploy by hand only when it needs proof on a host now;
[Deploy a change on main](#deploy-a-change-on-main) says which hosts and how.
When a host you deploy by hand is unreachable, read its line in
`tailscale status`. A line without `offline`, or with `offline, last seen`
under about 6 minutes ago, can be a short outage. Retry the deploy once
after about 6 minutes, and report the host as the blocker only when it is
still unreachable. A host offline for longer, such as one that is powered off,
gets no retry; report that it still runs an older system.

This guide uses these terms:

- A **release** is a copy of the files that Git tracks, plus the untracked
  files that Git does not ignore, under
  `~/.local/state/nixos-config-deploy/releases/` on the target. After the
  upload only the build changes it, by adding inputs to its `flake.lock`.
- The **candidate** is the new release that a deploy builds the system from.
  A failed candidate stays on the target for inspection.
- `~/.local/state/nixos-config-deploy/current` is a symlink to the last
  release that deployed successfully. The deploy updates it atomically after
  a successful deploy.
- The **rollback timer** is `deploy-rollback.timer` on the target. When it
  fires, it restores the previous system.

## Check before you deploy

A change reaches `main` only through the git hooks of `devenv.nix`, which
direnv installs when it loads the devenv shell. GitHub does not block a push.
The `validate` workflow (`.github/workflows/validate.yml`) then checks the tip
of the push on a runner; the other commits of a multi-commit push get no run of
their own. A host's hourly install takes the newest commit of `main` with a
successful run, and a manual `upgrade` takes the tip without waiting
([Updater](workstations.md#updater)).

| Hook | Runs | Took |
| --- | --- | --- |
| pre-commit | `nix fmt`; a file it rewrites stops the commit until a second `git add` | under 2 s of formatting on nixos-rog, as treefmt reports it (2026-11-01) |
| pre-push | `ci/gate.sh` under `heavy` where it exists: the private-value scan, the public-ciphertext guard ([Secrets](architecture.md#secrets)) and the `agents/` checks on the pushed commits ([agents/README.md](../agents/README.md#checks)), then `ci/checks.sh` on the working tree, which a push that changes only `agents/` skips | 153 s alone on nixos-rog with a 10.4 GiB peak (`ci/checks.sh` under `heavy`, 2026-11-13); it built no host's system. Before the job pool, the same checks took 389 s alone and 11 min 47 s beside the hourly install and another session's gate |

Both times come from a test clone. The same checks run with one
command, and `devenv tasks run ci` also builds every host's system with
`ci/build-hosts.sh`:

```sh
devenv test
devenv tasks run ci
```

The `validate` workflow runs `ci/checks.sh`, `scripts/test-install-report.sh`,
`scripts/test-upgrade-policy.sh`, `scripts/test-update-fixer.sh` and
`scripts/test-update-issues.sh`, and the upgrade VM tests when the commit changes a path listed in
`ci/lifecycle-paths.txt` ([Test deploy.sh in a VM](#test-deploysh-in-a-vm)). A
run for a commit that already has a successful `validate` run, which a push
followed by the `update` workflow's run produces, ends after a lookup of that
run. A run for a commit without one validates in full, also when an earlier run
of that commit failed or was cancelled.

The workflow's `public-ciphertext` job runs `ci/public-ciphertext.py` on the
pushed commits and tree, with no secret and no Nix, so a push that skipped the
hooks is still reported ([Secrets](architecture.md#secrets)). It runs for every
commit, also one whose `validate` run is skipped, and a failure fails the run,
so no host installs that commit. A push whose previous tip is missing from the
history fails it, because the commits in between could not be checked. It
reports after the push: the files are already public.

The hooks check the working tree. prek sets unstaged edits aside while a hook
runs only when something is staged, and then the hooks check the staged tree.
The checked tree is the pushed one only when everything is committed and the
push sends `HEAD`, so commit everything before you push. When Nix reports a
clean tree, `ci/checks.sh` evaluates that commit (`git+file://...?rev=`) and
stores each host's systems (check 4 below) for `scripts/affected-hosts.sh`; with
uncommitted changes it stores nothing.

The pre-push hook evaluates each host's system and builds no host's system,
so a push never builds or downloads a system for another machine. The `update`
workflow runs the same checks with `ci/gate.sh --no-private-scan`
([Update inputs, apps and the kernel](updates.md)). A writer script that fails
shellcheck or flake8 only in a system build therefore passes the hook; prove a
changed writer script with `scripts/build.sh` before it lands, as
[AGENTS.md](../AGENTS.md) says. Each host builds only its own system, when it
installs `main` by itself every hour
([Upgrade a host to main](#upgrade-a-host-to-main)), so a commit that does not
build for a host fails that host's next hourly install. When that build step
fails a second time within six hours, in this `main` or an earlier one, the
host keeps its system, records that `main` as failed and skips it in the
hourly runs for six hours or until `main` moves, a host with a desktop shows "Update failed",
and each host opens a GitHub issue that an agent can
fix from ([Failures and notifications](workstations.md#failures-and-notifications)).
`upgrade` tries that `main` again. `devenv tasks run ci` builds every host's
system before a push.

The gate exists only where the devenv shell loaded. nixos-desktop,
nixos-latitude and nixos-rog install devenv
(`home-manager/profiles/workstation.nix`), and devbox installs it in its own
Home Manager layer (`machines/devbox/home.nix`). A clone that never
ran `direnv allow` has no hooks, and on nixos-rog, nixos-desktop and devbox `heavy`
fails without a user session bus, which fails the push hook. Git opens the SSH
connection to GitHub before the pre-push hook runs and holds it open, and GitHub
closes idle connections. To keep the connection open, `home-manager/modules/git.nix`
sets `core.sshCommand` to `ssh -o ServerAliveInterval=30 -o ServerAliveCountMax=10`.
Ten missed keepalives in a row, 300 s, end the connection, so the connection
holds for a hook of any length while GitHub answers the keepalives.

Every worktree runs the same repository hooks: prek registers them in the
shared `.git/config`, and a clone from before prek 0.6.1 keeps prek's scripts
in `.git/hooks`. A worktree can also carry a registration of its own. Each
hook reads the config link that the devenv shell writes in the worktree where
Git runs. The shell's install step, `ci/install-git-hooks.sh`, adds a missing
repository hook, lets only the main checkout refresh a shared hook of another
prek, and stops the shell with a message when the hook Git runs differs from
what `prek install` writes for this config. Other worktrees may depend on a
shared hook, so agree a compatible replacement with its owner rather than
removing it. Until `direnv allow <worktree>` and a first
`direnv exec <worktree> true` have run there, a commit in it fails with
`config file not found: .pre-commit-config.yaml`. Commit from a worktree only
after that step; `PREK_ALLOW_NO_CONFIG=1` skips the hooks and with them every
check.

A script that prek 0.6.0 wrote differs from what 0.6.1 writes only in the
quotes around the path to prek, so it counts as a hook of another prek. Any
other edit of that line, such as a variable in the path, still stops the shell.
To move a clone with such scripts to the pinned prek, run
`direnv exec <main checkout> true`: the main checkout's shell rewrites both
scripts in place, and until then a linked worktree's shell keeps them and
prints a note. The rewrite keeps `<event>.legacy`, the earlier hook that prek
moved aside at its first install and still runs, the scripts of other events
and every other registration in Git config. Afterwards
`git hook list --show-scope <event>` shows `hook from hookdir` in every
checkout and no local or worktree `prek-managed-<event>`. A global
`prek-managed-<event>` can stay, because it does nothing while the script
exists. The `PREK=` line of each script in the main checkout's `.git/hooks`
names the pinned prek.

To check without a loaded shell, these scripts copy the working tree to `/tmp`
on the host that runs them and run Nix there, under `heavy` where the host has
it:

```sh
scripts/check.sh
scripts/check.sh --fix
scripts/eval.sh '.#nixosConfigurations.nixos-latitude.config.system.build.toplevel.drvPath'
```

`check.sh` runs `ci/gate.sh --working-copy`, the checks of the pre-push hook on
the staged tree of a copy without commits, with
import from derivation forbidden. With `--fix` it formats first
and copies the changed files back before it checks. `eval.sh` evaluates
one attribute and does not forbid import from derivation.

To prove that a package or overlay builds before it lands, run
`scripts/build.sh [ATTRIBUTE...]`, because the checks above build no host's
system, so a package, overlay or writer script stays unbuilt until a host
installs it. It builds each flake attribute in a copy of this checkout and prints
the output paths. A package that modules load with `pkgs.callPackage
../../pkgs/NAME.nix { }` has no flake attribute, so pass its file instead, such
as `pkgs/claude-tools.nix`; the script builds it with nixos-rog's
`pkgs.callPackage` and no extra arguments. A file that takes an argument
nixos-rog's pkgs lack, such as the `src` of `pkgs/stay-green.nix` or the
`claudeTools` of `pkgs/claude-accounts-widget.nix`, exits 2 with that
argument's name; build a system that uses it instead. With no attribute the
script builds nixos-rog's system, which compiles whatever the caches lack. The
script activates nothing and stops at the first build that fails.

Only `scripts/build.sh .#checks.x86_64-linux.deploy-script` keeps a result
link. The last successful build for this user on this host replaces
`${XDG_CACHE_HOME:-$HOME/.cache}/nixos-config/deploy-script`. This link
protects one result from garbage collection across worktrees and rebases.
Nix evaluates the checkout every time and reuses an output only when the
derivation still matches. A failed build never replaces the link.
The next invocation of `scripts/build.sh` removes a link at least seven
days old. To release it sooner, unlink that symlink. The next garbage
collection can reclaim paths with no other roots. Run
`scripts/test-build-retention.sh` to check this in a disposable store.

```sh
scripts/build.sh '.#nixosConfigurations.nixos-rog.pkgs.deskflow'
```

These checks prove that each host's system evaluates; they build no host's
system. The deploy builds the candidate on the target in
step 5, and a failed build leaves the running system as it was and the
candidate release on the target
([When a deploy fails](#when-a-deploy-fails)). The checks do not prove that the
hardware and services work after activation. To read the last deployed source on the target, run
`ssh nixos-latitude 'cd "$(readlink -f ~/.local/state/nixos-config-deploy/current)" && <command>'`.

`ci/checks.sh` runs the first three checks in order, then one pool of jobs,
three at a time (`PARALLEL_EACH_JOBS` in `scripts/lib/parallel-each.sh`): one
job per host (check 4) and one job that runs checks 5 to 9 in order.

1. `lock files`: `flake.lock` matches `flake.nix`.
2. `formatting`: `nix fmt -- --ci` changes nothing.
3. `flake outputs`: the flake has only `checks`, `formatter` and
   `nixosConfigurations`.
4. The host job: the host's system derivation type and `drvPath`, evaluated
   with the public fixtures
   ([The flake input](../secrets-snapshot/README.md#the-flake-input)), so its
   `drvPath` is not the one the host installs; only the host itself can
   evaluate that system, with its own snapshot. Then a build of the host's sops
   manifests, which fails when the fixtures lack a declared key, and the
   ordering-cycle check of the deploy's step 8
   ([What the deploy does](#what-the-deploy-does)) on its units, and the same
   check on its user units from `default.target` and
   `graphical-session.target`. Those are the NixOS user units in
   `/etc/systemd/user`; Home Manager's units are not in it.
   `ci/unit-cycles.nix` builds the unit files without the programs they start,
   so it downloaded about 1.8 GiB instead of the whole system on a GitHub
   runner on 2026-10-13, and `systemd-analyze verify` reads them.
5. `flake checks`: builds the `scheme-catalogue` check, which compares the
   scheme parser with `yq`, the `theme-contrast` check, which runs
   `scripts/lib/theme-contrast.py` on nixos-rog's theme packs, and the
   `patches` check (`ci/patches.nix`), which unpacks each nixpkgs package that
   this repository patches and applies its patches, and builds each package
   whose overlay edits it in `preFixup` or `postFixup`. It unpacks each
   package on `stdenvNoCC` with only the attributes its unpack and patch
   phases read, so no build input, such as the CachyOS kernel that the NVIDIA
   open module's `makeFlags` name, enters the check; devbox lists no CachyOS
   binary cache (`nixosModules/kernel.nix`) and would build that kernel from
   source. The `patches` check fails when an overlay in `overlays/` patches
   a package it does not list, so
   a nixpkgs move after which a patch no longer applies fails without a build
   of the whole system. The `secrets-toolchain` check (`ci/secrets-toolchain.nix`)
   runs `secrets-toolchain-interop` on the `age`, `sops` and `secretspec` of
   the nixpkgs that `flake.lock` pins, with `ci/server-boot/secrets.yaml` as a
   fixture, so a nixpkgs move after which `age-keygen` no longer makes hybrid
   keys, or sops or secretspec no longer works with them, fails here
   ([Secrets toolchain](../secrets-toolchain/README.md)). The dev shell builds
   the same toolchain from the nixpkgs that `devenv.lock` pins, which moves
   separately (`devenv update`), so the two can differ; `devenv tasks run
   secrets:interop` checks the shell's tools. The `hybrid-secrets` check
   (`ci/hybrid-secrets.sh`) runs the `sops-install-secrets` that the hosts
   activate with on throwaway hybrid keys in user mode, and runs
   `ci/private-scan.sh` with `.gitleaks.toml` on throwaway commits (the scan
   `ci/gate.sh` runs locally in the pre-push hook and `devenv test`; the
   workflows skip it, and so does `scripts/check.sh`, whose fresh copy has no
   merge base), so a
   `sops-nix` move whose installer no longer reads hybrid keys, or a gitleaks
   move that stops catching a hybrid identity, fails here. The
   `public-ciphertext` check (`ci/public-ciphertext/test.sh`) runs
   `ci/public-ciphertext.py` on throwaway repositories that hold real sops and
   age files, keys and snapshot bundles ([Secrets](architecture.md#secrets)).
   The `recovery-kit` check (`ci/recovery-kit.nix`) makes, refreshes, prints and
   restores offline recovery kits of synthetic domains, so an age, sops or CUPS
   move that breaks a kit fails here
   ([Recovery kits](../pkgs/recovery-kit/README.md#tests)).
6. `box browser feature`: evaluates the box browser of devbox, nixos-rog and
   nixos-desktop (`ci/box-browser.nix`), to check its units, the display's
   command line and where each keeps its passwords
   ([Check](box-browser.md#check)).
7. `server record`: evaluates a bare server record (`ci/server.nix`) and
   checks that it gets no workstation piece, keeps its access setup (sshd on
   port 2222 by public key, Tailscale SSH, only Tailscale's UDP port) and the
   Limine fields of its record, and that a streamed desktop adds only its own
   pieces. It checks that the Tailscale-only firewall assertion fails for each of
   six ways to open a port (TCP or UDP ports and ranges, a trusted interface and a
   per-interface port), what the schema accepts and rejects, and that
   nixos-desktop and nixos-rog keep the fallback copy of their EFI binary.
8. `VM tests`: the flake still defines the `devbox-boot-bios`,
   `deploy-script`, `secrets-fixture`, `recovery-kit-stick`, `fresh-install` and
   `upgrade-*` VM checks, by name. It evaluates and runs none; a `deploy.sh`
   change runs `deploy-script` ([Test deploy.sh in a VM](#test-deploysh-in-a-vm)),
   `recovery-kit-stick` is run by hand before a change of `pkgs/recovery-kit` or `ci/recovery-kit` lands
   (`scripts/build.sh .#checks.x86_64-linux.recovery-kit-stick`),
   `ci/gate.sh` runs `secrets-fixture` before a push that changes its files,
   `scripts/lib/deploy-target.sh` or `flake.lock` ([Secrets](architecture.md#secrets)),
   and a nixpkgs move that breaks a VM test's evaluation shows up at that run.
   On 2026-11-13, before `secrets-fixture` existed, evaluating
   `devbox-boot-bios` and `deploy-script` on every push took 98 s and a
   6.3 GB heap on nixos-rog.
9. `binary cache copies`: the substituters and keys in the install docs and
   `.github/workflows/update.yml` match the hosts' `nix.settings`, except the
   tailnet-only cache `cache.statuslantern.com`, which a GitHub runner and an install
   medium cannot reach.

Without a `#`, `scripts/eval.sh` prints one value of nixos-rog's
configuration; give a flake attribute with `#` for another host. A string
prints raw, and any other value needs `--json`.

Before you deploy a new or changed `script` of a nixos-rog systemd service, run
it with `scripts/run-unit-on-rog.sh`. It builds and runs the script on nixos-rog
as root with only the unit's environment, so a command missing from the unit's `path` fails there
instead of after the deploy. It refuses, with exit 3, a unit that runs as
another user or has no `script`. A unit still running at the timeout passes, as
a long-running unit should.

For a new or changed Home Manager user unit, such as `oled-care`, add `--user`.
It runs the unit as built, ExecStartPre, conditions and environment included,
in oruc's user manager under another name, and prints its journal. The copy
runs beside the real unit when that runs, so a daemon such as `podsd`
may meet its own running instance. A oneshot unit still running at the
timeout fails, and so does a unit whose condition was not met.

```sh
scripts/eval.sh 'systemd.services."oruc-cpu-limits".environment.PATH'
scripts/run-unit-on-rog.sh oruc-cpu-limits 40
scripts/run-unit-on-rog.sh --user oled-care
```

## Deploy

`switch` is the default action. It activates the generation now and makes it
the boot default:

```sh
./deploy.sh nixos-latitude
```

`test` activates the generation until reboot and does not change the boot
default. `boot` sets the boot default and does not activate the running
system:

```sh
./deploy.sh nixos-latitude test
./deploy.sh nixos-latitude boot
```

A successful deploy ends with the line `Deployment completed from release <release>.`
When the new system no longer holds some packages, the line before it names
them, as `dix` lists them under REMOVED. The full `dix` comparison comes
earlier, before the activation.

After a deploy to nixos-rog, run `scripts/verify-nixos-rog.sh`. Exit 0 means
that no automated check failed, and the report lists the manual checks for a
person. Exit 1 means that a check failed, and the JSON report names it. By
default the report is a timestamped file under
`~/.local/state/nixos-config-verify/`. For a change you can see on screen,
follow
[Check a visual change](nixos-rog.md#check-a-visual-change).

A deploy that changes the session launcher or an `ORUC_SHELL` condition does
not reach a niri session that is already open. That session started niri
without the new variable, so the shell's services do not start, because their
`ORUC_SHELL` condition fails. The screen stays grey, with no bar or launcher.
This check is for a niri desktop with more than one shell. nixos-rog is that
host. nixos-latitude has one niri shell, so it does not set `ORUC_SHELL`.
To confirm on the host you deployed, run
`ssh <host> 'systemctl --user show-environment | grep ORUC_SHELL'`. The line
must read `ORUC_SHELL=<shell>` for the shell that the session runs. No line, or
another shell, means the session predates the change. Log out and back in to fix it. On a grey screen, press Super+Shift+E, then
Enter, to return to the login screen.

## Deploy a change on main

Deploy a pushed change from a detached worktree of its commit, so the deploy
needs no `--allow-dirty`. The main checkout may hold another session's
uncommitted edits, and `--allow-dirty` would ship them.

First find the hosts that the push affects. A push can carry several commits,
so the script compares the system `drvPath` of every host at the pushed commit
`<sha>` with the one at `<old>`, the `main` the push landed on. The host that
runs it evaluates both from GitHub, so this step needs no worktree. It runs
one `nix eval` per host, under `heavy` where the host has it, so the memory limit
in `pkgs/work-scopes.nix` applies to each evaluation separately. The two
commits can be evaluated in parallel. Each worker evaluates one host at a
time. The host that runs the script keeps each
commit's result in `${XDG_CACHE_HOME:-~/.cache}/nixos-config/affected-hosts/`,
so the `--running` check after the deploy and the next push's comparison skip
that evaluation, as does what `ci/checks.sh` stored for a commit before its
push. A commit with `secrets-snapshot/lock.json` is evaluated with its public
fixtures, because this host does not hold the other hosts' secrets, and each
host's digest in the lock is compared too. An older commit without the lock,
from before the secrets left this repository, is evaluated with the secrets it
tracked. The two kinds are stored apart, and neither is read as the other
(`scripts/lib/host-systems.sh`). From the main checkout, run:

```sh
git fetch origin
scripts/affected-hosts.sh <old>..<sha>
```

`<old>` is the `origin/main` you rebased onto before the push, and `<sha>` the
commit you pushed. With one commit, `scripts/affected-hosts.sh <sha>` compares
it with its parent. It cannot evaluate a commit older than 3941e78, the first
one whose machine records define `deployLogin`.

Deploy each host that it prints as `affected`. A host it prints as `unchanged`
needs no deploy.

Every host installs `main` by itself every hour, the PCs only on AC power
([Updater](workstations.md#updater)), and devbox reboots at night for a new kernel
([Deploy to a server](#deploy-to-a-server)). Leave an affected
host to its timer, and deploy it by hand only when the change needs proof on
that host now, such as a new systemd unit or a change on screen, or when Omer
asked for it there. A hand deploy
exits 77 while the timer's run installs `main`, and the timer skips its run
while a hand deploy holds the lock
([One deploy at a time](#one-deploy-at-a-time)).

`scripts/affected-hosts.sh --running` lists each host whose running system
differs from `main` (with a lock: whose revision or secrets digest does), such as one that was offline at the last deploy, and each
host whose hourly install skips because of the release it runs, so run it
before you end a session that deployed. For a host that is behind, it lists the commits the host lacks. A
host that is behind only by commits that another session or the `update`
workflow pushed is left to its timer: report it and leave it. When Omer asked
for what such a commit brings to a host, such as a newer app, run `upgrade` on
that host, in any session, once the tip of `main` has a successful `validate`
run, unless `scripts/affected-hosts.sh --running` reports the host as `skips`:
the timer can be an hour away and can skip.

For each affected host, run this block from the main checkout as one
background task, with nothing after it. It makes the deploy worktree unless it
exists, prints the path of a new log as its only output, and deploys with its
output in that log:

```sh
d=$HOME/Desktop/workspace/worktrees/nixos-config/deploy-<short-sha>
[ -d "$d" ] || git worktree add -q --detach "$d" <sha>
logs=$(scratch-dir deploy) || exit 1
log=$(mktemp "$logs/<host>.XXXXXX") && echo "$log" && cd "$d" && { ./deploy.sh <host> switch > "$log" 2>&1; rc=$?; echo "exit $rc" >> "$log"; exit $rc; }
```

Each run gets its own log, because two agents can deploy the same commit to
the same host, and the second one exits 77 (see
[One deploy at a time](#one-deploy-at-a-time)). Every session shares `/tmp`,
so the logs sit in the session's own folder, which `scratch-dir deploy`
creates under `/tmp/agents/` and names after `CLAUDE_CODE_SESSION_ID` or
`CODEX_THREAD_ID`, and the session's cleanup removes only its own logs.
Without either variable `scratch-dir` exits 1 and the block stops before the
deploy. The task's exit code is the deploy's exit code; a command after the
block would replace it with its own.
The log's last line is `exit <code>` however the deploy ends, so
`wait-exit <log> <seconds>` ends on it. On success, the line before it
is `Deployment completed from release <release>.`

A shell that runs with the kernel's no-new-privileges flag set, such as an
OpenCode sandboxed agent session, cannot run this deploy: the flag blocks the
`sudo` call that arms the rollback timer, and the deploy exits 71 after the
build with nothing activated and the candidate release left for inspection.
Run the block from the user's systemd manager instead, which starts the
process without the flag: write the block into a script file, then wrap the
call as `systemd-run --user --unit=deploy-<short-sha> --wait --quiet <script> <log>`,
with a unit name unique per run.

The deploy ships everything on that commit, including other sessions' pushed
changes. Deploy a commit at or after the one that runs on the host. The running
commit is the `revision=` line of the release record whose `system=` line
matches `readlink -f /run/current-system` on the host (see
[Release records and cleanup](#release-records-and-cleanup)).
`git merge-base --is-ancestor <running> <sha>` exits 0 when your commit is at or
after it. A running release from another checkout that holds files the older commit lacks makes the
deploy exit 78 (see [Dirty trees and other checkouts](#dirty-trees-and-other-checkouts)).

Before you remove the worktree with `git worktree remove`, run
`git status --short` in it. The deploy copies the target's `flake.lock` into
the worktree, and a changed lock is lost with the worktree unless you commit it
on a branch.

### Skipped installs

A host that `--running` reports as `skips` runs a `test` deploy, a deploy from
a dirty tree, or a commit `main` lacks, and its hourly install skips while it
does ([Updater](workstations.md#updater)). Its DETAIL names the branch and the
commit. A deploy that another session made is that session's: report it and
leave it. End a deploy this session made after its change is on `main`: run
`upgrade` on the host, or deploy the pushed commit with the block in
[Deploy a change on main](#deploy-a-change-on-main), then
run `--running` again until the host prints `current`. In that block, set `d` to
the checkout that made the test deploy, with the pushed commit checked out:
when its commits were amended since, the deploy from another worktree exits
78. On devbox, when `main`
has a new kernel, `upgrade` outside the reboot window only sets the boot
default and the host keeps running the test deploy
([Deploy to a server](#deploy-to-a-server)), so use the block there.

## Upgrade a host to main

Every host installs the newest validated `main` by itself every hour with NixOS's
`system.autoUpgrade` ([Updater](workstations.md#updater)). Run `upgrade` on a host
to do it now. On devbox run it as root (`ssh root@devbox upgrade`), because
omer's sudo needs a password there. From devbox itself that SSH login is refused, so follow Sudo in
`~/.claude/reference/devbox.md`, or wait for the hourly install. `upgrade` starts `nixos-upgrade.service`, prints the unit's log while it
runs and exits with the run's status, or 1 when the run skipped or postponed
its activation, on every host. It refuses to start on battery. On devbox, a `main` that changes the kernel outside the night
window only becomes the boot default, and `upgrade` still exits 0
([Deploy to a server](#deploy-to-a-server)).

`nixos-rebuild` on every host refuses every action except `switch`, `boot` or
`test` with `--rollback`, `list-generations` and `--help`, and points to
`upgrade` (`nixosModules/upgrade.nix`). A plain `sudo nixos-rebuild switch` once built
the stale install copy in `/etc/nixos` on nixos-desktop and switched to it,
which removed users and services until a deploy of `main` brought them back.

## Deploy to a server

devbox installs `main` with the same `system.autoUpgrade` as the PCs
([Updater](workstations.md#updater)), and `oruc.autoUpgrade.reboot` adds a reboot.

**Why root.** A deploy from nixos-desktop or nixos-rog logs in as root over
Tailscale SSH, because omer's sudo needs a password on a server and a deploy
cannot type it. Passwordless sudo comes only with the `remoteAccess` feature
(`nixosModules/connectivity.nix`), which the schema allows on workstations only.
The `deployLogin` field of the host's machine record (`machines/schema.nix`)
names that user, and `deploy.sh` and `scripts/affected-hosts.sh` log in as it,
since the `devbox` alias in `~/.ssh/config` logs in as omer for the editors. So
the lock and the release records live under
`/root/.local/state/nixos-config-deploy/`, and `nixos-upgrade.service` checks
that lock (`DEPLOY_HOME` in `nixosModules/auto-upgrade.nix`). Run a deploy on
the box itself as root too (`sudo -i`); one as omer keeps its lock and records
in omer's home, where `nixos-upgrade.service` and
`scripts/affected-hosts.sh --running` do not look. On the host it runs on,
`--running` reads the records of `deployUser` in that host's machine record at
the evaluated commit (`deployLogin`, or the machine's user when `deployLogin` is
null), the user `nixos-upgrade.service` reads, through `sudo -n` when that is
not the caller. So run as omer on devbox, it prints devbox as `unreachable`,
because omer's sudo needs a password; run it there as root, or from
nixos-desktop or nixos-rog. It refuses a shallow checkout, because its ancestry
checks need the history of `main`.

**The reboot.** Devbox stages a system with a different kernel, initrd or kernel
modules as the boot default. The current system stays active. The hourly
installer records `awaiting-reboot` and exits successfully. After the reboot,
`nixos-upgrade-accept.service` checks the staged system before the next run,
and a failed check holds the host and makes the accepted system the boot
default again ([Updater](workstations.md#updater)). A later run whose `main`
builds the running, accepted system changes nothing (phase `unchanged`).
Another build takes the usual test activation and health checks before
committing boot entries. Before test activation the installer checks for the
work a switch would cut off: active factory scopes, user jobs, services in
transition and shutdown inhibitors. Once it finds none, it locks out new
managed starts and checks again. While it finds work or a managed start
holds the lock, it checks again every 2 seconds for up to a minute, without
locking out starts meanwhile. A maintenance hold or a pending reboot ends the
wait at once. Core activity (working agents, their shell commands and job
scopes) does not count, since a live switch leaves those programs running; the
Core check below guards a replacement of Core itself. A switch that restarts a service such a program
uses, such as rootless Docker or `vibe-proxy`, can still break the command
that uses it. Work that outlasts the minute, or a check that
keeps failing, defers activation before a transaction begins. Every live activation, on any host, also first runs the new system's
own Core check, the one its Home Manager activation runs before it writes
anything, as each user that has Core, and defers while one refuses. Only a running generation matching the boot default enters the
installed ledger. An unchanged commit can still require a reboot. Check
`/var/lib/nixos-upgrade/pending-system`.

**What a reboot cuts off.** Automatic and manual upgrades use
`scripts/reboot-decision.sh` after the build. The window runs from 03:00
until 07:00 Europe/Istanbul. Core work, blocked agents, unresolved holders,
active factory scopes, the agent of `update-fixer`, shell commands,
activating services, user jobs, shutdown inhibitors and failed probes defer
the reboot. The final check locks out managed starts and verifies the work,
window and boot generation again. Check `journalctl -u nixos-upgrade -g reboot-check` for the reason.

Each eligible date counts once in `postponed-nights`. After two nights the
host reports the episode through the install issue channel. Work continues
to defer reboot on every later night. Another pending generation keeps the
same episode. A new boot or a canceled update resets the count. The
migration hold in `/var/lib/nixos-upgrade/maintenance` survives reboot.

See [Limit switch](../pkgs/claude-tools/README.md#limit-switch) for
conversation recovery and [devbox.md](devbox.md) for factory recovery.

Limine counts no boot attempts, so a new kernel that does not boot leaves the
host down until someone opens the provider's console and picks the previous
entry from Limine's menu. On devbox, the SigNoz rule `devbox AWS certificate
expiring or missing` (Status Lantern `signoz/rules/devbox-certificate.json`)
alerts about 2 hours after the last certificate metric, which stops with the
host. [recovery.md](recovery.md#devbox) has the console path and when it may be used.

**Who sees a failure.** devbox has no desktop, so a failed run shows no popup.
It leaves `nixos-upgrade.service` failed, which `systemctl --failed` lists, and
starts `nixos-upgrade-failed.service`, which records the revision in
`/var/lib/nixos-upgrade/failed` when the same build step or check fails a
second time within six hours, or a boot check fails once. devbox exports
only metrics, so the unit's lines stay in its journal
(`journalctl -u nixos-upgrade`).

**The session check.** SSH can still answer while a switch broke the desktop.
The deploy user's running services form the session check of step 11 below,
such as the compositor, the shell and the keyring. The running system lists the
services to leave out in `/etc/nixos-config-deploy/session-ignore`, one shell
glob per line. They are long-running agents that a switch may restart and that
no deploy should undo. A host sets the list with `oruc.deploy.sessionIgnore`
(`nixosModules/deploy-host.nix`); a host without the option has no file and
leaves out nothing more. On devbox the list holds the long-running agents of
omer. A deploy of that host runs as root, whose session has none of them, so
the list matters only for a deploy as omer.

## What the deploy does

`switch` and `test` activate the candidate, check it, and roll back when a
check fails. `boot` builds the same way, then makes the build the system
profile and boot default. It activates nothing and has no rollback timer.

The deploy runs these steps in order:

1. It takes the deploy lock on the host. See
   [One deploy at a time](#one-deploy-at-a-time). Under the lock it refuses a
   host whose installers hold (exit 83): an interrupted install, a staged
   system that failed its boot check or has booted without one yet, or an
   unreadable record ([A held host](recovery.md#a-held-host)). `--recover`
   deploys over the hold. It copies the markers, and a staged system that has
   not passed its boot check, to
   `/var/lib/nixos-upgrade/recovered/` and removes them only once its own
   transaction is on disk, and it puts them back when the deploy ends without
   writing boot entries. It never overrides the lock, a running
   `nixos-upgrade.service` or `nixos-upgrade-accept.service`, or a pending
   rollback timer. Before the first record, it records the running system as
   accepted when the host has no accepted record yet, as the hourly install
   does.
2. Before it uploads anything, it checks the running release and the
   boot-default release. See [Dirty trees and other checkouts](#dirty-trees-and-other-checkouts).
3. It copies the source-controlled files to a new release, the candidate.
4. It stops before it changes anything when a rollback timer from an earlier
   run is still pending (exit 70).
5. It builds the candidate on the target. When the candidate has a secrets
   lock, the deploy first verifies the bundle that the lock names for the host
   and builds with it. A missing or damaged bundle ends the deploy (exit 88)
   ([Delivery](../secrets-snapshot/README.md#delivery)). When the build fails,
   the running system stays as it was, and the candidate release stays for
   inspection.
6. It prints dix's comparison of the running and the new system. A failed
   comparison does not stop the deploy.
7. In every action, it refuses a candidate whose secrets are not the ones its
   revision names (exit 86). With a secrets lock, the system and each
   specialisation, hidden names included, must carry `/etc/secrets-snapshot`
   with `kind=live`, this host and the digest the lock names for it. Without a
   lock none may carry the file. So a system with the public fixtures of CI
   (`kind=fixture`) never activates. It also refuses a system or
   specialisation it cannot check: an `etc` that is not a directory it can
   search, or a specialisation list it cannot read. The hourly install runs the
   same check before its trial ([Secrets](architecture.md#secrets)).
   Next, also in every action and in the hourly install, the keys that the host
   has now must open every sops file of the candidate and of its
   specialisations, and an existing `/var/lib/sops-nix/key.txt` must be a
   regular file that only root can read, with exactly one post-quantum key
   (exit 89). Nothing makes a missing key at this point, so a host that lost its
   identity keeps its running system, its boot default and its secrets.
   [When this check protects a host](recovery.md#when-the-key-check-protects-a-host)
   names the installs that run without it.
   Then, for `switch` and `boot`, on a host whose firmware enforces Secure Boot and
   whose running or boot-default system signs Limine, it refuses a candidate
   that does not sign it (exit 81). For `switch`, the deploy activates before
   it installs the boot loader, so the service that signs Limine again would
   already be gone. For `boot`, both copies would stay unsigned until that
   service runs at the shutdown ([Secure Boot](recovery.md#secure-boot)). A
   host with firmware variables whose `SecureBoot` variable cannot be read
   counts as enforcing.
8. It checks that the candidate's units hold no ordering cycle, which would
   stop the next boot before it reaches its targets (exit 80).
9. For `switch` and `boot`, before it changes the boot default, it checks that
   `/boot` is mounted (exit 79 otherwise).
10. For `switch` and `boot`, it checks the free space on the ESP. The ESP needs
    room for all kernels and initrds of the new generation and its
    specialisations together, plus 1 GiB. Each boot entry copies its kernel and
    initrd to the ESP before the installer removes old ones, so a nearly full ESP
    would fail halfway through. The deploy counts every distinct kernel and
    initrd of the candidate and its specialisations, even those already on the
    ESP. Every host has a 4 GiB ESP, and the 1 GiB left free covers a few more
    generations. Without that room, it exits 74 and does not touch the ESP, and
    nothing on the target has changed.
11. For `switch` and `test`, when the deploy user is logged in, it records that
    user's running services, because SSH can still answer while the switch broke
    the desktop. The session is the compositor, the shell and the keyring. The
    list leaves out these services, which come and go on their own:
    - services that a timer, socket or path started
    - apps that a launcher or autostart started (`app-*`)
    - `systemd-run` jobs (`run-*`)
    - transient D-Bus services (`dbus-*`)
    - services that the running system lists for this check, such as
      long-running agents that a switch may restart
      ([The session check](#deploy-to-a-server))

    When the deploy cannot list the services, it stops before it arms the
    rollback timer.
12. For `switch` and `boot`, it records the deploy in the target's installer
    state as an install transaction, through the candidate's
    `/etc/nixos-config-deploy/upgrade-lifecycle`, so a power cut leaves the
    same hold an interrupted hourly install leaves. A candidate without that
    file, built before the accepted record existed, skips this step and the
    records of steps 15 and 17. Then it arms the rollback timer for 420
    seconds (exit 71 when it cannot).
13. It activates the candidate with `switch-to-configuration test` in a system
    service, so an SSH drop cannot interrupt the activation.
14. It opens fresh SSH logins and checks that `sshd` and `tailscaled` are
    active.
15. Twenty seconds after the SSH check, it checks the recorded user services.
    Then it checks that the candidate keeps every capability of the accepted
    system ([Updater](workstations.md#updater)), such as SSH or a unit that
    ran. The next list says what happens when a check fails.
16. It stops the rollback timer. It first takes the lock again when the
    connection that held it dropped, and the stop itself first checks on the
    target that this deploy holds the lock ([One deploy at a
    time](#one-deploy-at-a-time)).
17. For `switch` and `boot`, it makes the checked build the system profile and
    boot default in a system service, `deploy-boot`, so an SSH drop cannot
    interrupt the install. It does not build or activate the build again.
    When the candidate names boot loaders that must be signed
    (`oruc.deploy.signedBootLoaders`, which a `secureBoot` host sets to its
    two copies of Limine), the same service then checks each with
    `sbverify`. The same service records the build as the accepted system
    when it runs and its boot files match the booted ones, and otherwise as
    pending, so `nixos-upgrade-accept.service` checks it after the next boot.
    A `boot` deploy always records pending, because its build has not run a
    boot yet. `test` changes no record. The service refuses (exit 85) unless
    the deploy still owns the target's install transaction, the target
    recorded the rollback timer as stopped and nothing holds the host. Every
    write to the records, by either installer or the boot check, holds
    `/var/lib/nixos-upgrade/lifecycle.lock`; activation runs outside it, and
    a boot check that activation starts during an install or deploy of the
    same boot writes nothing. A Limine install whose output
    reports an error or a failed sync, or whose `limine bios-install` fails
    (`nixosModules/bootloader.nix` makes its failure print an error), counts as a write with an unknown
    result (exit 82): the deploy restores nothing and the host holds.
18. After the whole deploy succeeds, it updates `current` and copies the
    target's `flake.lock` into this repository. Then it prints
    `Deployment completed from release <release>.`

A host that deploys itself (the host name given is its own) runs every step
locally. It checks the two units without an SSH login.

Activation starts a new system service but leaves running user services as
they were. A user service that looks for a system service only when it starts
misses one that the deploy added. Plasma's powerdevil finds
power-profiles-daemon this way, so after a deploy that first enables the
daemon, the battery applet shows "Power Profile: Not available" until
`systemctl --user restart plasma-powerdevil.service`. This command lists the
profiles the applet shows:

```sh
busctl --user call org.kde.Solid.PowerManagement /org/kde/Solid/PowerManagement/Actions/PowerProfile org.kde.Solid.PowerManagement.Actions.PowerProfile profileChoices
```

When a step after the build fails, the deploy acts as follows:

- **A user service fails the step 15 check.** One of them failed or waits to
  restart, or the deploy cannot query them. The deploy restores the previous
  system at once and exits 75. This check catches a switch that breaks the
  desktop shell or compositor while SSH still answers. It does not catch a
  service that its `ORUC_SHELL` condition keeps from starting; see the
  grey-screen paragraph under [Deploy](#deploy).
- **A required check, or a capability of the accepted system, fails on the
  candidate.** The required checks are the access units, SSH on loopback where
  sshd runs and the network, whatever the accepted record names. The deploy
  restores the previous system at once and exits 84.
- **Activation fails.** The deploy restores the previous system at once. A
  unit that fails during activation (`switch-to-configuration` exit 4) counts
  as a failed activation.
- **The SSH connection drops during activation.** The deploy reconnects and
  polls for the exit status that the activation unit records in
  `/run/deploy-activate.status`, until 180 seconds after it started the
  activation. It takes the result only from that recorded status, never from
  the exit code of the SSH session, because a Tailscale SSH session that a
  `tailscaled` restart hangs up can end with exit status 1, the code of a
  failed activation. It restores the previous system at once when the status
  is not 0 or the unit ended without one. When no status arrives in time, the
  deploy exits 1 and the rollback timer restores the previous system, at most
  420 seconds after the deploy armed it.
- **The restore fails.** The deploy restores the previous system by starting
  `deploy-rollback.service`, the unit the rollback timer runs, which records
  its exit status in `/run/deploy-rollback.status`. The deploy reads that
  status over fresh logins, until 180 seconds after the start, not the exit
  code of the SSH session. When the status is not 0, or no status arrives, the
  deploy prints `THE ROLLBACK FAILED` with the result, leaves the rollback
  timer armed, and the timer repeats the restore at its deadline. The boot
  default did not change, so a reboot also restores the previous system.
  After a restore with status 0, the deploy stops the timer and checks that
  the target runs the previous system and the timer reads `inactive`. It
  names the running system when that differs, and asks for a stop of
  `deploy-rollback.timer` by hand when the timer still reads `active` or its
  state cannot be read.
- **The stop of the rollback timer after a confirmed switch fails.** The
  deploy reads the running system, the timer state, and the status the
  rollback unit recorded for this release, over fresh logins. Only the
  candidate, an `inactive` timer and no recorded status count as stopped, so a
  timer that fired and left a failed restore exits 72. When the timer still
  reads `active` with no recorded status, the deploy says that the timer
  stays armed and the candidate keeps running, exits with the status of the
  stop, and does not make the candidate the boot default. When the state
  cannot be read within 180 seconds, the deploy says the timer may still be
  armed and does not make the candidate the boot default.
- **The target stops answering.** The rollback timer restores the previous
  system after 420 seconds. It needs no command from the machine that runs the
  deploy.
- **Installing the boot entries fails**, or a boot loader that the candidate
  names as signed does not verify after the install. The deploy tries to set
  the profile and boot entries back to the previous generation. After
  `switch` it also restores the previously running system. Exit 73 means
  these steps succeeded. Exit 82 means the result is uncertain: a restore
  failed, or the install or its check reported an error before any restore. On a `secureBoot` host, check both
  copies of Limine before a reboot ([Secure Boot](recovery.md#secure-boot)).
- **The boot entry install returns no result**, for example because the SSH
  connection dropped. The deploy reconnects and polls for the exit status that
  the install unit records in `/run/deploy-boot.status`, until 300 seconds
  after it started the install. When no status arrives in time, or the unit ended without one, it
  asks the target's lifecycle what became of the release. The lifecycle
  records the owner and outcome of each transaction it ends: a release that
  committed completes the deploy as usual, and one that ended without
  committing exits 73. A commit whose `committing` marker is still there,
  because the cut fell between the two, counts as unknown, and that marker
  already holds the host. When the target cannot tell, the deploy exits 76 and
  records a hold, because the profile and boot entries may name either
  system. When a later deploy or install superseded the release, that run
  decides, and this one exits 76 without a hold. Check the running system. No rollback timer is armed, and `journalctl -u deploy-boot.service` on the target shows how far
  the install got.

For `switch`, the candidate becomes the boot default only after it passes the
SSH check and the user-service check.

The deploy checks only what it can see: the build, activation, SSH, Tailscale
and the running user services. It does not roll back a program that starts but
misbehaves.

## Exit codes

The table lists every code from 64 to 99 that `deploy.sh` sets.
`nix fmt` runs `scripts/check-exit-codes.sh`, which fails when the table and the
scripts differ. A failed activation returns the exit status of
`switch-to-configuration`, such as 4. Other failures exit with other codes,
such as 1.

| Code | Cause | State of the target |
| --- | --- | --- |
| 64 | The command line is wrong: an unknown option, a wrong number of arguments, an invalid host name or an invalid action. | Unchanged. |
| 65 | The Git tree is dirty, and the command has no `--allow-dirty`. | Unchanged. |
| 70 | A rollback timer from an earlier deploy is still pending. | System unchanged; the candidate release stays. |
| 71 | The deploy could not arm the rollback timer. | Nothing activated. |
| 72 | The rollback ran before the deploy stopped the rollback timer. | The rollback timer's restore ran; `/run/deploy-rollback.status` holds its status. Boot default unchanged. |
| 73 | The boot entry installation or signature check failed. | Previous default restored. After `switch`, previous running system restored too. |
| 74 | The ESP lacks room for the new kernels and initrds plus 1 GiB. | ESP untouched. |
| 75 | A recorded user service failed, waits to restart, or could not be queried. | Previous system restored, unless the output says `THE ROLLBACK FAILED`. |
| 76 | The boot entry install reported no result, after a dropped connection or a unit that ended without one, and the target could not tell its outcome. | Unknown: the system profile and boot default point at the candidate or the previous system. Verify the running system. No rollback timer is armed. |
| 77 | Another deploy holds the lock on the host or its `deploy-activate.service` or `deploy-boot.service` still runs there (or their state cannot be read), `nixos-upgrade.service` is installing main there, or `nixos-upgrade-accept.service` is checking the boot. `--recover` waits for each of them too. | Unchanged, or, when the lock was lost during activation, the candidate until the rollback timer restores the previous system, at most 420 seconds after the deploy armed it. |
| 78 | A running or boot-default release holds files that this checkout lacks. | Unchanged. |
| 79 | `/boot` is not mounted. | Unchanged. |
| 80 | The candidate's units hold an ordering cycle, so the next boot would not finish. | Unchanged. |
| 81 | The firmware enforces Secure Boot, the running or boot-default system signs Limine, and the candidate does not. | Unchanged. |
| 82 | The boot entries or the records are in an uncertain state: the boot loader install or its check reported an error, which can happen before any restore, a restore after a boot entry failure failed or left the loader on another system, or a record could not be written or removed. | Check the active system, profile and boot entries before rebooting. Both installers hold until `--recover`, except after a deploy of a candidate without `/etc/nixos-config-deploy/upgrade-lifecycle`, which records no hold, except where another deploy or install took over the transaction during the restore, where that run decides, and except when only the final sync of the state directory failed, after the transaction and the `committing` marker were removed. |
| 83 | The host's installers hold: an interrupted install, a staged system that failed or has not yet passed its boot check, or an unreadable record. The output names the hold; `--recover` deploys over it ([A held host](recovery.md#a-held-host)). | Unchanged. |
| 84 | After activation, a required check (access units, SSH, network) or a capability that the accepted system had fails on the candidate. | Previous system restored, unless the output says `THE ROLLBACK FAILED`. |
| 85 | The boot entry install refused to start: this deploy no longer owns the target's install transaction (another deploy took it, or this deploy's rollback already ran and ended it), the target rebooted since the transaction began, the target does not record its rollback timer as stopped, or the host holds. | The boot entries are unchanged. The candidate runs until a rollback timer that is still armed restores the previous system; the timer may already have restored it and ended the transaction. Both installers hold until `--recover`, unless another deploy took over the transaction or the rollback ended it; then that run decides. |
| 86 | The `/etc/secrets-snapshot` of the candidate or of one of its specialisations does not match the secrets lock of the candidate: it is missing or names another host, digest or kind, or it exists although there is no lock. Or the candidate or a specialisation cannot be checked. | Unchanged. |
| 87 | The new system's Core check refuses activation because settings are invalid or specify a custom socket, a session holds work, or the check cannot inspect a session or account. A `boot` deploy does not run it. | Unchanged. |
| 88 | The candidate has a secrets lock, and the bundle it names for the host is not delivered, damaged or cannot be staged. The output says which. | Unchanged; the candidate release stays. |
| 89 | The keys the host has now do not open every sops file that the candidate or a specialisation installs, the host's age identity is not a regular file that only root can read with exactly one post-quantum key, or the candidate installs secrets without that check. The output names the file and the reason ([A host that lost its age identity](recovery.md#a-host-that-lost-its-age-identity)). | Unchanged; the candidate release stays. |

## Test deploy.sh in a VM

The flake check `deploy-script` (`ci/deploy-script.nix`) runs `deploy.sh` in
a NixOS VM test, as a user with sudo who deploys to the VM itself, the way
`./deploy.sh nixos-rog test` runs on nixos-rog. Run it locally. A usable
`/dev/kvm` accelerates the VM. Without it QEMU can use slower software
emulation. Nix must advertise the `kvm` system feature to schedule this
test even when QEMU uses emulation.

```sh
scripts/build.sh .#checks.x86_64-linux.deploy-script
```

`ci/gate.sh` runs it before a push that changes a path in
`ci/lifecycle-paths.txt` or has no merge base to compare with, as in the copy
that `scripts/check.sh` makes, and the `validate` workflow runs it on GitHub for a
commit that changes one since the newest successful `validate` run of the same
branch. It also runs when no such run exists, when the compared commit cannot
be fetched, or when the list of earlier runs is unavailable. Standard hosted
Linux runners need a udev rule before the Nix builders can open `/dev/kvm`; the
`deploy-vm` job sets the `enable_kvm` input of `cachix/install-nix-action`, which adds it.
The same job runs the `gastrodili-web` checks under the same rule with their own
list of paths, `ci/gastrodili-web-paths.txt` ([Tests](gastrodili-web.md#tests)).

Limine installs to a separate ESP on `/dev/vdb`, while the VM boots its kernel
directly, and the VM's specialisations are the candidates; each phase of
`ci/deploy-script/test.py` commits a `flake.nix` whose system is one of them
and checks the exit code, the running system and the boot default. The phases
cover a good switch, the lock, a pending rollback timer, an ordering cycle,
a fixture and a live system of the secrets snapshot layout on a revision
without a lock, each of which every action and the hourly install refuse,
the rollback after a failed activation or a broken user service, a restore
that fails, `oruc.deploy.sessionIgnore`, a failed boot entry install, an
install that leaves a boot loader unsigned, a checkout that would drop a file
of the running release, and a deploy that loses its wait for a working activation,
which it then reads from the recorded status. In that last phase, the
`client-ender` unit of the candidate ends the `systemd-run` clients, and the
test reads from its journal that it ended at least one. The `restorefail`
phase breaks `sshd` and makes the restore exit 4, and checks that the deploy
prints `THE ROLLBACK FAILED` and leaves the rollback timer armed; the
transaction it leaves then refuses a deploy (exit 83) and the hourly install,
until `--recover` deploys over it. Further phases stop a session service on
purpose, remove one, and run the hourly install with no user manager, and
check what a `test`, `boot` and failed `switch` deploy record, that a deploy
records the running system as accepted on a host without the record, and that
a deploy that does not own the transaction writes no boot entry (exit 85). Every
install in the VM signs Limine with a key that the test makes, and the
`unsigned` candidate drops that step.

Four more checks in `ci/upgrade-accept.nix` boot a VM from a disk image with
its own boot loader, so a reboot and a power cut (the VM killed and started
again) reach the boot entries the installers wrote. The `deploy-vm` job of
the `validate` workflow runs all of them and `fresh-install`, one job each,
under the same rule as `deploy-script`; `ci/gate.sh` runs only `deploy-script` before a
push:

- `upgrade-boot-check` (Limine) shows that Limine boots the system installed
  last, stages a system without `sshd` while `main` moves on, and checks the
  hold, the fallback boot default, the night reboot into it and that it
  happens once, a fallback that differs only in userspace, `--recover` by both
  installers, a `--recover` that fails and keeps the hold, a `deploy.sh
  --recover` that waits for a running boot check, a fallback that fails too,
  `upgrade` when `main` is already accepted, a run with nothing to install,
  and a boot check that has not run.
- `upgrade-power-cut` (Limine) cuts the power during the live trial, during
  the boot entry install and during the fallback's boot entry install, and
  checks that the host holds and that no record names a system it did not
  check.
- `upgrade-boot-counting` (systemd-boot, as on nixos-latitude) checks that a
  passed boot marks its entry good, that a boot whose check first finds no
  evidence is marked good once a later check passes, that a boot without a
  route is marked good on its local checks and stays staged until the network
  passes, that a failed one makes the loader fall back, and that an entry that never reaches userspace falls
  back after its two tries. It also keeps the accepted generation in the menu
  below six newer generations, and cuts the power at each step between a boot
  entry install and the accepted record.
- `upgrade-secrets` (Limine) runs a host with sops-nix and synthetic keys
  through a secrets lock: `scripts/deliver-secrets.sh`; the first snapshot by
  the hourly install once a late bundle arrives; a missing, damaged and
  wrong-host bundle in both installers; a stock `nixos-rebuild switch` and
  `boot`; a second snapshot installed by an unattended run; an install that
  loses power and its recovery without the inbox; a boot check that falls back
  to the earlier snapshot; and an offline start and rollback.

`fresh-install` (`ci/fresh-install.nix`) follows
[install-nixos-latitude.md](install-nixos-latitude.md) on an empty disk, from
the unpacked archive of a commit, with a host key and a delivered bundle, and
boots the result.

```sh
scripts/build.sh .#checks.x86_64-linux.upgrade-boot-check
```

The check does not cover a deploy over SSH, a real SSH disconnect, a boot
entry install that reports no result (exit 76), exits 71, 72, 74, 79 and 81,
the `deployLogin` lookup, or dix. Exit 81 needs a firmware that enforces
Secure Boot, which the VM lacks. Prove it on nixos-desktop from a worktree
with a commit that is never pushed: set `secureBoot = false` in its record and
add two services that are each ordered `after` the other. `./deploy.sh
nixos-desktop boot` and `switch` then exit 81, and `test` exits 80. A guard
that does not fire stops at the ordering-cycle check (exit 80), so no run
changes the host. No run covers a `SecureBoot` variable that cannot be read.
Nix caches a pass until the test, `deploy.sh`, `nixosModules/deploy-host.nix`
or the nixpkgs input changes, and `ci/checks.sh` only checks that the flake
still names it.

## One deploy at a time

Only one deploy runs on a host at a time. A second deploy exits 77 and names
the deploy that holds the lock.

The target's shell takes the lock with `flock` on `deploy.lock` in
`~/.local/state/nixos-config-deploy/` and holds it while it reads the deploy's
open pipe. The lock goes when that deploy exits or loses its connection.
Keepalives on both ends close a dead connection. The deploy's `ssh` probes every
10 seconds and ends the connection after 3 missed probes, 30 seconds. The
target's sshd (`nixosModules/ssh.nix`) probes every 15 seconds and ends it after
3 missed probes, 45 seconds. The target's end frees the lock, so the lock is
free within about 45 seconds.

When a deploy finds its own lock dropped before activation, another deploy may
have run since. It does these steps:

1. It takes the lock again.
2. It repeats the release check in
   [Dirty trees and other checkouts](#dirty-trees-and-other-checkouts).
3. It reads the running system again, because the rollback must restore that
   one.

It exits 77 if another deploy holds the lock by then, or 70 if another deploy
left a rollback timer. When the lock still names this deploy, the target has
not yet ended the dropped connection, so the deploy tries again every 5 seconds
for up to 50 seconds before it exits 77.

During activation, the pending rollback timer keeps other deploys out. A
`tailscaled` restart can end every SSH connection to the host, the lock's
included, so the deploy takes the lock again after activation when its
connection ended. The stop of the rollback timer then checks on the target that
the lock is held and names this deploy. A Tailscale SSH session can end on the
target while the deploy's `ssh` waits up to 30 seconds to notice, so when the
check finds the lock free, the deploy waits up to 40 seconds for that
connection to end, takes the lock again, and repeats the stop once. When another deploy holds the lock, the
deploy exits 77; when it cannot take the lock, it exits 1. In both cases it
leaves the rollback timer armed and the candidate running, and the timer
restores the previous system at most 420 seconds after the deploy armed it.

The check and the stop run in one login, but the boot entry install and the
`current` update after them run in later logins. When the lock drops between
the stop and those steps, another deploy can take it and activate while this
deploy installs its boot entries.

## Dirty trees and other checkouts

The deploy refuses a dirty Git tree. When that state is intentional, first
review every local change. Then use the single escape hatch for a dirty
deploy:

```sh
./deploy.sh --allow-dirty nixos-latitude test
```

A dirty deploy includes modified tracked files and untracked files that Git
does not ignore. The deploy never copies ignored files.

Before it uploads anything, the deploy checks two releases on the host. One is
the release that runs, and one is the release that is the boot default. The
deploy exits 78 when one of them meets both of these conditions:

- It came from another checkout.
- It holds a version of a file that is neither in the candidate nor anywhere
  in this checkout's history.

The deploy then prints that release's record and the files the deploy would
drop. A squash-merged branch passes when the version it deployed is the version
that merged, because the merge puts that version in `main`'s history. A clean
release of an earlier commit of the branch also passes once its PR merged:
GitHub must list the release's commit in a merged PR, and that PR's merge
commit must be in this checkout's history. Without GitHub, such a release
makes the deploy exit 78. The check compares the candidate files first and
reads Git history only for files that differ.

A system with no release record, such as one built by hand, is reported and not
checked, and so is a release whose `.blobs` file has a line without a blob.
`--replace` skips the check.

The last line says how to continue. It compares this checkout with its local
`origin/main`, so run `git fetch` first when the clone may be old:

- When the checkout shares no history with `origin/main`, the repository's
  history was likely rewritten. A checkout with no work of its own continues
  after `git fetch origin && git reset --hard origin/main`.
- When the checkout is behind `origin/main`, it continues after `git pull`.
- Otherwise merge the work into this checkout. Or, after the owner of that
  work agrees, rerun with `--replace`, as in
  `./deploy.sh --replace nixos-rog test`.

`--replace` drops the other checkout's work from the host, so it is wrong for
a checkout that is only out of date.

## Release records and cleanup

Each release has a record beside it,
`~/.local/state/nixos-config-deploy/releases/<release>.source`. The record
names these facts:

- the machine and checkout the release came from
- the branch and the commit
- whether the tree was dirty
- the action
- the start time
- `CLAUDE_CONFIG_DIR`, when an agent deployed it

Once the deploy's own activation succeeded and the candidate runs, the
activation unit on the target adds it as a `system=` line, and a boot entry
install adds it inside the target's transaction before that settles; a
record that is missing, lacks one of its revision, dirty flag, action and
branch or holds one twice, or cannot be written fails the activation or holds
the host, and the promotion refuses it too rather than write it again. So the hourly install finds a dirty
or test deploy by it even when the deploy loses its connection before the
promotion. A build or a failed activation adds nothing, so a deploy that
builds the system another release runs and fails or stops before it
activates leaves that release as the one that runs.

The hourly install takes the record that named the running system last, its
own `/var/lib/nixos-upgrade/installed` included. Each naming takes the next
number of the host's sequence, `/var/lib/nixos-upgrade/sequence`, under the
lifecycle lock, and writes it as the record's `sequence=` line, so a clock
change cannot reorder two records. A record from before the sequence orders
by modification time, before every numbered one, and a record that names the
system already keeps its number. A test deploy's record counts only in the
boot it ran in, its `boot_id=` line, and a release whose rollback restored
the previous system gets a `retired=1` line and names nothing after it. The
rollback writes it only once the previous system runs again, and a write that
fails keeps the transaction, so the host holds. An activation that starts
after the rollback timer already restored the previous system and retired the
record, such as one delayed by a machine that suspended in between, names the
candidate in that retired record, so the hourly install may replace that
candidate later. To
see who deployed what a host runs, read the record with the highest
`sequence=` whose `system=` line matches `readlink -f /run/current-system`.

A release that built also has `<release>.blobs` beside its record. It lists
the Git blob of every uploaded file, the one `git add` would store, so a
symbolic link gets the blob that holds its link text. A path with a tab, a
newline, `"` or `\` appears quoted, as `git ls-files` prints it. The deploy
uses it to find files that a new deploy would drop.

Release cleanup is explicit. This command deletes old releases:

```sh
./deploy.sh nixos-latitude prune
```

The command keeps the five newest releases. It always keeps the release
that `current` selects, and the releases whose records match the running
system or the boot default. It prints every older release it will delete.
Then it deletes those releases with their records and `.blobs` files.

## When a deploy fails

When the rebuild, the activation or a check after the upload fails, the failed
release stays on the target. The local `flake.lock` does not change. A build that
succeeds and then rolls back changes nothing locally. The `current` symlink
still points to the last successful release.

After a successful deploy changes `flake.lock`, commit that change before the
next clean deploy.

When a rebuild fails, do these steps:

1. Read the complete output of the rebuild. The failure message names the
   candidate release that stays on the target for read-only investigation.
2. Fix the source in this checkout. When you also try a fix with a rebuild on
   the target, apply the same fix here.
3. Run `scripts/check.sh` again.
4. Run the same deploy command again. For example, rerun the `test` action,
   which does not persist:

   ```sh
   ./deploy.sh nixos-latitude test
   ```

   The deploy prints `Deployment completed from release <release>.`
