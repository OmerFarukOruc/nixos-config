# Secrets toolchain

This folder builds the tools that make and read encrypted secrets, `age`
(with `age-keygen` and `age-inspect`), `sops` and `secretspec`, and a check
that they work with hybrid post-quantum age keys. It holds no secret,
recipient or policy, and it needs nothing but nixpkgs, so a public clone, a CI
runner and another repository can all build it.

## Interface

Contract version 1. A change that breaks a consumer raises `contractVersion`.

`import ./secrets-toolchain { inherit pkgs; }` returns:

| Attribute | Value |
| --- | --- |
| `contractVersion` | `1` |
| `versions` | the version of each tool, such as `{ age = "1.4.0"; ... }` |
| `tools` | the `age`, `sops` and `secretspec` packages |
| `package` | the three packages on one `bin` folder, for a dev shell or a runner |
| `interop` | the `secrets-toolchain-interop` command described below |
| `check` | a derivation that runs `secrets-toolchain-interop` against `package` in the Nix build sandbox |

The import takes an optional `fixtures` list of plaintext `.yaml`, `.yml`,
`.json` or `.env` files that must survive a sops round trip with a hybrid
key, such as a consumer's own synthetic test files.

Evaluation fails with a message naming the tool when `pkgs` holds `age` older
than 1.4.0, the first release whose `age-keygen` makes a hybrid key by default,
`sops` older than 3.13.3 or `secretspec` older than 0.22.0, the releases the
check proved.

The folder is also a flake, `github:OmerFarukOruc/nixos-config/<rev>?dir=secrets-toolchain`.
It commits no `flake.lock`, so the consumer's lock pins its `nixpkgs` input.
Leave that input separate to move the tools without moving the consumer's own
nixpkgs, or make it follow the consumer's nixpkgs. Its outputs, for
`x86_64-linux` and `aarch64-linux`:

- `packages.<system>.default` and `packages.<system>.interop`: `package` and
  `interop`.
- `checks.<system>.interop`: `check`.
- `lib.forPkgs pkgs`: the import above with another nixpkgs.
- `lib.contractVersion`.

A devenv consumer can add the tree as a `flake: false` input in `devenv.yaml`
and import `"${inputs.<name>}/secrets-toolchain"` with its own `pkgs`. Pin a
commit in every case, so a change here reaches a consumer only when it moves
the pin.

## The interoperability check

`secrets-toolchain-interop [--expect PREFIX] [FIXTURE...]` tests the tools that
the caller's `PATH` reaches, so it runs unchanged in any dev shell or CI runner.
It works in a new temporary folder with its own `HOME`, clears every `SOPS_*`,
`SECRETSPEC_*` and `AGE_*` variable, makes every key it uses there and deletes
the folder on exit, so it never reads a real key. With `--expect`, each tool
must be the one in `PREFIX/bin`. Each round trip runs in a folder of its own, so
a fixture may share a name with a built-in one.

It exits 0 when every check passes and nonzero at the first failure. A failed
check prints `secrets-toolchain-interop: ` and its cause to stderr; a tool that
fails where no check expects it stops the run with that tool's own status and
message. A usage error exits 2 before any check runs: an unknown option,
`--expect` without a prefix, or a fixture that is missing or is not a `.yaml`,
`.yml`, `.json` or `.env` file. Each comparison runs only on a result whose
command succeeded and printed something, and each expected refusal must fail
with its own cause in stderr, so a failing tool never passes as a match, a
mismatch or a refusal.

It checks that:

- `age-keygen` makes a hybrid ML-KEM-768 + X25519 key by default. It reads the
  stanza type of a file encrypted to the key with `age-inspect`, not the key's
  length. A classic X25519 key made with `-pq=false`, the legacy generation,
  must read as `X25519` and an SSH key as `ssh-ed25519`; an `age` or
  `age-inspect` error fails the check instead of counting as "not hybrid".
- `age` gives back what it encrypted to one hybrid recipient and to two, which
  each read the file. An unrelated key reads a file of its own but is refused
  on another key's file with `no identity matched any of the recipients`, and
  a hybrid plus classic recipient list is refused with `incompatible
  recipients`.
- `sops` round-trips YAML, JSON, dotenv, binary and the given fixtures with a
  hybrid key, wraps the data key in a hybrid stanza, and refuses an unrelated
  identity for want of the data key. A removed key below is refused the same
  way.
- A file encrypted to an SSH key and a hybrid key opens with either; after
  `sops rotate --rm-age` only the hybrid key opens it, under a new data key.
- A recipient change through `.sops.yaml`: `sops updatekeys` drops a classic
  key but keeps the data key that key could read, `sops rotate` replaces it,
  and the classic key no longer opens the file.
- `secretspec` `set`, `get` and `run` keep a multiline age identity byte for
  byte, trailing newline included, and `require_reason` refuses a read without
  a reason.
- Each provider reads only its own source. The dotenv file, the CI
  environment and a dotenv file decrypted by `sops` each hold a different
  token, and the first two different identities. With the dotenv file moved
  aside, the dotenv provider finds no token although the environment has one.
  With the file back, the `env` provider finds none without the variable. The `env`
  provider, which a CI runner fills, resolves the CI token and identity byte for
  byte through `secretspec get`, which prints what the provider resolved
  rather than what a child inherits. `check` passes with the values set and
  fails naming the token when it is missing. The dotenv file from `sops` gives
  its own token and no identity, although the CI values are in the
  environment.
