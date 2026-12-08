#!/bin/bash
# The UI jobs' watchdog for the runner's WindowServer deadlock.
#
#   ui-watchdog.sh <ui-tests.log> <out-dir>   run in the background beside
#                                             `make ui-test` (CI only)
#   ui-watchdog.sh --check <spindump.txt>     exit 0 when the dump shows
#                                             the deadlock (unit-tested)
#   ui-watchdog.sh --trigger <ui-tests.log>   exit 0 when the log has a line
#                                             that starts the check (unit-tested)
#
# What it guards against (CI runs 47236195073, 47286689147, 47385933814,
# 47413770446, 47443521061, 47459825400, 47499017380): WindowServer's
# texture release blocks for good in the paravirtual GPU driver
# (AppleParavirtResource::deleteHostResourceID -> IOGPUScheduler::
# scheduleWorkqueue), and from then on no app can connect to it: every
# launch waits in NSApplication init -> SLSMainConnection, and each test
# fails after ~70 s with "does not have a process ID" until the job times
# out. Two of those runs predate the toolbar changes (#232); the image was
# the same (20261123.0387.2) in every run.
#
# The same deadlock can start mid-test (runs 47894905436, 47952299265,
# 48050781205, 48075120540): the app and the test runner then wait on
# WindowServer, the test "exceeded execution time allowance", and the
# relaunched runner hangs with no "does not have a process ID" until the
# step times out. So a test timeout starts the check too.
#
# At the first of those lines in the log it saves, in
# <out-dir>: the DreaMail processes still alive (did the previous test's
# app exit?), a WindowServer spindump, WindowServer's and the GPU driver's
# log lines and the GPU's registry entry. Then, only if the dump shows the
# deadlock, it stops xcodebuild with an error: nothing can pass after it,
# and a stuck job otherwise runs 30+ minutes. Any other launch failure is
# left to XCTest as before.
set -u

# The deadlock: WindowServer's main thread has not run for 30 s and a
# thread is waiting in the driver's host-resource delete.
is_deadlock() {
    local dump=$1 idle
    grep -q 'deleteHostResourceID' "$dump" || return 1
    idle=$(grep -m1 '"ws_main_thread"' "$dump" | sed -nE 's/.*last ran ([0-9]+)(\.[0-9]+)?s ago.*/\1/p')
    [ -n "$idle" ] && [ "$idle" -ge 30 ]
}

# The log lines after which the deadlock is checked.
triggered() {
    grep -qE 'does not have a process ID|exceeded execution time allowance' "$1" 2>/dev/null
}

# A command that may itself hang on a stuck WindowServer: at most $1 s.
bounded() {
    local secs=$1
    shift
    perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$secs" "$@"
}

if [ "${1:-}" = "--check" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --check <spindump.txt>" >&2; exit 2; }
    is_deadlock "$2"
    exit
fi

if [ "${1:-}" = "--trigger" ]; then
    [ $# -eq 2 ] || { echo "usage: $0 --trigger <ui-tests.log>" >&2; exit 2; }
    triggered "$2"
    exit
fi

[ $# -eq 2 ] || { echo "usage: $0 <ui-tests.log> <out-dir>" >&2; exit 2; }
log=$1
out=$2

until triggered "$log"; do
    sleep 5
done

mkdir -p "$out"
echo "ui-watchdog: a launch failure or a test timeout; saving WindowServer diagnostics"
# shellcheck disable=SC2009 # pgrep cannot show state and elapsed time
ps -axo pid,ppid,stat,etime,command | grep -i '[d]reamail' > "$out/dreamail-processes.txt"
bounded 60 sudo spindump WindowServer 3 -file "$out/WindowServer-spindump.txt" >/dev/null 2>&1
bounded 60 log show --last 10m --style compact \
    --predicate 'process == "WindowServer" OR senderImagePath CONTAINS[c] "Paravirt"' \
    > "$out/WindowServer-log.txt" 2>&1
bounded 30 ioreg -l -w0 -r -c IOGPU > "$out/gpu-registry.txt" 2>&1

if [ -f "$out/WindowServer-spindump.txt" ] && is_deadlock "$out/WindowServer-spindump.txt"; then
    echo "::error::WindowServer is deadlocked in the paravirtual GPU driver (deleteHostResourceID): no app can start on this runner any more. UI tests stopped; diagnostics in the ui-test-failure artifact, WindowServer folder. Re-run the job."
    pkill -TERM -x xcodebuild
    # Its test runner is stuck too: if TERM is not enough, KILL.
    sleep 30
    pkill -KILL -x xcodebuild || true
else
    echo "ui-watchdog: no WindowServer deadlock in the dump; the tests go on"
fi
