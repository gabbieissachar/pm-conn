#!/bin/bash
# The tests of what a node holds, run from this copy of setup/ (a node's copy carries the tests of the reader, the organizer, the Herdr tool and the node itself).
# A node runs only the suites named below, a subset of what the owner's Mac runs: the reader store's, the store API's and the browser gates' are not part of a node, and the suites in the left-out list are not run here.
# The lists were cross-checked against `git ls-files` at the S0 landing (every suite in a folder a node's copy holds is named in one of them); a suite added after that runs only once someone reads it and names it.
#
# Usage: bash setup/node/test.sh [node|all] [--allow-loopback] [--list] [--concurrency <n>]
#   node  the node's own tests (the setup/node/*.test.js files named below, not homealias-api.test.js and not machines.test.js, which starts servers on loopback ports and runs with `all`): a lab of sockets, no TCP listener of any kind, so they may run on a shared machine.
#   all   (default) also the reader's, the organizer's and the Herdr tool's tests, JavaScript and Python. Many of those start servers on loopback TCP ports of their own, and a
#         few a stand-in Herdr: exactly what a shared machine must not do, because every account on it can reach loopback. On a shared machine `all` therefore refuses, unless
#         this process sits in a network namespace of its own (loopback is then private to it: `unshare --net`, setup/node/README.md "Running the tests"),
#         or --allow-loopback says the owner accepts loopback listeners for the minutes the tests run. Either way only loopback: the suites that bind the machine's real Tailscale
#         address are left out (see Never run), and the suites that start servers see a private machine (test-machine.json).
#   Never run: the suites in NEVER_RUN below. They write key, certificate,
#         passcode, sign-in or hook-settings files, hold token-shaped fixtures, run a stand-in keychain script, or bind the real Tailscale address, and some security software
#         treats those as an attack. They are left out of both groups. To run one of them, read it first and run it
#         by name: node --test <file> (python3 -m unittest <file> for a Python one). Also left out, because no one has reviewed them for a node yet: the Herdr tool's account-switch and transfer
#         suites, the organizer's account-switch suites, the meta-harness miner's tests and the hosted copy's two suites. They never ran on a node either; which of them a node may run is the owner's call.
#   --list  print the files each part would run, and the ones left out, and run nothing. Every file is named below, never found by a glob: a suite added later runs only once it is named here.
# It prints how long each part took, and exits 1 when any part failed. Run it in the foreground: a command started with & ignores Ctrl-C, and the Herdr tool's
# tests that interrupt their own child with SIGINT then fail for that reason alone.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
GROUP=all
ALLOW=0
LIST=0
CONCURRENCY=3
while [[ $# -gt 0 ]]; do
  case "$1" in
    node|all) GROUP="$1"; shift ;;
    --allow-loopback) ALLOW=1; shift ;;
    --list) LIST=1; shift ;;
    --concurrency) CONCURRENCY="${2:-3}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
[[ "$CONCURRENCY" =~ ^[0-9]{1,2}$ ]] || { echo "Not a number: $CONCURRENCY" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "Node.js not found." >&2; exit 1; }
cd "$ROOT" || exit 1

