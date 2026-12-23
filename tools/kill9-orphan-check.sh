#!/bin/bash
# Observer children and a killed app. Runs against the stand-in Herdr only (never a real session).
#
# Scenario 1 (reviewer F4): an observer child must not outlive a killed app.
#   start the app and wait for its observer child, kill -9 the app, confirm the child is still there with parent pid 1
#   (the leak), start the app again and confirm the leftover child was ended.
# Scenario 2: two running instances must not reap each other's children.
#   start instance A and instance B against the same state directory, each with its own observer child; kill -9 A; confirm
#   A's child is orphaned and B's is not; relaunch A. A's orphan must be ended (SIGTERM, then SIGKILL if it ignores that)
#   and B's child, B's receipt and B itself must be left alone.
# Scenario 3 (remote machine, slice H1): the same two rules for the tunnel of a `--remote` launch. The tunnel is the stand-in ssh
#   (`tools/fake-ssh-relay.py`, never the real ssh) relaying to the stand-in Herdr. A killed app leaves its tunnel behind with parent pid 1;
#   the next launch ends it, deletes its receipt and removes its socket and folder; a running instance's tunnel, folder, receipt and the instance are left alone.
cd "$(dirname "$0")/.." || exit 1
D=/tmp/conn-kill9-$UID; mkdir -p "$D"
printf '#!/bin/sh\nexec "%s/build/FakeHerdr" cli "$@"\n' "$PWD" > "$D/herdr"; chmod +x "$D/herdr"
build/FakeHerdr serve --dir "$D/s" --session fake --agents 6 >/dev/null 2>&1 &
FAKE=$!
KILL_AT_EXIT="$FAKE"
trap 'kill $KILL_AT_EXIT 2>/dev/null' EXIT
sleep 1
FAILED=0
fail() { echo "FAIL: $*"; FAILED=1; }
# launch STATE_DIR EXTRA_ARGS...  -> prints the app's pid. Agents 0 and 1 (blocked, done) are static panes: no output after
# the first frame, so their observer never sees EPIPE and really is orphaned by a kill -9.
launch() { local state="$1"; shift; CONN_STATE_DIR="$state" CONN_ARGS="--session fake --socket-dir $D/s --herdr-bin $D/herdr --fixture --agent-view --web off --background $*" build/Conn.app/Contents/MacOS/Conn >/dev/null 2>&1 & echo $!; }
child_of() { ps -axo pid=,ppid=,command= | awk -v p="$1" '$2==p && /terminal session observe/ {print $1}'; }
ppid_of() { ps -o ppid= -p "$1" 2>/dev/null | tr -d ' '; }
alive() { [ -n "$(ps -o pid= -p "$1" 2>/dev/null | tr -d ' ')" ]; }
# The app opens a stream for its first pane and then switches to the one --select asks for (a second or two after
# launch), so the first child is replaced. Wait until the same single child has been there for two seconds.
wait_child() {
  local app="$1" kid="" last="" stable=0
  for _ in $(seq 1 60); do
    kid=$(child_of "$app" | tail -1)
    if [ -n "$kid" ] && [ "$kid" = "$last" ]; then stable=$((stable + 1)); else stable=0; fi
    last="$kid"
    [ "$stable" -ge 4 ] && { echo "$kid"; return; }
    sleep 0.5
  done
  echo ""
}
wait_gone() { for _ in $(seq 1 30); do alive "$1" || return 0; sleep 0.2; done; return 1; }
owner_of_receipt() { sed -n 's/.*"ownerPid":\([0-9]*\).*/\1/p' "$1"; }

