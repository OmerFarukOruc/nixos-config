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

It exits 0 when every check passes. At the first failed check it prints
`secrets-toolchain-interop: ` and the failure to stderr and exits 1. It exits 2
on a usage error: an unknown option, `--expect` without a prefix, or a fixture
that is missing or is not a `.yaml`, `.yml`, `.json` or `.env` file. Each
comparison runs only on a result whose command succeeded and printed something,
so a failing tool never passes as a mismatch or a match.

It checks that:

- `age-keygen` makes a hybrid ML-KEM-768 + X25519 key by default. It reads the
  stanza type of a file encrypted to the key with `age-inspect`, not the key's
  length. A classic X25519 key made with `-pq=false`, the legacy generation,
  must read as `X25519` and an SSH key as `ssh-ed25519`; an `age` or
  `age-inspect` error fails the check instead of counting as "not hybrid".
- `age` gives back what it encrypted, refuses an unrelated identity, and
  refuses to encrypt to a hybrid and a classic recipient together.
- `sops` round-trips YAML, JSON, dotenv, binary and the given fixtures with a
  hybrid key, wraps the data key in a hybrid stanza, and refuses an unrelated
  identity.
- A file encrypted to an SSH key and a hybrid key opens with either; after
  `sops rotate --rm-age` only the hybrid key opens it, under a new data key.
- A recipient change through `.sops.yaml`: `sops updatekeys` drops a classic
  key but keeps the data key that key could read, `sops rotate` replaces it,
  and the classic key no longer opens the file.
- `secretspec` `set`, `get` and `run` keep a multiline age identity byte for
  byte, trailing newline included, and `require_reason` refuses a read without
  a reason.
- The `env` provider, which a CI runner fills, resolves a token and a
  multiline identity byte for byte through `secretspec get`, which prints what
  the provider resolved rather than what a child inherits. `check` passes with
  both values set and fails naming the token when it is missing. A dotenv file
  decrypted by `sops` serves as a provider.

In this repository the dev shell puts `package` and `secrets-toolchain-interop`
on `PATH`, `devenv tasks run secrets:interop` checks the tools the shell
reaches, and the flake check `secrets-toolchain` runs the check with the
synthetic secrets of `ci/server-boot/secrets.yaml` as a fixture in
`ci/checks.sh`.

The check does not cover sops-nix's `sops-install-secrets`, which decrypts at
activation with the age library sops-nix pins, nor a real key, host or CI
secret store.