# What runs: these files, named one by one, never by a glob.
NODE_FILES=(
  setup/node/asksswitch.test.js
  setup/node/deploy.test.js
  setup/node/machine.test.js
  setup/node/node.test.js
  setup/node/phoneswitch.test.js
  setup/node/pull-logs.test.js
  setup/node/stamp.test.js
  setup/node/unix-listen.test.js
)
READER_FILES=(
  setup/transcript-reader/address.test.js
  setup/transcript-reader/applines.test.js
  setup/transcript-reader/askanswers.test.js
  setup/transcript-reader/askcards.test.js
  setup/transcript-reader/asks.test.js
  setup/transcript-reader/asks-phone.test.js
  setup/transcript-reader/attach.test.js
  setup/transcript-reader/awakeclock.test.js
  setup/transcript-reader/batchclear.test.js
  setup/transcript-reader/board-rounds.test.js
  setup/transcript-reader/board.test.js
  setup/transcript-reader/commentkey.test.js
  setup/transcript-reader/compress.test.js
  setup/transcript-reader/connroute-api.test.js
  setup/transcript-reader/connroute.test.js
  setup/transcript-reader/copilot.test.js
  setup/transcript-reader/copypath.test.js
  setup/transcript-reader/copysync.test.js
  setup/transcript-reader/copy.test.js
  setup/transcript-reader/delta.test.js
  setup/transcript-reader/docbatch.test.js
  setup/transcript-reader/docfiles.test.js
  setup/transcript-reader/doctypes.test.js
  setup/transcript-reader/domwrite.test.js
  setup/transcript-reader/draftstore.test.js
  setup/transcript-reader/drain.test.js
  setup/transcript-reader/filerefs.test.js
  setup/transcript-reader/find.test.js
  setup/transcript-reader/folderbrowse.test.js
  setup/transcript-reader/folderfindpage.test.js
  setup/transcript-reader/folderpins.test.js
  setup/transcript-reader/foldersearch.test.js
  setup/transcript-reader/highlight.test.js
  setup/transcript-reader/hosted.test.js
  setup/transcript-reader/htmlselect.test.js
  setup/transcript-reader/keyrefs.test.js
  setup/transcript-reader/labcopy.test.js
  setup/transcript-reader/layout.test.js
  setup/transcript-reader/livealias.test.js
  setup/transcript-reader/live.test.js
  setup/transcript-reader/markdown.test.js
  setup/transcript-reader/mention.test.js
  setup/transcript-reader/offline.test.js
  setup/transcript-reader/parkedpane.test.js
  setup/transcript-reader/permissions-dialogs.test.js
  setup/transcript-reader/phonegate.test.js
  setup/transcript-reader/phonequeue.test.js
  setup/transcript-reader/phonescope.test.js
  setup/transcript-reader/phonewire.test.js
  setup/transcript-reader/picker.test.js
  setup/transcript-reader/pins.test.js
  setup/transcript-reader/pinstore.test.js
  setup/transcript-reader/replyqueuestore.test.js
  setup/transcript-reader/replyqueue.test.js
  setup/transcript-reader/replyturn.test.js
  setup/transcript-reader/runner.test.js
  setup/transcript-reader/seal.test.js
  setup/transcript-reader/searchscope.test.js
  setup/transcript-reader/selectcopy.test.js
  setup/transcript-reader/sendconfirm.test.js
  setup/transcript-reader/sendonce.test.js
  setup/transcript-reader/sentmatch.test.js
  setup/transcript-reader/servesettings.test.js
  setup/transcript-reader/sessionrefs.test.js
  setup/transcript-reader/sheet.test.js
  setup/transcript-reader/steps.test.js
  setup/transcript-reader/tasktags.test.js
  setup/transcript-reader/turnwindow.test.js
  setup/transcript-reader/undosend.test.js
  setup/transcript-reader/worker.test.js
  setup/herdr-organizer/test/boundary.test.js
  setup/herdr-organizer/test/bundles.test.js
  setup/herdr-organizer/test/guard.test.js
  setup/herdr-organizer/test/integration.test.js
  setup/herdr-organizer/test/linux-identity.test.js
  setup/herdr-organizer/test/machines-api.test.js
  setup/herdr-organizer/test/machines-page.test.js
  setup/herdr-organizer/test/machines.test.js
  setup/herdr-organizer/test/page-commands.test.js
  setup/herdr-organizer/test/page-policy.test.js
  setup/herdr-organizer/test/page-refresh.test.js
  setup/herdr-organizer/test/page.test.js
  setup/herdr-organizer/test/parse.test.js
  setup/herdr-organizer/test/redact.test.js
  setup/herdr-organizer/test/rollover-preview.test.js
  setup/herdr-organizer/test/rollover-switches.test.js
  setup/herdr-organizer/test/rollover.test.js
  setup/herdr-organizer/test/serve-snapshot.test.js
  setup/herdr-organizer/test/tier1.test.js
  setup/node/machines.test.js
)
PY_FILES=(
  setup/transcript-reader/test_bounded_read.py
  setup/transcript-reader/test_cache.py
  setup/transcript-reader/test_copilot.py
  setup/transcript-reader/test_craft_anything.py
  setup/transcript-reader/test_handoff_chain.py
  setup/transcript-reader/test_keyed_replies.py
  setup/transcript-reader/test_key_links.py
  setup/transcript-reader/test_live.py
  setup/transcript-reader/test_message_link.py
  setup/transcript-reader/test_parked_chain.py
  setup/transcript-reader/test_parser.py
  setup/transcript-reader/test_permission_hook.py
  setup/transcript-reader/test_questionnaire.py
  setup/transcript-reader/test_reader.py
  setup/transcript-reader/test_redact.py
  setup/transcript-reader/test_resident.py
  setup/transcript-reader/test_sheet_flags.py
  setup/transcript-reader/test_task_tags.py
  setup/transcript-reader/test_typed_asks.py
  setup/transcript-reader/test_typed_coverage.py
  setup/herdr-organizer/test/test_store_check.py
  setup/herdr/test-agent-identity-verifier.py
  setup/herdr/test-agent-session-autoregister.py
  setup/herdr/test-agent-session-registry.py
  setup/herdr/test-agent-session-shortcuts.py
  setup/herdr/test-archive-all-cli.py
  setup/herdr/test-claude-config-dirs.py
  setup/herdr/test-handoff-restart-cli.py
  setup/herdr/test-server-ports.py
  setup/herdr/test-workspace-organizer.py
)
# What never runs here, by path (some of them are not in every copy). Among them:
# the organizer's phone.test.js writes a passcode file and its api.test.js a Codex sign-in file with token fields; the reader's test_sync.py writes a token-shaped string,
# seals a copy under a passphrase and runs a stand-in keychain script. The last group is not reviewed for a node in this slice (a shared machine's allowlist is the owner's to extend):
# the suites that came with main after the node was built, and the miner's tests (fixture.py there is a helper, not a suite).
NEVER_RUN=(
  setup/transcript-reader/tailnet.test.js
  setup/transcript-reader/lite.test.js
  setup/transcript-reader/folder.test.js
  setup/transcript-reader/folderfind.test.js
  setup/transcript-reader/api.test.js
  setup/transcript-reader/html.test.js
  setup/transcript-reader/image.test.js
  setup/transcript-reader/syncall.test.js
  setup/transcript-reader/taskdocs.test.js
  setup/transcript-reader/server.test.js
  setup/transcript-reader/permissions.test.js
  setup/transcript-reader/storeapi/tailnet.test.js
  setup/node/homealias-api.test.js
  setup/transcript-reader/phonenode.test.js
  setup/transcript-reader/test_claude_homes.py
  setup/transcript-reader/test_inline_html.py
  setup/herdr-organizer/test/phone.test.js
  setup/herdr-organizer/test/api.test.js
  setup/transcript-reader/test_sync.py
  setup/herdr-organizer/test/account-switch.test.js
  setup/herdr-organizer/test/page-account-switch.test.js
  setup/herdr/test-claude-account-switch.py
  setup/herdr/test-claude-account-kit.py
  setup/herdr/test-switch-restart-cli.py
  setup/herdr/test-transfer-cli.py
  setup/transcript-reader/miner/tests/test_batch.py
  setup/transcript-reader/miner/tests/test_cleanup_decide_cli.py
  setup/transcript-reader/miner/tests/test_detect.py
  setup/transcript-reader/miner/tests/test_digest.py
  setup/transcript-reader/miner/tests/test_floor_lane_ledger.py
  setup/transcript-reader/miner/tests/test_read_route_clock.py
  setup/transcript-reader/miner/tests/test_run.py
  setup/transcript-reader/miner/tests/test_typed.py
)
if [[ $LIST == 1 ]]; then
  echo "node: ${NODE_FILES[*]}"
  if [[ "$GROUP" == all ]]; then echo "reader and organizer: ${READER_FILES[*]}"; echo "python: ${PY_FILES[*]}"; fi
  echo "left out (never run): ${NEVER_RUN[*]}"
  exit 0
