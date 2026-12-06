"""Rows for the Nix store, the boot partition, the Brave model, other users' homes, and a failing command."""

import glob
import json
import os
import pwd
import subprocess

from config import NIX_STORE
from holders import HOME
from measure import du_size
from rows import CommandError, Row, run


def side_rows(label: str, source) -> list[Row]:
    """Rows from another tool; a failing command becomes a look row that quotes it."""
    try:
        return source()
    except CommandError as e:
        return [Row(label, "look", str(e))]


def boot_rows() -> list[Row]:
    """The ESP and the system generations whose kernels it holds.

    angrr picks the generations (nixosModules/common.nix in nixos-config), so
    this row only reports them. `/boot` is not readable without root, so the
    count comes from the system profile links.
    """
    generations = len(glob.glob("/nix/var/nix/profiles/system-*-link"))
    used = int(run(["df", "-B1", "--output=used", "/boot"]).split()[-1])
    return [Row("`/boot` and generations", "leave",
                f"{generations} system generations; angrr drops old ones before each daily nix-gc; "
                f"running {os.uname().release}", alloc=used)]


def nix_rows() -> list[Row]:
    """The Nix store as one leave row: nix-gc runs daily, and angrr drops old system generations first.

    A `result` link or a `.direnv` folder in a work tree keeps its store paths
    out of the GC until the link or folder goes.
    """
    return [Row(NIX_STORE, "leave",
                "the daily nix-gc frees what no GC root keeps; `result` links and `.direnv` folders in work "
                "trees are GC roots", alloc=du_size(NIX_STORE))]


def home_rows(homes: list[str]) -> tuple[list[Row], list[str]]:
    """A leave row for each home that `du` measures as its owner through `sudo -n -u`, and the homes it cannot.

    A service user's home, such as a factory or app user's, often allows that
    without a password; the survey still removes nothing there.
    """
    rows, locked = [], []
    for home in homes:
        try:
            user = pwd.getpwuid(os.stat(home).st_uid).pw_name
            proc = subprocess.run(["sudo", "-n", "-u", user, "du", "-sxB1", home],
                                  capture_output=True, text=True, timeout=600, check=False)
        except (OSError, KeyError, subprocess.SubprocessError):
            locked.append(home)
            continue
        if not (total := proc.stdout.split()[:1]):
            locked.append(home)
            continue
        partly = "; some folders inside it stay unreadable, so the size is low" if proc.returncode else ""
        rows.append(Row(home, "leave", f"`{user}`'s home, measured with `sudo -n -u {user}`{partly}",
                        alloc=int(total[0])))
    return rows, locked


def brave_rows() -> list[Row]:
    base = f"{HOME}/.config/BraveSoftware"
    for prof in os.listdir(base) if os.path.isdir(base) else []:
        try:
            with open(f"{base}/{prof}/Local State") as f:
                switch = json.load(f).get("optimization_guide", {}).get(
                    "on_device_foundational_model_user_settings")
        except (OSError, ValueError):
            continue
        if switch is None and not os.path.isdir(f"{base}/{prof}/OptGuideOnDeviceModel"):
            return [Row("Brave on-device model", "look",
                        "not downloaded, but `optimization_guide.on_device_foundational_model_user_settings` "
                        "is unset, so Brave can still fetch it")]
    return []
