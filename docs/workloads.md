# Measure a local workload

Run `python3 -I scripts/lib/measure-work.py 60` in one terminal to sample
the whole machine for 60 seconds. Run the workload in another terminal
on the same machine. The observer reads kernel counters and prints one
JSON record. It collects no command lines, filenames or terminal contents.

Use `/run/current-system/sw/bin/time -f '%e %U %S %M %x' heavy COMMAND`
for a standalone job. The fields are elapsed, user and system seconds,
largest process RSS in KiB and exit status. RSS here is not the sum of the
workers. Run a project's scoped command directly. Both `ci/gate.sh` and
`ci/build-hosts.sh` use the installed launcher for Nix work even outside
the development shell. Nested jobs retain their existing scope.

Compare the same inputs at the same revision, first separately, then
at the same time. Match cache conditions, repeat in reverse order and
verify the outputs. Record elapsed time for the entire batch including
waiting and retries. Record failed jobs and lost sessions separately.
Do not start more work on a busy host just to measure it.

- `cpu_busy_pct` counts user, nice, system and interrupt time across CPUs.
  The sampled minimum `available_min_mib` includes reclaimable memory.
  Swap traffic includes zram.
- `stalls_pct` uses changes in [Linux pressure counters](https://docs.kernel.org/accounting/psi.html)
  over the sample. `some` means at least one stalled task. `full` means all
  non-idle tasks were stalled on that resource. These intervals overlap.
- `wake_p95_ms` and `wake_max_ms` measure how late the observer woke from
  its 100 ms sleeps. Check actual interactive latency separately.
- `disks` reports [device counters](https://docs.kernel.org/admin-guide/iostats.html)
  for whole device queues, excluding partitions and virtual layers such
  as zram. Mean completion time is null when no requests completed.
- `oom_kills` counts kernel kills on the host. Check the journal separately
  for systemd-oomd and the scope's memory.events for a particular job.

Concurrent `scripts/affected-hosts.sh` runs share an evaluation on a cold
cache when `flock` and the writable local cache are available. Only readers
of the same commit under the same Nix version wait for one another. The
existing input prefetch still runs before the parallel evaluations. A failed
evaluation leaves the next reader free to retry. Run `scripts/test-workload.sh`
to check the observer, direct CI commands and simultaneous cold reads.
