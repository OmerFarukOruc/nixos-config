from __future__ import annotations

import math
import re

from claude_tools.accounts import accounts, manual_accounts
from claude_tools.agents import sessions
from claude_tools.errors import Failed
from claude_tools.limits import NO_RESET_WAIT, WINDOWS, Hold, full_window, hold, holds, parse_holds, parse_limit
from claude_tools.settings import Settings
from claude_tools.store import locked, now, read_json, write_json
from claude_tools.usage import LOGGED_OUT, WRONG_LOGIN, by_name, entries, load_cache, locked_refresh

SESSION_MAX, WEEK_MAX = 90, 95
EVEN_BURN = {key: 100 / (length / 3600) for key, length in WINDOWS.items()}
MIN_ELAPSED = {"five_hour": 900, "seven_day": WINDOWS["five_hour"]}
REFRESH_BUDGET = 120
START_MAX_AGE = 900
PACE_BAND = 5
SLOW_LEAD = 1
PICK_WAIT = 120
RECENT = 60
FIRST, LASTS, SHORT, MANUAL, BLOCKED = range(5)
GROUPS = ("first", "lasts", "short", "manual", "blocked")
BY_HAND = "by hand only"
CAPS = (("five_hour", SESSION_MAX), ("seven_day", WEEK_MAX))
LABELS = {"five_hour": "5h", "seven_day": "7d"}


def span(seconds: float) -> str:
    seconds = int(seconds)
    d, h, m = seconds // 86400, seconds % 86400 // 3600, seconds % 3600 // 60
    return f"{d}d {h}h" if d else f"{h}h {m}m" if h else f"{m}m"


def size(plan: str | None) -> float:
    m = re.search(r"(\d+)x", plan or "")
    return int(m[1]) / 5 if m else 1


def pace(used: float, resets_at: int | None, window: int, at: int) -> float | None:
    if not resets_at or not 0 < resets_at - at <= window:
        return None
    return used - (1 - (resets_at - at) / window) * 100


def week_ahead(e: dict, at: int) -> float | None:
    w = e.get("seven_day")
    d = pace(w["used"], w.get("resets_at"), WINDOWS["seven_day"], at) if w else None
    return d if d is not None and d > PACE_BAND else None


def window_now(w: dict | None, at: int) -> tuple[float, int | None]:
    if not w or not w.get("resets_at") or w["resets_at"] <= at:
        return 0.0, None
    return w["used"], w["resets_at"]


def burn(readings: list[dict], key: str, at: int) -> float:
    total = 0.0
    for e in readings:
        w, checked = e.get(key), e.get("checked")
        if not w or not checked or not w.get("resets_at") or w["resets_at"] <= at:
            continue
        elapsed = WINDOWS[key] - (w["resets_at"] - checked)
        if elapsed >= MIN_ELAPSED[key]:
            total += w["used"] * size(e.get("plan")) / (elapsed / 3600)
    return max(total, EVEN_BURN[key])


def readable(e: dict) -> bool:
    return e.get("state") in ("ok", "expiring") and bool(e.get("five_hour") or e.get("seven_day"))


def login_needed(e: dict) -> str | None:
    if e.get("state") == LOGGED_OUT:
        return "logged out"
    if e.get("state") == WRONG_LOGIN:
        return e.get("error") or "logged in as another account"
    return None


def blocker(e: dict, held: list[Hold], at: int, model: str | None = None) -> tuple[str, int | None] | None:
    if why := login_needed(e):
        return why, None
    found = [(h.reason or "limit", h.until) for h in held if h.blocks(model)]
    if not e.get("five_hour") and not e.get("seven_day"):
        return " · ".join([*(why for why, _ in found), "no reading yet"]), None
    if not readable(e):
        return " · ".join([*(why for why, _ in found), "usage unreadable"]), None
    for key, cap in CAPS:
        used, reset = window_now(e.get(key), at)
        if used >= cap and reset:
            found.append((f"{LABELS[key]} at {used:.0f}%", reset))
    if full := full_window(e, at, model) if model else None:
        found.append((f"{full[1].removesuffix(' limit')} at 100%", full[0]))
    if not found:
        return None
    why, end = max(found, key=lambda b: b[1])
    return f"{why}, free in {span(end - at)}", end


def free_time(e: dict, held: list[Hold], at: int, model: str | None = None) -> int | None:
    b = blocker(e, held, at, model)
    return at if b is None else b[1]


def runs_out(e: dict, key: str, cap: int, rate: float, at: int) -> float:
    used, reset = window_now(e.get(key), at)
    seconds = (cap - used) * size(e.get("plan")) / rate * 3600
    return seconds if reset and seconds < reset - at else math.inf


