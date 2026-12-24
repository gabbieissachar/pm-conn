#!/bin/bash
# Run Conn. Options go through the CONN_ARGS environment variable (AppKit treats stray argv words as files to open).
#   ./run.sh                      live: observe-only client of a Herdr session of this Mac. No name is built in: Conn opens the session chosen last time if it is running, else the only
#                                 running one, else it asks (the status bar's session text, Agents > Choose Herdr Session…, or Cmd+K; README "Choosing the Herdr session")
#   ./run.sh --session NAME       open this Herdr session and skip those rules (a launch with --session never changes the remembered choice)
#   ./run.sh --session-pick A,B   test hook for a scripted launch: pick these sessions through the chooser, two seconds apart (a lab, with --selftest)
#   ./run.sh --write NAME         allow the compose box to send to that session (default: none)
#   ./run.sh --fixture            a stand-in Herdr with invented agents, invented web pages; safe to screen-share,
#                                 and the one place the compose box is exercised
#   CONN_PARTS=NAME ./run.sh      build and run with an optional part (README "Optional parts"). Not set, the app that is there runs as it was built, or a new build without any part;
#                                 set to other parts than that app has (or to nothing), it is built again. A part's own options are listed in tools/parts/NAME/fixture.sh.
#   ./run.sh --renderer grid      the cell-grid pane view (SwiftTerm is the default)
#   ./run.sh --text-panes         poll pane text (pane.read) instead of streaming: works across Herdr protocol changes
#   ./run.sh --mode herdr|agent|editor   --web on|off   --select N   --dark|--light   --privacy   --open FILE
#                                 A plain launch opens on the Herdr client view and attaches its client; a scripted launch
#                                 opens on it too and never attaches (see README "Herdr client mode").
#   ./run.sh --fixture --fixture-machines N   N stand-in machines (a scripted launch; README "Machines"): this Mac's `fake` session and `fake-m2` to `fake-mN` (four agents each, the same pane ids), shown as
#   ./run.sh --fixture --fixture-usage        made-up Claude plan usage for the top bar (README "Claude usage in the title bar")
#                                 the machines mac, mac2 to macN. No ssh and no tunnel. CONN_FAKE_HERDR names the stand-in executable, so a check can stop a machine and serve it again.
#   ./run.sh --agent-view         turn the Agent view on (off by default; --no-agent-view forces it off; also CONN_AGENT_VIEW=1 or
#                                 `defaults write dev.local.conn conn.agentView -bool YES`; see README "The Agent view flag")
#   ./run.sh --reader-live-page   the Reader view loads the reader's live page (one conversation at a time) instead of the 86 MB embedded page (on by default only
#                                 when the reader has links to other machines; --no-reader-live-page forces it off; also CONN_READER_LIVE_PAGE=1 or
#                                 `defaults write dev.local.conn conn.reader.livePage -bool YES`; see README "The Reader view on the live page").
#   CONN_FOOTPRINT_LOG=FILE       appends the Reader web process's footprint and CPU time to FILE every 10 minutes (CONN_FOOTPRINT_LOG_EVERY=SECONDS changes that), with the
#                                 live-page flag on or off, so a day on the embedded page is the baseline of the week's trial (README "The week's trial").
#   ./run.sh --client-config FILE  the Herdr client view starts its client with this config (default: a generated copy of your
#                                 Herdr config with Herdr's sidebar hidden; FILE must be in Conn's folder or a temp folder)
#   ./run.sh --selftest 10 | --shot FILE | --tour DIR | --quit-after N
#   ./run.sh --background ...     test mode: no focus, no Dock icon or menu-bar item, invisible click-through windows.
#                                 Every scripted launch (--ui-check, --shot, --tour, --selftest, --quit-after, ...) implies it;
#                                 --foreground (or CONN_FOREGROUND=1) opts out.
cd "$(dirname "$0")"
BUILT_PARTS=build/Conn.app/Contents/Resources/parts.txt
WANTED_PARTS=$(tools/parts.sh) || exit
if [ ! -d build/Conn.app ] || { [ -n "${CONN_PARTS+set}" ] && [ "$WANTED_PARTS" != "$(cat "$BUILT_PARTS" 2>/dev/null || echo unknown)" ]; }; then ./build.sh || exit; fi
ARGS="$*"
if [[ " $ARGS " == *" --fixture "* ]]; then
  # Short path: a Unix socket path is limited to 104 bytes.
  # One folder per checkout, so two checkouts running --fixture at once do not share (and delete) each other's sockets.
  DIR=/tmp/conn-fixture-$UID-$(printf %s "$PWD" | cksum | cut -d" " -f1)
  mkdir -p "$DIR"
  printf '#!/bin/sh\nexec "%s/build/FakeHerdr" cli "$@"\n' "$PWD" > "$DIR/herdr"
  chmod +x "$DIR/herdr"
  build/FakeHerdr serve --dir "$DIR/s" --session fake --agents 24 >/dev/null 2>&1 &
  FAKE=$!
  # A second stand-in session and a folder with no server (a stopped session), so the session chooser has a running one to switch to and a stopped one to show.
  build/FakeHerdr serve --dir "$DIR/s" --session fake-b --agents 6 >/dev/null 2>&1 &
  FAKEB=$!
  mkdir -p "$DIR/s/idle"
  export CONN_FAKE_HERDR="$PWD/build/FakeHerdr"
  EXTRA_PIDS=""
  if [[ "$ARGS" =~ --fixture-machines[[:space:]]+([0-9]+) ]] && [ "${BASH_REMATCH[1]}" -ge 2 ]; then
    for n in $(seq 2 "${BASH_REMATCH[1]}"); do
      [ "$n" -le 8 ] || break
      build/FakeHerdr serve --dir "$DIR/s" --session "fake-m$n" --agents 4 >/dev/null 2>&1 &
      EXTRA_PIDS="$EXTRA_PIDS $!"
    done
  fi
  trap 'kill $FAKE $FAKEB $EXTRA_PIDS 2>/dev/null' EXIT
  sleep 0.8
  ARGS="--session fake --socket-dir $DIR/s --herdr-bin $DIR/herdr --write fake $ARGS"
  # The reader's glance feed a fixture launch reads is a scratch copy of the invented one, so a check can rewrite it the way the reader does (the bundle is never written to).
  if [ -z "${CONN_READER_GLANCE:-}" ]; then
    cp build/Conn.app/Contents/Resources/fixture/fixture-glance.json "$DIR/glance.json" && export CONN_READER_GLANCE="$DIR/glance.json"
  fi
  # The other machines' asks (the reader node's peer-asks.json, slice H5) are a scratch copy too, so a check can rewrite it the way the node does.
  if [ -z "${CONN_PEER_ASKS_FILE:-}" ]; then
    cp build/Conn.app/Contents/Resources/fixture/peer-asks.json "$DIR/peer-asks.json" && export CONN_PEER_ASKS_FILE="$DIR/peer-asks.json"
  fi
  # The same for the star list: a check that stars a session (the reader writes stars.json) writes this copy, never the bundle's.
  if [ -z "${CONN_READER_STARS:-}" ]; then
    cp build/Conn.app/Contents/Resources/fixture/fixture-stars.json "$DIR/stars.json" && export CONN_READER_STARS="$DIR/stars.json"
  fi
  # An optional part of this build may bring a stand-in service: its fixture.sh starts it, adds its process to EXTRA_PIDS and its options to ARGS.
  for part in $(cat "$BUILT_PARTS" 2>/dev/null); do
    [ ! -f "tools/parts/$part/fixture.sh" ] || . "tools/parts/$part/fixture.sh"
  done
fi
CONN_ARGS="$ARGS" build/Conn.app/Contents/MacOS/Conn
