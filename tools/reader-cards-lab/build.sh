#!/bin/bash
# Builds the reader cards lab (slice Q3, ported from the spike): the native reader's own sources, the dictation engine it names, and the lab's main.swift,
# compiled into one binary with swiftc (as tools/phone/build.sh builds the phone app), so the lab needs no SwiftPM resolve and no app launch.
# Usage: tools/reader-cards-lab/build.sh OUTDIR [-Onone]   (default -O). Writes OUTDIR/reader-cards-lab.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
out="${1:?usage: build.sh OUTDIR [-Onone]}"
opt="${2:--O}"
mkdir -p "$out"
sources=()
while IFS= read -r f; do sources+=("$f"); done < <(find "$repo/Sources/ConnReader" "$repo/Sources/ConnDictation" "$repo/tools/reader-cards-lab" -name '*.swift' | sort)
flags=()
[ -f "$repo/Sources/ConnReader/View/CardPlacement.swift" ] && flags=(-D CARDS)
xcrun swiftc "$opt" ${flags[@]+"${flags[@]}"} -module-name ReaderCardsLab "${sources[@]}" -o "$out/reader-cards-lab"
