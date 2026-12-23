#!/usr/bin/env bash
# The real-Herdr bake-off of the embedded client lens (ROADMAP N4, then N5), in an isolated lab session.
#
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-client-lab/run-lab.sh [A|B|K]
#
# Run A is the bake-off proper (checks 1 to 4, 6 to 8 and 10; the client is driven at pty level, no N5 code), then check 9. Run B repeats what needs the N5 code (check 2's drag, check 5's
# lock, check 6's guard against the app's own host and lock filter). Run K is check 9 alone (the key lab with a foreground client attached), for when only that needs a rerun.
#
# What it does, and what it never does:
#   - It makes the lab session only with the firstmate lab helper (`name`, then `provision`), and removes it only with the helper's `teardown`, from one EXIT trap installed
#     before anything is provisioned. It never runs `server`, `session stop`, `session delete`, `update` or `reload-config`, and no Herdr call here is scoped by an ambient
#     HERDR_SESSION alone: every call goes through the helper's `run`, which adds the explicit --session.
#   - The one call the helper's `run` refuses is `session attach`, which is the embedded client. HerdrClientBakeoffLabTests starts it as `herdr session attach <lab session>`
#     with the lab name as the explicit argument and no HERDR_SESSION in its environment, as HerdrClientLabTests does, and stops it before the teardown below. That one exception
#     is the owner's (plan review of conn-herdr-client-lens) and is written up in the planning notes. The suite also reads the lab session's snapshot directly over
#     its socket (read-only, the explicit fm-lab- session, as HerdrClientLabTests does); nothing is written that way.
#   - No real agent is started and no input goes to one. The stand-ins are lab-screen.py scripts (30 of them: 10 workspaces of 3 tabs, the first two drawing a Claude Code-like and
#     a Codex-like screen) and, for check 9, lab-agent.py of tools/herdr-key-lab. Nothing here touches the fleet session, `default` or any session it did not make.
#   - The HERDR_ pane variables of the calling pane are removed from every call (a worker runs inside a Herdr pane of the fleet).
#   - It writes `uptime` before and after, and prints a `lab:` line for each fact the suite settles. Scratch output stays in a folder under $TMPDIR (nothing is deleted).
#
# Needs: jq, python3, the firstmate lab helper (its tripwire needs the fleet session running), and the Swift toolchain the unit tests use.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
RUN=${1:-A}
case "$RUN" in A|B|K) ;; *) echo "run-lab: the run is A, B or K" >&2; exit 2 ;; esac
: "${HERDR_LAB_HELPER:?set HERDR_LAB_HELPER to the firstmate lab helper (bin/fm-herdr-lab.sh)}"
[ -x "$HERDR_LAB_HELPER" ] || { echo "run-lab: $HERDR_LAB_HELPER is not executable" >&2; exit 2; }
for tool in jq python3; do command -v "$tool" >/dev/null 2>&1 || { echo "run-lab: $tool is required" >&2; exit 2; }; done

# The fleet session the helper must keep unchanged: the one HERDR_SESSION names (the helper resolves it the same way when this is unset).
export FM_HERDR_LAB_FLEET_SESSION=${FM_HERDR_LAB_FLEET_SESSION:-${HERDR_SESSION:-default}}
# A worker's own pane variables must not reach a lab call (the socket one would aim at the fleet).
clean() { env -u HERDR_PANE_ID -u HERDR_TAB_ID -u HERDR_WORKSPACE_ID -u HERDR_ENV -u HERDR_SOCKET_PATH "$@"; }

LAB=$("$HERDR_LAB_HELPER" name conn-lens) || exit 2
SCRATCH=${LENS_LAB_OUT:-${TMPDIR:-/tmp}/conn-lens-lab-$$-$(date +%s)}
mkdir -p "$SCRATCH/logs" || exit 2
# One EXIT trap, installed before anything is provisioned: it tears the lab session down through the helper whatever happens. The suite has already stopped its clients.
cleanup() { clean "$HERDR_LAB_HELPER" teardown "$LAB"; }
trap cleanup EXIT
h() { clean "$HERDR_LAB_HELPER" run "$LAB" "$@"; }

