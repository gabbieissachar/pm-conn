#!/bin/bash
# Checks that an optional part (README "Optional parts") is in a build only when CONN_PARTS names it, or a part that needs it.
# usage: tools/parts-check.sh           builds Conn without parts, with each part, with all of them, and without again, and checks each build. The order is the point: a switch either way must
#                                       leave nothing of the build before it. Several release builds: take a turn in the Swift queue on a shared Mac. It ends on the build without parts.
#        tools/parts-check.sh --built   checks the build that is there, for the parts CONN_PARTS names now (seconds, builds nothing)
# What the running app shows in each setting is `./run.sh --fixture --ui-check` ("a build without optional parts ...").
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
APP=build/Conn.app
ALL=$(for folder in Sources/Conn/Parts/* Sources/ConnCore/Parts/*; do [ ! -d "$folder" ] || basename "$folder"; done | LC_ALL=C sort -u)
T=$(mktemp -d "${TMPDIR:-/tmp}/conn-parts-check-XXXXXX")
failed=0
report() { # report NAME ok|bad DETAIL
  if [ "$2" = ok ]; then echo "PASS $1"; else echo "FAIL $1: $3"; failed=1; fi
}

# The names of the types a part declares and nothing in the build uses, one a line. The program holds the name of every type it was built with, so these say whether the part is in it. A name
# short enough to turn up by chance is left out.
types_of() { # types_of PART WANTED: a part that is not in the build of the WANTED parts
  local part=$1 other out=()
  for other in $ALL; do printf '%s\n' "$2" | grep -qx "$other" || out+=(-not -path "*/Parts/$other/*" -not -path "Sources/Fake$other*"); done
  find "Sources/Conn/Parts/$part" "Sources/ConnCore/Parts/$part" -name '*.swift' -exec cat {} + 2>/dev/null \
    | sed -nE 's/^((public|final|open|indirect|@[A-Za-z]+(\([^)]*\))?) +)*(class|struct|enum|protocol|actor) +([A-Z][A-Za-z0-9]{7,}).*/\5/p' | LC_ALL=C sort -u > "$T/types"
  find Sources -name '*.swift' "${out[@]}" -exec cat {} + | LC_ALL=C grep -oF -f "$T/types" | LC_ALL=C sort -u > "$T/shared"
  LC_ALL=C comm -23 "$T/types" "$T/shared"
}

check() { # check PARTS (one a line, as tools/parts.sh prints them)
  local wanted=$1 label part there has
  label=$(echo ${wanted:-no part})
  if [ "$(cat "$APP/Contents/Resources/parts.txt" 2>/dev/null || echo missing)" = "$wanted" ]; then report "[$label] parts.txt" ok; else report "[$label] parts.txt" bad "$(cat "$APP/Contents/Resources/parts.txt" 2>&1 | tr '\n' ' ')"; fi
  for part in $ALL; do
    if printf '%s\n' "$wanted" | grep -qx "$part"; then
      has=yes
      if LC_ALL=C grep -qaF "ConnExtension_$part" "$APP/Contents/MacOS/Conn"; then report "[$label] $part is in the app" ok; else report "[$label] $part is in the app" bad "no class ConnExtension_$part in the program"; fi
    else
      has=no
      { echo "ConnExtension_$part"; types_of "$part" "$wanted"; } > "$T/names"
      there=$(LC_ALL=C grep -aoF -f "$T/names" "$APP/Contents/MacOS/Conn" | LC_ALL=C sort -u | tr '\n' ' ')
      if [ -z "$there" ]; then report "[$label] nothing of $part is in the program ($(wc -l < "$T/names" | tr -d ' ') names looked for)" ok; else report "[$label] nothing of $part is in the program" bad "$there"; fi
      there=$(find "$APP/Contents/Resources" -type f -not -path '*/Resources/parts/*' -exec grep -lai -- "$part" {} + | tr '\n' ' ')
      if [ -z "$there" ]; then report "[$label] no shared file of the app names $part" ok; else report "[$label] no shared file of the app names $part" bad "$there"; fi
    fi
    same "[$label] the files $part brings" $has "tools/parts/$part/resources" "$APP/Contents/Resources/parts/$part"
    same "[$label] the stand-in service of $part" $has "Sources/Fake$part" "build/Fake$part"
  done
}

same() { # same NAME WANTED(yes|no) SOURCE BUILT: BUILT is there exactly when the part is wanted and has a SOURCE
  local want=no is=no
  [ "$2" = yes ] && [ -e "$3" ] && want=yes
  [ -e "$4" ] && is=yes
  if [ $want = $is ]; then report "$1" ok; else report "$1" bad "$4: wanted $want, there $is"; fi
}

if [ "${1:-}" = --built ]; then
  wanted=$(tools/parts.sh) || exit 2
  check "$wanted"
  exit $failed
fi
[ -n "$ALL" ] || echo "no optional part in this checkout: only the build without parts is checked"
# A part that another one needs is in that one's build, so it gets none of its own.
needed=$(cat tools/parts/*/needs 2>/dev/null | LC_ALL=C sort -u)
sets=$(for part in $ALL; do printf '%s\n' "$needed" | grep -qx "$part" || echo "$part"; done)
[ "$(printf '%s\n' "$sets" | grep -c .)" -lt 2 ] || sets="$sets
$(printf '%s\n' "$sets" | paste -sd, -)"
CONN_PARTS= ./build.sh || exit 2
check ""
for set in $sets; do
  CONN_PARTS=$set ./build.sh || exit 2
  check "$(CONN_PARTS=$set tools/parts.sh)"
done
if [ -n "$sets" ]; then
  CONN_PARTS= ./build.sh || exit 2
  check ""
fi
exit $failed
