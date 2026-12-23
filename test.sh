#!/bin/bash
# Run the unit tests (CONN_PARTS=NAME ./test.sh: with an optional part and its tests; README "Optional parts"). The Command Line Tools ship Swift Testing but SwiftPM does not point at it on its own.
set -euo pipefail
cd "$(dirname "$0")"
tools/fetch-deps.sh
CLT=/Library/Developer/CommandLineTools
# The first two options: a changed CONN_PARTS is seen (build.sh says why).
exec swift test --disable-build-manifest-caching --manifest-cache none \
  -Xswiftc -F"$CLT/Library/Developer/Frameworks" -Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing" \
  -Xlinker -F"$CLT/Library/Developer/Frameworks" -Xlinker -rpath -Xlinker "$CLT/Library/Developer/Frameworks" \
  -Xlinker -rpath -Xlinker "$CLT/Library/Developer/usr/lib" "$@"
