"""Sample this Linux host for SECONDS and print one JSON record.

Run alongside the work. The observer launches no jobs and reads no command lines.
"""

import argparse
import json
import math
import os
import time
from pathlib import Path


def counters():
    cpu = Path("/proc/stat").read_text().splitlines()[0].split()
    # Guest time is included in user and nice. Exclude idle, iowait and steal from busy.
    ticks = list(map(int, cpu[1:9]))
    vm = dict(line.split() for line in Path("/proc/vmstat").read_text().splitlines())
    stall = {}
    for resource in ("cpu", "io", "memory"):
        for line in Path("/proc/pressure", resource).read_text().splitlines():
            kind, *fields = line.split()
            if resource == "cpu" and kind == "full":
                continue
            stall[f"{resource}_{kind}"] = int(dict(f.split("=") for f in fields)["total"])
    disks = {}
    for row in Path("/proc/diskstats").read_text().splitlines():
        _, _, name, *values = row.split()
        # Count whole device queues once, excluding partitions, zram and device-mapper.
        if Path("/sys/block", name, "device").exists():
            disks[name] = list(map(int, values[:8]))
    return {
        "ticks": sum(ticks),
        "busy": sum(ticks[:3]) + sum(ticks[5:7]),
        "pswpin": int(vm["pswpin"]),
        "pswpout": int(vm["pswpout"]),
        "oom_kill": int(vm["oom_kill"]),
        "stall": stall,
        "disks": disks,
    }


def disk_rates(before, after, elapsed):
    result = {}
    for name in before.keys() & after.keys():
        delta = [b - a for a, b in zip(before[name], after[name])]
        if min(delta) < 0:
            continue
        record = {}
        for op, offset in (("read", 0), ("write", 4)):
            count, _, sectors, ms = delta[offset : offset + 4]
            record[f"{op}_mib_s"] = round(sectors / 2048 / elapsed, 3)
            record[f"{op}_mean_ms"] = round(ms / count, 3) if count else None
        result[name] = record
    return result


def available():
    for line in Path("/proc/meminfo").read_text().splitlines():
        if line.startswith("MemAvailable:"):
            return int(line.split()[1]) / 1024
    raise RuntimeError("MemAvailable missing from /proc/meminfo")


def measure(seconds):
    before = counters()
    start = time.monotonic()
    low = available()
    late = []
    while True:
        now = time.monotonic()
        if late and now >= start + seconds:
            break
        deadline = min(now + 0.1, start + seconds)
        time.sleep(max(0, deadline - now))
        late.append(max(0, time.monotonic() - deadline) * 1000)
        low = min(low, available())
    after = counters()
    elapsed = time.monotonic() - start
    late.sort()
    page = os.sysconf("SC_PAGE_SIZE") / 2**20
    return {
        "seconds": round(elapsed, 4),
        "samples": len(late),
        "available_min_mib": round(low, 2),
        "wake_p95_ms": round(late[math.ceil(0.95 * len(late)) - 1], 3),
        "wake_max_ms": round(late[-1], 3),
        "cpu_busy_pct": round(100 * (after["busy"] - before["busy"]) / (after["ticks"] - before["ticks"]), 2),
        "stalls_pct": {
            key: round((n - before["stall"][key]) / 10000 / elapsed, 4)
            for key, n in after["stall"].items()
        },
        "swap_in_mib": (after["pswpin"] - before["pswpin"]) * page,
        "swap_out_mib": (after["pswpout"] - before["pswpout"]) * page,
        "oom_kills": after["oom_kill"] - before["oom_kill"],
        "disks": disk_rates(before["disks"], after["disks"], elapsed),
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seconds", type=int)
    args = parser.parse_args()
    if args.seconds <= 0:
        parser.error("seconds must be positive")
    print(json.dumps(measure(args.seconds), sort_keys=True))