def place(e: dict, rates: dict[str, float], at: int) -> tuple[tuple, str]:
    lasts_for = {key: runs_out(e, key, cap, rates[key], at) for key, cap in CAPS}
    out = min(lasts_for, key=lasts_for.get)
    five_reset, week_reset = window_now(e.get("five_hour"), at)[1], window_now(e.get("seven_day"), at)[1]
    lasts = lasts_for[out] >= (five_reset or at + WINDOWS["five_hour"]) - at
    short = "" if lasts else f"{LABELS[out]} limit in about {span(lasts_for[out])}"
    if week_reset and lasts_for["seven_day"] == math.inf:
        week = window_now(e["seven_day"], at)[0]
        return ((FIRST, not lasts, week_reset),
                f"{WEEK_MAX - week:.0f}% of the week unused, resets in {span(week_reset - at)}"
                + (f" · {short}" if short else ""))
    if short:
        return (SHORT, -lasts_for[out]), short
    if five_reset:
        why = f"lasts to its 5h reset in {span(five_reset - at)}"
    elif e.get("five_hour"):
        why = "5h window not started"
    else:
        why = f"week resets in {span(week_reset - at)}" if week_reset else "week not started"
    return (LASTS, week_reset or at + WINDOWS["seven_day"]), why


def spread(rows: list[tuple[str, dict, tuple, str]], live: dict[str, int], at: int) -> list[tuple[tuple, str, int, str]]:
    ahead = {n: week_ahead(e, at) for n, e, _, _ in rows}
    load = {n: live.get(n, 0) / size(e.get("plan")) for n, e, _, _ in rows}
    emptiest_fast = min((load[n] for n in load if ahead[n] is not None), default=math.inf)
    out = []
    for n, _, key, why in rows:
        later = ahead[n] is not None or load[n] > emptiest_fast + SLOW_LEAD
        why += f" · week {ahead[n]:.0f} points ahead of an even spread" if ahead[n] is not None else ""
        out.append(((later, load[n], *key), n, key[0], why))
    return out


def order(readings: dict[str, dict], names: list[str], held: list[Hold], at: int, model: str | None = None,
          live: dict[str, int] | None = None, manual: frozenset[str] = frozenset()) -> list[tuple[str, int, str]]:
    rates = {key: burn(list(readings.values()), key, at) for key in WINDOWS}
    places, rows = [], []
    for i, n in enumerate(names):
        e, mine = readings.get(n) or {}, [h for h in held if h.account == n]
        if b := blocker(e, mine, at, model):
            why, free = b
            places.append(((2, free is None, free or 0, i), n, BLOCKED, why))
        elif n in manual:
            key, why = place(e, rates, at)
            places.append(((1, key), n, MANUAL, f"{BY_HAND} · {why}"))
        else:
            rows.append((n, e, *place(e, rates, at)))
    if live is None:
        places += [((0, key), n, key[0], why) for n, _, key, why in rows]
    else:
        places += [((0, key), n, group, why) for key, n, group, why in spread(rows, live, at)]
    return [(n, group, why) for _, n, group, why in sorted(places)]


def current_holds(settings: Settings) -> list[Hold]:
    at = now()
    remote = [h for x in load_cache(settings).get("hosts", []) for h in parse_holds(x.get("holds"), at)]
    return list({h.key: h for h in sorted([*holds(settings.holds_file, at), *remote], key=lambda h: h.until)}.values())


def ranked(settings: Settings, readings: dict[str, dict], names: list[str], model: str | None = None,
           live: dict[str, int] | None = None) -> list[tuple[str, int, str]]:
    return order(readings, names, current_holds(settings), now(), model, live, manual_accounts(settings.accounts_file))


def startable(settings: Settings, readings: dict[str, dict], names: list[str], model: str | None = None,
              live: dict[str, int] | None = None) -> list[str]:
    return [n for n, g, _ in ranked(settings, readings, names, model, live) if g < MANUAL]


def best(settings: Settings, readings: dict[str, dict], names: list[str], model: str | None = None,
         live: dict[str, int] | None = None) -> str | None:
    return next(iter(startable(settings, readings, names, model, live)), None)


def open_sessions(settings: Settings, dirs: dict[str, str]) -> dict[str, int]:
    by_dir = sessions(settings.home)
    return {n: by_dir.get(d, 0) for n, d in dirs.items()}


def valid_pick(p: object, at: int) -> bool:
    return (isinstance(p, dict) and isinstance(p.get("account"), str) and isinstance(p.get("at"), int)
            and isinstance(p.get("seen"), int) and p["at"] > at - PICK_WAIT)


