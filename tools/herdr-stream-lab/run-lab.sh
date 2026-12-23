#!/usr/bin/env bash
# The real-Herdr runs of the pane stream work (ROADMAP L21 and L20), in an isolated lab session.
#
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-stream-lab/run-lab.sh backlog [--stall N] [--label TEXT]
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-stream-lab/run-lab.sh record --out DIR
#
# backlog   a pane floods the screen with full-screen redraws, the stream test blocks the queue that applies frames for N seconds (default 20) and reports how many
#           frames and bytes piled up, how the process footprint moved and how long the pile took to run (Sources/ConnStreamTest/Backlog.swift).
# record    a pane runs a fixed script of made-up text (lab-screen.py script), the stream test records what Herdr says about it (status, snapshot, events, the pane stream,
#           the final screen) into DIR/<version>-p<protocol>/, and refuses to write if anything names the person running it (Sources/ConnStreamTest/Record.swift).
#           Copy the folder to Tests/ConnCoreTests/Fixtures/herdr/ and run `./test.sh --filter HerdrReplayTests`: a Herdr version that breaks a decode fails there the day it is recorded.
#
# It provisions a throwaway session through the firstmate lab helper (which refuses the `default` session and anything but `fm-lab-...`, and whose tripwire needs the
# fleet session to be running), starts a lab pane (lab-screen.py, not an agent) and tears the session down. Every call to the `herdr` program goes through the helper's
# `run`: the stream test is given a one-line shim as its `herdr` that drops the `--session NAME` pair the test adds and runs `fm-herdr-lab.sh run <lab> ...`. The
# JSON socket calls (snapshot, pane.read) go to the lab session's own socket, whose path carries the lab name; nothing here touches `default` or any session it did not make.
#
# Needs: jq, python3, the firstmate lab helper, and the stream test built (`swift build --product ConnStreamTest`).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
: "${HERDR_LAB_HELPER:?set HERDR_LAB_HELPER to the firstmate lab helper (bin/fm-herdr-lab.sh)}"
[ -x "$HERDR_LAB_HELPER" ] || { echo "run-lab: $HERDR_LAB_HELPER is not executable" >&2; exit 2; }
for tool in jq python3; do command -v "$tool" >/dev/null 2>&1 || { echo "run-lab: $tool is required" >&2; exit 2; }; done
STREAM_TEST=${CONN_STREAM_TEST:-$ROOT/.build/debug/ConnStreamTest}
[ -x "$STREAM_TEST" ] || { echo "run-lab: $STREAM_TEST is missing; run: swift build --product ConnStreamTest" >&2; exit 2; }
MODE=${1:-}
[ -n "$MODE" ] || { echo "usage: run-lab.sh backlog [--stall N] [--label TEXT] | record --out DIR" >&2; exit 2; }
shift

LAB=$("$HERDR_LAB_HELPER" name conn-stream) || exit 2
SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/conn-stream-lab.XXXXXX") || exit 2
# One EXIT trap, installed before anything is provisioned: it tears the lab session down through the helper whatever happens.
# It keeps the script's own exit status unless the teardown fails: a lab that could not be torn down must not end as a pass.
cleanup() { local rc=$?; "$HERDR_LAB_HELPER" teardown "$LAB" || rc=$?; exit "$rc"; }
trap cleanup EXIT
h() { "$HERDR_LAB_HELPER" run "$LAB" "$@"; }

"$HERDR_LAB_HELPER" provision "$LAB" || exit 1
echo "run-lab: lab session $LAB" >&2

# The `herdr` the stream test runs: the same call, through the helper.
SHIM="$SCRATCH/herdr"
printf '#!/bin/sh\n[ "$1" = --session ] && shift 2\nexec "%s" run "%s" "$@"\n' "$HERDR_LAB_HELPER" "$LAB" > "$SHIM"
chmod +x "$SHIM"

pane_of() { # <workspace label>
  local out
  out=$(h workspace create --label "$1" --cwd "$SCRATCH" --no-focus) || return 1
  printf '%s' "$out" | jq -r '[.. | objects | select(has("pane_id")) | .pane_id][0] // empty'
}

case "$MODE" in
  backlog)
    STALL=20; LABEL="lab flood"
    while [ $# -gt 0 ]; do
      case "$1" in
        --stall) STALL=$2; shift 2 ;;
        --label) LABEL=$2; shift 2 ;;
        *) echo "run-lab: unknown option $1" >&2; exit 2 ;;
      esac
    done
    pane=$(pane_of lab-flood)
    [ -n "$pane" ] || { echo "run-lab: no pane id" >&2; exit 1; }
    h pane run "$pane" "python3 -I '$HERE/lab-screen.py' flood --seconds $((STALL + 60))" >/dev/null || exit 1
    # Herdr lists a pane as an agent only once something reports one for it: report a stand-in `claude` that is working, so the stream test picks this pane.
    h pane report-agent --source conn-lab --agent claude --state working --seq "$(date +%s)" "$pane" >/dev/null || exit 1
    sleep 3
    uptime >&2
    CONN_HERDR_BIN="$SHIM" "$STREAM_TEST" backlog --session "$LAB" --pane "$pane" --stall "$STALL" --label "$LABEL"
    uptime >&2
    ;;
  record)
    OUT=
    while [ $# -gt 0 ]; do
      case "$1" in
        --out) OUT=$2; shift 2 ;;
        *) echo "run-lab: unknown option $1" >&2; exit 2 ;;
      esac
    done
    [ -n "$OUT" ] || { echo "run-lab: record needs --out DIR" >&2; exit 2; }
    mkdir -p "$OUT" || exit 1
    # The script runs from the scratch folder by a relative name, so no prompt, title or path in the pane names the person running the lab.
    cp "$HERE/lab-screen.py" "$SCRATCH/lab-screen.py" || exit 1
    pane=$(pane_of lab-record)
    [ -n "$pane" ] || { echo "run-lab: no pane id" >&2; exit 1; }
    h pane run "$pane" "python3 -I lab-screen.py script --go go --done done" >/dev/null || exit 1
    h pane report-agent --source conn-lab --agent claude --state working --seq "$(date +%s)" "$pane" >/dev/null || exit 1
    sleep 3
    CONN_HERDR_BIN="$SHIM" "$STREAM_TEST" record --session "$LAB" --pane "$pane" --out "$OUT" --go "$SCRATCH/go" --done "$SCRATCH/done"
    ;;
  *) echo "run-lab: unknown mode $MODE" >&2; exit 2 ;;
esac
