#!/usr/bin/env bash
# The real-Herdr proof of the sidebar's truth (README "The sidebar", ROADMAP L8, L22, L7, L16), in an isolated lab session.
#
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-truth-lab/run-lab.sh
#
# It provisions a throwaway session through the firstmate lab helper (the helper refuses the `default` session and anything but `fm-lab-...`, and its tripwire needs the
# live fleet session to be running), makes three workspaces (the first only holds Herdr's focus, so the other two can show `done`: a focused pane goes straight to `idle`), and runs
# HerdrTruthLabTests against them with the real store. The suite drives the lab only through the helper: `run` with `pane report-agent` for states, and `stop` and
# `provision` for one deliberate stop and restart. Nothing here touches the fleet session or any session that is not the one it made. The run prints a `lab:` line for each
# fact it settles (the counters Herdr sends, a real `done`, what the sidebar reads after a stop and after a restart); paste them into ROADMAP.
#
# Needs: jq, the firstmate lab helper (whose tripwire needs the fleet session running) and the Swift toolchain the unit tests use.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
: "${HERDR_LAB_HELPER:?set HERDR_LAB_HELPER to the firstmate lab helper (bin/fm-herdr-lab.sh)}"
[ -x "$HERDR_LAB_HELPER" ] || { echo "run-lab: $HERDR_LAB_HELPER is not executable" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "run-lab: jq is required" >&2; exit 2; }

LAB=$("$HERDR_LAB_HELPER" name conn-truth) || exit 2
# One EXIT trap, installed before anything is provisioned: it tears the lab session down through the helper whatever happens.
cleanup() { "$HERDR_LAB_HELPER" teardown "$LAB"; }
trap cleanup EXIT
h() { "$HERDR_LAB_HELPER" run "$LAB" "$@"; }

"$HERDR_LAB_HELPER" provision "$LAB" || exit 1
echo "run-lab: lab session $LAB"

# A pane id from whatever JSON `workspace create` answers with: the first object that carries one, so the exact nesting does not matter.
pane_of() { # <workspace label>
  local out
  out=$(h workspace create --label "$1" --cwd "${TMPDIR:-/tmp}" --no-focus) || return 1
  printf '%s' "$out" | jq -r '[.. | objects | select(has("pane_id")) | .pane_id][0] // empty'
}

# A new session has no workspace, and the first one made takes Herdr's focus: a focused pane that finishes goes straight to `idle`, never to `done`. So a workspace
# that only holds the focus comes first, and the two the suite reports on come after it.
F=$(pane_of lab-focus); A=$(pane_of lab-a); B=$(pane_of lab-b)
[ -n "$F" ] && [ -n "$A" ] && [ -n "$B" ] || { echo "run-lab: no pane ids for the lab workspaces" >&2; exit 1; }
echo "run-lab: focus holder $F, a -> $A, b -> $B"

CONN_HERDR_LAB_TRUTH_SESSION=$LAB CONN_HERDR_LAB_TRUTH_PANES="a=$A,b=$B" CONN_HERDR_LAB_HELPER=$HERDR_LAB_HELPER "$ROOT/test.sh" --filter HerdrTruthLabTests
