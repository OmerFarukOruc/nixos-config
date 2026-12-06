from __future__ import annotations

import http.client
import json
import os
import socket
import subprocess
import time
import urllib.error
import urllib.request
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor, wait
from pathlib import Path

from claude_tools.accounts import accounts, env_for, folder, listed_accounts, other_login, outside_session
from claude_tools.errors import Failed
from claude_tools.limits import holds
from claude_tools.settings import Settings
from claude_tools.store import epoch, locked, now, read_json, write_json

USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
FRESH = 300
EXPIRING = 5 * 86400
LOGGED_OUT, WRONG_LOGIN = "logged-out", "wrong-login"
LOGIN_STATES = {LOGGED_OUT: "logged out", WRONG_LOGIN: "wrong login"}
PROBE_TIMEOUT = 90
RENEW_TIMEOUT = 20
SSH_TIMEOUT = 20
CHECK_WORKERS = 4
REMOTE_CACHE = ".cache/claude-tools/usage.json"


def oauth(config_dir: str, home: Path) -> dict:
    return read_json(folder(config_dir, home) / ".credentials.json").get("claudeAiOauth") or {}


def identity(config_dir: str, creds: dict, home: Path) -> dict:
    cfg = read_json(Path(config_dir) / ".claude.json" if config_dir else home / ".claude.json")
    acct = cfg.get("oauthAccount") or {}
    email, org = acct.get("emailAddress"), acct.get("organizationName")
    if org and email and org == f"{email}'s Organization":
        org = "personal"
    plan = creds.get("subscriptionType")
    tier = (creds.get("rateLimitTier") or "").rsplit("_", 1)[-1]
    if plan and tier.endswith("x") and tier[:-1].isdigit():
        plan = f"{plan} {tier}"
    return {"email": email, "org": org, "plan": plan}


def claude_version() -> str:
    try:
        out = subprocess.run(["claude", "--version"], capture_output=True, text=True, timeout=30, check=False).stdout
        return out.split()[0]
    except (OSError, IndexError, subprocess.TimeoutExpired):
        return "2"


class ApiError(Exception):
    def __init__(self, status: int, text: str):
        super().__init__(text)
        self.status = status


def api_usage(token: str, version: str) -> dict:
    req = urllib.request.Request(USAGE_URL, headers={
        "Authorization": f"Bearer {token}",
        "anthropic-beta": "oauth-2025-04-20",
        "User-Agent": f"claude-code/{version}",
        "Accept": "application/json",
    })
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            data = json.load(r)
    except urllib.error.HTTPError as e:
        raise ApiError(e.code, f"usage endpoint answered HTTP {e.code}") from None
    except (OSError, ValueError, http.client.HTTPException) as e:
        raise ApiError(0, f"usage endpoint unreachable: {e}") from None

    def window(key: str) -> dict | None:
        w = data.get(key)
        return {"used": float(w["utilization"]), "resets_at": epoch(w.get("resets_at"))} if w else None

    try:
        scoped = [{"label": ((x.get("scope") or {}).get("model") or {}).get("display_name") or "model",
                   "used": float(x["percent"]), "resets_at": epoch(x.get("resets_at"))}
                  for x in data.get("limits") or [] if x.get("kind") == "weekly_scoped"]
        return {"five_hour": window("five_hour"), "seven_day": window("seven_day"), "scoped": scoped}
    except (AttributeError, KeyError, TypeError, ValueError) as e:
        raise ApiError(0, f"usage endpoint answered an unknown shape: {e!r}") from None


def claude_print(config_dir: str, probe_dir: Path, args: list[str], timeout: float) -> subprocess.CompletedProcess[str]:
    probe_dir.mkdir(parents=True, exist_ok=True)
    env = env_for(outside_session(os.environ), config_dir)
    cmd = ["claude", "-p", "--safe-mode", "--no-session-persistence", "--model", "haiku", "--max-turns", "1", *args]
    return subprocess.run(cmd, cwd=probe_dir, env=env, capture_output=True, text=True, timeout=timeout,
                          stdin=subprocess.DEVNULL, check=False)


