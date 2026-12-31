# Workstations

- [Updater](#updater)
- [Failures and notifications](#failures-and-notifications)
- [Heavy commands](#heavy-commands)
- [Switch the scheme](#switch-the-scheme)
- [Dictation](#dictation)
- [Gaming](#gaming)

These procedures hold for more than one PC, and each section names the hosts it
covers. Facts that hold only for the laptop are in [nixos-rog.md](nixos-rog.md).

A date in this guide marks a measurement or a reading of upstream source on that
day. Repeat the measurement before you rely on it.

## Updater

Every host installs the newest validated `main` with NixOS's
`system.autoUpgrade` (`nixosModules/auto-upgrade.nix`, turned on by
`oruc.autoUpgrade.enable`). `nixos-upgrade.timer` starts `nixos-upgrade.service`
every hour, with up to 10 minutes of random delay, and `Persistent=true` runs a
missed hour soon after boot. Before each run, `scripts/upgrade-condition.sh`
fetches `main` into `/var/lib/nixos-upgrade/repo.git` over git, which needs no
GitHub token. The fetch runs git's automatic maintenance of that repository
before it exits (`maintenance.autoDetach=false`), because a detached
maintenance process outlives the check and systemd logs it as a left-over
process when the next step starts. The timer installs the tip once that exact SHA
has a successful `validate.yml` run. Until then it takes the newest commit with a
successful run that neither the running system nor one staged for the next boot
holds, so a push during a validation does not cost an hour. It waits when there
is no such commit, when `main` lacks the running or the staged revision or the
host cannot tell it, or when a commit after it has a subject that starts with
`Revert`, so no host installs what a revert undoes. A bad commit that an ordinary commit repairs can still install in that
time. The host caches the SHA it took in `eligible`. The
workflow checks the tip of each push, and checks the default branch after the update
workflow because a push with its repository token does not start push jobs.
A run for a SHA that already has a successful run ends without repeating the
checks and counts as a successful run itself. A run for a SHA with no successful
run validates in full, also after an earlier run of that SHA failed or was
cancelled.
This gate trusts the repository workflow and anyone who can edit it.

`scripts/upgrade-lifecycle.sh` builds that pinned revision. It shares
preflight, test activation, session checks and boot installation with
`deploy.sh` through `scripts/lib/deploy-target.sh`. During a 420-second
trial it checks access services and repeats working baseline probes for
local SSH, Tailscale, Secret Service, the collector, rendering devices and
NVIDIA enumeration. With the NVIDIA CDI generator enabled, it also
requires a working generator and a nonempty device list. The trial then
checks the access units, SSH on loopback, the network and every capability
the accepted system passed, as a deploy does. Only the manual deploy checks SSH from outside.
An unsuccessful trial triggers a local restore in `ExecStopPost`. A failed
restore or interrupted boot write holds the host. See
[Recovery](recovery.md#a-held-host).

`/var/lib/nixos-upgrade/accepted` names the accepted system: the last system
that passed a check on this host, with the capabilities it passed (units that
ran, SSH, network, rendering, NVIDIA and CDI). A switch that passes its trial
becomes accepted at once. A system staged for the next boot is recorded in
`pending` with the boot it was staged in. After it boots,
`nixos-upgrade-accept.service` checks it locally, before any new install,
against the access units, SSH on loopback where sshd runs, the network and
every other capability the accepted system passed: it needs no network fetch,
evaluation or AC power. A pass makes it accepted, and the record keeps every
capability the system accepted before it passed. A failure writes `hold`, makes
the accepted system the boot default again, verifies the boot entry and
reports the failure; devbox then reboots into it in its night window, once,
and a PC boots it at its next restart. When the evidence is not there yet, such
as a tailnet that is not up yet, the check runs again every 15 minutes, and
until then installs wait. Each capability passes, fails, does not apply or
is not ready yet. NVIDIA and CDI do not apply on a host without an NVIDIA
device, and with one, a missing CDI generator fails. The network is not ready
while Tailscale is not running or the host has no IPv4 or IPv6 default route;
in the first 15 minutes after boot that only waits, and later it fails. On a
host with `oruc.autoUpgrade.offlineBoots` (nixos-latitude), a boot with no
route waits for one as long as it takes, and the system stays staged until
then. Its installs and deploys check the network whenever a route exists;
without one their live check skips it, so a deploy over the LAN does not roll
back. On every other host a live check without a route fails. A check that is
not ready never accepts the system. On nixos-latitude, systemd-boot counts
the tries of a new entry, and a boot is marked good on its local checks alone
([nixos-latitude.md](nixos-latitude.md#operation)). A boot entry install of the
fallback that switch-to-configuration refuses, because an activation holds
its lock, is written on the next check instead. A boot of the accepted
system from an entry that counts tries holds both installers until that
entry is marked good. Only root reads the ESP, so a deploy asks the running
system's lifecycle through `sudo -n`, and holds when it gets no answer. The accepted
system stays the newest generation below a staged one, and the GC root
`/nix/var/nix/gcroots/upgrade-accepted` keeps its closure. PCs never reboot automatically. When the NVIDIA module is loaded, a
change to the booted kernel, modules or initrd stages the boot default and
waits for a manual reboot to avoid mixing driver versions. Devbox stages
changed boot files for its [night window](deploy.md#deploy-to-a-server).
A successful run whose running system is the boot default, or the boot check
of a staged system, writes the system and the commit to
`/var/lib/nixos-upgrade/installed`, which `scripts/lib/running-revision.sh`
reads, so `scripts/affected-hosts.sh --running` can tell a host that is behind.
`flake.lock` on `main` moves every 2 hours
([Update inputs, apps and the kernel](updates.md)), so a new upstream release
reaches the host within about 3 hours. The run stops after 3 hours
(`TimeoutStartSec`), and its `MemoryHigh` slows it above 12 GiB.

The service skips a run, without a failure, when:

- the host is on battery (`ConditionACPower`);
- `nixos-upgrade-failed.service` still reports a failure, which reads the
  files of the run that failed, for at most five minutes;
- `deploy.sh` holds the deploy lock, a deploy's `deploy-rollback.timer` is
  pending, or its activation or boot entry install still runs, which outlives
  a dropped deploy connection and its lock;
- `/boot` is not mounted, or has less than 1 GiB free;
- fetching `main` fails, such as while GitHub cannot be reached;
- the host runs a `test` deploy, a deploy from a dirty tree, or a commit that
  `main` lacks, such as a branch deployed for a proof, so the hour does not
  undo it;
- the commit it would take reached the failure limit less than six hours ago;
- the tip awaits validation and the run finds no older commit to take, as the
  start of this section says;
- `main` builds the accepted system, which runs and is the boot default
  already (phase `unchanged`); this keeps the `failed`, `rejected` and
  `installed` records as they were, and `upgrade` takes the full install path
  instead;
- the host holds, or a staged system has booted and is not checked yet
  ([A held host](recovery.md#a-held-host));
- `MemAvailable` in `/proc/meminfo` is below the 10 GiB threshold in
  `scripts/upgrade-condition.sh`.

`deploy.sh` exits 77 while the service runs, so the two never switch at once.

To install `main` now, run `upgrade` on the host (`nixosModules/upgrade.nix`,
a command every host has). It starts `nixos-upgrade.service`, prints its log
while it runs and exits with the run's status, or 1 when the run skipped. A
switch that re-executes systemd makes `systemctl start` print "D-Bus
connection terminated while waiting for jobs."; `upgrade` then takes the run's
result from the journal. Its run ignores the skips for a deploy the hour would undo, a failed revision,
validation and memory. A hold applies unless you run `upgrade --recover` after reading
[A held host](recovery.md#a-held-host). On devbox the work probe still applies:
while one of `omer`'s user jobs runs, the run waits up to a minute for it to end
and then installs. If the job runs longer, the run records `deferred` and keeps
the running system, and `upgrade` exits 1. Its output names the job (`user unit
<name> is running`); run `upgrade` again once it ends. From nixos-desktop:

```sh
ssh -t nixos-rog upgrade
```

A switch leaves the desktop shell, the keyring and other user services on their
old version. `home-manager/README.md` lists them.

During Core migration, record each trigger's initial state. Stop
`nixos-upgrade.timer` and wait for the service to finish before creating
the root-owned `/var/lib/nixos-upgrade/maintenance` marker on the three
migration hosts. Both units check it, including after boot. Confirm the skipped start for the maintenance condition in
`journalctl -u nixos-upgrade.service` and check that `upgrade` exits 1.

On devbox, stop dispatch timers, the factory path, the fixer and the
scanner timer. Leave the receiver and tunnel running. Under the deployment
user's `~/.local/state/herdr-maintenance`, create separate `dispatch`,
`scanner` and `ui` markers. Run `flock -x ~/.local/state/herdr-maintenance/callback.lock true`
after setting the dispatch marker to wait for admitted callbacks. Verify
that no jobs or worker scopes remain before switching. New stop requests
stay in the queue. Release only the markers this migration created, one
at a time, after verifying each new service. Restart the previously active
timers and paths explicitly and inspect the queue and their active states.
Removing a persistent marker alone does not start a skipped timer.

The service installs `main` again on top of a generation you restored. To pause
it across reboots, mask the timer in the persistent control directory. This
also works when the restored generation runs an older installer. The link command fails if the path is in use. The mask stops scheduled runs.
Do not run `upgrade` by hand during recovery.

```sh
sudo mkdir -p /etc/systemd/system.control
sudo ln -s /dev/null /etc/systemd/system.control/nixos-upgrade.timer
sudo systemctl daemon-reload
sudo systemctl stop nixos-upgrade.timer
systemctl show -p LoadState nixos-upgrade.timer
```

Wait for `LoadState=masked` and for `systemctl is-active nixos-upgrade.service`
to print `inactive` or `failed`. Masking the timer leaves an existing run
alone. The control directory comes before the NixOS units in
`systemctl show -p UnitPath`, so the mask also survives activation.
A runtime mask under `/run/systemd/system` has lower priority and cannot
override the installed unit. Check `systemctl is-enabled nixos-upgrade.timer`
after reboot and keep the hold visible until someone resumes the timer.
To resume, verify that the link is the mask you created, then run

```sh
sudo unlink /etc/systemd/system.control/nixos-upgrade.timer
sudo systemctl daemon-reload
sudo systemctl start nixos-upgrade.timer
systemctl list-timers nixos-upgrade.timer
```

The persistent timer can run immediately to catch up. An older temporary
mask in `/run/systemd/system.control` lasts until reboot.

### Packages no cache holds

cache.nixos.org does not hold the packages that come from this flake's own
inputs, overlays or settings, such as pods, DankMaterialShell (DMS),
Deskflow, the Glass KWin effect and Qt style, linctl, the Infisical CLI and
the sddm-astronaut login theme. Each host compiles them itself when an update changes them. It
also compiles the modules it builds against the CachyOS kernel
([The kernel](updates.md#the-kernel)).

whisper-cpp is one of them. `machines/nixos-rog/media.nix` builds it for the
RTX 4070's CUDA architecture (sm_89) only, so the laptop compiles it each time
an update changes its derivation.

## Failures and notifications

Run `scripts/upgrade-dashboard.sh` on a workstation for the latest recorded
event, completed installs (including staged boots), rollbacks, skips, last
successful duration in seconds, event age in minutes, lag in minutes
(`lag_seconds` below) and pending reports.
It returns nonzero for unreadable hosts, holds ([A held
host](recovery.md#a-held-host)), disabled timers, stale events
or delivery delayed over 30 minutes. Three hours awaiting validation or
four days awaiting reboot also raise an alert. The desktop user timer checks devbox
every 15 minutes and notifies once after two consecutive failures. This
depends on a working desktop session. An offline laptop can be expected.
Hosts with telemetry enabled (`oruc.telemetry.enable`, only devbox) run
`upgrade-metrics.timer` every five minutes. It sends nine integer gauges
through the local collector to SigNoz, with the resource attribute
`host.name` set to the host's name, such as `devbox`. Each run sends all
nine, so a missing gauge means the export stopped: the host is down, the
collector cannot deliver, or `upgrade-metrics.service` fails
(`journalctl -u upgrade-metrics`). The service runs only once
`/var/lib/nixos-upgrade/events` exists. Delivery runs independently of
activation. A SigNoz threshold rule compares the latest value of a gauge, so
the gauges an alert needs are ages, not timestamps. The suggested thresholds
are first guesses for devbox, from the reasons below the table.

| Gauge | Unit | Meaning | Suggested alert |
| --- | --- | --- | --- |
| `nixos.upgrade.lag_seconds` | seconds | How long this host has lacked the output of the newest validated `main` as its accepted and running system; 0 while it is both | above 259200 (72 hours) |
| `nixos.upgrade.evaluation_age_seconds` | seconds | Time since the hourly install last evaluated a validated `main`; before its first such evaluation, time since the host's enrollment, the first export that found none (`/var/lib/nixos-upgrade/enrolled`, written once) | above 43200 (12 hours) |
| `nixos.upgrade.recovery_hold` | 0 or 1 | 1 while anything holds both installers, as `upgrade_hold` in `scripts/lib/deploy-target.sh` decides ([A held host](recovery.md#a-held-host)), including a staged boot not checked yet and a boot not marked good yet; the `transaction` and `committing` marker of a running hourly install do not count, a running deploy's do | 1 for 30 minutes |
| any of the nine, missing | | The export stopped | missing for 30 minutes |
| `nixos.upgrade.last_event_timestamp` | Unix seconds | Time of the last line in `events` | none |
| `nixos.upgrade.last_healthy_timestamp` | Unix seconds | Time of the last install that ended `healthy`, or of a staged system that passed its boot check (`accepted`); 0 when there is none | none |
| `nixos.upgrade.last_install_seconds` | seconds | From `evaluation` to `healthy` or `awaiting-reboot` in the last run that reached either; 0 when there is none | none |
| `nixos.upgrade.rollbacks` | count | Verified restores after a failed trial (`rolled-back`) in all of `events`; a boot check's fallback holds the host, so `recovery_hold` reports it | none |
| `nixos.upgrade.skips` | count | Runs that skipped or deferred, in all of `events` | none |
| `nixos.upgrade.queued_reports` | count | Install reports waiting in `outbox`, including set-aside `.rejected` files | none |

`lag_seconds` compares outputs, not commits. Each run that evaluates a
validated `main`, whose SHA `upgrade-condition.sh` wrote to `eligible`,
records in `/var/lib/nixos-upgrade/newest`, before it builds, defers or
stops: the system that `main` builds for this host (`target`), the
evaluation time (`time`) and `behind_since`. `behind_since` is 0 while that
output is both the accepted and the running system, so a trial or a staged
boot of it still counts as behind. Otherwise it holds the time the host fell
behind: a new output keeps it, so a stream of commits does not reset the lag,
and a commit that leaves this host's output as it was adds none. Besides each
evaluation, every acceptance (a switch, a deploy or the boot check of a staged
system) updates `behind_since`, so the lag ends when the output is accepted
and starts again when another system is. The boot check's timer updates it
every 15 minutes as well, which catches a running system that changed without
an acceptance, such as an older generation booted by hand. The gauge is the
time now minus `behind_since`, and 0 whenever the output is both accepted and
running. The record survives reboots, and a run that defers still writes it,
so the lag goes on through devbox's deferrals while agents work and its wait
for the night window. It starts at the first hourly evaluation after
validation, up to about 70 minutes after the validation ends. The record is
telemetry: when its lock stays busy for 10 seconds or fails, the run skips it
and goes on. A manual `upgrade` of a `main` without a successful validation
records nothing. Neither does a run that skips before its evaluation, such as
one that waits for validation, a hold, a host that runs a test deploy, low
memory or a `main` marked failed; `evaluation_age_seconds` rises instead.

The thresholds come from these observations:

- `lag_seconds`: devbox deferred every hourly run from 2026-12-13 21:07 to
  2026-12-15 11:07 local time, about 38 hours, while agents worked, until a
  deploy replaced its system (`/var/lib/nixos-upgrade/events`). A new
  kernel staged at the end of such a stretch then waits for the next 03:00
  to 07:00 window, up to about 16 hours more, and its boot check after that.
  The two together come to about 54 hours on a healthy devbox, so 72 hours
  stays quiet for them and reports a third day.
- `evaluation_age_seconds`: a host that installs evaluates every hour, with
  up to 10 minutes of random delay. The longest wait on a healthy host
  follows a `main` whose second install fails: the run can take up to its
  3-hour `TimeoutStartSec` after the evaluation, the host then skips that
  `main` for six hours, and the next timer run starts up to 70 minutes later,
  about 10 hours 10 minutes in all. 12 hours is above that. When no
  new commit of `main` passes validation for that long, every host stops evaluating, and the
  dashboard's `validation` flag names that cause. Until its first
  successful evaluation of a validated `main`, a host counts from its
  enrollment, which no failed evaluation or skip moves, so a host that never
  evaluates successfully reaches the threshold 12 hours after enrollment.
- `recovery_hold`: a deploy keeps its `transaction` from its activation to
  its boot entry install, and a staged boot holds until its boot check passes,
  which waits up to 15 minutes for the network after boot. 30 minutes lets
  either end first; how long a deploy's part takes is not measured.
- A missing gauge: the export runs every five minutes, so 30 minutes is six
  missed exports.

`/var/lib/nixos-upgrade/events` records epoch seconds, revision, phase and
systemd invocation ID. Follow a failure with
`sudo journalctl _SYSTEMD_INVOCATION_ID=<id>` and inspect `failed-units`
and root-only `failed-evidence` before the next attempt. Use a failed
unit’s InvocationID with the same journal command for the specific service
error.
The last verified closure remains rooted at
`/nix/var/nix/gcroots/upgrade-healthy`. A successful activation with older
boot files stays at `awaiting-reboot` until a matching run passes.

On failure, `nixos-upgrade-failed.service`
(`scripts/upgrade-failed.sh`) handles the failure. It first names the
failure's class and the step or check that failed, and records both in
`/var/lib/nixos-upgrade/failure`:

- `build`: the host's secrets snapshot, evaluation, build, or the preflight
  check before activation. The check is the reason the snapshot cannot be used
  ([Delivery](../secrets-snapshot/README.md#delivery)), the failed derivation's
  whole store path, the last `error:` line of the evaluation, `secrets check`
  when the host's keys do not open the new system's secrets
  ([exit 89](deploy.md#exit-codes)), or `preflight`.
- `activation`: the switch to the new system. The check names the units that
  failed.
- `health`: the checks after the switch. The check is the last check line
  the run printed, such as `These required checks, or checks the accepted
  system passed, fail now: ssh`.
- `boot-check`: the check of a staged system after it booted
  ([A held host](recovery.md#a-held-host)).
- `unknown`: any other failure.

A check name leaves out store hashes, except in a failed derivation's path, so
a changed derivation is another step. A download, name lookup or connection
error, or a switch service that could not start, is the check `temporary`. A
failure the service cannot name is the check `unknown`.

The service then charges that check in `/var/lib/nixos-upgrade/failures`,
whatever the revision of `main`. A build can time out under load, so the
first failure of a check within six hours only records it. The next hourly
run tries again. The
second failure of that check within six hours reaches the limit, also when a
newer `main` fails on it, so commits that keep failing on the same build step
do not each get a retry. A `temporary` check reaches the limit at its third
failure, and every `unknown` failure shares one check. At the limit the
service marks that `main` as failed in `/var/lib/nixos-upgrade/failed`,
records the candidate output in `rejected` when known, and shows a critical
"Update failed" popup through systembus-notify. A failed boot check, and any
failure while the host holds, charge nothing and report at once: the hold
already stops every install until someone recovers it. An unchanged output is deferred for six hours even if
`main` moves. A new output is eligible immediately. A `main` that waits for its
secrets bundle (`/var/lib/nixos-upgrade/snapshot-wait`) is also eligible at the
next hourly run after any bundle arrives. The module that enables
systembus-notify is `nixosModules/monitoring.nix`. The first
`error:` line is in `journalctl -u nixos-upgrade`. `upgrade` tries that `main`
again, and its failure reports at once when that check failed within six hours. A run that a signal stopped,
such as a shutdown, or that failed before it chose a `main`, records nothing.
On nixos-desktop a run also fails when it cannot sign Limine for Secure Boot;
[Secure Boot](recovery.md#secure-boot) says what that leaves on `/boot`.

On a host that imports `nixosModules/install-reports.nix` (nixos-desktop,
nixos-rog, nixos-latitude and devbox), which sets `oruc.autoUpgrade.issueReports` and
decrypts the App's secrets, the same service also runs `install-report failed`
(`scripts/install-report.sh`) when a failure reaches the limit, or at once for a failed restore or boot check. The first run after a crash also
requests a report for an unreported hold. It keeps one open
GitHub issue per host, with the labels `install-failed` and `host:<host>`,
posted by the GitHub App `nixos-config-hosts` and assigned to the repository's owner. Omer does not
watch the repository, so the assignment is what makes GitHub notify him; it never notifies a person
of their own activity. The App can write only issues of this repository. A later
failure comments on the open issue. A secrets snapshot that stays unusable for
the same reason and digest is one failure and adds no second comment while the
issue is open, and so is a failed secrets check. Their reports quote no log line,
which could name a private file: they hold a fixed reason, the host and, for a
snapshot, the digest, and the rest stays in the host's journal. The issue holds what an agent needs to fix
the failure without asking: the failed step (build or switch), the failure
class, the failed check and what closes it, the failed package and its last 40 log lines from `nix log`, or the units that failed
after the switch, the commits since the last installed revision, the command
that reproduces it on the agent's own host, and how to prove the fix. The repository is
public, so the log lines and unit names pass through the private-value filter
of `agents.yaml` first; the commit lines are public already. The report compares the
active system with the last recorded install, system profile and booted system.
A match alone says nothing about a failed service or a rollback.

Before blocking the revision the host queues the filtered report under
`/var/lib/nixos-upgrade/outbox`. If saving fails, the handler fails and the
revision remains retryable. Each JSON file records one event. Its UUID stays
in the issue body or comment across retries, including a lost GitHub reply.
Deleting that marker or closing the issue by hand can break deduplication.
The local sequence orders failures and recoveries even across clock changes.
Each writer numbers the next file after the last pending one under a lock.
The UUID distinguishes events even when an empty queue starts over.

Every five minutes `install-report.timer` starts `install-report.service`
when a report is queued, an install is postponed or a postponed-install issue
is open, even when the installer skips. The service runs `install-report drain`
and then `install-report postponed` (below), each for up to 100 seconds. Drain
mints an App token only when events are pending. Delivery stops at the first error, leaving that event
and later events for the next run. Check `journalctl -u install-report` for
errors. The worker sets aside malformed files with a `.rejected` suffix.
A GitHub rejection delays all later reports for that host until corrected.
Delivery errors stay in the journal so they do not fail a concurrent switch.

A run that defers activation keeps the running system and exits cleanly, so
it raises no failure: the new system's Core check refused, or on devbox the
work probe or a held start lock postponed it. Each such run records
`deferred` and creates `/var/lib/nixos-upgrade/postponing`, which lets the
timer start the service. A run that skips an output rejected within six hours
records `skipped-rejected` instead, since the failure report covers it. The
service's second command, `install-report postponed`, reads `events`. An
episode runs from the first `deferred` line after the last run that
finished, which recorded `healthy`, `unchanged`, `awaiting-reboot` or
`accepted`, to the latest `deferred` line. A failed build or a rolled-back
trial finishes nothing. Once an episode spans a day, the command opens one
issue for it, with the labels `install-postponed` and `host:<host>` and a
title that holds its start time. The issue names the last recorded install,
the candidate and the latest `Activation postponed` line of
`journalctl -u nixos-upgrade`, after the private-value filter. `postponed`
stores the episode and the issue number, and holds `new` in place of the
number until GitHub answers the create; a lost answer is found again by the
title. When a run finishes, the command comments with that run and closes the
issue; an issue closed by hand gets no comment. A later deferral starts a new
episode. Each command of the service runs even when the other fails, so a
stuck report in `outbox` holds back no postponed issue. A staged boot that
waits for a quiet night counts as finished; its two-night notice is separate.

`reported` stores the open issue number so a queued recovery can close it
without waiting for a label lookup. Older empty markers use a label lookup.
`incidents` lists each failure the open issue records, with its time, class,
candidate and check, a digest of the class and check, and the proofs it still
needs. Each proof counts only from after the failure, and the failure closes
once it needs none:

- `build`: a later install whose revision built after the failure.
- `activation` and `health`: a later hourly install whose run passed its
  activation and health step, which its `health` line in `events` shows.
- `unit:`, `session:` and `cap:` checks: that run's health step ran the
  check. It runs the access units, and the probes and session services its
  baseline in `baseline/` recorded, so a session service that was not running
  proves nothing. The network counts only when `trial-checks`, which the
  trial writes after it passes, names it for that run: an offline host
  without a route skips the network probe, which then proves nothing. A
  failed health check needs the checks it names, or, when it names none, every
  check of its run.
- `boot`: a later boot check that accepted a staged system, whoever staged it,
  which an `accepted` line in `events` shows.
- `boot:` checks: the last accepted boot passed the check, as
  `boot-checks` records. A check that does not apply, such as the GPU of a
  laptop booted in integrated mode, is not recorded and proves nothing.

A failed activation needs `activation`. A failed boot check needs `boot` and
`boot:` for each check it names. Any other failure needs `activation`,
`health` and `boot`. A failure that comes back while the issue is open keeps
the proofs it still needed and adds those of the new run. An issue reported by
a release before failure classes needs every proof. So does each failure such
a release queued, even after `incidents` exists, as when a host boots an older
release again, except one whose report names a failed boot check, which needs
`boot`, or a failed build, which needs `build`. Such a release's queued
recovery closes nothing.

A recorded install queues closure only when every failure has its proof, the
active kernel, initrd and kernel modules match the booted ones, and tailscaled
and any configured sshd are active. The next successful hourly install checks
again. A PC may need a reboot. After an issue that was reported is closed, such
as by hand, the next failure opens a new one, and the failures of the closed
issue no longer count. These local checks do not test a remote login,
the desktop or the application that failed. Run
`bash scripts/test-install-report.sh` for the offline delivery and recovery test.

A desktop app keeps running the store path it started from, so an update that
a switch installs reaches it only after the app restarts.
`home-manager/modules/stale-apps.nix` starts the `stale-apps` user service at
every Home Manager activation. It looks at the apps that have a `.desktop` file
in the user profile, and names each one whose running process uses a store
path that an earlier system generation's user profile held and the current one
no longer holds, in one "Restart to use the update" popup. That store path is
the process's executable, or for a process of `bash` or `electron`, a store
path in its arguments, as in `electron /nix/store/<app>/…/app.asar`. It names an old version once:
`~/.local/state/stale-apps/notified` lists the store paths it already named,
and each run rewrites that list with the old versions still running.
`journalctl --user -u stale-apps` shows its runs.

## Heavy commands

On nixos-desktop, nixos-rog and devbox, Core's server and holders run as
systemd user services under `session.slice`. They have no shared Herdr
ceiling. The holder starts each terminal through `systemd-run --scope`
before the program executes. Shells, explicit programs, templates and
restored commands all enter `session-terminals.slice` in their own scopes.
The launcher replaces itself, preserving the terminal leader and process
group. Core's nonterminal `hc exec` and jobs launched with `heavy` use
independent scopes in `app-jobs.slice`. Core services and terminal scopes
ask systemd-oomd to prefer other candidates under pressure.

| Work | RAM | Swap | Tasks |
| --- | ---: | ---: | ---: |
| One desktop or laptop terminal | 20 GiB | 6 GiB | 4096 |
| One desktop or laptop job | 18 GiB | 4 GiB | 4096 |
| One command of Claude Code on a desktop or laptop | 12 GiB | 4 GiB | 4096 |
| All those commands from the Ghostty tabs of a PC together | 20 GiB | 6 GiB | none |
| All those commands from one Core terminal on a desktop or laptop | 20 GiB | 6 GiB | none |
| One command of Claude Code on devbox | 24 GiB | 8 GiB | 4096 |
| All those commands from one Core terminal on devbox | 32 GiB | 8 GiB | none |
| One devbox terminal or job | 32 GiB | 8 GiB | 4096 |
| One devbox factory agent or warmup scope | 32 GiB | 8 GiB | 4096 |
| All work in the devbox factory user slice | 48 GiB | 10 GiB | 16384 |

These are ceilings. No RAM is reserved. The launchers keep the caller's
priority and add no CPU quota, early memory throttle or queue.
If the kernel kills a job's worker for lack of memory, `OOMPolicy=kill`
ends that job's other workers too. A terminal uses `continue` so a killed
child does not trigger a stop of the entire terminal. The kernel can still
select the shell itself. Concurrent jobs can still exhaust the machine.

For a large shell pipeline, start the shell inside the job. For example,
`heavy zsh -c 'producer | consumer'` scopes both commands and the shell.
The calling shell evaluates `$(...)` before it starts a command, so
`heavy consumer "$(producer)"` can still fill the terminal's memory.
Stream large output directly or write it to a file. This applies in
Ghostty as well as Core.

Claude Code runs each command of its Bash and Monitor tools through
`agent-shell` (`CLAUDE_CODE_SHELL_PREFIX`, set in
`home-manager/modules/heavy.nix`). In a Ghostty tab or a Core terminal,
`agent-shell` moves itself into a new scope below `app-jobs.slice` and then
becomes the shell of the command. From a Ghostty tab the scope is in
`app-jobs-agents.slice`, which all tabs share. From a Core terminal it is in a
slice of that terminal, `app-jobs-core-<name of its scope>.slice` with `_` for
each `-`, which stops when its last command ends. So
whatever the command expands or starts counts against its own scope and not
against the tab with the agent. Process ID, folder, streams, priority and exit
code stay as they are without the prefix. In every other place, such as a
`heavy` job, a service, an SSH login or a sandbox, and when the scope cannot
start, the command runs where the agent runs. Hooks, status lines and stdio
MCP servers pass through the prefix too. They stay with the agent, because
they are short or live as long as it does.

A kernel kill in such a scope uses `continue`: the biggest process dies and
the shell lives on to report `Killed` and exit code 137. When the shell itself
grew, as in `x=$(producer)`, Claude Code shows `Exit code 1` and no output;
`oom-report` names the kill.

Two jobs of 18 GiB do not fit in the 30 GiB of a PC, so a command gets less
than a job, and the commands of all Ghostty tabs share the 20 GiB and 6 GiB
that one tab has (`nixosModules/memory.nix`). One command at its limit leaves
8 GiB for the others and 10 GiB for the desktop. When several grow at once, the
kernel kills the biggest process among them. The commands of one Core terminal
together get the limits of that terminal, beside what its own scope holds. Core
terminals share no limit. A command that needs more than 12 GiB belongs under
`heavy`, which leaves these budgets and gets the budget of a job. Commands,
terminals and jobs together can still exhaust a machine.

Claude Code's own cap, `CLAUDE_CODE_TOOL_MEMORY_LIMIT`, is not used: it leaves
swap unlimited, sets one limit for the commands of all sessions together instead
of one for each command, and creates no systemd unit. When it is on, `agent-shell` still moves the
command to its scope.

Claude Code quotes the command line once more for the prefix, so a very long
command with thousands of single quotes can fail with `E2BIG`. Write such text
with the Write tool.

Codex 0.180.0 has no setting for such a prefix: its
[config schema](https://github.com/openai/codex/blob/rust-v0.180.0/codex-rs/core/config.schema.json)
sets only the environment, the login shell and the sandbox of a command. A
[`PreToolUse` hook](https://developers.openai.com/codex/hooks) can rewrite a
command, but Codex takes the rewrite only with the decision `allow`. So the
commands of Codex, and Codex itself, stay in the scope of their tab, or of the
Claude Code command that started them.

The factory has a separate user manager. Its launchers already create
named scopes. `machines/devbox/factory-resources.nix` matches both prefixes
and limits the account's system slice by its existing UID. Each named
factory scope uses `OOMPolicy=kill`. If the account hits its ceiling,
the kernel can select a different factory job from the one that grew.
The selected job loses all its workers. The factory supervisor outside
the scope handles the missing agent or failed assessment.

The individual limit leaves room above the largest recorded peak of 17.8 GiB in 142
recent scopes. The account ceiling leaves about 15 GiB of physical RAM
outside that slice on the current machine. These are initial estimates.
Check `memory.peak`, `memory.events` and `/proc/pressure/memory` during
large runs before adjusting them.

The Nix helpers, pre-push gate and `codex-ask` already call `heavy` when
installed. Use `heavy <command> [argument...]` for a standalone full suite,
build or evaluation. `pkgs/work-scopes.nix` exports `HEAVY_ACTIVE=1` for
project scripts and checks the actual cgroup to keep nested calls in the
same job. Run Nix on the host you work on. The scope covers the
Nix client and evaluation. Builds in `nix-daemon.service`, containers
and `nixos-upgrade.service` have their own resource policies.

Before switching, inventory every server, holder, terminal and background
job from outside the session. Wait for the owner to finish any work.
Check `herdr status server` against `systemctl --user show herdr-default.service
-p MainPID -p ConditionResult`. A skipped service can leave a manually
started server in a login session. Drain that server too. Never assume
a stopped unit means the session is empty.

Start `herdr-core.service` on an empty host. This unit initializes the
default session. The long-lived owner is a transient `hc-serve-*.service`.
Compare `hc server status --json` with `systemctl --user show 'hc-serve-*.service'
'hc-hold-*.service' -p MainPID -p Slice`. A different executable or an
unmanaged listener needs investigation before reopening launches.
The packaged client refuses to start a standalone server when the user
manager is unavailable. Retained holders keep their running processes.
Only holders with the current build accept new terminals.

In a new terminal, `cat /proc/$$/cgroup` should show
`session-terminals.slice`. Compare it with `heavy cat /proc/self/cgroup`,
which should show `app-jobs.slice`. Check again after restoring a terminal.
A missing scope blocks cutover. Revert the generation only after draining
new work. Changing generations cannot move an existing process.

Run `scripts/build.sh .#checks.x86_64-linux.work-scopes` to check both
budgets, nesting and factory isolation in a disposable VM.
`scripts/build.sh .#checks.x86_64-linux.agent-scopes` runs `agent-shell`,
`heavy` jobs and growing shells in a VM with 2 GiB of RAM. The growing commands
reach first their own limit, then the shared budget, then the RAM of the
machine, and everything else in the VM has to survive.

On 2026-10-24, measurements under `heavy` used each scope's `memory.peak`.
With the combined `nix flake check`, `ci/checks.sh` peaked at 10.0 GiB.
`MemoryHigh` held it there, with 181 `high` events in `memory.events` and about
0.4 GB of swap in `memory.swap.peak`. With one evaluation per host,
`ci/checks.sh` peaked at 8.5 GiB. The ordering-cycle check, then the separate
script `ci/unit-cycles.sh` and now a step of each host job, peaked at 4.9 GiB
with one host at a time. `devenv test` peaked at 8.8 GiB.

On 2026-11-01, the same measurement gave 5.31 GiB for `ci/checks.sh` and
2.58 GiB for the ordering-cycle check with one host at a time, and 7.85 GiB and
3.68 GiB with two at a time, with no `high` or `max` event in either.

On 2026-11-13, `ci/checks.sh` alone on nixos-rog took 389 s with two hosts at
a time and its other checks after them, at a 7.9 GiB peak. With one job per
host that evaluates the system and then builds its units, one job for the
other checks, and three jobs at a time, it took 153 s at a 10.4 GiB peak, with
no `high` or `max` event. The host jobs took 27 s (devbox), 95 s
(nixos-latitude), 117 s (nixos-desktop) and 120 s (nixos-rog), the other
checks 50 s. nixos-rog's job bounds the run, so a fourth job would save only
the wait for a free slot, about 27 s.

`ci/checks.sh` evaluates each host's derivation type and `drvPath` in one
process with the public fixtures, then builds that host's units in more
processes. They run one after another, so a host job holds one evaluator heap
at a time. `nix fmt`
checks the formatter; the output gate rejects new output kinds or formatter
systems until their coverage is added. The host jobs and the job with the
other checks run three at a time (`PARALLEL_EACH_JOBS`, which `ci/checks.sh`
sets to 3 over the default of 2 in `scripts/lib/parallel-each.sh`), so a new
host adds one evaluator heap only while it runs, and at most three heaps share
the gate's job scope. `parallel_each` prints a job's output when the job ends, so the
jobs' lines never interleave. `prepare-update.sh inputs` evaluates the hosts
two at a time, the library default, when inputs moved.

The `update` workflow pins `PARALLEL_EACH_JOBS` to 3 in
`.github/workflows/update.yml`, the value `ci/checks.sh` uses, because its
runner has no `heavy` scope and a change of that value needs the runner measured
again. On
2026-11-02 the runner had 4 CPUs and 15 GiB as `free -g` shows it. In probe
run 41540059527, a `ci/update.sh` run that moved three inputs on a warm store
took 11.9 min with 3 evaluations at a time and peaked at 11.7 GiB used,
against 14.2 min and 9.2 GiB with 2; on a cold store it peaked at 12.5 GiB.
With 4 at a time, a cold run in probe run 41535294049 peaked at 14.3 GiB and
evaluated the hosts no faster than with 3.

Before the parallel evaluations start, `ci/checks.sh` fetches every flake input in
one process (`fetch_inputs` in `scripts/lib/host-systems.sh`), and so do
`prepare-update.sh inputs` and `scripts/affected-hosts.sh`, the latter for
each commit without a stored result. This lets parallel evaluations reuse
the fetched inputs.

## Switch the scheme

`theme` switches the Base16 scheme without a rebuild, on every workstation. It
takes any scheme of the theme pack, which holds every tinted-theming and
`assets/schemes` scheme ([Theme](architecture.md#theme)):

```sh
theme                      # prints the active scheme, the record's, the console and login screen scheme, and any failed apply
theme --list               # prints the slug of every scheme in the pack, one per line
theme tokyo-night-dark
```

`theme --help` lists when each app takes the new scheme: at once, at its next
start or open, or at the next login or boot. It is the one list, so this
section holds only what the help text leaves out.

Claude Code follows the scheme because its `settings.json`
(`agents/claude/settings.json`) selects `custom:scheme`, and its status line reads the pack's `statusline`
fact at its next refresh. Every segment's text reaches 4.5:1 on its background
in every scheme. The usage bars take the scheme's green, yellow and red, each
lightened or darkened only as far as 4.5:1 needs. VS Code's text, button text,
muted text such as descriptions and line numbers, and comments reach 4.5:1
contrast on the editor background in every scheme, and on the side bar too
where the scheme allows it ([Theme](architecture.md#theme)). `theme` tells
Noctalia and DMS to switch to the scheme's dark or light mode, and selects the
scheme's palette in Noctalia when another palette was picked there. kVitals in
the Plasma panel draws its text, warning and critical values in the KDE
colors, so it changes with them.

A live color scheme change can crash an Electron app; start it again. On
nixos-latitude, which has no Plasma, the GTK colors and the KDE colors and icon
theme in `~/.config/kdeglobals` follow the scheme at each app's next start. In
a niri session, niri's cursor and the dark or light preference in dconf follow
the scheme at once.

A scheme without a file in `assets/wallpapers` gets the default wallpaper
recolored to it, rendered the first time `theme` selects the scheme
([Theme](architecture.md#theme)).

The console, the login screen and the Limine boot menu keep the scheme after a
reboot. A light scheme leaves the login screen on the record's colors, because
it draws the form at 30 % opacity over the dark Jake video, where a light
scheme's dark text loses contrast. The keyboard's Aura light on nixos-rog and
the case lights on nixos-desktop do not follow the scheme. The keyboard shows
the record's color, and the case lights show the `openrgb-boot` profile. `Fn+F4`
picks another Aura effect, and asusd saves it. The effect stays until a switch
restarts asusd or the laptop reboots, because a switch or a boot restores the
record's Aura file and asusd reads it when it starts.
Telegram follows once it has loaded the palette: open Telegram's Settings, type
`loadcolors` with no text field focused, and pick
`~/.config/oruc/oruc.tdesktop-palette`; it then repaints at each switch.
[Theme](architecture.md#theme) lists the apps that keep fixed colors. The choice
lasts across deploys and reboots, and `theme <record's scheme>` goes back.
On a host without Plasma, each deploy and boot writes the record's GTK
settings to dconf until `theme --reapply` runs the reloads a moment later.

`scripts/check-theme.sh SCHEME...` switches to each scheme, checks the colour
files and a tmux server and two Neovim instances it starts, and switches back.
In a running Plasma session it also checks the KDE colors, the dark or light
set and the Glass glow. It checks VS Code's `settings.json` after each switch,
and `--contrast` also checks, in every scheme, the text contrast of the VS Code
theme, the Claude Code status line, the KDE colours, and the text each app
draws on an accent. The `theme-contrast` flake check runs the same contrast
checks on the built pack before each push.
`--host nixos-latitude` runs it there.

A scheme that tinted-theming lacks goes in `assets/schemes`
([architecture.md](architecture.md#theme)).

## Dictation

Superwhisper (`home-manager/profiles/personal.nix`) runs on nixos-rog and
nixos-desktop. It types a single-line dictation into the focused field through
its addon for fcitx5, an input method that KWin starts for apps that use text
input, and pastes other dictations. `nixosModules/fcitx5.nix`, which both PCs
import, sets up fcitx5 with the layout of `services.xserver.xkb.layout` and
points `kwinrc`'s `[Wayland]` `InputMethod` at it. `personal.nix` writes the
addon's file, `~/.local/share/fcitx5/addon/superwhisper.conf`, with the
library of the Superwhisper that is installed. Superwhisper writes that file
itself, with the path of the version that runs then, when you accept its
"Better text insertion available" offer, and does not update it later. The next
Home Manager activation moves such a file to a `.hm-backup-` copy beside it,
which fcitx5 does not load, and links the managed one.

KWin starts fcitx5 at login and starts it again when `InputMethod` changes, and
fcitx5 loads the addon when it starts. To load a new addon file without a new
login, make KWin start fcitx5 again:

```sh
v=$(kreadconfig6 --file kwinrc --group Wayland --key InputMethod)
kwriteconfig6 --file kwinrc --group Wayland --key InputMethod --notify ""
sleep 2
kwriteconfig6 --file kwinrc --group Wayland --key InputMethod --notify "$v"
sleep 5
ls "$XDG_RUNTIME_DIR/superwhisper-fcitx5.sock"
```

The last command finds `superwhisper-fcitx5.sock` once fcitx5 has loaded the
addon; until then Superwhisper pastes. Once fcitx5 saves its settings, it reads
its own copy in `~/.config/fcitx5/profile`, so delete that file after a layout
change. fcitx5's XDG autostart entry is hidden, so in Plasma only KWin starts
fcitx5, and niri on nixos-rog does not start it at login, so Superwhisper pastes
there. Choosing None under System Settings, Keyboard, Virtual Keyboard lasts
only until the next Home Manager activation. Superwhisper then offers its
insertion again; do not accept it, because Nix owns the addon file it writes.

In Plasma, Superwhisper's hold key, F9, works only after Superwhisper opens a
global shortcuts session with the desktop portal, `xdg-desktop-portal`. Its
helper asks the portal once when the daemon starts, with a 2 s timeout, and
turns the key off until Superwhisper restarts when the portal does not answer
in time. The same check at start also turns off typing through the portal's
remote desktop interface. On 2026-12-11 the portal on nixos-rog took 10.4 s to
start at login, and F9 did nothing until Superwhisper was restarted.
`personal.nix` therefore starts `superwhisper.service` after
`xdg-desktop-portal.service`. Pressing F9 starts a recording once the key is
bound. When it does not, `journalctl --user -b | grep -E 'superwhisper[0-9]+_[13]"'`
shows what the helper of each daemon run asked the portal: `_1` is its request
to open the session and `_3` its request to bind the keys, both named with the
helper's PID. No lines with the PID of the current helper mean it never asked,
and `systemctl --user restart superwhisper` makes it ask again.

## Gaming

`features.gaming` turns this on for nixos-desktop and nixos-rog
(`nixosModules/gaming.nix`, `machines/<host>/gaming.nix`,
`home-manager/modules/gaming.nix`).

- Steam offers GE-Proton (`proton-ge-bin` from nixpkgs), Proton-CachyOS
  (`pkgs/proton-cachyos.nix`) and Proton-Wineland (`pkgs/proton-wineland.nix`)
  besides Valve's own Proton. All three carry the wine.inf fix in
  `pkgs/proton-tarball/reapply-wine-inf.py`, which applies a new release's
  `wine.inf` to a prefix an older release made; nixpkgs lacks it
  (NixOS/nixpkgs#581490). The update workflow moves the two local packages
  ([Apps](updates.md#apps)).
- Proton uses ntsync once the `ntsync` module has made `/dev/ntsync`.
- The login limit `nice -8` lets wineserver raise game threads.
- nixos-desktop's Steam sets `PROTON_FSR4_UPGRADE=1`, which upgrades FSR 3.1
  games to FSR 4 on the RX 7900 XTX, and `MANGOHUD=1`. gamescope is installed
  without `capSysNice`, which breaks it inside Steam (NixOS/nixpkgs#351516).
- nixos-rog's Steam runs Vulkan on the Radeon
  (`VK_LOADER_DRIVERS_SELECT=*radeon*`), so the RTX 4070 sleeps, and sets
  `MANGOHUD=1`. `game-nvidia %command%` runs a game on the RTX with
  `PROTON_DLSS_UPGRADE=1` and the HUD pinned to the RTX. A game started on AC
  holds the Performance profile until it exits, also when AC is unplugged
  meanwhile.

### Launch options

Type these in a game's Steam properties. None of them suits a game with
anti-cheat or an online game; those stay on Valve's Proton without options.

| Option | Use |
| --- | --- |
| `game-nvidia %command%` | nixos-rog, a game for the RTX 4070 |
| `PROTON_FSR4_INDICATOR=1 %command%` | the FSR 4 watermark, to see that the upgrade works |
| `PROTON_USE_OPTISCALER=1 %command%` | GE-Proton, Proton-CachyOS or Wineland, an offline game that offers DLSS 2+, FSR 2+ or XeSS |
| `ENABLE_LAYER_MESA_ANTI_LAG=1 %command%` | nixos-desktop, a game with Anti-Lag 2 |
| `PROTON_DXVK_LOWLATENCY=1 %command%` | Proton-CachyOS or Wineland, a DirectX 9 to 11 game without frame generation |
| `PROTON_VKD3D_LOWLATENCY=1 %command%` | Proton-CachyOS, a DirectX 12 game without frame generation |
| `MANGOHUD=0 gamescope --mangoapp -w <width> -h <height> -f -F fsr -- %command%` | nixos-desktop, the game at a lower size scaled up with FSR 1 |

The FSR 4 and DLSS options download the DLL at a game's first start; the
version follows the manifest that GE-Proton's README names.

### MangoHud

`home-manager/modules/gaming.nix` writes `~/.config/MangoHud/MangoHud.conf` from
a theme renderer (colors, font, position, the preset order and, on nixos-rog,
`pci_dev` of the Radeon), and `~/.config/MangoHud/presets.conf` with the rows of
each layout. On nixos-rog, `game-nvidia` points MangoHud at
`MangoHud-nvidia.conf`, the same file with the RTX's `pci_dev`, through
`MANGOHUD_CONFIGFILE`, and at `presets-nvidia.conf` through
`MANGOHUD_PRESETSFILE`. On nixos-rog the layouts leave out the rows MangoHud
0.8.4 drew as 0 or nonsense on both laptop GPUs: junction and memory
temperature, fan, voltage and power limit (the RTX showed a fan of 1024%). They
also leave out CPU power on the Radeon, where it read 0.0 W, while the RTX
layouts keep it. nixos-desktop's RX 7900 XTX shows every row.
`overlays/mangohud.nix` keeps MangoHud from reading an NVIDIA GPU that
`pci_dev` does not name, so a game on the Radeon leaves the RTX asleep; the
limits of that patch are in [RTX 4070 sleep](nixos-rog.md#rtx-4070-sleep).
`MANGOHUD_CONFIG=read_cfg` would draw every preset row twice in MangoHud 0.8.4,
and that variable splits a PCI address at its colons.

The HUD starts on full detail; Right Shift+F10 moves to the panel layout, then
the compact one. Rows live only in `presets.conf`, because MangoHud applies
`MangoHud.conf` after the preset and its row settings would win in every
layout. Use GOverlay only to preview other settings: Home Manager owns these
files, so copy a setting you keep into the module.

The extra rows each read one sysfs file: EPP and the sched_ext scheduler on
both PCs, and the platform profile and AC on nixos-rog only.