echo "run-lab: uptime before: $(uptime)"
clean "$HERDR_LAB_HELPER" provision "$LAB" || exit 1
echo "run-lab: lab session $LAB, scratch $SCRATCH, run $RUN"

# The first id of a kind (pane_id, tab_id, workspace_id) in whatever JSON a command answers with, so the exact nesting does not matter.
id_of() { # <key> ; JSON on stdin
  jq -r --arg k "$1" '[.. | objects | select(has($k)) | .[$k]][0] // empty'
}

PANES=""
probe_pane=""
add_pane() { PANES="${PANES:+$PANES,}$1=$2"; }
start_screen() { # <pane> <label> <mode> [lab-screen options...]
  local pane=$1 label=$2 mode=$3
  shift 3
  h pane run "$pane" "python3 -I '$HERE/lab-screen.py' --session '$LAB' --label '$label' --mode $mode --helper '$HERDR_LAB_HELPER' --pane '$pane' --log '$SCRATCH/logs/$label.log' $*" >/dev/null || return 1
  add_pane "$label" "$pane"
}

if [ "$RUN" != K ]; then
# 10 workspaces of 3 tabs: 30 agents. The label of a stand-in is the label of its tab (W03-T2), so the screen says which tab it is.
for w in 01 02 03 04 05 06 07 08 09 10; do
  out=$(h workspace create --label "W$w" --cwd "${TMPDIR:-/tmp}" --no-focus) || { echo "run-lab: workspace W$w failed" >&2; exit 1; }
  ws=$(printf '%s' "$out" | id_of workspace_id); pane=$(printf '%s' "$out" | id_of pane_id); tab=$(printf '%s' "$out" | id_of tab_id)
  [ -n "$ws" ] && [ -n "$pane" ] || { echo "run-lab: no ids for W$w: $out" >&2; exit 1; }
  [ -n "$tab" ] && h tab rename "$tab" "W$w-T1" >/dev/null
  mode=fleet; [ "$w" = 01 ] && mode=claude
  start_screen "$pane" "W$w-T1" $mode || exit 1
  for t in 2 3; do
    out=$(h tab create --workspace "$ws" --label "W$w-T$t" --cwd "${TMPDIR:-/tmp}" --no-focus) || { echo "run-lab: tab W$w-T$t failed" >&2; exit 1; }
    pane=$(printf '%s' "$out" | id_of pane_id)
    [ -n "$pane" ] || { echo "run-lab: no pane for W$w-T$t: $out" >&2; exit 1; }
    mode=fleet; { [ "$w" = 01 ] && [ "$t" = 2 ]; } && mode=codex
    start_screen "$pane" "W$w-T$t" $mode || exit 1
  done
done

# A workspace of two panes side by side (the in-screen click of check 4), and a plain shell pane the suite starts the scrollback stand-in in (check 3).
out=$(h workspace create --label "SPLIT" --cwd "${TMPDIR:-/tmp}" --no-focus) || exit 1
split_ws=$(printf '%s' "$out" | id_of workspace_id); left=$(printf '%s' "$out" | id_of pane_id)
start_screen "$left" "SPLIT-L" claude --mouse || exit 1
out=$(h pane split "$left" --direction right --no-focus) || exit 1
right=$(printf '%s' "$out" | id_of pane_id)
start_screen "$right" "SPLIT-R" codex --mouse || exit 1
out=$(h workspace create --label "SB" --cwd "${TMPDIR:-/tmp}" --no-focus) || exit 1
add_pane SB "$(printf '%s' "$out" | id_of pane_id)"
# The pane check 10 attaches to directly: it re-emits a clipboard set, a kitty image, a sixel and a link on every redraw, and has 100 lines of scrollback.
out=$(h workspace create --label "PROBE" --cwd "${TMPDIR:-/tmp}" --no-focus) || exit 1
probe_pane=$(printf '%s' "$out" | id_of pane_id)
start_screen "$probe_pane" "PROBE" claude --probe --scrollback 100 || exit 1

sleep 8   # each stand-in draws and reports itself once
echo "run-lab: panes $PANES"
echo "run-lab: uptime after the fleet is up: $(uptime)"
fi

