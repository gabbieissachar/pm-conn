#!/bin/bash
# The node of a shared machine: the reader and the organizer, started, stopped and checked together, each on its own owner-only unix socket (README.md).
# It runs on the machine that hosts the node (sigma-1), from the copy of setup/ that deploy.sh put there. Nothing here opens a TCP port, unless the owner has switched the phone on (phone on).
#
# Usage: bash setup/node/node.sh <command> [options]
#   init --id <id> --label <text> [--alias <path>]... [--tier shared|private] [--force]
#          write the machine file (~/.config/fleet/machine.json): who this machine is, and the other spellings of its home folder. Refuses to replace one without --force.
#          The tier is shared on every platform unless --tier private is given (a Mac that keeps its own ports needs --tier private, or no file: a missing file is private on macOS).
#   paths  print where the node's sockets are (the reader's, the organizer's and the peer lane's) and the ports a browser's address carries, one key=value per line (the owner's
#          forward and the owner's reader link read them)
#   verify [--expect <commit>]   compare this copy of the code with its stamp (stamp.js)
#   start  verify the stamp, then start the reader and the organizer on their sockets (niced, so the machine's own work comes first)
#   build  build the reader's pages from its reading list once (reader.py rebuild; niced). The first start has no page until this has run; after it, the page's Sync lists
#          the sessions of the live Claude panes, and the server rebuilds by itself
#   stop   stop both; restart  stop, then start
#   status both servers, their sockets, whether either holds a TCP listener (only the phone's, when it is switched on), and the stamp
#   phone on --owner <login> | off | status | passcode | cert
#          the owner's phone (README "The phone"): off unless switched on, and kept until `off`. `on` names the only Tailscale login that may connect; `passcode` sets the
#          node's own passcode (typed twice, nothing shown); `cert` fetches or renews the HTTPS certificate. After `on` or `off`, restart.
#   asks on | off | status
#          Claude's permission asks, question dialogs and plan approvals (README "Claude's asks"): off unless switched on, and kept until `off`. `off` takes hold at once;
#          after `on`, add the hook to each Claude config folder and restart.
#   doctor everything status says, and the checks of doctor.js (modes, no store, no store telemetry in Claude's settings, tools); add --expect <commit> to compare the copy
# Environment: CONN_NODE_DIR (the folder of the sockets and logs, default ~/.local/state/conn-node), CONN_NODE_PEER_LANE=1 (a private machine's node also opens the peer lane; a shared machine's always does),
# CONN_NODE_READER_PORT (18768) and CONN_NODE_ORGANIZER_PORT (18767):
# the ports of the address a browser uses, which must be the ones the owner's forward listens on (forward.sh). They are not bound here.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
export CONN_NODE_DIR="${CONN_NODE_DIR:-$HOME/.local/state/conn-node}"
NODE_DIR="$CONN_NODE_DIR"
READER_PORT="${CONN_NODE_READER_PORT:-18768}"
ORGANIZER_PORT="${CONN_NODE_ORGANIZER_PORT:-18767}"
READER_SOCKET="$NODE_DIR/reader.sock"
ORGANIZER_SOCKET="$NODE_DIR/organizer.sock"
PEER_SOCKET="$NODE_DIR/peer.sock"
SERVE="$ROOT/setup/transcript-reader/serve.sh"
ORGANIZER="$ROOT/setup/organizer-serve.sh"

for port in "$READER_PORT" "$ORGANIZER_PORT"; do
  if [[ ! "$port" =~ ^[0-9]{4,5}$ ]] || (( port < 1024 || port > 65535 )); then echo "Not a usable port: $port (1024 to 65535)" >&2; exit 2; fi
done
if [[ "$READER_PORT" == "$ORGANIZER_PORT" ]]; then echo "The reader and the organizer need two different ports." >&2; exit 2; fi
if ! command -v node >/dev/null 2>&1; then echo "Node.js not found." >&2; exit 1; fi

# A server started from a Herdr pane would belong to that pane: only the binary's own variable is kept (the organizer's restore does the same).
for name in $(compgen -e | grep '^HERDR_' || true); do [[ "$name" == HERDR_BIN_PATH ]] || unset "$name"; done
# A shell that ssh starts has a short PATH: herdr, claude and fm-session usually sit in ~/.local/bin. It goes last, so it never shadows a system program.
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$PATH:$HOME/.local/bin" ;; esac

verify() { node "$HERE/stamp.js" verify --root "$ROOT" "$@"; }

# Starts nothing unless the copy is exactly what its stamp says: a half-finished copy or a hand edit runs no code on a shared machine.
verified_or_stop() {
  local out code
  out="$(verify 2>&1)"; code=$?
  if [[ $code -ne 0 ]]; then
    echo "$out"
    echo "Not starting: this copy of the code is not the stamped one. Copy it again from the owner's machine (setup/node/deploy.sh)." >&2
    exit 1
  fi
}

