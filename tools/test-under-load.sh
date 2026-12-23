#!/bin/bash
# Run the unit tests with busy loops beside them, to see what a loaded machine does to a timing assumption (the send and bridge tests, the key path tests, and a few
# speed bounds failed at 30 to 40 seconds with 64 loops before `testPatience` and `testWindow` in Tests/ConnCoreTests/Support.swift).
#
#   tools/test-under-load.sh [loops [seconds [test.sh arguments]]]      default: 64 loops, 160 seconds
#
# The loops end by themselves after the given seconds (never more than the test run needs: the script waits for the tests, then stops them). Nothing is left running.
set -u
cd "$(dirname "$0")/.."
loops="${1:-64}"; seconds="${2:-160}"; [ $# -ge 2 ] && shift 2 || shift $#
pids=()
for _ in $(seq 1 "$loops"); do ( end=$((SECONDS + seconds)); while [ $SECONDS -lt $end ]; do :; done ) & pids+=($!); done
sleep 8
./test.sh "$@"; status=$?
for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
wait 2>/dev/null
exit $status
