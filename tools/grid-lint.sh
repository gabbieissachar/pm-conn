#!/bin/bash
# Advisory lint for Conn's 4 pt spacing grid (README "The 4 pt spacing grid", `Space` in ConnCore).
#
# Lists the number literals in the SwiftUI chrome that are off the grid. A value is on the grid when it is 0, 1 or 2 (hairlines and
# optical nudges) or a multiple of 4. It reads:
#   .padding(...)                      every number inside the parentheses
#   spacing: N   width: N   height: N   cornerRadius: N     (minWidth, maxHeight and the like are different words and are not read)
#   .offset(...)   .position(...)      every number inside the parentheses
# Each line is `file:line: kind value (nearest N)`. "Nearest" is the closest value on the grid; a tie goes down from 4 up
# (6 to 4, 10 to 8, 14 to 12: the chrome gets tighter, never wider) and up below 4 (3 to 4, 1.5 to 2).
#
# Advisory: the exit status is 0 whatever it finds. `--strict` exits 1 when something is off the grid (a later gate).
#
#   tools/grid-lint.sh [--strict] [--summary] [PATH ...]      PATH: a Swift file or a folder (default Sources/Conn, Sources/ConnReader/View)
#
# Not read: the pane drawing (`GridTerminalView.swift`, fitted to Herdr's cell grid), the in-process checks (`*Check.swift`) and the
# capture helpers, which are not chrome. A number that is not a literal (`Space.sm`, a variable) is on the grid by construction.
# Probes that measure real frames are a later slice (ROADMAP).
set -u
strict=0 summary=0
paths=()
for a in "$@"; do
  case $a in
    --strict) strict=1 ;;
    --summary) summary=1 ;;
    -h|--help) sed -n '2,/^set -u/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "grid-lint: unknown option: $a" >&2; exit 2 ;;
    *) paths+=("$a") ;;
  esac
done
root=$(cd "$(dirname "$0")/.." && pwd)
[ ${#paths[@]} -gt 0 ] || paths=("$root/Sources/Conn" "$root/Sources/ConnReader/View")

files=()
for p in "${paths[@]}"; do
  if [ -d "$p" ]; then
    while IFS= read -r f; do files+=("$f"); done < <(find "$p" -name '*.swift' -type f | LC_ALL=C sort)
  elif [ -f "$p" ]; then
    files+=("$p")
  else
    echo "grid-lint: no such file or folder: $p" >&2; exit 2
  fi
done

skip() {
  case $(basename "$1") in
    *Check.swift|GridTerminalView.swift|Capture.swift|Diagnostics.swift|main.swift) return 0 ;;
  esac
  return 1
}

list=()
for f in "${files[@]}"; do skip "$f" || list+=("$f"); done
[ ${#list[@]} -gt 0 ] || { echo "grid-lint: no Swift files to read"; exit 0; }

out=$(awk '
function ongrid(v) { return v == 0 || v == 1 || v == 2 || (v == int(v) && v % 4 == 0) }
function nearest(v,   lo, hi) {
  if (v < 4) {                      # candidates 0, 1, 2, 4: a tie goes up
    best = 0; bd = 1e9
    split("0 1 2 4", c, " ")
    for (i = 1; i <= 4; i++) { d = v - c[i]; if (d < 0) d = -d; if (d < bd || (d == bd && c[i] > best)) { bd = d; best = c[i] } }
    return best
  }
  lo = int(v / 4) * 4; hi = lo + 4
  return (v - lo <= hi - v) ? lo : hi   # a tie goes down
}
function scan(text, kind, file, ln,    s, num, v) {
  s = " " text
  while (match(s, /[^A-Za-z0-9_.][0-9]+(\.[0-9]+)?/)) {
    num = substr(s, RSTART + 1, RLENGTH - 1)
    s = substr(s, RSTART + RLENGTH)
    v = num + 0
    total[kind]++
    if (!ongrid(v)) { off[kind]++; printf "%s:%d: %s %s (nearest %s)\n", file, ln, kind, num, nearest(v) }
  }
}
{
  line = $0
  sub(/\/\/.*$/, "", line)                       # a comment is not code
  gsub(/"([^"\\]|\\.)*"/, "\"\"", line)           # nor is the inside of a string
  rest = line
  while (match(rest, /\.(padding|offset|position)\(/)) {
    kind = substr(rest, RSTART + 1, RLENGTH - 2)
    after = substr(rest, RSTART + RLENGTH)
    rp = index(after, ")")
    args = rp ? substr(after, 1, rp - 1) : after
    scan(args, kind, FILENAME, FNR)
    rest = after
  }
  rest = line
  while (match(rest, /(^|[^A-Za-z0-9_])(spacing|width|height|cornerRadius): *[0-9]+(\.[0-9]+)?/)) {
    hit = substr(rest, RSTART, RLENGTH)
    rest = substr(rest, RSTART + RLENGTH)
    sub(/^[^A-Za-z]/, "", hit)
    split(hit, kv, ":")
    scan(kv[2], kv[1], FILENAME, FNR)
  }
}
END {
  n = split("padding spacing width height cornerRadius offset position", kinds, " ")
  for (i = 1; i <= n; i++) if (total[kinds[i]] > 0) printf "#count %s %d %d\n", kinds[i], total[kinds[i]], off[kinds[i]] + 0
}
' "${list[@]}")

lines=$(printf '%s\n' "$out" | grep -v '^#count' | grep -v '^$')
if [ "$summary" = 0 ] && [ -n "$lines" ]; then
  printf '%s\n' "$lines" | sed "s|^$root/||"
fi
echo "grid-lint: number literals read and how many are off the 4 pt grid (0, 1, 2 and multiples of 4 are on it)"
printf '%s\n' "$out" | grep '^#count' | awk '{ printf "  %-13s %4d read, %4d off\n", $2, $3, $4; t += $3; o += $4 } END { printf "  %-13s %4d read, %4d off\n", "total", t, o }'
bad=$(printf '%s\n' "$lines" | grep -c .)
[ "$strict" = 1 ] && [ "$bad" -gt 0 ] && exit 1
exit 0
