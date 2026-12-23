#!/usr/bin/env bash
# The permission-prompt lab (README "Permission prompts Herdr did not call blocked", ROADMAP N11): what Herdr reports while a REAL Claude Code waits at
# a WebFetch prompt and at a Bash prompt, which detection rule wins, and how long the state takes to follow each answer. It is the reproduction and the
# regression check for the fix.
#
#   HERDR_LAB_HELPER=/path/to/firstmate/bin/fm-herdr-lab.sh tools/herdr-prompt-lab/run-lab.sh [--out DIR] [--cwd DIR] [--hold S] [--long-hold S]
#                                                                                           [--cases a,b,...] [--hook 'COMMAND'] [--replay-from DIR] [--dry-run]
#
# It provisions a throwaway session through the lab helper (which refuses `default` and anything but `fm-lab-...`), makes a workspace in a scratch working
# folder, starts one Claude in it (`claude --setting-sources project --settings <recorder> --model haiku --permission-mode manual`: project settings only, so none of the
# owner's own hooks run from it), answers its trust dialog, and runs the cases. A case sends Claude an instruction, waits for the question to be drawn, samples Herdr
# every second (`agent explain --json --verbose` and the visible screen), answers the prompt with a key, and samples until the state and the screen clear. Every prompt
# is answered No or Esc except one Bash "Yes", which only creates an empty file in the scratch folder. The instructions name an `.invalid` address, so nothing is fetched.
# Claude may have no WebFetch tool of its own in the lab: the fetch goes through the `web-fetch` agent, so the WebFetch prompt is drawn "from the web-fetch agent".
#
# Cases: webfetch-no (a WebFetch prompt held --long-hold seconds, answered No: the key is the number the screen gives the "No" row), webfetch-esc (answered Esc),
# bash-yes (answered 1), bash-no (answered No, the same way: 4 on Claude 2.1.346, where 3 is "switch to auto mode"), and, only when
# asked for with --cases, bash-bg and webfetch-bg (a Bash or a WebFetch prompt while a background `sleep` task runs: does the terminal-title spinner, rule 1100, keep
# Herdr on `working`?). After the cases, the captured prompt screens are replayed through
# `agent explain --file` as captured and with the "esc to cancel" footer removed, to show which rule takes over without it.
# --replay-from DIR runs only the replay (no Claude, no model turn) on the prompt screens an earlier run saved in DIR/screens.
# --hook adds one more hook command (the fix under test) beside the recording hook, so the same cases run with it.
# A recording hook writes one line per Claude hook event (time, event, notification type, tool name) and nothing else; it reports nothing to Herdr.
#
# Output (in --out, default under $TMPDIR): timeline.tsv (epoch, case, phase, Herdr's state, winning rule, 1 when the screen shows a question), samples/*.json (the raw
# `explain` when the state or rule changed), screens/*.txt (what the pane showed and what Herdr's detector was given), events.txt (Claude's hook events), lab.txt (the
# `lab:` lines; paste them into ROADMAP). Every Herdr call goes through the helper's `run`, which adds the explicit --session; nothing here touches any other session.
#
# Needs: jq, the Claude CLI on PATH (real turns on a small model, billed to the account that is signed in), the lab helper, and the running fleet session the helper's
# tripwire checks (the one HERDR_SESSION names, `default` when unset). A full run is about six model turns: run it only where those turns may be spent.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)

OUT=""; CWD=""; REPLAY_FROM=""; HOLD=30; LONG_HOLD=180; CASES="webfetch-no,webfetch-esc,bash-yes,bash-no"; HOOK=""; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT=${2:-}; shift 2 ;;
    --cwd) CWD=${2:-}; shift 2 ;;
    --hold) HOLD=${2:-}; shift 2 ;;
    --long-hold) LONG_HOLD=${2:-}; shift 2 ;;
    --cases) CASES=${2:-}; shift 2 ;;
    --hook) HOOK=${2:-}; shift 2 ;;
    --replay-from) REPLAY_FROM=${2:-}; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,/^set -u/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "run-lab: unknown option $1" >&2; exit 2 ;;
  esac
done
case "$HOLD$LONG_HOLD" in *[!0-9]*|"") echo "run-lab: --hold and --long-hold are whole seconds" >&2; exit 2 ;; esac
: "${HERDR_LAB_HELPER:?set HERDR_LAB_HELPER to the firstmate lab helper (bin/fm-herdr-lab.sh)}"
for tool in jq; do command -v "$tool" >/dev/null 2>&1 || { echo "run-lab: $tool is required" >&2; exit 2; }; done
if [ "$DRY" = 0 ]; then
  [ -x "$HERDR_LAB_HELPER" ] || { echo "run-lab: $HERDR_LAB_HELPER is not executable" >&2; exit 2; }
  command -v claude >/dev/null 2>&1 || { echo "run-lab: the claude CLI is required" >&2; exit 2; }
