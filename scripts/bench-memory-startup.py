#!/usr/bin/env python3
"""Startup and memory benchmark of the Release app on the demo mailbox.

  scripts/bench-memory-startup.py startup [--runs N] [--app PATH]
  scripts/bench-memory-startup.py memory  [--runs N] [--app PATH] [--idle SECONDS]

Launches the app itself (DREAMAIL_DEMO=1: fixed fictional mailbox, no Google
account) and only ever measures that PID. Prints one line per run and the
median. Run it through `make bench-startup` / `make bench-memory`.

- cold: the demo database is removed first, so the app seeds it again.
- warm: relaunch on the existing demo database.
- first inbox row: the first `reload.total` perf event (DREAMAIL_PERF=1), the
  moment the thread list is loaded, read from the unified log. It is a few
  tens of ms before the row is painted.
- The first launch of a fresh build is a discarded warm-up (macOS checks a new binary).
- memory: phys_footprint from `footprint` after the first row plus --idle s.
"""
import argparse
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

APP = "build/dd.noindex/Build/Products/Release/DreaMail.app"
LIBRARY = Path.home() / "Library"
UNIT = {"B": 1, "KB": 1 << 10, "MB": 1 << 20, "GB": 1 << 30}


def demo_dirs():
    # Sandboxed builds keep Application Support inside their container.
    found = [LIBRARY / "Application Support" / "DreaMailDemo"]
    found += (LIBRARY / "Containers").glob("io.github.bateman.DreaMail*/Data/Library/Application Support/DreaMailDemo")
    return found


def first_row_seconds(pid, t0, timeout=60):
    """Seconds from t0 to the first `reload.total` of this process."""
    start = datetime.fromtimestamp(t0 - 1).strftime("%Y-%m-%d %H:%M:%S")
    cmd = ["log", "show", "--info", "--style", "ndjson", "--start", start, "--predicate",
           f'processID == {pid} AND subsystem == "io.github.bateman.DreaMail.perf"']
    deadline = time.time() + timeout
    while time.time() < deadline:
        for line in subprocess.run(cmd, capture_output=True, text=True).stdout.splitlines():
            if '"reload.total' not in line:
                continue
            stamp = datetime.strptime(json.loads(line)["timestamp"], "%Y-%m-%d %H:%M:%S.%f%z")
            return stamp.timestamp() - t0
        time.sleep(0.5)
    raise SystemExit(f"no first inbox row within {timeout}s (pid {pid})")


def footprint_mb(pid):
    out = Path(f"/tmp/bench-footprint-{pid}.json")
    subprocess.run(["footprint", "-j", str(out), str(pid)], capture_output=True, check=True)
    data = json.loads(out.read_text())
    out.unlink()
    return data["processes"][0]["footprint"] / (1 << 20)


def launch(app, cold):
    if cold:
        for d in demo_dirs():
            shutil.rmtree(d, ignore_errors=True)
    # `open` starts it as LaunchServices does (a sandboxed app stalls when exec'd directly).
    t0 = time.time()
    subprocess.run(["open", "-n", "--env", "DREAMAIL_DEMO=1", "--env", "DREAMAIL_PERF=1", app], check=True)
    exe = str(Path(app).resolve() / "Contents" / "MacOS")
    for _ in range(100):
        pids = subprocess.run(["pgrep", "-f", exe], capture_output=True, text=True).stdout.split()
        if pids:
            return int(pids[0]), t0
        time.sleep(0.1)
    raise SystemExit("the app did not start")


def stop(pid):
    os.kill(pid, signal.SIGTERM)
    for _ in range(100):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.1)
    os.kill(pid, signal.SIGKILL)


def one_run(app, cold, idle):
    pid, t0 = launch(app, cold)
    try:
        row = first_row_seconds(pid, t0)
        if idle is None:
            return row, None
        time.sleep(idle)
        return row, footprint_mb(pid)
    finally:
        stop(pid)
        time.sleep(1)


def report(label, values, unit):
    print(f"{label}: median {statistics.median(values):.2f} {unit} "
          f"(min {min(values):.2f}, max {max(values):.2f}, n={len(values)})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["startup", "memory"])
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--app", default=APP)
    ap.add_argument("--idle", type=float, default=15, help="seconds after the first row (memory)")
    args = ap.parse_args()
    if not Path(args.app).is_dir():
        sys.exit(f"{args.app} not found: run `make bench-build` first")
    # A freshly built app is checked by macOS on its first launch (~30 s): not measured.
    one_run(args.app, True, None)
    if args.mode == "startup":
        for cold in (True, False):
            rows = []
            for i in range(args.runs):
                row, _ = one_run(args.app, cold, None)
                rows.append(row)
                print(f"  {'cold' if cold else 'warm'} run {i + 1}: {row:.2f} s")
            report("cold first row" if cold else "warm first row", rows, "s")
    else:
        mem = []
        for i in range(args.runs):
            row, mb = one_run(args.app, i == 0, args.idle)
            mem.append(mb)
            print(f"  run {i + 1}: first row {row:.2f} s, idle footprint {mb:.1f} MB")
        report(f"idle phys_footprint ({args.idle:g} s after first row)", mem, "MB")


if __name__ == "__main__":
    main()