def renew(config_dir: str, probe_dir: Path) -> str | None:
    try:
        p = claude_print(config_dir, probe_dir, ["/usage"], RENEW_TIMEOUT)
    except subprocess.TimeoutExpired:
        return f"claude -p /usage did not finish in {RENEW_TIMEOUT} s"
    return None if p.returncode == 0 else f"claude -p /usage exited {p.returncode}"


class ProbeError(Exception):
    def __init__(self, text: str, logged_out: bool):
        super().__init__(text)
        self.logged_out = logged_out


def probe_windows(stdout: str) -> tuple[dict | None, str]:
    windows, result = None, ""
    for line in stdout.splitlines():
        try:
            ev = json.loads(line)
        except json.JSONDecodeError:
            continue
        if ev.get("type") == "rate_limit_event":
            uw = (ev.get("rate_limit_info") or {}).get("unifiedWindows") or {}
            windows = {k: {"used": round(float(w["utilization"]) * 100, 1), "resets_at": w.get("resetsAt")}
                       if (w := uw.get(k)) else None for k in ("five_hour", "seven_day")}
        elif ev.get("type") == "result" and ev.get("is_error"):
            result = str(ev.get("result") or ev.get("subtype") or "")
    return windows, result


def probe(config_dir: str, probe_dir: Path, timeout: float) -> dict:
    try:
        p = claude_print(config_dir, probe_dir, ["--output-format", "stream-json", "--verbose", "Reply with ok."], timeout)
    except subprocess.TimeoutExpired:
        raise ProbeError(f"claude -p did not finish in {timeout:.0f} s", False) from None
    windows, result = probe_windows(p.stdout)
    if windows and (windows["five_hour"] or windows["seven_day"]):
        return windows
    text = (result or p.stderr).strip().replace("\n", " ")[:200]
    if not text:
        raise ProbeError(f"claude -p exited {p.returncode} without a usage reading", False)
    low = text.lower()
    raise ProbeError(text, any(w in low for w in ("login", "log in", "authenticat", "oauth", "401")))


def login_end(creds: dict) -> int | None:
    expires = creds.get("refreshTokenExpiresAt")
    return int(expires) // 1000 if expires else None


def as_wrong_login(entry: dict, other: str) -> dict:
    return {**entry, "state": WRONG_LOGIN, "error": other, "email": None, "org": None, "plan": None,
            "five_hour": None, "seven_day": None, "scoped": [], "source": None}


def check(settings: Settings, config_dir: str, old: dict | None, version: str,
          owner: Callable[[dict], str | None]) -> dict:
    home = settings.home
    creds = oauth(config_dir, home)
    entry = {**identity(config_dir, creds, home), "state": "ok", "error": None, "five_hour": None,
             "seven_day": None, "scoped": [], "login_expires_at": login_end(creds), "checked": now(), "source": None}
    if not creds.get("refreshToken") or (entry["login_expires_at"] or now() + 1) <= now():
        entry["state"] = LOGGED_OUT
        return entry
    if other := owner(entry):
        return as_wrong_login(entry, other)

    def stale(err: str) -> dict:
        entry["state"], entry["error"] = "error", err
        if old and old.get("five_hour"):
            entry.update(five_hour=old["five_hour"], seven_day=old["seven_day"], scoped=old.get("scoped", []),
                         source="stale", checked=old.get("checked"))
        return entry

    def api_reading(creds: dict) -> dict | None:
        if (creds.get("expiresAt") or 0) // 1000 <= now() + FRESH:
            return None
        try:
            return api_usage(creds["accessToken"], version)
        except ApiError as e:
            if e.status != 401:
                raise
            return None

    def relogin() -> tuple[dict, dict | None]:
        creds = oauth(config_dir, home)
        entry.update(identity(config_dir, creds, home))
        entry["login_expires_at"] = login_end(creds) or entry["login_expires_at"]
        other = owner(entry)
        return creds, as_wrong_login(entry, other) if other else None

    probe_dir, started, renew_error = settings.cache / "probe", time.monotonic(), None
    try:
        windows = api_reading(creds)
        if windows is None:
            renew_error = renew(config_dir, probe_dir)
            creds, wrong = relogin()
            if wrong:
                return wrong
            windows = api_reading(creds)
    except ApiError as e:
        return stale(str(e))
    source = "api"
    if windows is None:
        try:
            windows, source = probe(config_dir, probe_dir, PROBE_TIMEOUT - (time.monotonic() - started)), "probe"
        except ProbeError as e:
            error = "; ".join(filter(None, (str(e), renew_error)))
            _, wrong = relogin()
            if wrong:
                return wrong
            if e.logged_out:
                entry["state"], entry["error"] = LOGGED_OUT, error
                return entry
            return stale(error)
        _, wrong = relogin()
        if wrong:
            return wrong
    if not (windows["five_hour"] or windows["seven_day"]):
        return stale("the usage reading named no window")
    entry.update(windows, source=source)
    if entry["login_expires_at"] and entry["login_expires_at"] - now() < EXPIRING:
        entry["state"] = "expiring"
    return entry