fi

[ -n "$OUT" ] || OUT="${TMPDIR:-/tmp}/conn-prompt-lab-$(date +%s)"
[ -n "$CWD" ] || CWD="$OUT/work"
MODEL=${CONN_PROMPT_LAB_MODEL:-haiku}
T_PROMPT=120   # seconds to wait for a question to be drawn
T_ANSWER=20    # seconds to follow the state after an answer
T_IDLE=90      # seconds to wait for Claude to settle between cases
T_READY=90     # seconds to wait for the first idle prompt box
if [ "$DRY" = 1 ]; then T_PROMPT=0; T_ANSWER=0; T_IDLE=0; T_READY=0; HOLD=0; LONG_HOLD=0; fi

# The paths are typed into the pane's shell, written into Claude's hook settings and named in the instructions, each read from another working folder: make them
# absolute, and refuse a single quote (they are quoted with single quotes).
case "$OUT$CWD$REPLAY_FROM" in *\'*) echo "run-lab: --out, --cwd and --replay-from must not hold a single quote" >&2; exit 2 ;; esac
mkdir -p "$OUT" "$CWD" || exit 2
OUT=$(cd "$OUT" && pwd) && CWD=$(cd "$CWD" && pwd) || exit 2
[ -z "$REPLAY_FROM" ] || REPLAY_FROM=$(cd "$REPLAY_FROM" && pwd) || exit 2
mkdir -p "$OUT/samples" "$OUT/screens" || exit 2
TSV="$OUT/timeline.tsv"; EVENTS="$OUT/events.txt"; LABTXT="$OUT/lab.txt"; SETTINGS="$OUT/lab-settings.json"
: > "$EVENTS"; : > "$LABTXT"
[ -s "$TSV" ] || printf 'epoch\tcase\tphase\tstate\trule\tprompt_on_screen\tall_matched\n' > "$TSV"

# What to pull out of `agent explain --json` (Herdr 0.9.5): the final state, the winning rule as "id:priority", and every rule that matched (the ones that lost too).
JQ_STATE='.state // "?"'
JQ_RULE='(.matched_rule // null) | if . == null then "-" else "\(.id):\(.priority)" end'
JQ_MATCHED='[.evaluated_rules[]? | select(.matched == true) | "\(.id):\(.priority)"] | join(",")'

lab() { echo "lab: $*" | tee -a "$LABTXT"; }
say() { echo "run-lab: $*"; }
nap() { [ "$DRY" = 1 ] || sleep "$1"; }

if [ "$DRY" = 1 ]; then
  LAB=fm-lab-dry
  h() { echo "would run: herdr --session $LAB $*" >&2; }
  cleanup() { :; }
else
  LAB=$("$HERDR_LAB_HELPER" name conn-prompt) || exit 2
  # One EXIT trap, installed before anything is provisioned: it tears the lab session down through the helper whatever happens.
  cleanup() { "$HERDR_LAB_HELPER" teardown "$LAB"; }
  h() { "$HERDR_LAB_HELPER" run "$LAB" "$@"; }
fi
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- Claude's settings for the lab: the recording hook on every event worth knowing, plus the hook under test -------------------------------------------------------
EVENT_NAMES="Notification PermissionRequest PreToolUse PostToolUse Stop UserPromptSubmit SessionStart SessionEnd"
jq -n --arg rec "sh '$HERE/record-hook.sh' '$EVENTS'" --arg hook "$HOOK" --arg evs "$EVENT_NAMES" '
  ($evs | split(" ")) as $e
  | {permissions: {allow: ["Bash(sleep *)", "Bash(sleep:*)"]}, hooks: ($e | map({key: ., value: [{hooks: ([{type: "command", command: $rec}] + (if $hook == "" then [] else [{type: "command", command: $hook}] end))}]}) | from_entries)}' > "$SETTINGS" || exit 2