- SecretSpec's `sops` provider, in the layout
  `sops://secrets/{project}/{profile}.yaml` with recipients from a `.sops.yaml`
  beside `secretspec.toml`, writes one file per profile (three here) to the
  hybrid recipient alone. It reads with each identity source on its own:
  `SOPS_AGE_KEY_FILE`, `SOPS_AGE_KEY`, `SOPS_AGE_KEY_CMD`, the default
  `keys.txt`, `age_key_file` and `age_key_cmd` in the provider URI, and an
  `age_key` credential of a provider alias, which reads the `age_key` of its
  dotenv file, first or last, and is refused when that key is wrong although
  a working key sits beside it under another name. It keeps a multiline identity byte
  for byte, keeps profiles apart and injects through `run`. It refuses no
  identity and an unrelated one. A key file in the URI replaces
  `SOPS_AGE_KEY_FILE` from the environment, and an alias credential replaces
  `SOPS_AGE_KEY`. After its last call, SecretSpec's audit log holds a new
  record of each write per profile, of the reads through the sops provider,
  the refusals, the fallback to `env` and the final `run`, and no value of any
  profile or identity is in the clear in the three files or the audit log. A
  search that cannot read a file fails the check rather than passing as a
  clean result.
- Two behaviours a consumer must allow for, which the check records so that a
  change shows: sops tries every identity source it finds, so a key file in
  the URI does not stop `SOPS_AGE_KEY` or the default `keys.txt` from
  decrypting (the check reads with an unrelated URI key and each of those,
  then is refused once the `keys.txt` is gone); and a secret whose `providers` list names `env` after a `sops`
  provider takes the `env` value when sops fails, with only a warning. A
  caller that must read with one identity alone clears the other sources, and
  a secret that must fail without its key names no fallback.

In this repository the dev shell puts `package` and `secrets-toolchain-interop`
on `PATH`, built from the nixpkgs that `devenv.lock` pins, and `devenv tasks
run secrets:interop` checks the tools the shell reaches. The flake check
`secrets-toolchain` builds the toolchain from the nixpkgs that `flake.lock`
pins and runs the check with the synthetic secrets of
`ci/server-boot/secrets.yaml` as a fixture in `ci/checks.sh`. The two locks
move separately, so their tools can differ.

Each host's main user (Omer's account) gets `package` from the hosts'
nixpkgs too (`home-manager/modules/applications.nix`), so `age`, `sops` and
`secretspec` outside a dev shell are the ones the flake check proves. devenv
ships an older `secretspec` in its own `bin`; the toolchain outranks it on
that user's `PATH`, and devenv itself still runs its own copy. Other accounts
such as `sl-factory` on devbox, which install devenv, still reach devenv's
`secretspec` outside a dev shell.

The check does not cover sops-nix's `sops-install-secrets`, which decrypts at
activation with the age library sops-nix pins; this repository's flake check
`hybrid-secrets` (`ci/hybrid-secrets.sh`) runs the hosts' own one in user
mode. Nor does it cover a real key, host or CI secret store, or SecretSpec's
`age://` provider and `age_identity` type.

## SecretSpec's own age support

Use the `sops://` provider, which the check covers. The check does not assert
the following about secretspec 0.22.0 with age 1.4.0, so try it again when
either release moves.

- A write through `age://` (`set`, or a `delete` that removes a key) encrypts
  the whole file again to the current recipients, not the ones it had. A
  `recipients-file` that lists only classic keys turns a hybrid file classic. A
  shorter list removes the readers it leaves out, and no list at all keeps only
  the writer. The command succeeds with no warning, so check the recipients
  before you write.
- `age://` refuses a recipient list that mixes classic and hybrid keys, and
  leaves the file as it was. `sops` accepts such a list, so a staged move that
  keeps both kinds of reader needs `sops`. A classic key can still open that
  file, which is therefore not post-quantum until the key is removed and the
  data key rotated.
- `age://` refuses a native hybrid identity (`AGE-SECRET-KEY-PQ-1...`, what
  `age-keygen` makes by default) with `identity file contains non-identity
  data`. One such line makes the whole identity file unusable, even for a
  classic file. A hybrid file works with the form that `age-plugin-pq -identity`
  makes from that identity, with `age-plugin-pq` on `PATH`. That file is a
  private key too.
- `type = "age_identity"` generates a classic X25519 identity. Make a hybrid
  key with `age-keygen` instead.

Both refusals show in a disposable scratch folder outside any repository, with
`AGE_IDENTITY` unset. Make it the working directory, and give it a
`secretspec.toml` that declares `TOKEN` and these throwaway files, never real
ones: `hybrid.key` from `age-keygen`, `hybrid.age` encrypted to that key,
`classic.key` from `age-keygen -pq=false`, and `mixed.pub` with both public
keys. Each command exits 1 with the error in the comment above it.

```sh
# identity file contains non-identity data on line 3
secretspec get TOKEN --reason fixture \
  --provider 'age://hybrid.age?identity=hybrid.key'

# Cannot encrypt to a recipient with labels 'postquantum' alongside a recipient
# with no labels
secretspec set TOKEN fixture --reason fixture \
  --provider 'age://mixed.age?identity=classic.key&recipients-file=mixed.pub'
```