fi

TIER="$(node "$HERE/machine.js" tier 2>/dev/null)" || TIER=shared
# A network namespace of its own shows no interface but lo.
isolated() { [[ -r /proc/net/dev ]] && [[ "$(awk -F: 'NR > 2 { gsub(/ /, "", $1); if ($1 != "lo") c++ } END { print c + 0 }' /proc/net/dev)" == 0 ]]; }

if [[ "$GROUP" == all ]]; then
  if [[ "$TIER" == shared && "$ALLOW" != 1 ]] && ! isolated; then
    echo "This machine is shared, and the reader's, organizer's and Herdr tool's tests start servers on loopback TCP ports." >&2
    echo "Run them in a network namespace of their own:  unshare --net --map-root-user bash -c 'ip link set lo up; exec bash setup/node/test.sh all'" >&2
    echo "or pass --allow-loopback if you accept loopback listeners for the minutes they run. 'node' alone opens none." >&2
    exit 2
  fi
  # What the tests that need a loopback listener check before they run one (a shared machine opens none unless it was told it is isolated).
  export CONN_TEST_ALLOW_TCP=1
fi

FAILED=()
part() {  # part <name> <command...>: runs it, reports how long it took
  local name="$1" start="$SECONDS" code; shift
  echo "=== $name"
  "$@"; code=$?
  echo "=== $name: $([[ $code == 0 ]] && echo passed || echo "FAILED (exit $code)") in $((SECONDS - start)) s"
  [[ $code == 0 ]] || FAILED+=("$name")
}

part "node's own tests (JavaScript)" node --test "${NODE_FILES[@]}"

if [[ "$GROUP" == all ]]; then
  # The suites from here on start servers of their own (serve.sh, organizer-serve.sh, in copies of the repo) and expect what a private machine does: loopback TCP.
  # Loopback was allowed above, so for them the machine is private (test-machine.json). Without this, on a shared machine those scripts would serve on the node's own
  # socket and meet the real node. The node's own tests, which ran first, are not given this: they build their own machine files.
  export CONN_MACHINE_FILE="$HERE/test-machine.json"
  part "reader and organizer (JavaScript)" node --test --test-concurrency="$CONCURRENCY" "${READER_FILES[@]}"
  command -v python3 >/dev/null 2>&1 || { echo "python3 not found." >&2; exit 1; }
  for file in "${PY_FILES[@]}"; do
    # A hyphen cannot be in a module name, so those files run as scripts; the others through unittest.
    if [[ "$(basename "$file")" == *-* ]]; then part "$file" python3 "$file"; else part "$file" python3 -m unittest "$file"; fi
  done
fi

echo
if (( ${#FAILED[@]} )); then echo "FAILED: ${FAILED[*]}"; exit 1; fi
echo "All parts passed ($((SECONDS)) s)."