# --- sampling ---------------------------------------------------------------------------------------------------------------------------------------------------------
PANE=""; LAST_KEY=""; NSAMPLE=0; S_STATE="?"; S_RULE="-"; S_FLAG=0
screen() { h pane read "$PANE" --source visible 2>/dev/null; }
asks() { # a permission question on the screen: a "Do you want to ...?" row and a numbered "1. Yes" row among the last 16 rows that hold text
  local t; t=$(grep -v '^[[:space:]]*$' | tail -n 16)
  printf '%s\n' "$t" | grep -Eiq 'do you want to .*\?$' && printf '%s\n' "$t" | grep -Eq '^[[:space:]]*(❯[[:space:]]*)?1\.[[:space:]]+Yes'
}
# The number of the "No" answer on the screen (it is 3 on a WebFetch prompt and 4 on a Bash prompt of Claude 2.1.346; the number 3 of a Bash prompt is "switch to auto mode").
no_digit() { grep -E '^[[:space:]]*(❯[[:space:]]*)?[0-9]+\.[[:space:]]+No([^[:alnum:]]|$)' | tail -n 1 | grep -Eo '[0-9]+' | head -n 1; }
sample() { # <case> <phase>  -> sets S_STATE S_RULE S_FLAG
  local c=$1 phase=$2 ex vis key matched
  NSAMPLE=$((NSAMPLE + 1))
  ex=$(h agent explain "$PANE" --json --verbose 2>/dev/null)
  vis=$(screen)
  S_STATE=$(printf '%s' "$ex" | jq -r "$JQ_STATE" 2>/dev/null); [ -n "$S_STATE" ] || S_STATE="?"
  S_RULE=$(printf '%s' "$ex" | jq -r "$JQ_RULE" 2>/dev/null); [ -n "$S_RULE" ] || S_RULE="-"
  matched=$(printf '%s' "$ex" | jq -r "$JQ_MATCHED" 2>/dev/null); [ -n "$matched" ] || matched="-"
  S_FLAG=0; printf '%s' "$vis" | asks && S_FLAG=1
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$c" "$phase" "$S_STATE" "$S_RULE" "$S_FLAG" "$matched" >> "$TSV"
  key="$c|$S_STATE|$S_RULE"
  if [ "$key" != "$LAST_KEY" ] || [ $((NSAMPLE % 20)) -eq 0 ]; then printf '%s' "$ex" > "$OUT/samples/$c-$NSAMPLE.json"; fi
  LAST_KEY=$key
}
snap() { # <case> <label>: what the pane shows, and what Herdr's detector was given
  screen > "$OUT/screens/$1-$2-visible.txt"
  h pane read "$PANE" --source detection > "$OUT/screens/$1-$2-detection.txt" 2>/dev/null
  h pane get "$PANE" > "$OUT/screens/$1-$2-pane.json" 2>/dev/null
}
settle() { # <case>: wait until Claude is back at an idle prompt with no question drawn
  local c=$1 i=0 calm=0
  while [ "$i" -lt "$T_IDLE" ]; do
    sample "$c" settle
    if [ "$S_STATE" = idle ] && [ "$S_FLAG" = 0 ]; then calm=$((calm + 1)); else calm=0; fi
    [ "$calm" -ge 3 ] && return 0
    i=$((i + 1)); nap 1
  done
  [ "$DRY" = 1 ] || lab "$c: Claude did not settle to idle within ${T_IDLE}s (state $S_STATE)"
  return 1
}

# --- summary of one case, from the timeline -------------------------------------------------------------------------------------------------------------------
summarise() { # <case> <prompt epoch> <answer epoch> <key>
  local c=$1 pe=$2 ae=$3 key=$4
  awk -F'\t' -v c="$c" -v pe="$pe" -v ae="$ae" -v key="$key" '
    $2 == c && $3 == "hold" { st[$4]++; ru[$5]++; mt[$7]++; n++; if ($4 == "blocked" && first == "") first = $1 - pe }
    $2 == c && $3 == "answer" && $1 >= ae { if (clear == "" && $6 == 0) clear = $1 - ae; if (left == "" && $4 != "blocked") left = $1 - ae; last = $4 }
    END {
      s = ""; for (k in st) s = s (s == "" ? "" : ", ") k " x" st[k]
      r = ""; for (k in ru) r = r (r == "" ? "" : ", ") k " x" ru[k]
      m = ""; for (k in mt) m = m (m == "" ? "" : " | ") k " x" mt[k]
      printf "lab: %s: while the question waited (%d samples) Herdr said %s; winning rule(s): %s; every rule that matched: %s\n", c, n, (s == "" ? "-" : s), (r == "" ? "-" : r), (m == "" ? "-" : m)
      printf "lab: %s: Herdr first said blocked %s after the question was drawn\n", c, (first == "" ? "NEVER" : first "s")
      printf "lab: %s: answered with %s; the question left the screen after %s; Herdr left blocked after %s (last state %s)\n", c, key, (clear == "" ? "-" : clear "s"), (left == "" ? "-" : left "s"), last
    }' "$TSV" | tee -a "$LABTXT"
}

