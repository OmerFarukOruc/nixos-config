# Private secrets snapshot

The tools that bind a host's encrypted secrets, kept outside this public
repository, to a reviewed public revision. A **snapshot** is one host's set of
sops files. Its **manifest** lists each file with its sha256. Its **digest** is
the sha256 of the manifest. A public revision commits a **lock** that names the
digest of each host's snapshot, so a review of the revision is a review of the
exact ciphertext each host gets.

No host uses this yet. It holds no secret, recipient or policy, and the flake
check `secrets-snapshot` proves it on synthetic keys and ciphertext only. The
migration steps that remain are under [Integration](#integration).

## Files

- `default.nix`: `import ./secrets-snapshot { inherit pkgs; }` gives `schema`,
  `verify` and `resolver`, the `secrets-snapshot` program.
- `verify.nix`: the evaluation guard. It uses builtins only.
- `resolver.sh`: the program's source.
- [`ci/secrets-snapshot.nix`](../ci/secrets-snapshot.nix) and
  [`ci/secrets-snapshot/test.sh`](../ci/secrets-snapshot/test.sh): the flake
  check. `ci/checks.sh` builds it with the other flake checks.

## Formats

All three formats carry `schema`, now 1. A change to any of them raises
`schema` in `default.nix`, and the program and `verify.nix` accept only that
one, so a revision never reads a snapshot made for another format.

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
administrator, share one.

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
one bundle per host and `lock.json`. A host's bundle holds exactly the files
whose readers name it. A shared file is the same bytes in every bundle. It
refuses a file whose sops recipients are not exactly the administrators plus
its readers, a file that is not sops ciphertext for age recipients alone, a
file in STORE that the policy lacks, and the reverse. The output depends only
on the policy's content and the files' bytes. Key order, umask, time zone and
file times do not change it.

`secrets-snapshot stage LOCK HOST INBOX STATE` runs on the host. INBOX is
where the trusted delivery path leaves bundles. STATE is an existing private
directory given by an absolute path. The command reads the digest that LOCK
names for HOST. When `STATE/snapshots/<digest>` exists, it checks the copy
again and prints its path without reading INBOX, so a rollback works offline.
Otherwise it copies `INBOX/<host>-<digest>.tar` into a temporary directory
inside `STATE/snapshots`, checks that the bundle holds only `manifest.json`
and regular files in `files/`, unpacks it and verifies it. It then makes it
read-only, syncs it, renames it to `STATE/snapshots/<digest>` and prints that
path. A run takes `STATE/lock` first, so runs never overlap.

Nothing deletes a verified snapshot. A staged copy that no longer matches its
digest moves to `STATE/quarantine/<digest>.<time>.<pid>` and is never used;
the next delivery stages it again. The only thing a run removes is a
`.partial-*` directory that a stopped run left before its rename, which never
held a verified snapshot.

`secrets-snapshot verify DIR HOST DIGEST SCHEMA KIND` checks a directory
without changing anything.

| Exit | Meaning | What the host keeps |
|---|---|---|
| 0 | Printed the verified staged path. | |
| 2 | Usage error, or a host name with characters outside `[a-z0-9-]`. | Everything. |
| 40 | `bundle` refused the policy, the store or OUT. | OUT is not created. |
| 41 | The lock is unreadable, has another schema or no kind, or names no snapshot or a malformed digest for HOST; or the staged snapshot under that digest was made for another host or kind. | Everything, the staged snapshot included. |
| 42 | The bundle has not been delivered yet. The revision is not eligible on this host. | Everything. |
| 43 | INBOX or the bundle cannot be read, such as when the delivery's credentials are missing. | Everything. |
| 44 | The bundle is truncated, holds other entries, or does not match the digest, host, kind or schema. | Everything. Nothing is staged. |
| 45 | Another run held `STATE/lock` for `SECRETS_SNAPSHOT_LOCK_SECONDS` (default 300). | Everything. |
| 46 | STATE is relative, `/`, a symlink, missing or not writable. | Everything. |
| 47 | A write in STATE failed, such as on a full disk. | Every verified snapshot. The next run clears a partial copy. |

Before it reads INBOX, every run has moved a staged copy that no longer
matches its digest to quarantine, whatever its exit.

`SECRETS_SNAPSHOT_CRASH_AT` exists only for the test. It stops the program
with SIGKILL at a named point to stand in for a power cut.

## The evaluation guard

`verify { lock; host; kind; src; needs; }`, from `default.nix`, returns
`{ digest, host, kind, schema, files.<name>, marker }` or throws. It throws
unless the lock has this revision's schema and the expected kind and names a
digest for the host; `src` holds exactly `manifest.json` and `files/`; the
manifest's sha256 is that digest; the manifest names this schema, kind and
host; the files are exactly the manifest's regular files at its hashes; and
every name in `needs` is among them. `marker` is the text a system writes to
`etc/secrets-snapshot`: `kind=`, `host=` and `digest=` lines.

A system makes every use of its toplevel depend on the result with
`builtins.seq`, so an evaluation without the reviewed snapshot reaches no
derivation at all. Reading a file through `files.<name>` copies that
ciphertext into the Nix store, as sops-nix already does with a `sopsFile`.

## What the check proves

The flake check runs `ci/secrets-snapshot/test.sh` in the build sandbox with
age 1.4 hybrid keys and sops from the secrets toolchain, and a Nix with its own
store under the build directory. It shows that:

- Each host's bundle holds exactly the files that name it, readable with that
  host's key, and no host's key opens a file outside its bundle.
- A second bundle of the same inputs, with keys reordered and another umask,
  time zone and file times, is byte-identical.
- `bundle` refuses each policy and store fault listed above.
- `stage` stages, reuses offline and refuses each lock, delivery, bundle and
  STATE fault in the exit table, with STATE unchanged.
- A damaged staged copy is never used and stays in quarantine.
- A SIGKILL before the rename leaves no snapshot under its final name; one
  after it leaves a complete one. The next run clears the partial copy.
- A run that cannot take `STATE/lock` stages nothing, and four parallel runs
  end with one verified snapshot.
- A synthetic public flake whose `secrets` input defaults to a placeholder
  refuses to evaluate without `--override-input secrets path:<staged>`, and
  refuses another host's snapshot, a changed or extra file, a missing needed
  file, another schema, a fixture snapshot or lock, and a lock that names
  another host's snapshot.
- A changed shared file changes exactly its readers' digests and the system's
  derivation, with the code unchanged. Each revision evaluates only with its
  own snapshot. With the inbox gone, a rollback to the first revision reuses
  its staged snapshot and evaluates to the first system's derivation again,
  and both snapshots stay.

## Integration

These steps remain before any host uses a snapshot. Each one needs its own
review.

1. **One staged path per run.** The hourly install
   (`scripts/upgrade-lifecycle.sh`), `deploy.sh`, `scripts/eval.sh`,
   `scripts/lib/work-copy.sh` and `scripts/affected-hosts.sh` run `stage`
   once against the lock of the revision they handle. They then pass the same
   `--override-input secrets path:<staged>` to the evaluation, the build, the
   comparison with the running system, the deploy, a resumed run and a
   rollback. None of them fetches between those steps.
2. **Generations record their digest.** Each installed generation records the
   digest it was built from. A rollback calls `stage` with the lock of the
   revision it returns to, so it reuses that snapshot offline. A generation
   without a recorded digest is not eligible for rollback.
3. **The installer check learns the marker.** `check_secrets_layout` in
   `scripts/lib/deploy-target.sh` keeps refusing `kind=fixture`. It accepts
   `kind=live` only when `host=` is the target and `digest=` is the digest the
   revision's lock names for it, for the system and each specialisation.
4. **A public input.** `flake.nix` gains a `secrets` input with
   `flake = false` whose default is a public placeholder, so a caller that
   does not override it, an old updater included, gets an evaluation error.
   Fixture systems for CI keep their own lock and `kind=fixture` snapshots.
5. **Delivery.** The trusted deployment path leaves each host's bundle in its
   INBOX before the matching public revision becomes eligible. Until it
   arrives, `stage` exits 42 and the host stays on its generation. The
   transport, its credentials and the private store need Omer's approval.
6. **Retention.** Nothing deletes a snapshot automatically. A later change may
   remove a snapshot that no retained generation records, and only with
   review.
7. **Reporting.** The hourly install reports each nonzero exit through its
   existing install reports.

## Limits

- Durability rests on fsync and rename. The test stops the program with
  SIGKILL, which keeps the page cache, so it does not prove a real power cut.
- The lock is per STATE. Two runs with different STATE directories for one
  host are not serialized.
- INBOX stands in for the delivery path. A real transport, its credentials and
  their failure modes are not tested.
- `bundle` reads only age recipients in YAML or JSON sops files. A file with
  PGP, cloud KMS, Vault or key groups is refused.
- The evaluation proof uses a synthetic flake, not a NixOS system with
  sops-nix. Hosts' activation, boot and the installers are unchanged.
