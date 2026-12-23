#!/usr/bin/env bash
# The real-Herdr proof of the key path (README "Stopping an agent", ROADMAP N6), in an isolated lab session.
#
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-key-lab/run-lab.sh
#
# It provisions a throwaway session through the firstmate lab helper (the helper refuses the `default` session and anything but `fm-lab-...`, and its tripwire needs one
# running `default` Herdr session), starts a stand-in agent (lab-agent.py, not a real agent) in a pane of its own for each case, runs HerdrKeyLabTests against those panes
# with the real client, gate and ledger, and tears the session down. Every Herdr call goes through the helper's `run`, which adds the explicit --session; nothing here
# touches `default`, `demo` or any session that is not the one it made. The run prints a `lab:` line for each fact it settles (Herdr's error code for a bad key, the
# `agent` label Herdr gives each stand-in, how long Herdr takes to report the change); paste them into ROADMAP N6.
#
# `devin` is a stand-in that follows Devin's Escape rules (ROADMAP L1): the armed plan stops it with two Escapes and leaves an idle one alone.
#
# Needs: jq, python3, the firstmate lab helper (whose tripwire needs one running `default` Herdr session), and the Swift toolchain the unit tests use. Run on 2026-11-14
# against Herdr 0.9.5 (protocol 22): it passed, and the helper's teardown left `default` and `demo` as it found them.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
: "${HERDR_LAB_HELPER:?set HERDR_LAB_HELPER to the firstmate lab helper (bin/fm-herdr-lab.sh)}"
[ -x "$HERDR_LAB_HELPER" ] || { echo "run-lab: $HERDR_LAB_HELPER is not executable" >&2; exit 2; }
for tool in jq python3; do command -v "$tool" >/dev/null 2>&1 || { echo "run-lab: $tool is required" >&2; exit 2; }; done

LAB=$("$HERDR_LAB_HELPER" name conn-keys) || exit 2
# One EXIT trap, installed before anything is provisioned: it tears the lab session down through the helper whatever happens.
cleanup() { local rc=$?; "$HERDR_LAB_HELPER" teardown "$LAB" || rc=$?; exit "$rc"; }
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

PANES=""
start() { # <name> <agent label> <mode> [lab-agent.py options...]
  local name=$1 label=$2 mode=$3 pane
  shift 3
  pane=$(pane_of "lab-$name")
  [ -n "$pane" ] || { echo "run-lab: no pane id for $name" >&2; exit 1; }
  h pane run "$pane" "python3 -I '$HERE/lab-agent.py' --helper '$HERDR_LAB_HELPER' --session '$LAB' --pane '$pane' --label $label --mode $mode $*" >/dev/null || exit 1
  PANES="${PANES:+$PANES,}$name=$pane"
  echo "run-lab: $name -> $pane ($label, $mode)"
}

start stops claude interrupts --delay 0.8
start ignores claude ignores
start blocked claude blocked --delay 0.8
start grok grok interrupts --stop-key ctrl+c --delay 0.8
start devin devin devin --delay 0.8
sleep 5   # each stand-in reports its first state

CONN_HERDR_LAB_KEYS_SESSION=$LAB CONN_HERDR_LAB_KEYS_PANES=$PANES "$ROOT/test.sh" --filter HerdrKeyLabTests
