#!/bin/bash
# The reader's, organizer's and Herdr tools' suites that setup/node/test.sh does not run, for CI (.github/workflows/ci.yml).
#
# Usage: bash tools/ci-tests.sh rest|shaped [--list]
#   rest    every suite that test.sh neither runs nor leaves out, so that a new suite is run from its first day. Without the store's and the board's (their own steps) and
#           tools/parity-pair (it drives a browser on Linux).
#   shaped  the suites test.sh leaves out: they write files shaped like keys, passcodes and sign-in files. For a machine that is thrown away; read one before you run it on your own.
#   --list  print the files and run nothing
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
GROUP="${1:-}"
[[ "$GROUP" == rest || "$GROUP" == shaped ]] || { echo "Usage: bash tools/ci-tests.sh rest|shaped [--list]" >&2; exit 2; }
cd "$ROOT" || exit 1

LISTS="$(bash setup/node/test.sh all --list)" || exit 1
shaped="$(printf '%s\n' "$LISTS" | sed -n 's/^left out (never run): //p' | tr ' ' '\n')"
named="$(printf '%s\n' "$LISTS" | sed 's/^[^:]*: //' | tr ' ' '\n')"
if [[ "$GROUP" == shaped ]]; then
  files="$shaped"
else
  every="$(find setup tools \( -name '*.test.js' -o -name 'test_*.py' -o -name 'test-*.py' \) -not -path '*/node_modules/*' -not -path '*/store/tests/*' -not -path '*/board/tests/*' -not -path 'tools/parity-pair/*')"
  files="$(comm -23 <(printf '%s\n' "$every" | LC_ALL=C sort) <(printf '%s\n' "$named" | LC_ALL=C sort))"
fi

js=(); py=()
while IFS= read -r file; do
  [[ -f "$file" ]] || continue
  case "$file" in *.js) js+=("$file") ;; *.py) py+=("$file") ;; esac
done <<< "$files"
if [[ "${2:-}" == --list ]]; then printf '%s\n' ${js[@]+"${js[@]}"} ${py[@]+"${py[@]}"}; exit 0; fi

export CONN_MACHINE_FILE="$ROOT/setup/node/test-machine.json" CONN_TEST_ALLOW_TCP=1
FAILED=()
if (( ${#js[@]} )); then node --test --test-concurrency=3 "${js[@]}" || FAILED+=("the JavaScript suites"); fi
for file in ${py[@]+"${py[@]}"}; do
  echo "=== $file"
  # A name with a hyphen is no module name, and those suites import their neighbours: they run from their own folder.
  if [[ "$(basename "$file")" == *-* ]]; then ( cd "$(dirname "$file")" && python3 "$(basename "$file")" ) || FAILED+=("$file"); else python3 -m unittest "$file" || FAILED+=("$file"); fi
done
if (( ${#FAILED[@]} )); then printf 'FAILED: %s\n' "${FAILED[@]}"; exit 1; fi
echo "All passed."