# --- one case ---------------------------------------------------------------------------------------------------------------------------------------------------
run_case() { # <name> <instruction> <answer key> <hold seconds>
  local c=$1 text=$2 key=$3 hold=$4 i=0 seen=0 pe ae started
  started=$(date +%s)
  sample "$c" baseline
  say "$c: sending the instruction (Herdr says $S_STATE before it)"
  # `agent prompt` writes the text and a delayed Enter as one submission (a separate Enter right after a paste is not taken as "send" by Claude's box).
  local before after
  before=$(grep -c UserPromptSubmit "$EVENTS")
  h agent prompt "$PANE" "$text" >/dev/null
  # The delayed Enter is sometimes lost and the text stays in the box (it then joins the next instruction): when no turn started, press Enter.
  nap 4; after=$(grep -c UserPromptSubmit "$EVENTS")
  if [ "$after" = "$before" ]; then lab "$c: the instruction was not submitted after 4s; Enter pressed"; h pane send-keys "$PANE" enter >/dev/null; fi
  local worked=0 calm=0
  while [ "$i" -lt "$T_PROMPT" ]; do
    nap 1; i=$((i + 1))
    sample "$c" wait
    [ "$S_FLAG" = 1 ] && { seen=1; break; }
    # Claude answered without asking (it worked, then sat idle with no question): no point waiting out the full limit.
    [ "$S_STATE" = working ] && { worked=1; calm=0; }
    if [ "$worked" = 1 ] && [ "$S_STATE" = idle ]; then calm=$((calm + 1)); fi
    [ "$calm" -ge 8 ] && break
  done
  if [ "$seen" = 0 ]; then
    [ "$DRY" = 1 ] || lab "$c: never reached a question within ${T_PROMPT}s (Herdr said $S_STATE); the instruction needs changing"
    snap "$c" noprompt; h pane send-keys "$PANE" esc >/dev/null; settle "$c"; return 0
  fi
  pe=$(date +%s)
  snap "$c" drawn
  say "$c: question drawn after $((pe - started))s; holding ${hold}s (Herdr says $S_STATE, rule $S_RULE)"
  i=0
  while [ "$i" -lt "$hold" ]; do nap 1; i=$((i + 1)); sample "$c" hold; done
  snap "$c" held
  ae=$(date +%s)
  if [ "$key" = no ]; then key=$(screen | no_digit); [ -n "$key" ] || key=esc; fi
  h pane send-keys "$PANE" "$key" >/dev/null
  nap 3; sample "$c" answer
  if [ "$S_FLAG" = 1 ] && [ "$key" != esc ]; then
    lab "$c: key $key left the question on the screen after 3s; Esc sent instead"
    key="$key then esc"; h pane send-keys "$PANE" esc >/dev/null
  fi
  i=0
  while [ "$i" -lt "$T_ANSWER" ]; do
    sample "$c" answer
    [ "$S_FLAG" = 0 ] && [ "$S_STATE" != blocked ] && [ "$i" -ge 3 ] && break
    nap 1; i=$((i + 1))
  done
  snap "$c" answered
  summarise "$c" "$pe" "$ae" "$key"
  { echo "lab: $c: Claude hook events from the instruction to the end of the case (epoch event notification-type tool):"; awk -v a="$started" -v b="$(date +%s)" '$1 >= a && $1 <= b {print "lab:   " $0}' "$EVENTS"; } | tee -a "$LABTXT"
  settle "$c"
}

