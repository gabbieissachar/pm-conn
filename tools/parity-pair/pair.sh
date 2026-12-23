#!/usr/bin/env bash
# The picture pair (checklist.md, section 2): the real web page on made-up data, at 480 and 300 pt, light and dark, beside the native reader.
#
#   tools/parity-pair/pair.sh <conversation id> <area> [--data <folder>] [--native <folder>] [--eval <script.js>] [--out <folder>]
#
# <area> names the pictures (header, bar, marks). --data is a folder in the reader's layout; without it the newest one a fixture launch of
# Conn wrote in the temp folder, so the page shows the conversations the native fixture shows. --native holds the native crops, named
# native-<area>-<480|300>-<light|dark>.png; this script does not launch Conn. --out is where the pictures go (a new temp folder
# otherwise). It reads only the repo and the data folder, serves on a free loopback port and leaves its scratch folder in place.
set -euo pipefail

usage() { sed -n '2,9p' "$0" >&2; exit 2; }
[ $# -ge 2 ] || usage
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../.." && pwd)
id=$1; area=$2; shift 2
data=''; out=''; extra=()
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || usage
  case $1 in
    --data) data=$2 ;;
    --out) out=$2 ;;
    --native | --eval) extra+=("$1" "$2") ;;
    *) usage ;;
  esac
  shift 2
done

scratch=$(mktemp -d "${TMPDIR:-/tmp}/parity-pair.XXXXXX")
[ -n "$out" ] || out=$scratch/pictures

if [ -z "$data" ]; then
  # The folder a fixture launch of Conn writes for its native reader: the conversations the native pictures show.
  # `--ui-check` suites leave folders of the same shape, so take the newest that has the conversation.
  while IFS= read -r folder; do
    if grep -qs -- "$id" "$folder/index.json"; then data=$folder; break; fi
  done < <(ls -td "${TMPDIR:-/tmp}"/conn-native-reader-*/live 2>/dev/null || true)
  [ -n "$data" ] || { echo "pair.sh: no fixture data with conversation $id. On a Mac run './run.sh --fixture --native-reader' once and let the reader show, or give --data <folder>" >&2; exit 1; }
fi
grep -q "$id" "$data/index.json" || { echo "pair.sh: no conversation $id in $data/index.json" >&2; exit 1; }

prototype=$repo/setup/transcript-reader/prototype
python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import build_prototype as b; sys.stdout.write(b.fill_template(b.TEMPLATE, "null", sys.argv[2])[0])' \
  "$prototype" live > "$scratch/index.html"

python3 -I "$here/standin.py" "$scratch/index.html" "$data" > "$scratch/address" 2> "$scratch/standin.log" &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for _ in $(seq 50); do
  [ -s "$scratch/address" ] && break
  sleep 0.2
done
[ -s "$scratch/address" ] || { echo "pair.sh: the stand-in server did not start; see $scratch/standin.log" >&2; exit 1; }

node "$here/shoot.js" "$(cat "$scratch/address")#s=$id" "$out" "$area" ${extra[@]+"${extra[@]}"}
