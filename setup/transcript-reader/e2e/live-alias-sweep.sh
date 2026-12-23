#!/bin/bash
# The browser checks that open the reader through its old address, or through the lite page, run with the server's alias on and the build's embedded page skipped:
# the state the Reader view is in after S4a is switched on (README "The live page at the old address"). Every check starts a lab of its own (a copy of this reader
# with made-up conversations and a fake Herdr, on a free port) and a browser session of its own, so nothing real is read, written or sent to; the two variables below
# reach each lab's server through the check's environment. By hand, not part of `node --test`:
#
#   setup/transcript-reader/e2e/live-alias-sweep.sh <scratch folder> [check name ...]
#
# With no names it runs the checks below one after the other and prints one line each (pass or fail, and how many of its steps passed), then the total. A failing check is
# not the end of the run. The exit status is the number of checks that failed. Each check's full output is <scratch folder>/<name>.log.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
folder="${1:?usage: live-alias-sweep.sh <scratch folder> [check name ...]}"
shift
mkdir -p "$folder"
checks=("$@")
if [ ${#checks[@]} -eq 0 ]; then
  # The message addresses and the Tasks board's reply links, the links a reply makes to the reader's own address and to other sessions, the lite page's own checks
  # (partial loads, the phone, Watch columns, the draft and the follow rules), and the files a reply names.
  # (reply-address-check, phone-lite-check and launch-check drive Playwright, which this machine does not have: PLAYWRIGHT_PATH names a folder that does.)
  checks=(message-link-check board-reply-link-check session-ref-check key-links-check glance-starts-check partial-load-check watch-columns-check watch-draft-check watch-follow-check file-ref-check hidden-send-check doc-view-check session-pick-check tasks-link-check sheet-scope-check sheet-reply-check reply-queue-check held-send-move-check)
fi
export CONN_READER_LIVE_ALIAS=1
export CONN_READER_SKIP_EMBEDDED_PAGE=1
failed=0
for name in "${checks[@]}"; do
  log="$folder/$name.log"
  mkdir -p "$folder/$name"
  started=$(date +%s)
  if node "$here/$name.js" "$folder/$name" >"$log" 2>&1; then verdict=PASS; else verdict=FAIL; failed=$((failed + 1)); fi
  summary=$(grep -E '^[0-9]+ passed, [0-9]+ failed' "$log" | tail -1)
  printf '%s  %-26s %s  (%ss)\n' "$verdict" "$name" "${summary:-no summary line}" "$(( $(date +%s) - started ))"
done
printf '\n%s of %s checks failed (CONN_READER_LIVE_ALIAS=1, CONN_READER_SKIP_EMBEDDED_PAGE=1)\n' "$failed" "${#checks[@]}"
exit "$failed"
