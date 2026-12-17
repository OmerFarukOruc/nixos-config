# Private secrets snapshot

The tools that bind a host's encrypted secrets, kept outside this public
repository, to a reviewed public revision. A **snapshot** is one host's set of
sops files. Its **manifest** lists each file with its sha256. Its **digest** is
the sha256 of the manifest. A public revision commits a **lock** that names the
digest of each host's snapshot, so a review of the revision is a review of the
exact ciphertext each host gets.

No host uses this yet: `secrets-snapshot/lock.json` does not exist, so every
host still reads the files tracked in `secrets/`. CI already evaluates every
host through it with public fixtures. This folder holds no secret, recipient or
policy. [The switch](#the-switch) says how the hosts move to it.

## Files

- `schema.nix`: the schema number, read by `verify.nix` and built into the
  program.
- `default.nix`: `import ./secrets-snapshot { inherit pkgs; }` gives `schema`,
  `verify` and `resolver`, the `secrets-snapshot` program. `verify` needs no
  `pkgs`.
- `verify.nix`: the evaluation guard. It uses builtins only.
- `resolver.sh`: the program's source.
- `placeholder/`: the default of the flake input `secrets`, without a snapshot.
- `lock.json`: the live lock, once the secrets leave this repository.
- [`ci/secrets-snapshot.nix`](../ci/secrets-snapshot.nix) and
  [`ci/secrets-snapshot/test.sh`](../ci/secrets-snapshot/test.sh): the flake
  check. `ci/checks.sh` builds it with the other flake checks.

## Formats

All three formats carry `schema`, now 1. A change to any of them raises it in
`schema.nix`. One extension of the policy did not: two recipients for a host whose
key changes. Only `bundle` reads the policy, on the private side. A program from
before the extension refuses such a policy (exit 40) and writes nothing, and
bundles and locks keep their format, so every program of schema 1 reads them.

The program and `verify.nix` accept only the schema of their own revision, and
neither a caller's argument nor the environment changes it: `verify` has no
`schema` parameter, and the wrapper that `default.nix` builds sets
`SECRETS_SNAPSHOT_SCHEMA` from `schema.nix` whatever the caller's environment
says. `resolver.sh` run on its own, outside that wrapper, takes the variable
from the environment. So a revision never reads a snapshot made for another
format.

The **policy** is private. It names each administrator's and each host's
recipient, and the readers of each file:

```json
{
  "schema": 1,
  "admins": ["age1pq1..."],
  "hosts": { "<host>": "age1pq1..." },
  "files": { "<host>.yaml": ["<host>"], "shared.yaml": ["<host>", "<other-host>"] }
}
```

A host that reads no file still gets a snapshot, with no files. Every reader
has its own recipient: the policy is refused when two hosts, or a host and an
administrator, share one. A host's value is one recipient, or, while its key
changes, a list of exactly two different ones, the old and the new. Each file it
reads must then name both.

A **bundle** is `<host>-<digest>.tar`, holding `manifest.json` and `files/`.
The manifest is compact JSON with sorted keys and no final newline:

```json
{"files":{"shared.yaml":"<sha256>"},"host":"<host>","kind":"live","schema":1}
```

`kind` is `live` for a host and `fixture` for public CI, which never runs on a
host.

The **lock** is public, committed as reviewed:

```json
{ "hosts": { "<host>": "<digest>" }, "kind": "live", "schema": 1 }
```

## The program

`secrets-snapshot bundle [--kind live|fixture] POLICY STORE OUT` runs on the
private side. STORE holds the sops files. It writes a new directory OUT with
one bundle per host and `lock.json`. It copies the policy and each file once
into a private directory, checks the copies and builds every bundle from them.
An edit made after a file has been copied reaches no bundle. An edit made
earlier in the run, before that file is copied, is included. Copying is not
atomic, so the policy and the files must not change while they are being
copied. A host's bundle holds
exactly the files whose readers name it. A shared file is the same bytes in
every bundle.

It refuses a file whose sops recipients are not exactly the administrators
plus its readers, a file in STORE that the policy lacks, and the reverse. It
accepts only sops YAML (`.yaml`, `.yml`) or JSON (`.json`) that is a single
document, whose metadata names age recipients and no other kind of key, whose
every value, `false` and `null` included, and `mac` field are each exactly
one sops token, and whose every YAML comment is exactly one comment token or a
bare `#`. A token is `ENC[AES256_GCM,data:...,iv:...,tag:...,type:...]` with
canonical base64 data, a canonical base64 32-byte IV and 16-byte tag, and
nothing before or after it, not even a newline. That refuses a value an
`_unencrypted` key or an `encrypted_regex` left in plaintext, and plaintext
inside or after something shaped like a token. Keys stay readable, as in every
sops file. These checks are syntax only: without a key it neither verifies the
MAC nor decrypts, so it does not show that the data in a token is ciphertext.
The output depends only on the policy's content and the files' bytes. Key order, umask, time zone and file times do not change it.

`secrets-snapshot stage LOCK HOST INBOX STATE` runs on the host. INBOX is
where the trusted delivery path leaves bundles. STATE is an existing private
directory given by an absolute path. The command reads the digest that LOCK
names for HOST. When `STATE/snapshots/<digest>` exists, it checks the copy
again, makes sure it is read-only and synced, and prints its path without
reading INBOX, so a rollback works offline.
Otherwise it copies `INBOX/<host>-<digest>.tar` into a temporary directory
inside `STATE/snapshots`, checks that the bundle holds only `manifest.json`
and regular files in `files/`, unpacks it and verifies it. It then renames it to
`STATE/snapshots/<digest>`, makes it read-only, syncs it and the directory that
names it, checks that nothing in it is writable and prints that path. The reuse
above runs the same last step, so a run stopped between the rename and that
step is completed by the next one, online or offline. A run takes
`STATE/lock` first, so runs never overlap.

Nothing deletes a verified snapshot. A staged copy that no longer matches its
digest moves to `STATE/quarantine/<digest>.<time>.<pid>` and is never used;
the next delivery stages it again. The only thing a run removes is a
`.partial-*` directory that a stopped run left. A run stopped before its
rename can leave part or all of the copied bundle and a verified copy there;
one stopped after it leaves only the copied bundle, since the snapshot already
has its final name. Nothing in that directory ever had a final name, so no run
printed it.

`secrets-snapshot verify DIR HOST DIGEST KIND` checks a directory without
changing anything, against the program's own schema.

| Exit | Meaning | What stays |
|---|---|---|
| 0 | Printed the verified, read-only staged path. | |
| 2 | Usage error, or a host name with characters outside `[a-z0-9-]`. | STATE. |
| 40 | `bundle` refused the policy, the store or OUT. | OUT is not created. |
| 41 | The lock is unreadable, has another schema or no kind, or names no snapshot or a malformed digest for HOST; or the staged snapshot under that digest was made for another host or kind. | STATE, that staged snapshot included. |
| 42 | The bundle has not been delivered yet. The revision is not eligible on this host. | Every verified snapshot. |
| 43 | INBOX or the bundle cannot be read, such as when the delivery's credentials are missing. | Every verified snapshot. |
| 44 | The bundle is truncated, holds other entries, or does not match the digest, host, kind or schema. | Every verified snapshot. Nothing is staged. |
| 45 | Another run held `STATE/lock` for `SECRETS_SNAPSHOT_LOCK_SECONDS` (default 300). | STATE. |
| 46 | STATE is relative, `/` under any name (`//`, `/.`, a symlink to `/` with a trailing slash), a symlink or missing, or its `snapshots`, `quarantine` or `lock` cannot be created. | STATE. |
| 47 | A write in STATE failed, such as on a full disk, including the copy of a readable bundle into STATE. | Every verified snapshot. The next run clears a partial copy and completes a snapshot it could not make read-only. |

Before it reads INBOX, a run that finds a staged copy that no longer matches
its digest moves it to quarantine, whatever its exit. So exits 42 to 44 and 47
can leave STATE changed by that move, never by a change to a verified
snapshot.

`SECRETS_SNAPSHOT_CRASH_AT` and `SECRETS_SNAPSHOT_PAUSE_AT` exist only for the
test. The first stops the program with SIGKILL at a named point, the way an
interrupted run stops; the page cache survives, so it is not a power cut. The
second makes `bundle` wait after its first host until the test lets it go.

## The evaluation guard

`verify { lock; host; kind; src; needs; }`, from `default.nix` or
`verify.nix` alike, takes no other argument, so a caller cannot pass its own
schema. It returns
`{ digest, host, kind, schema, files.<name>, marker }` or throws. It throws
unless the lock has this revision's schema and the expected kind and names a
digest for the host; `src` holds exactly `manifest.json` and `files/`; the
manifest's sha256 is that digest; the manifest names this schema, kind and
host; the files are exactly the manifest's regular files at its hashes; and
every name in `needs` is among them. `marker` is the text a system will write
to `etc/secrets-snapshot`: `kind=`, `host=` and `digest=` lines. The
installers compare it with the lock before they activate a system
([Installers](#installers)).

A system makes every use of its toplevel depend on the result with
`builtins.seq`, so an evaluation without the reviewed snapshot reaches no
derivation at all. Reading a file through `files.<name>` copies that
ciphertext into the Nix store, as sops-nix already does with a `sopsFile`.

## The flake input

The flake input `secrets` is a folder with one folder per host, `<host>/`,
each a staged snapshot. Its default, `placeholder/`, holds none. A caller
overrides it with `--override-input secrets path:<folder>`:

- a host's own snapshot, with that one host folder, from `secrets_input`;
- the public fixtures in `ci/secrets-fixtures/`, with all four hosts and their
  own `lock.json` of kind `fixture`, so one folder serves every host. Their
  values are the word `fixture`, encrypted to keys that nobody kept.

`nixosModules/secrets.nix` verifies the host's folder and gives each file as
`config.oruc.secretFiles."<name>"`, which every `sopsFile` names. Which lock
it verifies against depends on the input and the revision:

| Input | Revision | The host reads |
|---|---|---|
| the fixtures | any | the fixtures, against `ci/secrets-fixtures/lock.json`; the system carries `kind=fixture` and refuses activation (`nixosModules/secrets-fixture.nix`) |
| any other | has `secrets-snapshot/lock.json` | the snapshot that lock names, or the evaluation fails; the system carries `kind=live` |
| any other | has no such lock | the files tracked in `secrets/`; the system carries no marker |

Committing `lock.json` is therefore the switch. Only a read of a secret file or
of the system itself runs the check, so every other option evaluates without a
snapshot. The boot test `devbox-boot-bios` is the one flake check that runs it.
`builtins.getFlake` does not see `--override-input`, so what calls it, such as
the unit-cycle check of `ci/checks.sh`, evaluates each host with the default
input: with the tracked files until the lock exists. No such caller reads a
secret file or a system, so each also evaluates with a lock and no snapshot.

Scripts take the arguments from `scripts/lib/secrets-input.sh`:

- `secrets_input LOCK HOST STATE` stages a host's snapshot and adds it to the
  Nix store as the input, with a garbage collection root in `STATE/roots`. It
  gives no argument for a revision without a lock, so older revisions still
  build.
- `secrets_fixtures ROOT` gives the fixtures. `ci/checks.sh`,
  `ci/build-hosts.sh`, `scripts/prepare-update.sh` and, for a commit with a
  lock, `scripts/affected-hosts.sh` use them, so none needs a private file.
- `secrets_input_for ATTRIBUTE` serves `scripts/eval.sh`, `scripts/build.sh`,
  `scripts/run-unit-on-rog.sh` and `scripts/check-secrets.sh`: with a lock, this
  host's own snapshot for its own attributes and the fixtures for any other. It
  stages in `SECRETS_SNAPSHOT_STATE`, by default
  `${XDG_STATE_HOME:-~/.local/state}/secrets-snapshot`.

Bundles come from `SECRETS_SNAPSHOT_INBOX`, by default
`/var/lib/secrets-snapshot/inbox`.

A new secret file or key needs a fixture: add it to `ci/secrets-fixtures.json`
and run `scripts/make-secrets-fixtures.sh` in the dev shell. `ci/checks.sh`
builds each host's sops manifest, which fails when the fixtures lack a declared
key.

## What the check proves

The flake check runs `ci/secrets-snapshot/test.sh` in the build sandbox with
age 1.4 hybrid keys and sops from the secrets toolchain, and a Nix with its own
store under the build directory. It shows that:

- Each host's bundle holds exactly the files that name it, readable with that
  host's key, and no host's key opens a file outside its bundle.
- A second bundle of the same inputs, with keys reordered and another umask,
  time zone and file times, is byte-identical. A bundle paused after its
  first host, while the shared file and the policy change, still writes the
  same bundles.
- `bundle` refuses each policy and store fault listed above, including a
  value left in plaintext in YAML or JSON, a plaintext `false` or `null`, a
  second document, a plaintext comment on its own line or after a value,
  plaintext inside or after a token-shaped comment, value or `mac` field, a
  token of the wrong length, grouping or padding or with a final newline, and
  an unsupported format. It accepts the bare `#` that sops leaves as it is.
  Host names that match its own working entries, such as `capture`, `work`
  and `out`, bundle normally.
- `stage` stages, reuses offline and refuses each lock, delivery, bundle and
  STATE fault in the exit table. A refused lock leaves STATE unchanged; the
  other refusals leave every verified snapshot unchanged. A schema in the
  environment does not change what it reads.
- A damaged staged copy is never used and stays in quarantine.
- A run stopped with SIGKILL before the rename leaves no snapshot under its
  final name; one stopped after it leaves a complete, still writable one. The
  next run, offline where it can be, ends with the read-only snapshot and no
  partial copy.
- A STATE whose `snapshots`, `quarantine` or `lock` cannot be created exits
  46. A run that cannot create its temporary directory in `STATE/snapshots`,
  or cannot copy a readable bundle into STATE, exits 47 and leaves nothing
  behind. A run that fails to make a snapshot read-only after its rename also
  exits 47, and keeps the snapshot under its final name for the next run to
  finish; the check does not provoke that failure.
- A run that cannot take `STATE/lock` stages nothing, and four parallel runs
  end with one verified snapshot.
- A synthetic public flake that imports `default.nix` without `pkgs` and
  whose `secrets` input defaults to a placeholder refuses a `schema` argument
  and refuses to evaluate without `--override-input secrets path:<staged>`, and
  refuses another host's snapshot, a changed or extra file, a missing needed
  file, another schema, a fixture snapshot or lock, and a lock that names
  another host's snapshot.
- A changed shared file changes exactly its readers' digests and the system's
  derivation, with the code unchanged. Each revision evaluates only with its
  own snapshot. With the inbox gone, a rollback to the first revision reuses
  its staged snapshot and evaluates to the first system's derivation again,
  and both snapshots stay.
- `secrets_input` gives no argument for a revision without a lock and for an
  undelivered bundle, and otherwise an input with which that host evaluates and
  another does not, also after a garbage collection.

## Installers

Every host has the program and an empty inbox before the first lock exists, so
the lock is only data. A run of an installer calls `secrets_input` once, with the
lock of the revision it installs, and gives the same arguments to every
evaluation and build of that run. The path it passes is a store path that
nobody can change in between.

| Installer | The program | STATE |
|---|---|---|
| the hourly install and `upgrade` (`scripts/upgrade-lifecycle.sh`) | of the running system | `/var/lib/secrets-snapshot` |
| `deploy.sh`, on the target | built from the candidate | `~/.local/state/secrets-snapshot` of the deploy user |
| `scripts/install-host.sh`, on a NixOS installer | built from the unpacked commit | temporary |

All three read `/var/lib/secrets-snapshot/inbox`, the last one under `/mnt`.

When the bundle is missing or cannot be used, the run ends before it evaluates
anything. The host keeps its running system, boot default and services. `deploy.sh`
exits 88. The hourly install reports the reason like a failed build
([Failures and notifications](../docs/workstations.md#failures-and-notifications)).
It leaves `/var/lib/nixos-upgrade/snapshot-wait`, and the next hourly run after
any bundle arrives tries again, also within the six hours that a failed `main`
waits.

Before anything activates, `check_secrets_layout` in
`scripts/lib/deploy-target.sh` compares the `etc/secrets-snapshot` of the system
and of every specialisation with this host and the digest in the lock
([Secrets](../docs/architecture.md#secrets)). Then `check_secrets_open` proves that
the keys on the host open every file the system installs, with or without a lock.
A bundle made for another key of the host, or a host that lost its key, ends
there (exit 89), and the host keeps its running system, boot default and secrets.

A rollback activates a system that is already built. Its encrypted files are in
the Nix store as part of it, so it needs no bundle, no staged snapshot and no
network.

## Delivery

`scripts/deliver-secrets.sh FOLDER` changes the secrets of every host. FOLDER
holds `policy.json` and the sops files in `secrets/`, committed in a private Git
repository. Run it on a PC that deploys, from an up-to-date checkout of this
repository:

1. Edit the files in FOLDER and commit them there. The script refuses
   uncommitted changes, and it reads the commit.
2. Run `scripts/deliver-secrets.sh FOLDER`. It builds the bundles, sends each
   host only its own one over the connection `deploy.sh` uses, and prints
   `delivered`, `already there`, `unreachable` or `failed` for each. A bundle
   appears in the inbox whole, under its final name, or not at all.
3. Commit `secrets-snapshot/lock.json`, which the script wrote, and push it to
   `main`. Each host installs it at its next hourly run.

The script writes the lock only after every host has its bundle (exit 3
otherwise), so there is no lock to push before the delivery. For a host that
stays offline, name it with `--offline-ok HOST`. It then keeps its system after
the push. Run the same command again when the host is back: the same commit of
FOLDER gives the same bundles, the lock does not change, and the next hourly run
of the host installs it.

The lock holds host names and digests only. No host gets access to the private
repository, and nothing of FOLDER but the lock reaches this checkout.

A bundle goes to a NixOS installer instead with
`--installer HOST=LOGIN@ADDRESS`, for a first install
([nixos-desktop](../docs/install-nixos-desktop.md),
[nixos-latitude](../docs/install-nixos-latitude.md)).

## Retention

Nothing deletes a bundle in the inbox, a snapshot in STATE or a root in
`STATE/roots`. Each is as large as the host's sops files. Delete one by hand only
when no generation of the host names its digest:

```sh
grep -hs ^digest= /nix/var/nix/profiles/system-*-link/etc/secrets-snapshot | sort -u
```

Deleting one that a generation names breaks no rollback. It only stops that
host from building the generation's revision again without a new delivery.

## The switch

Committing the first `lock.json` moves every host to its snapshot.
Until then each reads the files in `secrets/`. The order is:

1. Every host runs a system with the installers above:
   `test -d /var/lib/secrets-snapshot/inbox` on it succeeds.
2. FOLDER holds the same sops files as `secrets/`, and
   `scripts/deliver-secrets.sh` has delivered them.
3. The commit with `lock.json` reaches `main`.
4. After every host runs a system with `kind=live`, a later commit deletes
   `secrets/` and the branch for tracked files in `nixosModules/secrets.nix`.

A host whose running system is older than these installers cannot install a
revision with a lock by itself. Its evaluation fails, because it passes no
snapshot, and it keeps its system. Deliver its bundle and run `./deploy.sh HOST
switch` from a checkout of `main`: the deploy brings its own installer. Until the
lock names another snapshot, a revert of the commit in step 3 is the way back.

## Limits

- Durability rests on fsync and rename. The test stops the program with
  SIGKILL, which keeps the page cache, so it does not prove a real power cut.
- `bundle` checks the syntax of each file, not its MAC or that it decrypts,
  because the private side need not hold a host key. Base64 inside a
  well-formed token could still encode readable text. Keys in a sops file stay
  readable.
- The lock is per STATE. Two runs with different STATE directories for one
  host are not serialized.
- The flake check fills INBOX by hand. The VM tests `upgrade-secrets` and
  `fresh-install` deliver over SSH to a VM; no test covers Tailscale SSH.
- `bundle` accepts only age recipients in YAML or JSON sops files. A file
  with PGP, cloud KMS, Vault or key groups, or a dotenv, INI or binary sops
  file, is refused.
- The evaluation proof of this check uses a synthetic flake. `ci/checks.sh`
  evaluates every NixOS host with the public fixtures and, until
  `secrets-snapshot/lock.json` exists, with its tracked secrets. The manifest
  builds use the fixtures. The VM test `upgrade-secrets` covers activation, boot
  and the installers with a small synthetic host.
