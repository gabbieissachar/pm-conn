#!/bin/bash
# Run the iPhone reader app's check in the iOS Simulator, headless: `xcrun simctl` boots a device (never Simulator.app, no window),
# installs build/phone/ConnReaderPhone.app, launches it with --check, waits for its result file, copies the results and the app's
# pictures into the folder given, takes one `simctl io screenshot`, prints the results and shuts the device down if it booted it.
#   tools/phone/sim-check.sh --shots <folder> [--device <name>] [--turns <n>] [--limit <seconds>]
# --limit is how long the check may take, 600 when it is not given. On a small Intel Mac the whole check took 24 minutes and one with --turns 300 took 5: give it more time there, or fewer turns.
# The device is CONN_PHONE_SIM or "conn-reader-iphone", made from the newest iPhone type and runtime when it does not exist yet.
# Exit status: 0 when every result line passes, 1 when one fails, 2 when the check did not finish.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
shots="" device="${CONN_PHONE_SIM:-conn-reader-iphone}" turns="" limit=600
while [ $# -gt 0 ]; do
  case "$1" in
    --shots) shots="$2"; shift 2 ;;
    --device) device="$2"; shift 2 ;;
    --turns) turns="$2"; shift 2 ;;
    --limit) limit="$2"; shift 2 ;;
    *) echo "sim-check: unknown option $1" >&2; exit 64 ;;
  esac
done
[ -n "$shots" ] || { echo "sim-check: --shots <folder> is required" >&2; exit 64; }
app="$repo/build/phone/ConnReaderPhone.app"
[ -d "$app" ] || { echo "sim-check: build the app first (tools/phone/build.sh)" >&2; exit 64; }
bundle=dev.local.conn.reader-phone
mkdir -p "$shots"

udid=$(xcrun simctl list devices -j | python3 -c "import json,sys; d=json.load(sys.stdin)['devices']; print(next((x['udid'] for r in d.values() for x in r if x['name']==sys.argv[1] and x.get('isAvailable',True)), ''))" "$device")
if [ -z "$udid" ]; then
  type=$(xcrun simctl list devicetypes -j | python3 -c "import json,re,sys; t=[(int(m[1]),x['identifier']) for x in json.load(sys.stdin)['devicetypes'] for m in [re.fullmatch(r'iPhone (\d+) Pro',x['name'])] if m]; print(max(t)[1] if t else '')")
  udid=$(xcrun simctl create "$device" "$type")
  echo "sim-check: made device $device ($udid, $type)"
fi
state=$(xcrun simctl list devices -j | python3 -c "import json,sys; d=json.load(sys.stdin)['devices']; print(next((x['state'] for r in d.values() for x in r if x['udid']==sys.argv[1]), ''))" "$udid")
booted_here=0
if [ "$state" != "Booted" ]; then xcrun simctl boot "$udid"; booted_here=1; fi
xcrun simctl bootstatus "$udid" -b >/dev/null

xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
xcrun simctl install "$udid" "$app"
data=$(xcrun simctl get_app_container "$udid" "$bundle" data)
# A fresh start: the made-up conversations, the build cache and the last results are written again by the app.
mv "$data/Library/Caches/live" "$data/Library/Caches/live.old.$$" 2>/dev/null || true
mv "$data/Library/Caches/turns" "$data/Library/Caches/turns.old.$$" 2>/dev/null || true
mv "$data/Documents/done" "$data/Documents/done.old.$$" 2>/dev/null || true
if [ -n "$turns" ]; then export SIMCTL_CHILD_CONN_PHONE_TURNS="$turns"; fi
xcrun simctl launch "$udid" "$bundle" --check >/dev/null

finished=0
for _ in $(seq 1 "$limit"); do
  if [ -f "$data/Documents/done" ]; then finished=1; break; fi
  sleep 1
done
cp "$data/Documents/check.txt" "$shots/phone-check.txt" 2>/dev/null || true
for f in "$data"/Documents/*.png; do [ -f "$f" ] && cp "$f" "$shots/"; done
xcrun simctl io "$udid" screenshot "$shots/phone-screen.png" >/dev/null 2>&1 || true
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
if [ "$booted_here" = 1 ]; then xcrun simctl shutdown "$udid" || true; fi

cat "$shots/phone-check.txt" 2>/dev/null || true
[ "$finished" = 1 ] || { echo "sim-check: the check did not finish in $limit seconds" >&2; exit 2; }
grep -q '^FAIL' "$shots/phone-check.txt" && exit 1
exit 0