def remote(host: str, old: dict | None, read_key: Path) -> dict:
    try:
        key = ["-i", str(read_key)] if read_key.exists() else []
        p = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", *key, host,
                            f"cat {REMOTE_CACHE}"], capture_output=True, text=True,
                           timeout=SSH_TIMEOUT, stdin=subprocess.DEVNULL, check=False)
        if p.returncode != 0:
            raise OSError(p.stderr.strip().splitlines()[-1][:200] if p.stderr.strip() else f"ssh exited {p.returncode}")
        data = json.loads(p.stdout)
        return {"host": host, "updated": data.get("updated"), "error": None, "accounts": data.get("accounts", []),
                "holds": data.get("holds", {})}
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError) as e:
        kept = old or {"updated": None, "accounts": []}
        return {"host": host, "updated": kept["updated"], "error": f"could not read its cache: {e}",
                "accounts": kept["accounts"], "holds": kept.get("holds", {})}


def load_cache(settings: Settings) -> dict:
    return read_json(settings.usage_cache) or {"version": 1, "host": socket.gethostname(), "updated": 0,
                                               "accounts": [], "hosts": []}


def failed_entry(name: str, old: dict | None, error: Exception) -> dict:
    kept = old or {"email": None, "org": None, "plan": None, "five_hour": None, "seven_day": None,
                   "login_expires_at": None, "checked": now()}
    return {**kept, "name": name, "state": "error", "error": f"claude-tools usage failed: {error!r}"[:200],
            "source": "stale" if kept.get("five_hour") else None}


def by_name(data: dict) -> dict[str, dict]:
    return {a["name"]: a for a in data.get("accounts", [])}


def refresh(settings: Settings, dirs: dict[str, str], only: list[str], max_age: int | None,
            deadline: float | None) -> dict:
    data = load_cache(settings)
    unknown = [n for n in only if n not in dirs]
    if unknown:
        raise Failed(f"no account {', '.join(unknown)} in accounts.json with a folder here; "
                     f"accounts: {', '.join(dirs)}")
    old, at = by_name(data), now()
    keep = {n for n in dirs if n in old and (only and n not in only or max_age is not None
                                             and at - (old[n].get("checked") or 0) <= max_age)}
    me = socket.gethostname()
    registry_data = read_json(settings.accounts_file)
    hosts = [] if only else [h for h in registry_data.get("remote_hosts", {}).get(me, []) if h != me]
    old_hosts = {h["host"]: h for h in data.get("hosts", [])}
    version = claude_version() if len(keep) < len(dirs) else ""
    listed = listed_accounts(registry_data) or {}
    pool = ThreadPoolExecutor(CHECK_WORKERS)
    checks = {n: pool.submit(check, settings, d, old.get(n), version, lambda found, n=n: other_login(n, found, listed))
              for n, d in dirs.items() if n not in keep}
    reads = [pool.submit(remote, h, old_hosts.get(h), settings.read_key) for h in hosts]
    wait([*reads, *(f for n, f in checks.items() if n not in old)])
    wait([f for n, f in checks.items() if n in old], None if deadline is None else max(0.0, deadline - time.time()))
    pool.shutdown(wait=False, cancel_futures=True)
    result, oldest = [], at
    for n in dirs:
        f = checks.get(n)
        if f is None or n in old and (f.cancelled() or not f.done()):
            result.append(old[n])
            oldest = min(oldest, old[n].get("checked") or 0)
            continue
        try:
            result.append({"name": n, **f.result()})
        except Exception as e:
            result.append(failed_entry(n, old.get(n), e))
    partial = any(n not in only for n in dirs) if only else False
    data = {"version": 1, "host": me, "updated": data.get("updated", 0) if partial else oldest, "accounts": result,
            "holds": {h.key: h.json() for h in holds(settings.holds_file, now())},
            "hosts": [f.result() for f in reads] if not only else data.get("hosts", [])}
    write_json(settings.usage_cache, data)
    return data


