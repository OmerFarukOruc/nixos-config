# Update inputs, apps and the kernel

- [Update by hand](#update-by-hand)
- [The kernel](#the-kernel)
- [Other inputs](#other-inputs)
- [Release tags](#release-tags)
- [Spotify and Spicetify](#spotify-and-spicetify)
- [Apps](#apps)
- [Workflow actions](#workflow-actions)
- [Canary](#canary)

The `update` workflow (`.github/workflows/update.yml`) runs on GitHub every
2 hours in two jobs. The `move` job runs `ci/update.sh move`: the two steps of
[Update by hand](#update-by-hand), apps and then inputs, a commit for each
move, and `ci/gate.sh --no-private-scan` on it (the pre-push gate without the
private-value scan, whose values the runner lacks). The moves run the code of
the moved inputs, so this job's GitHub token can only read, its checkout keeps
no credentials, and it gets no API key. It hands the commits that pass and its
warnings to the `publish` job as an artifact. The `publish` job runs
`ci/update.sh publish`, which runs no code of the moved inputs: it accepts
at most two commits in a line on top of the `main` the move started from,
each of which only edits or deletes files under `pkgs/`, `flake.nix`,
`flake.lock` or `devenv.lock` and keeps their file modes, pushes them to
`main` and updates the issues. The split keeps the write token and the API
key away from the code of the moved inputs. It does not bound what a move
writes into those files, because a real move rewrites lock files and
`package-lock.json` files whole, so a compromised move still decides the
content of `main` that the hosts install. `ci/update.sh` without an argument
runs `move` and then `publish` in one checkout, which is for a scratch clone
only. A move that fails a step stays out and turns the run red, and
so does a warning that every input stays where it is (llm-agents still moves
by its own check). The run then opens the
issue `update: a move stays out of main` with the label `update-stalled`, or
comments on the open one when the failure differs, and a run in which every
move passes its checks closes it. A warning that one app or input stays where
it is, such as an app that does not build, nixpkgs held back, a patch that no
longer applies or an input after whose move a host does not evaluate, leaves
the run green: the run opens the issue
`update: <item> stays where it is` with the label `update-held`, comments on it
when the warning or the item's version on `main` changes, such as after a new
upstream revision, and closes it once a run pushes a move of that item. A run also
closes it when `main` holds the item at another version than when the run held
it back, as after a fix that `update-fixer` pushed, and the run prints no
warning about the item. The first line of the issue and of each comment on the
warning names that version as `at=`: the start of an input's revision, the
version in an app's file, or the start of `devenv.lock`'s blob ID. A missing
warning alone leaves the issue open. So does a run whose apps or inputs could
not be prepared, and, for an input, a run in which every input stays where it
is, because that run does not check the patches. On devbox, `update-fixer.timer` starts an agent that
fixes the patch of a `patch` issue, or the Nix code that reads the input of
an `eval` issue, and `update-fixer` checks and lands the fix
([Update fixer](devbox.md#update-fixer)). When the run opens a new
`patch` or `eval` issue, `ci/triage.sh` first runs a read-only Claude Code
session on Opus 5.6, with at most $2 and 8 minutes, on the warning, a copy of
the pushed commit and the input's old and new upstream source, and the issue
gets its verdict as a `## Triage` section, a hint the fixing agent checks
before it acts on it. A later warning on the same issue gets no triage, and a
run triages at most 2 issues, so the triages, each bounded to 15 minutes, end
inside the 40 minutes of `publish` and cost at most $4 a run. The session can
only read those folders: it runs with the `Read`, `Grep` and `Glob` tools,
without the runner's environment and its GitHub token, and its answer passes a
JSON schema before it reaches the issue. It pays with the `ANTHROPIC_API_KEY`
secret of the GitHub environment `update-triage`, which only `main` may use,
so `gh workflow run update.yml` runs from `main`. Only the `publish` job
gets the key. Its step replaces itself with `ci/update.sh`, which starts itself
again without the variable and keeps the key on a file descriptor;
`ci/triage.sh` builds Claude Code from the checkout of the `main` the move
started from, not from the pushed commit, without the GitHub token in its
environment, and writes the key to a 0600 file only for the Claude session.
The `publish` checkout keeps no credentials, and only the push gets the token,
in its own environment. Without the secret, the issue opens
without the section and the run leaves a notice; when the session fails, a
warning, and the issue keeps no triage. The warning that llm-agents waits for
cache.numtide.com opens none, because it clears by itself. The run assigns each
issue to the repository's owner, because the owner does not watch the
repository and GitHub notifies an assignee anyway; GitHub also emails each
failed run. When `main` moves during the run, the run pushes nothing and
leaves the issues as they are, and the next run, 2 hours later, moves the apps
and inputs again from the new `main`. The summary of `move` lists the moves
and the warnings, and the summary of `publish` the push.
`gh workflow run update.yml` starts it now. It builds no host's
system. Besides each host's unit files and the theme checks, it builds the
`patches` check (`ci/patches.nix`), which unpacks each package that this
repository patches and applies its patches, and builds each package whose
overlay edits it after the build (GE-Proton's `proton` script), so a move
after which an edit no longer applies stays out. `prepare-update.sh inputs`
builds the same check before the gate does, so when a patch no longer applies,
only the input that holds the patched source stays where it is
([Update by hand](#update-by-hand), step 2). The gate also builds the
`secrets-toolchain` and `hybrid-secrets` checks ([Check before you deploy](deploy.md#check-before-you-deploy)),
and, when `flake.lock` moves, the `secrets-fixture` VM test, for which the
`move` job opens `/dev/kvm` ([Secrets](architecture.md#secrets)).
`prepare-update.sh` runs none of them and holds nothing back for them. A
nixpkgs move that fails `secrets-fixture`, such as one after which a system
no longer activates or boots through the programs that the fixture module
replaces, or a nixpkgs or `sops-nix` move
that fails the other two, such as one that brings an `age` older
than 1.4.0, a `sops`, `secretspec` or `sops-install-secrets` that no longer
reads hybrid keys, or a gitleaks that no longer catches a hybrid identity,
fails the gate, so the
whole inputs move stays out of `main` and the run opens or comments on
`update: a move stays out of main`. Pin the tool or fix the check by hand
before inputs move again. Any other move that evaluates but fails to build
reaches the hosts, which keep their system, try it once more at the next
hourly run, then show "Update failed" and open a GitHub issue
([Failures and notifications](workstations.md#failures-and-notifications)).
Each host tries the new `main` at its next hourly run.

`move-inputs.sh` and `update-release-tags.sh` run `nix flake update`, and
`update-app.sh` runs `nix hash convert` for the APT packages Grok Bot, the
Grok Build desktop app, Amp desktop and Brave Origin (only Brave Origin's index
is signed, and it checks that with `gpgv` through Nix), for the release-pointer packages
Claude Code and the Grok Build CLI and for Linear's local coding worker, whose
channel it checks with `openssl`; npm and `prefetch-npm-deps` through Nix
for the packages with an npm wrapper folder; and `nix flake prefetch` and a build for the apps
with a GitHub release source. Run those scripts in a
checkout on nixos-desktop or nixos-rog, which have Nix, `gh` and `jq`.
`update-app.sh antigravity-hub`, `update-app.sh openchamber` and
`update-app.sh impeccable` need no Nix. `scripts/prepare-update.sh` runs all
three scripts, and `devenv update` for `devenv.lock`
([Update by hand](#update-by-hand)).

Each script changes files in that checkout and commits nothing. Commit the
change and push it to `main` as [AGENTS.md](../AGENTS.md) describes, then
deploy as [deploy.md](deploy.md#deploy-a-change-on-main) describes.

## Update by hand

The `update` workflow runs these steps every 2 hours. Run them by hand when a move is
needed now, on nixos-desktop or nixos-rog, in a worktree on a branch from a
freshly fetched `origin/main`:

1. Move the apps. The script moves each app in `pkgs/` with `update-app.sh`
   and keeps a move only when the app builds on its own. It writes the commit
   body, one `- APP: VERSION` line per moved app, to the file named last, and
   commits nothing:

   ```sh
   scripts/prepare-update.sh apps nixos-rog /tmp/apps-changes
   if test -s /tmp/apps-changes; then
     git add -u -- pkgs
     printf '%s\n\n' 'chore(pkgs): update apps to their newest releases' | cat - /tmp/apps-changes | git commit -F - -- pkgs
   fi
   git status --short
   ```

2. Move the inputs. The script moves every input that the table below does
   not name with `move-inputs.sh`, and the inputs in the table by the rules
   there. When a host's system no longer evaluates after those moves, nixpkgs
   stays where it is. When that is not enough, the script searches the moved
   inputs for each input whose move alone from `main`'s lock fails, does not
   fetch, or leaves a host that does not evaluate: it moves half of them from
   `main`'s lock, evaluates every host, and searches each half that fails
   again, so one such input among 16 moved inputs costs about 8 evaluations of
   every host. It holds back each input it finds and moves the others again.
   When the hosts still do not evaluate, every input except llm-agents stays
   where it is. Then it
   builds the `patches` check. When a patch, or a `--replace-fail` edit of a
   patch phase, no longer applies, the input that holds the patched source
   stays where it is. For a source that no moved input holds, such as a
   package's download, each moved input stays where it is whose return to
   `main`'s lock changes the attributes the check unpacks and patches with
   (`ci/patch-attrs.nix`): nixpkgs for most packages, nix-cachyos-kernel for
   the NVIDIA driver that its own nixpkgs builds. A store path in a phase
   script counts only when it is a flake input, so a nixpkgs move that rebuilds
   a tool the script calls does not hold nixpkgs. The script evaluates the
   check once per moved input, with that input's part of `main`'s lock put
   back; an input whose evaluation fails that way prints a warning and is not
   held for the patch. The other inputs move again from `main`'s lock
   without the held ones, and the check runs again.
   After such a hold the hosts are evaluated again, and when that fails, every
   input except llm-agents stays where it is. A skill patch must apply without fuzz (`-F0` in
   `home-manager/modules/agent-skills/default.nix`), so a patch whose context
   changed upstream stays out as well. An app
   with a `passthru.depsBun` line moves again, because its dependency hash
   follows nixpkgs' bun. When something moved, it also moves `devenv.lock`
   with `devenv update`, while the dev shell of `devenv.nix` still builds with
   it:

   ```sh
   scripts/prepare-update.sh inputs nixos-rog /tmp/inputs-changes
   if test -s /tmp/inputs-changes; then
     git add -u -- flake.nix flake.lock devenv.lock pkgs
     printf '%s\n\n' 'chore(flake): update inputs to their newest releases' | cat - /tmp/inputs-changes | git commit -F - -- flake.nix flake.lock devenv.lock pkgs
   fi
   git status --short
   ```

   An empty changes file means nothing moved, so the block makes no commit.
   After each block, `git status --short` must print nothing. A file it lists
   changed outside the commit, so the build in step 3 would test a tree that
   step 4 does not push; find out which script changed it before you go on.

3. Build nixos-rog's system with `scripts/build.sh`. `devenv tasks run ci`
   builds every host's system instead
   ([Check before you deploy](deploy.md#check-before-you-deploy)); the
   pre-push hook builds none.
4. Push to `main` and deploy as [AGENTS.md](../AGENTS.md) describes.

Both modes take the host whose system decides the moves, and need nix, `gh`,
curl and jq. A move that stays out prints a `warning:` line on
stderr that names the cause, and the other moves go ahead. An optional fourth
argument names a file that gets one line per warning,
`KIND<tab>ITEM<tab>TEXT`, where KIND is `held` (ITEM stays where it is,
such as an app that does not build, nixpkgs after whose move a host does not
evaluate, or an input whose move fails or does not fetch), `patch` (a patch
no longer applies to the new ITEM), `eval` (a host does not evaluate with the
new ITEM alone, which a change to the Nix code that reads ITEM can fix),
`wait` (it clears by itself) or `stalled` (no input moves); for a `patch` or
`eval` warning, and a `held` warning of the inputs search, `FILE.d/ITEM.md`
holds the upstream change and the end of the patch's build log or of the
evaluation log. `ci/update.sh` reads both to write its
issues, because Nix prints its own `warning:` lines on the same stderr.

On nixos-desktop and nixos-rog, neither Nix nor the shell holds a GitHub
token, so a run soon hits GitHub's unauthenticated API limit. Nix then keeps an
input where it is with only an `HTTP error 403` warning, and `update-app.sh`
keeps an app. Run either mode with both tokens the `update` workflow passes,
Nix's access token and `GH_TOKEN`:
`GH_TOKEN="$(gh auth token)" NIX_CONFIG="access-tokens = github.com=$(gh auth token)"`.

To prove a change to the inputs mode on an input that moves, put back the
`flake.lock` of a commit whose root nixpkgs differs from `main`'s. A lock that
differs from `main` only in llm-agents moves nothing before `eval_error`,
because `move-inputs.sh` skips llm-agents and it moves later.
This prints each candidate and its root nixpkgs, `HEAD` last:

```sh
for c in $(git log --format=%h -n 6 -- flake.lock | sed 's/$/^/') HEAD; do
  printf '%s %s\n' "$c" "$(git show "${c}:flake.lock" | jq -r '.nodes[.nodes.root.inputs.nixpkgs].locked.rev[0:7]')"
done
git show <candidate>:flake.lock > flake.lock
```

Run the script under `bash -x` and check that the trace calls `eval_error`.
The changes file can stay empty, because the move can land on exactly
`main`'s lock and the file lists differences from `main`.

A package test that fails in the build of step 3 is a bug. Fix it in
`overlays/` before the push, as [Nixpkgs](../AGENTS.md#nixpkgs) describes. A
passing rerun does not clear it, because the test can fail again on the next
build of that package.

| Input | When it moves |
| --- | --- |
| llm-agents | Only when a cache holds its builds. See the paragraph below. |
| kwin-effects-glass, glass-style, hushmic, mac-tahoe, nixpkgs-spotify, spicetify-nix, tinted-vscode and warm-burnout | Never. Their `flake.nix` URLs pin a commit, so moving one is a hand edit. |

When the new llm-agents revision has a coding agent that cache.numtide.com does
not hold yet for the host's system, or the script cannot tell, llm-agents stays
where it is. So the laptop does not compile an agent at full load. The next
update tries again.

## The kernel

The three PCs run the CachyOS kernel of
[nix-cachyos-kernel](https://github.com/xddxdd/nix-cachyos-kernel) from its
`release` branch; devbox runs the nixpkgs kernel. Upstream moves that branch only to a kernel its Hydra has
built and pushed to its cache, cache.lantian.pub (upstream's README, "How to use
kernels"). `nixosModules/kernel.nix` adds that cache as a substituter on a host with a
CachyOS profile, so the
kernel moves with the other inputs, through `prepare-update.sh inputs` or
`nix flake update nix-cachyos-kernel`, and a host downloads it.

The cache holds a host's kernel only while the host builds it as upstream does:

- `nixosModules/kernel.nix` uses the input's `pinned` overlay, which builds the
  kernel with the input's own nixpkgs.
- `flake.nix` does not let the input follow our nixpkgs.

Each host compiles the modules it builds against the kernel: the NVIDIA open
module (`machines/nixos-rog/graphics.nix`), ryzen-smu, turbostat and
v4l2loopback on nixos-rog, and nct6687d on nixos-desktop. On 2026-10-30,
`scripts/build.sh` on nixos-desktop built the NVIDIA open module, ryzen-smu,
turbostat and nct6687d for kernel 7.3.0 in 155 s together.

`deploy.sh` builds on the target with the `nix.conf` the target runs, so a
host reads a new substituter only after it runs a system that lists it. Deploy
a substituter change to each host before the change that needs it.

## Other inputs

`scripts/move-inputs.sh` moves flake inputs to their newest upstream. It moves
an input pinned to a release tag with `update-release-tags.sh`, and an input
that follows a branch to the head of that branch with `nix flake update`. An
input pinned to a commit, such as `kwin-effects-glass`, stays where it is. To
move it, change its commit in `flake.nix`, then run
`nix flake update kwin-effects-glass` and check that `git diff flake.lock` shows
the new revision.

The `rex` input follows the tarball of the vendor's `preview` channel:
`nix flake update` locks the URL of the channel's newest release, and the
changes file names that release. The vendor publishes previews without notice,
so a release whose NixOS or Home Manager module no longer evaluates with our
options (`machines/devbox/rex.nix`, `home-manager/modules/rex.nix`) holds back
the inputs as any failed evaluation does ([Update by hand](#update-by-hand),
step 2), and while pkgs.superlogical.com does not answer, `nix flake update`
fails and no input moves. A new release reaches devbox, nixos-desktop and nixos-rog at
each host's next hourly install ([Rex](devbox.md#rex)).

pods' flake builds its package with the Rust toolchain that its
`rust-toolchain.toml` pins, which it downloads through its own `rust-overlay`
input, so a pods release never waits for a Rust release in nixpkgs. That input
follows our nixpkgs, and `flake.lock` holds its revision.

To add an input, write it in `flake.nix` and run `scripts/check.sh --fix`.
It locks each input that `flake.lock` lacks or whose URL changed, and copies
`flake.lock` back. Without `--fix`, the check fails while `flake.lock` lacks an
input, and so does the pre-push hook.

`move-inputs.sh` never moves llm-agents, because it moves only once
cache.numtide.com holds its builds. It moves every input, or only the inputs it
names. `prepare-update.sh inputs` runs it.

A plain `nix flake update` moves every input without a cache check. A host may
then compile the llm-agents packages. To move one input by hand, use `nix flake update <input>`, or
`scripts/update-release-tags.sh <input>` for an input pinned to a release tag.
`prepare-update.sh inputs` moves llm-agents once cache.numtide.com holds its
builds ([Update by hand](#update-by-hand)).

## Release tags

`scripts/update-release-tags.sh` moves inputs pinned to a GitHub release tag
(`github:owner/repo/v1.2.3` in `flake.nix`) to that repository's newest release
and locks them. It moves one of these sets:

- all of them
- only the inputs named
- with `--except`, all but those

## Spotify and Spicetify

`home-manager/modules/spicetify.nix` builds Spotify from `nixpkgs-spotify` and
patches it with `spicetify-nix`. Both inputs pin a commit, so `move-inputs.sh`
never moves them. A Spotify release that the spicetify-cli release cannot patch still
builds, then opens a blank window.

Spotify runs as a native Wayland client (`wayland = true`). Through XWayland, a
looping video in Spotify kept KWin's main thread at 30-50% of a core on nixos-rog,
and natively at 17-20%. With that option, spicetify-nix replaces the wrapper of
nixpkgs' `spotify` (its `fixupPhase`) with its own, so a move of `nixpkgs-spotify`
brings no wrapper change. To move them:

1. Set both commits in `flake.nix`, then run
   `nix flake update nixpkgs-spotify spicetify-nix`.
2. Read the `spotify` and `spicetify-cli` versions at the new nixpkgs commit. The
   "Compatibility" list in the notes of that
   [spicetify-cli release](https://github.com/spicetify/cli/releases) must
   include the Linux Spotify version.
3. Push to `main`, then run `./deploy.sh <host> switch` for each host that
   `scripts/affected-hosts.sh <old>..<sha>` prints. Launch Spotify on nixos-rog. If
   the window is blank, revert the commit and deploy those hosts again.
4. Check that Spotify still runs on Wayland:
   `grep -c -- --ozone-platform=wayland "$(readlink -f "$(command -v spotify)")"`
   prints 1, and `scripts/kwin-windows-on-rog.sh` lists its window with
   `"resourceClass":"spotify"`.

## Apps

`scripts/update-app.sh NAME` moves `pkgs/NAME.nix` to the vendor's newest
release, with no waiting period, and prints the new version. It
prints nothing when the app is current or when the package names no release
source.

Every app in `pkgs/` with an upstream release names its release source, except
Vibe Proxy, which is pinned to a commit of our fork for now (below the table).
The others are this repository's own code or follow a flake input or another
package: claude-tools, the Claude accounts widget, the Mac Tahoe plasmoids, the
glass Plasma style, stay-green, the cursor theme (from bibata-cursors) and the
agents' Python (`agent-python.nix`). ChatGPT, Claude Desktop, Codex and Herdr Core
come from the llm-agents input and move with it. Claude Code
(`pkgs/claude-code.nix`) is llm-agents' package, wrapper included, with the
version and binary that Anthropic's release pointer names, so it moves even
when llm-agents lags. Codex (`pkgs/codex.nix`) is llm-agents' package behind a
`codex` script that adds `--no-daemon` inside Core. Latitude retains its
own wrapper until its switch. agent-browser on nixos-desktop and nixos-rog
(`pkgs/agent-browser.nix`) is llm-agents' package with a patch
([Omer's Brave](box-browser.md#omers-brave)), so those two hosts compile it
when llm-agents moves it: 3 minutes and at most 5.4 GiB of memory on nixos-rog
on 2026-12-31, then a test of 45 seconds. devbox takes the build of cache.numtide.com.

The Stripe CLI is the one app here that Nix does not pin. Stripe recommends its
install script over a package because only a script install updates itself
(https://docs.stripe.com/stripe-cli/install), so `home-manager/modules/stripe.nix`
runs that script at a switch when `~/.stripe/bin/stripe` is missing, and the CLI
then moves within its major version by itself. A rollback of the host does not
roll it back. For another version, delete `~/.stripe/bin/stripe` and switch
again. The same step installs Stripe's plugin in Codex with
`stripe agent setup --client codex`. Claude Code installs its copy from
`enabledPlugins` in `agents/claude/settings.json`. Each plugin
needs its own Stripe sign-in on each host, and that sign-in expires after 14
days (https://docs.stripe.com/mcp).

Brave Origin (`pkgs/brave-origin.nix`) is nixpkgs' package, wrapper included,
with the `.deb` of Brave's APT repository, so a browser release, mostly
Chromium security fixes, reaches the hosts within hours instead of days and
with no waiting period. Once nixpkgs has the same release or a newer one, the
file returns nixpkgs' build. A running Brave keeps its build until its next
restart. `pkgs/brave-origin/archive-keyring.gpg` is the keyring that
brave.com/linux names (`https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg`).
When Brave signs with a key it lacks, the update warns that `InRelease`
carries no valid signature and Brave stays where it is: download the keyring
again, compare its fingerprints (`gpg --show-keys`) with the Linux release keys
on https://brave.com/signing-keys/, and commit it. `gpgv` trusts every key in
the keyring, expired or revoked, so refresh it the same way when Brave revokes
a key. Brave signs today with
`DBF1 A116 C220 B8C7 164F  9823 0686 B784 2003 8257`, valid until 2032-12-24.

Check every existing Core session separately before declaring an update
complete. Inventory `systemctl --user list-units 'hc-serve-*.service'` and
the sockets under `$XDG_RUNTIME_DIR/herdr-core`. Resolve the selector from
the unit's runtime environment. Leave custom or uncertain sockets alone.
Home Manager checks the peer UID, executable, service and version on the
running socket. Before writing settings it rejects a build change that
would strand active work. A Core that lists `server.restart_if_idle` is
replaced while its local terminals live, whether their agents are idle,
working or blocked, and in either direction, since a failed install rolls back
to the older build after the Core was replaced: its holders keep the programs,
and agents that run all day would otherwise hold every update. The replacement
still waits for every exec, transfer and terminal start. The check before the
switch defers at once; during activation, `checkCoreUpgrade` gives such work
up to a minute to end, `reconcileCore` a minute before the restart and a
minute more for a Core that a client of the previous generation started
meanwhile, before the activation fails and rolls back. A Core without that method waits while an agent works or
is blocked and, unless it is older than the new Core, while any program lives.
An unresolved managed session blocks activation.
The system switch puts the new `hc` on PATH before Home Manager runs, and that
client refuses the old Core with exit status 5 until it is replaced, so Home
Manager replaces it right after `writeBoundary`, before slower steps such as
`agentsPull`. A client connection open across the restart, such as an
`hc wait` or an output stream, ends; the programs keep running. A local patch
that changes how Core talks to its holders, or a release that changes the
holder protocol, needs the sessions drained by hand before it lands and before
a rollback from it.
A terminal of another machine, listed with an address such as `devbox/t1b`,
belongs to that machine's Core: its process ID is that machine's, and a restart
here only drops the line to it, which Core opens again while the program keeps
running there. Home Manager and the updater's work probe both leave such
terminals out.
An exec or a put is different: Core ends one when the connection that asked
for it goes, on the other machine too, so a restart here would end an
`hc exec --on devbox` that runs through this Core. Home Manager counts as work
to drain every exec this Core runs, a child of the Core in a scope under
`app-jobs.slice`, every exec that Core noted under
`$XDG_STATE_HOME/herdr-core/<session>/execs` in the last minute and may
still be starting, and every `hc exec` or `hc put` client whose socket is
this session's socket file. A note alone delays activation for one minute,
even if the program has exited. After that, a running child in a job scope
or a matching client still delays activation.
Home Manager looks for the client socket using `HC_SOCKET`, else
`XDG_RUNTIME_DIR` or `/run/user/<uid>` with `HC_SESSION`. It resolves relative
paths from the client's working directory and compares socket files.
A client configuration can override the default socket. The scan can miss
that client, direct RPC requests and incoming file transfers held only
in server memory.

Upstream Core 0.1.23 cannot refuse new work, so a scan cannot close the gap
between its last look and the restart. The Core package adds
`server.restart_if_idle` (`pkgs/herdr-core-restart.patch`), a separate method
with the parameters and result of `server.restart` and one more, `programs`.
Home Manager restarts a session whose Core lists the method only through it,
and passes the terminals its scan saw, each address with the pid of its
program. Core checks for work, compares the live terminals with `programs` and
closes admission to new execs, transfers and terminal starts under the one lock
that admission takes. Work is every exec, whole put and finish or abort of a
chunked put, from admission until its reply is written to the client's
connection (not only until the program ends), an exec or terminal start
forwarded to another machine through this Core included until its result is
back (once the machine is known: a request that names an unknown machine or
this one counts only as a local start does), every local terminal start until
the terminal exists or the start failed, and every incoming chunked transfer to a live terminal from its first accepted
request until it finishes, aborts or loses its connection, including the time
between pieces. When a connection closes, the replies still waiting for it are
let go, so they hold nothing; a start or a finish of a transfer that was
already admitted is not cancelled and runs to its end, and an exec or whole put
ends with its caller as before. Terminal programs, which the holder hands over,
and another machine's terminals are not work, but a live terminal that is not
among `programs`, has another pid (a kept terminal that was lost and recovered
at the same address) or has none yet (waiting for its recovery) is a refusal: a
program that started after the scan stays where it is. Recovery of kept
terminals does not run once a restart is decided. With work active or other terminals the call
fails with kind `busy`, changes nothing and the work completes; Home Manager
reports `drain before changing Core builds`. When the restart wins, an exec,
transfer or terminal start that arrives afterward is refused with kind
`unavailable` before it starts, and its client can retry against the
replacement. An unconditional `server.restart` closes admission the same way
but still ends work that already runs. A plain connection that does not read the
reply to a restart or stop is waited for at most five seconds before the Core
goes on, a framed one only for its usual 50 ms grace, so a client that never
reads cannot keep the Core from going. A transfer that nobody continues keeps
Core busy until its connection closes, it is aborted or its terminal ends.
Core has no timeout for it, so the restart waits instead of cutting it.

A Core that predates the method answers `-32601` and lists no
`server.restart_if_idle` in `hello`. Such a Core cannot close the gap, so it
gets a migration. Only when the scan below sees no work, Home Manager restarts
it with the unconditional `server.restart`, which keeps terminal programs
through their holders; the check before the switch allows that, and the
activation step performs it. There is no marker per host: each running Core
that lists no method and shows no work is migrated this way when Home Manager
reconciles its session, and the replacement lists the method. A same-version
Core of that kind with live programs is still refused under the drain rule
below. If the
scan sees work, the session is deferred as before. A Core that lists the
method is never restarted any other way: `busy`, or `-32601` from it, defers
without `server.restart`. A session that starts work between the scan and the
migration is still cut, as it was before the method existed. A client of the
previous generation, such as an app that reconnects, can start its own Core in
the moment between the restart and the new build's start, and the new client
then refuses it with exit status 5. Home Manager checks that Core as it
checked the first one and restarts it again, through the guarded method, only
when it lists the method, holds the same programs as the first did and shows
no work, and starts the new build, up to five tries. A Core of that kind
without the method is not restarted, because nothing could stop a program from
starting before an unconditional restart: the update ends in the refusal, rolls
back, and the next hourly install tries again. Any other owner ends in the
refusal as well. The scan below still runs
first and names work it can see. It can miss a client with a custom socket, a
direct RPC request and a transfer held only in server memory; the guarded
restart covers those. The reboot probe also checks job scopes for running
execs. The check before writing settings also refuses a session it cannot
inspect, such as one whose socket is missing, or any session while the user
manager is unavailable, because the step after the switch might reach it. That
step skips such a session. A session whose `HC_SOCKET` names another socket
than its own is left alone. It asks an eligible server to restart, then
reconnects with the packaged client and checks the version, executable and the
PID and start time of every program the restart was given.
Review skips in the Home Manager journal. After work ends, repeat activation
and verify the running executable. Leave the holders running. Avoid using
`hc server restart` for discovery because it starts stopped sessions.
`pkgs/herdr-core-restart-test.py` proves each ordering on standalone Cores; its
header gives the build and run commands.

An equal version number can hide a different package build. The managed
client checks the service cgroup and executable when connecting. If a
different build of the same version owns the socket, activation replaces
it through the guarded restart and keeps its programs. A Core of that kind
without the method is replaced only when the session is empty: drain its work
with the matching client from the previous generation, repeat activation and
confirm the new server, holder and
[terminal scopes](workstations.md#heavy-commands). A surviving holder from an
older build keeps its terminals alive but accepts no new one. The new Core
starts a holder of its own build for new terminals, and the old holder exits
after its last terminal ends.

The Grok Build CLI (`pkgs/grok-build-cli.nix`) is llm-agents' `grok` package,
wrapper included, with the binary of xAI's `unified` feed, which llm-agents
does not follow; `nixosModules/home-manager.nix` puts it in place of `grok` for
every user. The Grok Build desktop app (`pkgs/grok-build.nix`) is the `cursor`
package of Cursor's APT repository, built with nixpkgs' `buildVscode`. It sets
`vscodeVersion` to 1.121.0, below the 1.147.0 the app reports, because
`buildVscode` names the `@vscode/ripgrep-universal` path from 1.122.0 on and the
app ships neither that nor `@vscode/ripgrep`; the package points the ripgrep
step at the app's `@cursor/ripgrep-linux-x64` instead. A move of nixpkgs that
changes either step fails the evaluation of the package.

Before you decide that a vendor publishes no release source, read the `.deb`'s
`postinst` (`dpkg-deb -e <deb> <dir>`). Grok Bot's registers the APT
repository at `downloads.cursor.com` that its `passthru.aptIndex` names. That
repository's package record names SpaceXAI as the vendor.

| App | Release source |
| --- | --- |
| Grok Bot, Grok Build desktop, Amp desktop, Brave Origin | an APT index in `passthru.aptIndex`; `passthru.aptPackage` names the package when it differs from the file name, as `cursor` does for the Grok Build desktop app. For Brave Origin, `passthru.aptKeyring` names `pkgs/brave-origin/archive-keyring.gpg`, so `update-app.sh` reads the index only through the suite's `InRelease`, signed by that keyring, and refuses a version below the current one |
| Antigravity, OpenChamber | its electron-builder feed (`latest-x64-linux.yml`, `latest-linux.yml`) in `passthru.releaseFeed`; for Antigravity, `update-app.sh` also moves the build ID in its URL |
| Ovis, KVitals, linctl, the Infisical CLI | the newest GitHub release tagged v and digits, in `passthru.githubRepo`; `update-app.sh` sets the source hash. For a package that names a dependency hash, it then builds once with a placeholder in each one to learn them: `vendorHash` for linctl and the Infisical CLI, and for the Ovis the `outputHash` of its Bun dependencies and the `cargoHash` of its Rust program `ovis-pty-sidecar`, the PTY host that runs each terminal the web UI opens. `passthru.depsBun` holds the bun version that produced the Ovis's hash, so `update-app.sh` learns the hash again when nixpkgs' bun differs |
| pipewire-module-xrdp | the newest Git tag that is a v and digits, in `passthru.githubTags`, because upstream made no GitHub release for 0.2; `update-app.sh` sets the hash as it does for `passthru.githubRepo` |
| Proton-CachyOS, Proton Wineland | the newest GitHub release in `passthru.githubRepo` whose tag is `passthru.releaseTagPrefix` and a dated Proton version (`cachyos-11.0-20261015-slr`, `wineland-11.0-20261103`); other tags of those repositories, such as `wineland-bleeding-edge-*` or `cachyos-wineland-*`, are skipped. `update-app.sh` takes the hash from the `.sha512sum` file beside the `x86_64_v3` tarball. GE-Proton comes from nixpkgs as `proton-ge-bin` |
| Claude Code, Grok Build CLI | the `latest` file of the vendor's release bucket in `passthru.releasePointer`, and for Claude Code the `linux-x64` checksum in that version's `manifest.json`, for the Grok Build CLI the `.sha256` file beside the binary; `update-app.sh` follows `latest` down as well as up, because Anthropic withdraws a bad release by moving `latest` back |
| Linear's local coding worker | the signed envelope of Linear's `prod` channel in `passthru.releaseChannel`, the file `install.sh` reads; `update-app.sh` checks its signature with `pkgs/linear-coding-worker/release-key.pem`, the key `install.sh` pins, and sets the version, the build ID and the `linux-x64` sha256 from it. It follows the channel down as well as up |
| cf, impeccable, Oracle, OpenChamber's web server, a11y-mcp, axe-mcp-server | the `latest` dist-tag of the npm package in `passthru.npmPackage`; all but impeccable keep a wrapper `package.json` and its lockfile in `pkgs/NAME/`, and `update-app.sh` writes both again and sets `npmDepsHash` |

Vibe Proxy (`pkgs/vibe-proxy.nix`) builds the branch of
[pull request 5](https://github.com/pinion05/vibe-proxy/pull/5) from our fork,
because no upstream release holds its changes. The file has no
`passthru.githubRepo` line, so `update-app.sh` skips it, and a new commit on the
branch reaches devbox only through a hand edit of `rev`, `hash` and `version`.
To return to upstream after the pull request is merged and a release follows,
restore the upstream form of the file, let the updater pick the release, and
check that this release holds the merge:

```sh
merge=$(gh pr view 5 -R pinion05/vibe-proxy --json mergeCommit --jq '.mergeCommit.oid // empty')
git show 9925503:pkgs/vibe-proxy.nix > pkgs/vibe-proxy.nix
scripts/update-app.sh vibe-proxy
version=$(sed -n 's/^  version = "\(.*\)";$/\1/p' pkgs/vibe-proxy.nix)
gh api "repos/pinion05/vibe-proxy/compare/${merge:-not-merged}...v$version" --jq .status
```

Keep the new file only when every command succeeded and the last one prints
`ahead` or `identical`. On any other answer, such as `behind`, `diverged` or an HTTP 404, run
`git checkout pkgs/vibe-proxy.nix` and stay on the fork. In the same commit, add
Vibe Proxy (`cargoHash`) to the table row of `passthru.githubRepo` again, and
remove this note, the exception above the table and the mention of the fork in
[Agent runtime](devbox.md#agent-runtime). From then on the `update` workflow moves
the package.

The wrapper `package.json` of cf depends on cf, because cf has only beta releases
and its own `package.json` pins dev dependencies that do not resolve. The cf
wrapper also raises `ws` with an npm `overrides` entry to `^8.23.0`, because
cf 1.0.0-rc.7 and `@cloudflare/runtime-types` pin miniflare
5.20261127.1-beta, which pins `ws` 8.21.0, and `ws` 8.21.0 is affected by
GHSA-37g9-w4hg-h9qr (memory exhaustion), fixed in the 8.x line in 8.23.0.
`update-app.sh` keeps the entry, because it rewrites only the version and the
cf dependency. Drop it once `npm ls ws` in the wrapper, after locking without
the entry, lists only patched versions.

The wrapper of `openchamber-web` depends on `@openchamber/web`, the web server
that devbox runs. `pkgs/openchamber.nix` is the OpenChamber desktop app. The
`workerd` binary that `cf dev` runs goes through nix-ld
(`nixosModules/common.nix`).

`prepare-update.sh apps` builds each moved app on its own first. A version
that does not build stays where it is, and the script prints a warning that
quotes the build's last error line or its failed test. The other apps still move. The apps land
as their own commit, so a failing input move does not hold them back
([Update by hand](#update-by-hand)).

When an app's update check fails, the app stays where it is. Examples are an
unreadable feed or index, or a feed file that is not the one the package
downloads. Each run prints the error as a warning until a check succeeds.

## Workflow actions

`.github/workflows/update.yml` pins each action to a commit with its version in
a comment. Dependabot (`.github/dependabot.yml`) checks those pins every week
and opens one pull request that moves every action with a new release. GitHub runs no
check on a pull request, so land that pull request from a workstation instead
of with the merge button: fetch its branch, rebase it on `origin/main` and run
`git push origin HEAD:main`, so the pre-push gate runs. Dependabot closes the
pull request once `main` holds the new pins. Only the GitHub runner runs the
actions, so run `gh workflow run update.yml` after the push and check that the
run passes.

Dependabot also checks the pinned connector image of devbox's Threadsift stack
(`machines/devbox/threadsift/compose.yml`, [Threadsift](devbox.md#threadsift)).
Land its pull request the same way, then run `./deploy.sh devbox switch`, or
leave it to the hourly install, and check `threadsift.service` as the user
`threadsift` ([Threadsift](devbox.md#threadsift), Run user).

## Canary

The flake input `update-canary` follows the branch `update-canary` of this
repository, which holds `canary.txt` and an empty
`ci/public-ciphertext-allow.txt`, without which the gate refuses a push.
`ci/canary.patch` changes the `value:` line of `canary.txt`, and the `patches` check applies the patch. No host uses the
input. It tests the `update-held` loop from end to end: a commit to the branch
that changes the line above `value:` breaks the patch, so the next `update`
run holds the input back and opens an `update-held` issue of kind `patch`,
with the triage when the key is there. The fixing agent, as the user
`update-fixer` of devbox, then writes the patch again and never deletes it, and
the script `update-fixer`, as omer, lands it with the moved input and starts the
workflow, which closes the issue because `main` holds the input at the new
revision ([Update fixer](devbox.md#update-fixer)).

Run the test from a checkout of this repository. Its pre-push hook runs the
gate on the push and refuses a commit without a common history with `main`, so
the new commit gets `main` as its second parent. Every path counts as changed,
so the gate runs all its checks, VM tests included, which took about 20 minutes
on nixos-desktop:

```sh
git fetch origin main update-canary
blob=$(git show origin/update-canary:canary.txt |
  sed "s/^line: one.*/line: one, changed $(date -u +%FT%TZ)/" | git hash-object -w --stdin)
allow=$(printf '100644 blob %s\tpublic-ciphertext-allow.txt\n' "$(git hash-object -w --stdin </dev/null)" | git mktree)
tree=$(printf '100644 blob %s\tcanary.txt\n040000 tree %s\tci\n' "$blob" "$allow" | git mktree)
commit=$(git commit-tree "$tree" -p origin/update-canary -p origin/main -m 'test: break the update canary')
git push origin "$commit:refs/heads/update-canary"
gh workflow run update.yml
```
