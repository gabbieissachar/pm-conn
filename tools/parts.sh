#!/bin/bash
# The optional parts CONN_PARTS names, with the parts those are built on (`tools/parts/NAME/needs`), one a line and sorted (README "Optional parts"). build.sh and run.sh read it;
# Package.swift reads the variable and the same files itself.
# A name that is no part of this checkout is an error: a build that quietly lacks what was asked for is worse than none.
# usage: CONN_PARTS=Name,Other tools/parts.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
clean() { tr ',' '\n' | sed 's/^ *//; s/ *$//; /^$/d'; }
names=" "
look=$(printf '%s\n' "${CONN_PARTS:-}" | clean)
while [ -n "$look" ]; do
  more=""
  for name in $look; do
    case "$names" in *" $name "*) continue ;; esac
    if [ ! -d "$root/Sources/Conn/Parts/$name" ] && [ ! -d "$root/Sources/ConnCore/Parts/$name" ]; then
      echo "CONN_PARTS (or the needs of a part) names '$name', and there is no such part (Sources/Conn/Parts, Sources/ConnCore/Parts)" >&2
      exit 2
    fi
    names="$names$name "
    [ ! -f "$root/tools/parts/$name/needs" ] || more="$more
$(clean < "$root/tools/parts/$name/needs")"
  done
  look=$(printf '%s\n' "$more" | clean)
done
for name in $names; do printf '%s\n' "$name"; done | LC_ALL=C sort