def locked_refresh(settings: Settings, only: list[str], max_age: int | None, deadline: float | None = None) -> dict:
    dirs = accounts(settings.accounts_file)

    def fresh(data: dict) -> bool:
        return (max_age is not None and not only and now() - data.get("updated", 0) <= max_age
                and sorted(by_name(data)) == sorted(dirs))

    data = load_cache(settings)
    if fresh(data):
        return data
    with locked(settings.cache / "lock"):
        data = load_cache(settings)
        return data if fresh(data) else refresh(settings, dirs, only, max_age, deadline)


def entries(settings: Settings) -> dict[str, dict]:
    return by_name(load_cache(settings))


def combined(data: dict, accounts_file: Path) -> list[dict]:
    me = data.get("host") or socket.gethostname()
    hosts = [{"host": me, "local": True, "updated": data.get("updated"), "error": None,
              "accounts": data.get("accounts", [])}]
    hosts += [{**h, "local": False} for h in data.get("hosts", [])]
    listed = listed_accounts(read_json(accounts_file))
    names = list(dict.fromkeys(a["name"] for h in hosts for a in h["accounts"])) if listed is None else list(listed)
    return [combined_entry(n, hosts, listed or {}) for n in names]


def judged(name: str, a: dict, listed: dict[str, dict]) -> dict:
    other = other_login(name, a, listed) if a.get("state") != WRONG_LOGIN else None
    return as_wrong_login(a, other) if other else a


def combined_entry(name: str, hosts: list[dict], listed: dict[str, dict]) -> dict:
    logins, readings, found = [], [], []
    for h in hosts:
        a = next((judged(name, x, listed) for x in h["accounts"] if x["name"] == name), None)
        found += [a] if a else []
        if a is None:
            if h["accounts"] or not h["error"]:
                logins.append({"host": h["host"], "local": h["local"], "state": "missing",
                               "login_expires_at": None, "error": None})
            continue
        logins.append({"host": h["host"], "local": h["local"], "state": a["state"],
                       "login_expires_at": a.get("login_expires_at"), "error": a.get("error")})
        if a.get("five_hour") or a.get("seven_day"):
            readings.append((a.get("source") != "stale", a.get("checked") or 0, h["host"], a))
    known = next((a for a in found if a.get("email")), {})
    entry = {"name": name, "email": known.get("email"), "org": known.get("org"), "plan": known.get("plan"),
             "five_hour": None, "seven_day": None, "scoped": [], "checked": None, "source": None,
             "read_on": None, "logins": logins}
    if readings:
        *_, host, a = max(readings, key=lambda r: r[:2])
        entry.update(five_hour=a.get("five_hour"), seven_day=a.get("seven_day"), scoped=a.get("scoped", []),
                     checked=a.get("checked"), source=a.get("source"), read_on=host,
                     **{k: a.get(k) or entry[k] for k in ("email", "org", "plan")})
    return entry
