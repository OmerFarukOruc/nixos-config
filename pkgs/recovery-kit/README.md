# recovery-kit

`recovery-kit` makes and tests offline kits that open a domain's sops files when every computer that normally opens
them is gone. A domain is a set of encrypted files that one recovery key opens, such as one person's configuration or
one product. Each domain has two copies of its key:

- a kit, a folder on a USB stick: the key encrypted with a passphrase, the encrypted files, static `age` and `sops`,
  and instructions. One stick can hold the kits of several domains, each with its own key and passphrase.
- a printed page with the key itself, kept sealed and away from the stick.

## Commands

| Command | What it does |
| --- | --- |
| `recovery-kit create DESCRIPTION STICK` | makes a new post-quantum key and its kit on the mounted stick |
| `recovery-kit refresh DESCRIPTION STICK` | copies the current encrypted files and tools to the kit; it needs no passphrase and leaves the key as it is |
| `recovery-kit page KIT --printer ipps://ADDRESS/ipp/print` | prints the page straight on a network printer |
| `recovery-kit page KIT --by-hand PAGE.pdf` | writes a page with blanks, which is no secret, and shows the key once to copy |
| `recovery-kit verify KIT` | tests the kit alone; every kit of another domain next to it must stay shut |
| `recovery-kit verify --page DESCRIPTION --other OTHER` | tests the page alone: you type the key from the paper |

A new key opens nothing until someone who can open the files adds it to them. So the order is `create`, add the key in
`recipient.txt` to the repository's `.sops.yaml` and files, `refresh`, `page`, `verify`. Until then the kit holds a
`NOT-READY.txt`, and `verify` prints `NOT YET` for each file and exits 3. `refresh` refuses when one file does not name the
kit's key among its sops recipients, and leaves the kit as it was. That also catches a file that is added later without
the recovery key. Files can be YAML, JSON, `.env` or binary; `.ini` files and key groups are refused.

`verify` exits 0 when every file of the domain opens and every file of the others stays shut, 1 when something fails and
3 when something is not tested yet. It prints names, never values. A kit counts as tested only when `files.txt`, the files
and their checksums name the same files, for the kit itself and for each other kit. `create --replace` sets the earlier
kit aside as `DOMAIN.replaced-DATE-TIME`; `verify` tests that folder too, under its own name, when it belongs to another
domain. A neighbour whose `kit.json` does not match its checksum, or whose folder name does not fit its domain, fails the
test, because its files would otherwise stay out of it. `--other` adds a kit or a description from elsewhere, one per domain.

## Domain description

The description is a TOML file that names repositories and files, so keep it outside public repositories. Text is plain
ASCII, because the page shows it.

```toml
version = 1
domain = "example"              # folder name of the kit: a-z, 0-9 and -
title = "Example configuration" # heading of the instructions and the page

[[source]]                      # one or more
name = "config"                 # folder of these files in the kit
path = "~/src/config"           # local checkout; a relative path starts at this file
files = ["secrets/*.yaml"]      # patterns below path; each must match, and every match must be encrypted
repository = "https://github.com/example/config"
branch = "main"                 # default
note = "Sign in as example."    # optional line for the page
```

`create` and `refresh` copy the files as they are in `path`, and record its commit. Pull first. Each file is read once,
and the bytes that sops recognised as encrypted are the bytes that go on the stick.

## What protects the key

- The key and passphrase go between processes through pipes and memory. They are never in an argument, an environment
  variable or a file on a disk, and the passphrase is never shown. The stick only gets the encrypted key.
- The commands that handle a key run with core dumps off and in a systemd scope that may not swap. When that is not
  possible and the computer swaps to a disk, they refuse. `restore.sh` cannot make such a scope, so on a computer that
  swaps to a disk it refuses before it asks for anything, and names the command that turns swap off. The page reads the
  key in the same command that turns swap off and makes a new private folder in memory, so it stops when one of them
  fails. Swap on zram is allowed, because it stays in memory. Python, age and sops do not erase memory they release, so
  restart the computer if that matters.
