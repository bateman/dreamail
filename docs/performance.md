# Performance benchmarks

Reproducible startup and memory measurements of the Release app on the demo
mailbox (`DREAMAIL_DEMO=1`: fixed fictional mail, no Google account).
Inbox latency under UI automation is measured separately
(`.github/workflows/inbox-latency.yml`).

## Run

    make bench-startup     # cold and warm launch to the first inbox row
    make bench-memory      # idle phys_footprint after launch
    make bench-startup BENCH_RUNS=10

Each target builds Release (`make bench-build`) and runs
`scripts/bench-memory-startup.py`, which launches the app with `open`, reads
its PID and measures only that process. It opens the app window: run it with
the display awake, one benchmark at a time, with no other heavy work.
Results are the median of `BENCH_RUNS` (default 5) runs, with min and max.

## Method

- Build: Release, signing flags as `make install`; the AI, Calendar, Chat
  and PGP switches are off.
- Warm-up: the first launch of a new build is discarded; macOS checks a new
  binary and that launch takes about 30 s.
- Cold: the demo database is removed before the launch, so the app seeds it
  again. This is a cold database, not a cold disk cache (that needs `purge`
  with sudo).
- Warm: relaunch on the existing demo database.
- First inbox row: seconds from the launch command to the first
  `reload.total` perf event (`DREAMAIL_PERF=1`, unified log), when the thread
  list is loaded. The row is painted a few frames later.
- Memory: `phys_footprint` from `footprint` 15 s after the first row (idle).
  Memory after opening N conversations is not automated: it needs UI
  scripting, which needs the Accessibility permission.

## Results

Apple silicon Mac, macOS 27.2, v0.10.0 (`93471842`), 2026-12-11.

| Measurement | Median | Min to max |
|---|---|---|
| Cold launch to first row | 0.87 s | 0.85 to 0.91 s |
| Warm launch to first row | 0.83 s | 0.82 to 0.85 s |
| Idle phys_footprint | 96.5 MB | 96.2 to 97.5 MB |

Compare numbers only from the same machine. Add a row when a change affects
startup or memory. There is no CI threshold: the runners are shared.