echo "== scenario 1: one app, kill -9, relaunch"
S1=$D/state1-$$; mkdir -p "$S1"
APP=$(launch "$S1" --select 0); KID=$(wait_child "$APP")
echo "app=$APP observer child=$KID"
[ -n "$KID" ] || { fail "no observer child"; kill "$APP" 2>/dev/null; exit 1; }
ls "$S1/observers/"; cat "$S1/observers/$KID.json"; echo
[ "$(owner_of_receipt "$S1/observers/$KID.json")" = "$APP" ] || fail "the receipt does not name the app as owner"
kill -9 "$APP"; sleep 1
echo "after kill -9: child $KID alive=$(alive "$KID" && echo yes || echo no) ppid=$(ppid_of "$KID")"
APP2=$(launch "$S1" --select 2 --quit-after 8); sleep 3
if alive "$KID"; then fail "scenario 1: the leftover observer is still running"; kill "$KID"; else echo "PASS: the leftover observer was ended at the next launch"; fi
[ ! -e "$S1/observers/$KID.json" ] && echo "PASS: its receipt was deleted" || fail "scenario 1: its receipt is still there"
wait "$APP2" 2>/dev/null

echo "== scenario 2: two instances share one state directory"
S2=$D/state2-$$; mkdir -p "$S2"
A=$(launch "$S2" --select 0); B=$(launch "$S2" --select 1)
KILL_AT_EXIT="$FAKE $A $B"
KA=$(wait_child "$A"); KB=$(wait_child "$B")
echo "A=$A child=$KA   B=$B child=$KB"
[ -n "$KA" ] && [ -n "$KB" ] || { fail "an instance has no observer child"; exit 1; }
[ "$(owner_of_receipt "$S2/observers/$KA.json")" = "$A" ] && [ "$(owner_of_receipt "$S2/observers/$KB.json")" = "$B" ] \
  && echo "PASS: each receipt names its own instance as owner" || fail "scenario 2: receipts do not name their owners"
kill -9 "$A"; sleep 1
echo "after kill -9 of A: A's child alive=$(alive "$KA" && echo yes || echo no) ppid=$(ppid_of "$KA"); B's child alive=$(alive "$KB" && echo yes || echo no) ppid=$(ppid_of "$KB")"
[ "$(ppid_of "$KA")" = "1" ] || fail "scenario 2: A's child was not orphaned (it needs to be for the test to mean anything)"
A2=$(launch "$S2" --select 2 --quit-after 10); sleep 4
if alive "$KA"; then fail "scenario 2: the dead instance's observer is still running"; kill "$KA"; else echo "PASS: the dead instance's observer was ended"; fi
if alive "$KB" && alive "$B"; then echo "PASS: the running instance and its observer were left alone"; else fail "scenario 2: the running instance's observer or the instance itself is gone"; fi
[ ! -e "$S2/observers/$KA.json" ] && [ -e "$S2/observers/$KB.json" ] && echo "PASS: only the dead instance's receipt was deleted" || fail "scenario 2: receipts: A's present=$([ -e "$S2/observers/$KA.json" ] && echo yes || echo no) B's present=$([ -e "$S2/observers/$KB.json" ] && echo yes || echo no)"
wait "$A2" 2>/dev/null
kill "$B" 2>/dev/null; wait_gone "$KB" && echo "(B's observer ended with B)"