- `create` refuses a passphrase under 20 characters or one that opens another kit on the stick.
- `verify` runs the kit's own `restore.sh` in a namespace without a network, home, Nix store or other key.
- A kit is written in the work folder `.recovery-kit-DOMAIN`, synced, read back, opened with its passphrase when it is new,
  and only then gets its name. A full stick leaves the earlier kit or none. The read-back asks the kernel to forget its
  copy first, but a stick can still answer from a cache of its own.
- The kit is read again under its name. When that fails, the command fails and gives the earlier kit its name back, as far
  as the stick still takes changes. A stick pulled at that moment can hold the earlier kit in `.recovery-kit-DOMAIN/old`;
  the next `create` or `refresh` puts it back. What is left of the new kit is removed only when recovery-kit recognises
  all of it. Otherwise the command names the work folder, which you then move off the stick.
- `create` and `refresh` refuse a folder that is not the top of a mounted USB or removable disk. They take a stick that is
  empty or holds only kits, apart from what systems leave there (`System Volume Information`, `.Trash-*`, `lost+found`).
  They name anything else and change nothing. `refresh` removes the earlier copy of the kit, so it also refuses a kit
  folder with a file that is neither in `files.txt` nor one that recovery-kit writes. A work folder is
  only touched when it holds the marker file that recovery-kit wrote, or nothing but a part of it.

SHA256SUMS finds damage, not tampering: whoever can write to the stick can also write new sums.

## Why the page holds the bare key

The page could hold the key encrypted with the passphrase instead. It does not, because then one forgotten passphrase
would take both copies, and a passphrase used about once a year is the likeliest thing to be lost.

| Event | Bare key on the page (chosen) | Encrypted key on the page |
| --- | --- | --- |
| Passphrase forgotten | the page opens everything | both copies are lost |
| Stick found or stolen | useless without the passphrase | the same |
| Page found or copied | opens every file the finder can get | useless without the passphrase |
| Fire destroys the stick and the computers | the page and a GitHub sign-in are enough | also needs the passphrase |
| Typing it in by hand | 58 characters, with a checksum in the key | about 350 characters of base64 |

The price is the third row, so the page belongs in a sealed envelope where a passport would be safe, in another building
than the stick. An envelope that is open or missing means a new kit (`create --replace`), removing the old key from the
files, and replacing every secret in them: whoever has the key can still open old versions in the Git history.

Where the repository is private, the finder of the page also needs a GitHub sign-in. So does its owner: after a fire the
GitHub password and a recovery code must still be at hand, and they must not exist only inside the encrypted files.

## How the page reaches the paper

`page --printer` builds the PDF in memory and hands it to the printer over IPP with TLS. It uses no print queue, so no
spool file is made. It refuses `ipp://` to another computer, because that sends the key readable over the network, and a
printer that does not take PDF. The connection does not check who the printer is, and a printer can keep jobs in its own
memory or disk. For a shared, rented or unknown printer use `--by-hand`: the key then never leaves the terminal, and
`verify --page` finds a letter copied wrong.

## Tests

The flake check `recovery-kit` (`ci/recovery-kit/test.py`) runs every command on two synthetic domains with the
passphrases typed on a pseudo terminal. It restores from the kit, and runs the commands printed on the page, in a root
that holds only busybox. It starts the code through `ci/recovery-kit/entry.py`, because a build has no USB stick. The VM
check `recovery-kit-stick` (`ci/recovery-kit/stick.py`) uses a USB stick, and pulls it out during a write. No gate runs the
VM check, so run it by hand before a change of the tool lands:

```sh
scripts/build.sh .#checks.x86_64-linux.recovery-kit
scripts/build.sh .#checks.x86_64-linux.recovery-kit-stick
```