# --- replay: the captured prompt screens through the detector, as captured and without the footer ------------------------------------------------------------
# `agent explain --file` is a local classification of a saved screen against the active manifest. The variants are made from the real captures (the footer line
# deleted; and, for the "older shape", option 3 given the "(esc)" ending the stand-in's made-up screen has), so they show which rule takes over; they are not captures.
replay() {
  local f name v var out
  for f in "${REPLAY_FROM:-$OUT}"/screens/*-drawn-detection.txt; do
    [ -e "$f" ] || continue
    name=$(basename "$f" -drawn-detection.txt)
    for v in as-captured no-footer older-shape; do
      var="$OUT/screens/replay-$name-$v.txt"
      case "$v" in
        as-captured) cp "$f" "$var" ;;
        no-footer)   grep -vi 'esc to cancel' "$f" > "$var" ;;
        older-shape) grep -vi 'esc to cancel' "$f" | sed 's/\(3\. No, and tell Claude what to do differently\)$/\1 (esc)/' > "$var" ;;
      esac
      out=$(h agent explain --file "$var" --agent claude --json 2>/dev/null)
      lab "replay $name, $v: state $(printf '%s' "$out" | jq -r "$JQ_STATE" 2>/dev/null), winning rule $(printf '%s' "$out" | jq -r "$JQ_RULE" 2>/dev/null), every rule that matched: $(printf '%s' "$out" | jq -r "$JQ_MATCHED" 2>/dev/null)"
    done
  done
}
# --- the run ----------------------------------------------------------------------------------------------------------------------------------------------------
[ "$DRY" = 1 ] || "$HERDR_LAB_HELPER" provision "$LAB" || exit 1
say "lab session $LAB, output in $OUT, scratch working folder $CWD"
if [ -z "$REPLAY_FROM" ]; then
  WS=$(h workspace create --label lab-prompt --cwd "$CWD" --no-focus)
  PANE=$(printf '%s' "$WS" | jq -r '[.. | objects | select(has("pane_id")) | .pane_id][0] // empty' 2>/dev/null)
  [ "$DRY" = 1 ] && PANE=w1:p1
  [ -n "$PANE" ] || { say "no pane id from workspace create: $WS" >&2; exit 1; }
  say "pane $PANE"

  h pane run "$PANE" "claude --setting-sources project --settings '$SETTINGS' --model $MODEL --permission-mode manual --strict-mcp-config" >/dev/null

  # Wait for the first idle prompt box, answering the trust dialog on the way (Enter takes its default, "Yes, proceed").
  i=0; trusted=0
  while [ "$i" -lt "$T_READY" ]; do
    nap 1; i=$((i + 1))
    sample startup wait
    if screen | grep -Eiq 'do you trust|trust the files|trust this folder'; then
      if [ "$trusted" = 0 ]; then snap startup trust; lab "startup: the trust dialog is on screen; Herdr says $S_STATE (rule $S_RULE)"; fi
      h pane send-keys "$PANE" enter >/dev/null; trusted=1; nap 2; continue
    fi
    [ "$S_STATE" = idle ] && break
  done
  if [ "$DRY" = 0 ] && [ "$S_STATE" != idle ]; then lab "startup: Claude never reached an idle prompt within ${T_READY}s (Herdr says $S_STATE)"; snap startup stuck; exit 1; fi
  snap startup ready
  lab "startup: Claude ready in pane $PANE; Herdr says $S_STATE, rule $S_RULE"

  for c in $(printf '%s' "$CASES" | tr ',' ' '); do
    case "$c" in
      webfetch-no)  run_case webfetch-no  "Use the Agent tool with subagent_type web-fetch to fetch https://example.invalid/n11-lab and tell me the page title. Do nothing else." no "$LONG_HOLD" ;;
      webfetch-esc) run_case webfetch-esc "Use the Agent tool with subagent_type web-fetch to fetch https://example.invalid/n11-lab-two and tell me the page title. Do nothing else." esc "$HOLD" ;;
      bash-yes)     run_case bash-yes     "Use the Bash tool to run exactly this command and nothing else: touch '$CWD/n11-lab-ok.txt'" 1 "$HOLD" ;;
      bash-bg)      run_case bash-bg      "First start this command in the background with the Bash tool (run_in_background true): sleep 150. Do not wait for it. Then use the Bash tool to run exactly this command and nothing else: touch '$CWD/n11-lab-bg.txt'" esc "$HOLD" ;;
      webfetch-bg)  run_case webfetch-bg  "First start this command in the background with the Bash tool (run_in_background true): sleep 150. Do not wait for it. Then use the Agent tool with subagent_type web-fetch to fetch https://example.invalid/n11-lab-bg and tell me the page title." esc "$HOLD" ;;
      bash-no)      run_case bash-no      "Use the Bash tool to run exactly this command and nothing else: touch '$CWD/n11-lab-denied.txt'" no "$HOLD" ;;
      *) say "unknown case $c" >&2 ;;
    esac
  done
fi
replay

lab "done: $(($(wc -l < "$TSV") - 1)) samples in $TSV$([ "$DRY" = 1 ] || echo "; $(claude --version 2>/dev/null | head -n 1)")"