start() {
  verified_or_stop
  ( umask 077; mkdir -p "$NODE_DIR" ) && chmod 700 "$NODE_DIR" || { echo "The node folder could not be made private: $NODE_DIR" >&2; exit 1; }
  # The lite page is all a node serves: the build writes no embedded page, and the old address answers with the lite page (reader README, "The live page at the old address").
  export CONN_READER_LIVE_ALIAS=1 CONN_READER_SKIP_EMBEDDED_PAGE=1
  local rc=0
  # The peer lane (README "One list"): a second socket on which a private machine's node asks for this node's sessions. A shared machine's node always has one (it needs the machine file's
  # id); a private machine's has none unless CONN_NODE_PEER_LANE=1, because nothing reads a private machine's sessions through a link (the spec's Q2: the other Mac shows the others, no one shows it).
  local peer=() tier id
  tier="$(node "$HERE/machine.js" tier 2>/dev/null)"; id="$(node "$HERE/machine.js" id 2>/dev/null)"
  if [[ "$tier" == shared || "${CONN_NODE_PEER_LANE:-0}" == 1 ]]; then
    if [[ -n "$id" ]]; then peer=(--peer-socket "$PEER_SOCKET"); else echo "No machine id: this node serves no peer lane. Write one: bash setup/node/node.sh init --id <id> --label <name>"; fi
  fi
  nice -n 10 bash "$SERVE" start --socket "$READER_SOCKET" --port "$READER_PORT" ${peer[@]+"${peer[@]}"} || rc=1
  nice -n 10 bash "$ORGANIZER" --socket "$ORGANIZER_SOCKET" --port "$ORGANIZER_PORT" || rc=1
  [[ -f "$ROOT/setup/transcript-reader/out/live/index.html" ]] || echo "The reader has no page yet. Build it once: bash setup/node/node.sh build"
  return $rc
}

build() {
  command -v python3 >/dev/null 2>&1 || { echo "python3 not found." >&2; return 1; }
  CONN_READER_SKIP_EMBEDDED_PAGE=1 nice -n 10 python3 "$ROOT/setup/transcript-reader/reader.py" rebuild
}

stop() {
  local rc=0
  bash "$SERVE" stop --socket "$READER_SOCKET" --port "$READER_PORT" || rc=1
  bash "$ORGANIZER" stop --socket "$ORGANIZER_SOCKET" --port "$ORGANIZER_PORT" || rc=1
  return $rc
}

# The phone switch (phoneswitch.js); the passcode and the certificate are serve.sh's commands, on the node's own folder.
phone() {
  local what="${1:-status}"
  [[ $# -gt 0 ]] && shift
  case "$what" in
    on|off|status) node "$HERE/phoneswitch.js" "$what" "$@" ;;
    passcode|cert)
      ( umask 077; mkdir -p "$NODE_DIR" ) && chmod 700 "$NODE_DIR" || { echo "The node folder could not be made private: $NODE_DIR" >&2; return 1; }
      bash "$SERVE" "$what" --socket "$READER_SOCKET" --port "$READER_PORT" ;;
    *) echo "phone takes on --owner <login>, off, status, passcode or cert." >&2; return 2 ;;
  esac
}

# Claude's asks switch (asksswitch.js).
asks() {
  local what="${1:-status}"
  [[ $# -gt 0 ]] && shift
  case "$what" in
    on|off|status) node "$HERE/asksswitch.js" "$what" "$@" ;;
    *) echo "asks takes on, off or status." >&2; return 2 ;;
  esac
}

status() {
  local rc=0
  bash "$SERVE" status --socket "$READER_SOCKET" --port "$READER_PORT" || rc=1
  bash "$ORGANIZER" status --socket "$ORGANIZER_SOCKET" --port "$ORGANIZER_PORT" || rc=1
  verify "$@" || rc=1
  return $rc
}

command="${1:-}"
[[ $# -gt 0 ]] && shift
case "$command" in
  init) node "$HERE/machine.js" init "$@" ;;
  paths)
    echo "node_dir=$NODE_DIR"
    echo "reader_socket=$READER_SOCKET"
    echo "peer_socket=$PEER_SOCKET"
    echo "reader_port=$READER_PORT"
    echo "organizer_socket=$ORGANIZER_SOCKET"
    echo "organizer_port=$ORGANIZER_PORT"
    echo "home=$HOME"
    ;;
  verify) verify "$@" ;;
  start) start ;;
  build) build ;;
  stop) stop ;;
  restart) stop; start ;;
  status) status "$@" ;;
  phone) phone "$@" ;;
  asks) asks "$@" ;;
  doctor)
    status "$@"
    echo "---"
    node "$HERE/doctor.js" --root "$ROOT" --node-dir "$NODE_DIR" --reader-port "$READER_PORT" --organizer-port "$ORGANIZER_PORT" "$@"
    ;;
  *) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; exit 2 ;;
esac
