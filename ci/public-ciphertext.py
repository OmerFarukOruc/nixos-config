#!/usr/bin/env python3
"""usage: ci/public-ciphertext.py [--base BASE] REV

Refuses a push that publishes an encrypted or private secret file in this public
repository. It reads file contents, never names, so a sops file called
notes.txt is caught. A file counts when REV's tree holds it or when a commit in
BASE..REV added or changed it, so a file added by one pushed commit and removed
by a later one is still reported. Without BASE only REV's tree is read, and REV
may be a tree, as the index of a working copy without commits is. A caller that
checks a push must give BASE: a missing one would hide the commits in between.

What it recognises: sops files (YAML, JSON, dotenv, INI and binary envelopes all
hold sops tokens), age armor and binary age files, age and PEM or OpenSSH
private keys, and secrets-snapshot manifests and bundles, also inside tar, zip,
gzip, xz, bzip2 and zstd archives. An archive that nests deeper than DEPTH
levels, unpacks past LIMIT, or is zstd on a Python without that module counts as
a finding. A damaged archive is not read. Nothing is decrypted and nothing is
printed but paths, labels and commit ids.

ci/public-ciphertext-allow.txt names the only exceptions: sops files that were
already tracked, and fixtures under ci/. It guards against accidents by a trusted
committer, not against someone who edits the list.
Exit status: 0 clean, 1 refused, 2 the check could not run.
"""

import argparse
import bz2
import gzip
import io
import json
import lzma
import posixpath
import re
import subprocess
import sys
import tarfile
import zipfile
import zlib

ALLOW = "ci/public-ciphertext-allow.txt"
# The most bytes read out of one compressed stream or archive member.
LIMIT = 256 << 20
DEPTH = 4

BASE64 = "A-Za-z0-9+/="
# Base64 of "age-encryption.org/v1\n->", which starts every age file and so every
# armored one.
AGE_HEADER = "YWdlLWVuY3J5cHRpb24ub3JnL3YxCi0+"
# age's bech32 alphabet. A private key is AGE-SECRET-KEY-1 or, post-quantum,
# AGE-SECRET-KEY-PQ-1 followed by at least 58 of these; .gitleaks.toml holds the
# same pattern for the local scan.
BECH32 = "QPZRY9X8GF2TVDW0S3JN54KHCE6MUA7L"

DETECTORS = {
    # Every sops file, in any format, holds a mac token.
    "sops file": re.compile(
        rf"ENC\[AES256_GCM,data:[{BASE64}]*,iv:[{BASE64}]+,tag:[{BASE64}]+,type:[a-z]+\]".encode()
    ),
    # Armor is base64 of an age file; in JSON, INI and dotenv sops metadata the
    # line break is the two characters backslash and n.
    "age armor": re.compile(
        rf"-----BEGIN AGE ENCRYPTED FILE-----(?:\s|\\r|\\n)+{re.escape(AGE_HEADER)}".encode()
    ),
    # Binary, or base64 text of the whole file.
    "age file": re.compile(
        rf"\A(?:age-encryption\.org/v1\n-> |\s*{re.escape(AGE_HEADER)})".encode()
    ),
    "age private key": re.compile(
        rf"AGE-SECRET-KEY-(?:PQ-)?1[{BECH32}]{{58,}}".encode(), re.IGNORECASE
    ),
    # The default private-key rule of gitleaks, so PEM and OpenSSH keys count
    # also where the gitleaks scan does not run.
    "private key": re.compile(
        rb"-----BEGIN[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----[\s\S]{64,}?"
        rb"-----END[ A-Z0-9_-]{0,100}PRIVATE KEY(?: BLOCK)?-----"
    ),
}
# What a listed existing file may hold: sops ciphertext, whose metadata is armor.
SOPS = {"sops file", "age armor"}
HOST_NAME = re.compile("[a-z0-9-]+")
FILE_NAME = re.compile("[A-Za-z0-9][A-Za-z0-9._-]*")
SHA256 = re.compile("[0-9a-f]{64}")


class Unreadable(Exception):
    """A compressed stream or archive this check cannot read."""


def die(message):
    print(f"public-ciphertext: {message}", file=sys.stderr)
    sys.exit(2)


def git(*args, check=True):
    done = subprocess.run(["git", *args], capture_output=True, check=False)
    if check and done.returncode:
        die(f"git {' '.join(args)} failed: {done.stderr.decode(errors='replace').strip()}")
    return done