# The embedded client's bake-off (run A) or the N5 checks (run B). The suite's own name check refuses anything that is not fm-lab-...
OUT="$SCRATCH/suite-$RUN.log"
if [ "$RUN" != K ]; then
  CONN_HERDR_LAB_BAKEOFF_SESSION=$LAB CONN_HERDR_LAB_BAKEOFF_HELPER=$HERDR_LAB_HELPER CONN_HERDR_LAB_BAKEOFF_LOGS=$SCRATCH/logs \
    CONN_HERDR_LAB_BAKEOFF_PANES=$PANES CONN_HERDR_LAB_BAKEOFF_RUN=$RUN CONN_HERDR_LAB_BAKEOFF_KEYLAB=$ROOT/tools/herdr-key-lab CONN_HERDR_LAB_BAKEOFF_TOOLS=$HERE \
    "$ROOT/test.sh" --filter HerdrClientBakeoffLabTests > "$OUT" 2>&1
  echo "run-lab: suite exit $?"
  grep -E '^lab:' "$OUT"
  grep -E 'Test run with|Suite .*(passed|failed)|Issue recorded|error:' "$OUT" | head -40
fi

if [ "$RUN" = A ] || [ "$RUN" = K ]; then
  # Check 9: the key path and the answer strip with a foreground client attached. Four key-lab stand-ins (tools/herdr-key-lab/lab-agent.py, not real agents) get a workspace each,
  # the helper's own viewer attaches (a foreground Herdr client on a fixed 40 by 120 pty: the sanctioned way to hold a client without `session attach`), HerdrKeyLabTests runs
  # against the stand-ins, then the viewer is detached. Real Claude Code and Codex prompts are N6's lab, not this one.
  KEYPANES=""
  key_agent() { # <name> <agent label> <mode> [lab-agent.py options...]
    local name=$1 label=$2 mode=$3 out pane
    shift 3
    out=$(h workspace create --label "lab-$name" --cwd "${TMPDIR:-/tmp}" --no-focus) || return 1
    pane=$(printf '%s' "$out" | id_of pane_id)
    [ -n "$pane" ] || return 1
    h pane run "$pane" "python3 -I '$ROOT/tools/herdr-key-lab/lab-agent.py' --helper '$HERDR_LAB_HELPER' --session '$LAB' --pane '$pane' --label $label --mode $mode $*" >/dev/null || return 1
    KEYPANES="${KEYPANES:+$KEYPANES,}$name=$pane"
  }
  key_agent stops claude interrupts --delay 0.8 && key_agent ignores claude ignores && key_agent blocked claude blocked --delay 0.8 && key_agent grok grok interrupts --stop-key ctrl+c --delay 0.8
  sleep 5
  if clean "$HERDR_LAB_HELPER" viewer start "$LAB"; then
    echo "lab: check 9: a foreground client (the helper's viewer, 120 columns by 40 rows) is attached while the key lab runs"
    CONN_HERDR_LAB_KEYS_SESSION=$LAB CONN_HERDR_LAB_KEYS_PANES=$KEYPANES "$ROOT/test.sh" --filter HerdrKeyLabTests > "$SCRATCH/keys-A.log" 2>&1
    echo "run-lab: key lab exit $?"
    grep -E '^lab:' "$SCRATCH/keys-A.log"
    grep -E 'Test run with|Issue recorded|error:' "$SCRATCH/keys-A.log" | head -10
    clean "$HERDR_LAB_HELPER" viewer stop "$LAB"
  else
    echo "lab: check 9: the viewer could not be started, so the key lab did not run"
  fi

fi

if [ "$RUN" = A ]; then
  # Check 10: direct attach, from a pty, through the helper's `run` (an `agent attach` is not a session operation).
  python3 -I "$HERE/direct-attach-probe.py" --helper "$HERDR_LAB_HELPER" --session "$LAB" --pane "$probe_pane" \
    --logs "$SCRATCH/logs" | grep -E '^lab:'
fi
echo "run-lab: uptime after: $(uptime)"
echo "run-lab: full output in $SCRATCH"