def recent_picks(settings: Settings, at: int) -> list[dict]:
    data = read_json(settings.picks_file).get("picks")
    return [p for p in data if valid_pick(p, at)] if isinstance(data, list) else []


def waiting(picks: list[dict], counts: dict[str, int]) -> dict[str, int]:
    out = {}
    for n in {p["account"] for p in picks}:
        mine = [p for p in picks if p["account"] == n]
        arrived = max(0, counts.get(n, 0) - min(p["seen"] for p in mine))
        out[n] = max(0, len(mine) - arrived)
    return out


def live_sessions(settings: Settings, dirs: dict[str, str]) -> dict[str, int]:
    counts = open_sessions(settings, dirs)
    pending = waiting(recent_picks(settings, now()), counts)
    return {n: c + pending.get(n, 0) for n, c in counts.items()}


def note_pick(settings: Settings, account: str, dirs: dict[str, str]) -> None:
    at = now()
    seen = open_sessions(settings, dirs).get(account, 0)
    picks = [*recent_picks(settings, at), {"account": account, "at": at, "seen": seen}]
    write_json(settings.picks_file, {"picks": picks})


def record_pick(settings: Settings, account: str, dirs: dict[str, str]) -> None:
    with locked(settings.picks_file.with_suffix(".lock")):
        note_pick(settings, account, dirs)


def drop_pick(settings: Settings, account: str) -> None:
    with locked(settings.picks_file.with_suffix(".lock")):
        picks = recent_picks(settings, now())
        mine = [i for i, p in enumerate(picks) if p["account"] == account]
        if mine:
            del picks[mine[-1]]
            write_json(settings.picks_file, {"picks": picks})


def configured_model(settings: Settings) -> str | None:
    configured = read_json(settings.home / ".claude" / "settings.json").get("model")
    return configured if isinstance(configured, str) else None


def default_model(settings: Settings) -> str | None:
    return settings.env_model or configured_model(settings)


def start_account(settings: Settings, dirs: dict[str, str], model: str | None) -> str | None:
    data = locked_refresh(settings, [], START_MAX_AGE)
    with locked(settings.picks_file.with_suffix(".lock")):
        name = best(settings, by_name(data), list(dirs), model, live_sessions(settings, dirs))
        if name:
            note_pick(settings, name, dirs)
    return name


def next_account(settings: Settings, skip: str | None, model: str | None = None,
                 current: str | None = None) -> str | None:
    dirs = accounts(settings.accounts_file)
    names = [n for n in dirs if n != skip]
    at, readings = now(), entries(settings)
    held = {h.account for h in current_holds(settings) if h.blocks(model)}
    fresh = [n for n in names if n not in held and at - ((readings.get(n) or {}).get("checked") or 0) > RECENT]
    if fresh:
        data = locked_refresh(settings, fresh, RECENT, at + REFRESH_BUDGET)
        readings = by_name(data)
    with locked(settings.picks_file.with_suffix(".lock")):
        nxt = best(settings, readings, names, model, live_sessions(settings, dirs))
        if nxt and nxt != current:
            note_pick(settings, nxt, dirs)
    return nxt


def refuse_fallback(settings: Settings, name: str) -> None:
    if why := login_needed(entries(settings).get(name) or {}):
        raise Failed(f"every account is limited or unreadable, and {name} is {why}; "
                     f"run claude-tools accounts login {name}")


def fallback_account(settings: Settings, dirs: dict[str, str], caller: str | None,
                     model: str | None = None) -> str | None:
    manual = manual_accounts(settings.accounts_file)
    if caller is not None and caller not in manual:
        return caller
    ranks = ranked(settings, entries(settings), list(dirs), model)
    return next((n for n, _, _ in ranks if n not in manual), None)


def free_at(settings: Settings, names: list[str], at: int, model: str | None = None) -> int | None:
    readings, held, manual = entries(settings), current_holds(settings), manual_accounts(settings.accounts_file)
    times = [free_time(readings.get(n) or {}, [h for h in held if h.account == n], at, model)
             for n in names if n not in manual]
    return min((t for t in times if t is not None), default=None)


def hold_limit(settings: Settings, name: str, text: str, said: int | None = None) -> Hold | None:
    at = now()
    said = said or at
    until, reason, model = parse_limit(text, said) or (None, "limit", None)
    if until is not None and until <= at:
        return None
    usable = name in accounts(settings.accounts_file)
    entry = by_name(locked_refresh(settings, [name], None)).get(name, {}) if usable else {}
    full = full_window(entry, at, model) if readable(entry) else None
    if full is None:
        until, reason = said + NO_RESET_WAIT, f"{reason} with no full window"
    elif until is None:
        until, reason = full
    if until <= at:
        return None
    return hold(settings.holds_file, Hold(name, until, reason, model))