class Objects:
    """One git cat-file --batch process that reads blobs by id."""

    def __init__(self):
        self.proc = subprocess.Popen(
            ["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE
        )

    def read(self, oid):
        self.proc.stdin.write(oid.encode() + b"\n")
        self.proc.stdin.flush()
        header = self.proc.stdout.readline().split()
        if len(header) != 3 or header[1] != b"blob":
            die(f"git cat-file cannot read {oid}")
        data = self.proc.stdout.read(int(header[2]))
        self.proc.stdout.read(1)
        return data

    def close(self):
        self.proc.stdin.close()
        self.proc.wait()


def bounded(stream):
    data = stream.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise Unreadable(f"more than {LIMIT >> 20} MiB unpacked")
    return data


def unzstd(data):
    try:
        from compression import zstd  # Python 3.14
    except ImportError:
        raise Unreadable("zstd data, and this Python has no zstd module") from None
    return bounded(zstd.ZstdFile(io.BytesIO(data)))


def members(data):
    """Yields (name, bytes) for what an archive or compressed stream holds."""
    try:
        if data[:2] == b"\x1f\x8b":
            with gzip.GzipFile(fileobj=io.BytesIO(data)) as stream:
                yield "", bounded(stream)
        elif data[:6] == b"\xfd7zXZ\x00":
            with lzma.LZMAFile(io.BytesIO(data)) as stream:
                yield "", bounded(stream)
        elif data[:3] == b"BZh":
            with bz2.BZ2File(io.BytesIO(data)) as stream:
                yield "", bounded(stream)
        elif data[:4] == b"\x28\xb5\x2f\xfd":
            yield "", unzstd(data)
        elif data[:4] == b"PK\x03\x04":
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                for info in archive.infolist():
                    if not info.is_dir():
                        with archive.open(info) as stream:
                            yield info.filename, bounded(stream)
        elif data[257:262] == b"ustar":
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:") as archive:
                for member in archive:
                    if member.isfile():
                        if member.size > LIMIT:
                            raise Unreadable(f"a member of more than {LIMIT >> 20} MiB")
                        yield member.name, archive.extractfile(member).read()
    except (OSError, EOFError, lzma.LZMAError, zipfile.BadZipFile, tarfile.TarError, zlib.error):
        # A damaged archive is not read, and not reported. The detectors have
        # already run on its raw bytes.
        return


def manifest_kind(data):
    """The kind of a secrets-snapshot manifest ('live' or 'fixture'), else None."""
    if len(data) > 1 << 20 or data.lstrip()[:1] != b"{" or b'"files"' not in data:
        return None
    try:
        manifest = json.loads(data)
    except ValueError:
        return None
    # The shape verify.nix reads: these four keys, and no file for a host that
    # reads none.
    if not isinstance(manifest, dict) or set(manifest) != {"files", "host", "kind", "schema"}:
        return None
    files = manifest["files"]
    if (
        isinstance(files, dict)
        and isinstance(manifest["host"], str)
        and HOST_NAME.fullmatch(manifest["host"])
        and isinstance(manifest["schema"], int)
        and manifest["kind"] in ("live", "fixture")
        and all(FILE_NAME.fullmatch(n) and isinstance(h, str) and SHA256.fullmatch(h) for n, h in files.items())
    ):
        return manifest["kind"]
    return None


def classify(data, depth=0):
    """The labels of what DATA holds, empty for an ordinary file."""
    labels = {label for label, rx in DETECTORS.items() if rx.search(data)}
    kind = manifest_kind(data)
    if kind:
        labels.add(f"secrets-snapshot {kind} manifest")
    try:
        for name, body in members(data):
            if depth >= DEPTH:
                raise Unreadable(f"nested more than {DEPTH} levels")
            inner = classify(body, depth + 1)
            for label in sorted(inner):
                if label.endswith(" manifest") and posixpath.basename(name) == "manifest.json":
                    inner.discard(label)
                    inner.add(label.removesuffix("manifest") + "bundle")
            labels |= inner
    except Unreadable as error:
        labels.add(f"uninspectable archive ({error})")
    return labels


_allow_cache = {}


def read_allow(rev):
    """The exceptions REV's list names: exact files, and fixture files or folders.
    Returns None when REV has no list."""
    if rev not in _allow_cache:
        done = git("show", f"{rev}:{ALLOW}", check=False)
        existing, fixtures = set(), []
        for number, line in enumerate(done.stdout.decode().splitlines() if not done.returncode else [], 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            kind, _, path = line.partition(" ")
            path = path.strip()
            where = f"{ALLOW}:{number}"
            if not path or re.search(r"[*?\[\]\\]|(^|/)\.\.?(/|$)|//|\s", path):
                die(f"{where}: {path!r} is not a plain path")
            if kind == "existing" and not path.endswith("/"):
                existing.add(path)
            elif kind == "fixture" and path.startswith("ci/") and path != "ci/":
                fixtures.append(path)
            else:
                die(f"{where}: expected 'existing FILE' or 'fixture ci/FILE' or 'fixture ci/FOLDER/'")
        _allow_cache[rev] = None if done.returncode else (existing, fixtures)
    return _allow_cache[rev]


def tree(rev):
    """The files of REV's tree, symlinks included: {path: (mode, blob id)}."""
    out = git("ls-tree", "-r", "-z", rev).stdout.decode(errors="surrogateescape")
    files = {}
    for entry in filter(None, out.split("\0")):
        info, _, path = entry.partition("\t")
        mode, kind, oid = info.split()
        if kind == "blob":
            files[path] = (mode, oid)
    return files


def added(base, head):
    """{(path, mode, blob id): (commit, first parent)} for each file a commit in
    BASE..HEAD added or changed; the parent is None for a root commit."""
    found = {}
    lines = git("rev-list", "--reverse", "--parents", f"{base}..{head}").stdout.decode().split("\n")
    for line in filter(None, lines):
        commit, *parents = line.split()
        # A merge counts for what it brings in over its first parent; the
        # commits it merges are in the range themselves.
        before = [parents[0]] if parents else ["--root"]
        raw = git(
            "diff-tree", "-r", "-z", "--no-commit-id", "--no-renames", "--diff-filter=ACMRT", *before, commit
        ).stdout.decode(errors="surrogateescape")
        tokens = raw.split("\0")
        for meta, path in zip(tokens[0::2], tokens[1::2]):
            _, mode, _, oid, _ = meta[1:].split()
            if mode != "160000":
                found.setdefault((path, mode, oid), (commit, parents[0] if parents else None))
    return found


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", help="the revision the push builds on")
    parser.add_argument("head", metavar="REV")
    args = parser.parse_args()

    def resolve(rev, kind):
        return git("rev-parse", "--verify", f"{rev}^{{{kind}}}").stdout.decode().strip()

    base = resolve(args.base, "commit") if args.base else None
    head = resolve(args.head, "commit" if base else "tree")
    lists = read_allow(head)
    if lists is None:
        die(f"{head[:12]} has no {ALLOW}, so nothing is allowed; restore the file")
    fixtures = lists[1]

    # Each file version that REV holds or that a pushed commit added, with the
    # commit that added it and the state it was added to. A file nobody added in
    # this push was already there: it is judged against BASE, or in a tree-only
    # check against the tree itself.
    candidates = {(path, mode, oid): (None, base or head) for path, (mode, oid) in tree(head).items()}
    if base:
        candidates.update(added(base, head))

    def listed(path, mode, labels, parent, commit):
        """Whether an existing entry excuses PATH: a regular file that holds a sops
        token and no other finding, and that the commit's parent already tracked
        under an entry of its own list. A parent without a list is the one in which
        the list first arrives; there the commit's own list counts. So an entry
        added together with its file excuses nothing."""
        if parent is None or mode == "120000" or "sops file" not in labels or not labels <= SOPS:
            return False
        entries = (read_allow(parent) or read_allow(commit or head))[0]
        return path in entries and git("cat-file", "-e", f"{parent}:{path}", check=False).returncode == 0

    problems = [
        f"{ALLOW} lists {path}, which this tree no longer holds; remove the entry with the file"
        for path in sorted(lists[0] - tree(head).keys())
    ]
    objects, labels_of = Objects(), {}
    try:
        for (path, mode, oid), (commit, parent) in sorted(candidates.items()):
            if oid not in labels_of:
                labels_of[oid] = classify(objects.read(oid))
            labels = labels_of[oid]
            if not labels:
                continue
            if listed(path, mode, labels, parent, commit):
                continue
            if any(path == f or (f.endswith("/") and path.startswith(f)) for f in fixtures):
                if not any(label.startswith("uninspectable") or " live " in label for label in labels):
                    continue
                reason = "a fixture rule never covers a live snapshot or an archive that cannot be read"
            else:
                reason = f"no entry in {ALLOW} excuses it"
            source = f"added by {commit[:12]}" if commit else "in the tree"
            problems.append(f"{path} ({source}): {', '.join(sorted(labels))}; {reason}")
    finally:
        objects.close()

    if problems:
        print(f"public-ciphertext: {len(problems)} problem(s) in the public tree:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        print(
            "public-ciphertext: this repository is public and a pushed commit stays public. Keep\n"
            "  encrypted and private files out of it (docs/architecture.md#secrets) and rewrite the\n"
            "  commits that add them before you push; a file removed later is still published.",
            file=sys.stderr,
        )
        return 1
    print(f"public-ciphertext: {len(candidates)} file versions checked, none refused")
    return 0


if __name__ == "__main__":
    sys.exit(main())
