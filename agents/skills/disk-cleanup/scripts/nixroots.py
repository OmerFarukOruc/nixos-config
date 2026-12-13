"""Look rows for what keeps the Nix store alive: GC roots in project folders and old system generations.

`nix-store --gc --print-roots` also drops GC root links whose target is gone, so this module is not strictly
read-only; that is the cleanup nix-gc does anyway.
"""

import glob
import json
import os
import re
import shutil

from config import FLOOR, KEEP_GENERATIONS
from holders import HOME, inside, tilde
from rows import CommandError, Row, run, size

PROFILES = "/nix/var/nix/profiles"
PROJECT_LINK = re.compile(r"(.+?)/\.(?:devenv|direnv)/")
GENERATION = re.compile(rf"{re.escape(PROFILES)}/system-(\d+)-link")
CHUNK = 300
TOP = 3


def gc_roots() -> tuple[dict[str, str], set[str]]:
    """Root link to store path, and the store paths that running processes hold, from `nix-store --gc --print-roots`.

    A process or a build in progress (a `{temp:PID}` root) ends and releases its paths, so they are not a root
    to drop, but they stay in use now: sizes leave them out of what removing a root frees. Sizes are estimates:
    keep-outputs and keep-derivations can keep more than the closure the script counts.
    """
    roots, running = {}, set()
    for line in run(["nix-store", "--gc", "--print-roots"]).splitlines():
        link, _, target = line.rpartition(" -> ")
        link = link.strip('"')
        if not target.startswith("/nix/store/"):
            continue
        if link.startswith(("/proc/", "{temp:")):
            running.add(target)
        elif not link.startswith("{"):
            roots[link] = target
    return roots, running


def closure(paths: list[str]) -> dict[str, int]:
    """Every store path the given paths reach, with its NAR size, which counts bytes before compression."""
    sizes: dict[str, int] = {}
    paths = [p for p in paths if os.path.lexists(p)]
    for i in range(0, len(paths), CHUNK):
        try:
            found = json.loads(run(["nix", "path-info", "-r", "--json", *paths[i:i + CHUNK]]))
        except ValueError as e:
            raise CommandError(f"`nix path-info` printed no JSON: {e}") from e
        items = found.items() if isinstance(found, dict) else ((x["path"], x) for x in found)
        sizes |= {p: v.get("narSize") or 0 for p, v in items if v}
    return sizes


def only_held_by(links: list[str], roots: dict[str, str], running: set[str]) -> int:
    """Bytes in the closure of these links that no other root and no running process reaches."""
    chosen = set(links)
    kept = closure(sorted({t for k, t in roots.items() if k not in chosen} | running))
    return sum(b for p, b in closure(sorted({roots[k] for k in chosen})).items() if p not in kept)


def project_of(link: str) -> str | None:
    """The project folder a devenv, direnv or `result` link belongs to, or None for any other root."""
    if not inside(link, HOME):
        return None
    if m := PROJECT_LINK.match(link):
        return m.group(1)
    return os.path.dirname(link) if os.path.basename(link).startswith("result") else None


def project_rows(roots: dict[str, str], running: set[str]) -> list[Row]:
    by_project: dict[str, list[str]] = {}
    for link in roots:
        if project := project_of(link):
            by_project.setdefault(project, []).append(link)
    if not by_project:
        return []
    links = [link for ls in by_project.values() for link in ls]
    reach = sorted(((sum(closure(sorted({roots[k] for k in ls})).values()), p) for p, ls in by_project.items()),
                   reverse=True)
    plans = sum("/.devenv/machine-plans/" in link for link in links)
    biggest = ", ".join(f"`{tilde(p)}` reaches {size(b)}" for b, p in reach[:TOP])
    return [Row("Nix GC roots in project folders", "look",
                f"{len(links)} `.devenv`, `.direnv` and `result` links in {len(by_project)} project folders keep "
                f"these store paths alive until the links go; {biggest}"
                + (f"; {plans} of the links sit in `.devenv/machine-plans`, one folder per past machine deploy"
                   if plans else "")
                + "; the links of a project nobody uses go, then `nix-collect-garbage` frees the paths, and the "
                  "next shell entry in that project evaluates again, which can rebuild or download",
                alloc=only_held_by(links, roots, running))]


def generation_rows(roots: dict[str, str], running: set[str]) -> list[Row]:
    def number(link: str) -> int:
        match = GENERATION.fullmatch(link)
        return int(match.group(1)) if match else 0

    links = sorted((p for p in glob.glob(f"{PROFILES}/system-*-link") if GENERATION.fullmatch(p)), key=number)
    current = {os.path.realpath(p) for p in ("/run/current-system", "/run/booted-system")}
    old = [link for link in links[:-KEEP_GENERATIONS] if os.path.realpath(link) not in current and link in roots]
    if not old:
        return []
    numbers = ", ".join(str(number(link)) for link in old)
    return [Row("Old system generations", "look",
                f"{len(old)} system generations ({numbers}) older than the newest {KEEP_GENERATIONS}, not the "
                "current or booted system, keep these store paths alive; each is a rollback point; "
                f"`sudo nix-env -p {PROFILES}/system --delete-generations {' '.join(map(str, map(number, old)))}`, "
                "then `nix-collect-garbage`",
                alloc=only_held_by(old, roots, running))]


def nix_root_rows() -> list[Row]:
    if not shutil.which("nix-store") or not shutil.which("nix"):
        return []
    roots, running = gc_roots()
    return [r for r in (*project_rows(roots, running), *generation_rows(roots, running)) if r.alloc >= FLOOR]