echo "== scenario 3: the tunnel of a remote machine (stand-in ssh)"
STANDIN="$PWD/tools/fake-ssh-relay.py"
S3=$D/state3-$$; mkdir -p "$S3"
# launch_remote STATE_DIR EXTRA_ARGS...  -> the app's pid. The stand-in plays ssh (CONN_REMOTE_SSH is read by a scripted launch only), the far folder is the stand-in Herdr's.
launch_remote() { local state="$1"; shift; CONN_REMOTE_SSH="$STANDIN" CONN_STATE_DIR="$state" CONN_ARGS="--remote mbp=standin:fake --socket-dir $D/s --herdr-bin $D/herdr --fixture --web off --background $*" build/Conn.app/Contents/MacOS/Conn >/dev/null 2>&1 & echo $!; }
tunnel_of() { ps -axo pid=,ppid=,command= | awk -v p="$1" '$2==p && /fake-ssh-relay.py/ && / -N / {print $1}' | head -1; }
wait_tunnel() { local kid=""; for _ in $(seq 1 60); do kid=$(tunnel_of "$1"); [ -n "$kid" ] && [ -e "$2/observers/$kid.json" ] && { echo "$kid"; return; }; sleep 0.5; done; echo ""; }
TA=$(launch_remote "$S3"); TB=$(launch_remote "$S3")
KILL_AT_EXIT="$FAKE $TA $TB"
KTA=$(wait_tunnel "$TA" "$S3"); KTB=$(wait_tunnel "$TB" "$S3")
echo "A=$TA tunnel=$KTA   B=$TB tunnel=$KTB"
[ -n "$KTA" ] && [ -n "$KTB" ] || { fail "an instance has no tunnel child"; exit 1; }
grep -q '"kind":"tunnel"' "$S3/observers/$KTA.json" && [ "$(owner_of_receipt "$S3/observers/$KTA.json")" = "$TA" ] \
  && echo "PASS: the tunnel's receipt says kind tunnel and names its instance as owner" || fail "scenario 3: the receipt of A's tunnel is not a tunnel receipt of A"
folder_of() { python3 -c 'import json,os,sys;print(os.path.dirname(json.load(open(sys.argv[1]))["socket"]))' "$1"; }
DIR_A=$(folder_of "$S3/observers/$KTA.json"); DIR_B=$(folder_of "$S3/observers/$KTB.json")
[ -d "$DIR_A" ] && [ -d "$DIR_B" ] || fail "scenario 3: a tunnel has no folder"
kill -9 "$TA"; sleep 1
echo "after kill -9 of A: A's tunnel alive=$(alive "$KTA" && echo yes || echo no) ppid=$(ppid_of "$KTA"); B's tunnel alive=$(alive "$KTB" && echo yes || echo no) ppid=$(ppid_of "$KTB")"
[ "$(ppid_of "$KTA")" = "1" ] || fail "scenario 3: A's tunnel was not orphaned (it needs to be for the test to mean anything)"
TA2=$(launch_remote "$S3" --quit-after 12); sleep 5
if alive "$KTA"; then fail "scenario 3: the dead instance's tunnel is still running"; kill "$KTA"; else echo "PASS: the dead instance's tunnel was ended at the next launch"; fi
if alive "$KTB" && alive "$TB"; then echo "PASS: the running instance and its tunnel were left alone"; else fail "scenario 3: the running instance's tunnel or the instance itself is gone"; fi
[ ! -e "$DIR_A" ] && echo "PASS: the dead instance's tunnel folder and socket are gone" || fail "scenario 3: the dead instance's tunnel folder is left: $(ls -A "$DIR_A")"
[ -d "$DIR_B" ] && echo "PASS: the running instance's tunnel folder is still there" || fail "scenario 3: the running instance's tunnel folder is gone"
[ ! -e "$S3/observers/$KTA.json" ] && [ -e "$S3/observers/$KTB.json" ] && echo "PASS: only the dead instance's receipt was deleted" || fail "scenario 3: receipts: A's present=$([ -e "$S3/observers/$KTA.json" ] && echo yes || echo no) B's present=$([ -e "$S3/observers/$KTB.json" ] && echo yes || echo no)"
wait "$TA2" 2>/dev/null
kill "$TB" 2>/dev/null; wait_gone "$TB"
# A plain SIGTERM is not a quit (no shutdown runs): the stand-in outlives it, as a real ssh would, and the next launch would end it. The check ends it here so nothing is left running.
if alive "$KTB"; then echo "(B's tunnel outlived a SIGTERM of B, as expected; ending it here)"; kill "$KTB"; wait_gone "$KTB"; else echo "(B's tunnel ended with B)"; fi
[ "$FAILED" = 0 ] && echo "ALL PASS" || { echo "SOME CHECKS FAILED"; exit 1; }
