#!/bin/bash
# The owner's one SSH forward to a node: the node's reader and organizer sockets, opened as two local ports on this machine (README "The forward").
# It runs on the owner's machine (the Mac). The shared machine never dials back: this is the only connection, and it carries no agent, no X11 and no reverse (-R) forward.
#
# Usage: bash setup/node/forward.sh open|close|status|command [--host sigma] [--dest '~/workspace/conn']
#   open     ask the node where its sockets are and which ports its address carries, then forward 127.0.0.1:<reader port> and 127.0.0.1:<organizer port> to them
#            through one ssh connection kept in the background (a control socket of its own under ~/.local/state/conn-node/, so ~/.ssh/config is not changed)
#   close    end that connection
#   status   whether it is up, and whether each end answers. Like `command`, it first makes one read-only ssh call, `node.sh paths`, to ask the node where its sockets are. That call is a login of its own and does not use the open forward's connection, so with the node unreachable `status` says it could not ask and exits 1
#   command  print the ssh command `open` would run, and open no forward (what `open` shows first). It makes one read-only ssh call first, `node.sh paths`, to ask the node where its sockets are; that changes nothing on the host
# Then open  http://localhost:<reader port>/setup/transcript-reader/out/live/index.html  and  http://localhost:<organizer port>/apps/wip-herdr-workspace-organizer.html.
# The ports are the node's (it checks Host and Origin against them), so there is nothing to choose here. CONN_NODE_SSH names another ssh program (a test's stand-in).

set -euo pipefail

HOST=sigma
# The ~ stays unexpanded on purpose: the host's shell expands it, not this one.
# shellcheck disable=SC2088
DEST='~/workspace/conn'
COMMAND=""
SSH="${CONN_NODE_SSH:-ssh}"
STATE="${CONN_NODE_LOCAL_DIR:-$HOME/.local/state/conn-node}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    open|close|status|command) COMMAND="$1"; shift ;;
    --host) HOST="${2:-}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    --dest) DEST="${2:-}"; shift 2 || { echo "$1 needs a value." >&2; exit 2; } ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done
if [[ -z "$COMMAND" ]]; then awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; exit 2; fi
# The first character is not "-": ssh would read such a word as one of its own options.
if [[ ! "$HOST" =~ ^[A-Za-z0-9_][A-Za-z0-9_.@-]*$ ]]; then echo "Not a host alias: $HOST" >&2; exit 2; fi
if [[ ! "$DEST" =~ ^[~A-Za-z0-9_./-]+$ ]]; then echo "Not a plain folder path: $DEST" >&2; exit 2; fi

CONTROL="$STATE/$HOST.ctl"
# The control socket's path must fit a socket address (about 100 bytes).
if (( ${#CONTROL} > 100 )); then echo "The control socket path is too long: $CONTROL (set CONN_NODE_LOCAL_DIR to a shorter folder)" >&2; exit 2; fi
BASE_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no)

node_paths() {
  # key=value lines from the node itself: its home, its sockets and the ports of its address.
  "$SSH" "${BASE_OPTS[@]}" "$HOST" "bash $DEST/setup/node/node.sh paths"
}
value() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }

if [[ "$COMMAND" == close ]]; then
  "$SSH" -S "$CONTROL" -O exit "$HOST" 2>&1 || { echo "No forward to $HOST was open."; exit 0; }
  exit 0
fi

PATHS="$(node_paths)" || { echo "Could not ask $HOST where the node is (ssh failed). Nothing was changed." >&2; exit 1; }
RSOCK="$(value "$PATHS" reader_socket)"; OSOCK="$(value "$PATHS" organizer_socket)"
RPORT="$(value "$PATHS" reader_port)"; OPORT="$(value "$PATHS" organizer_port)"
for item in "$RSOCK" "$OSOCK"; do [[ "$item" == /* && "$item" =~ ^[A-Za-z0-9_./@-]+$ ]] || { echo "The node reported a socket path this script will not forward to: $item" >&2; exit 1; }; done
for item in "$RPORT" "$OPORT"; do [[ "$item" =~ ^[0-9]{4,5}$ ]] || { echo "The node reported no usable port: $item" >&2; exit 1; }; done

FORWARD=("$SSH" "${BASE_OPTS[@]}" -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3
  -o ControlMaster=yes -o ControlPath="$CONTROL" -f -N
  -L "127.0.0.1:$RPORT:$RSOCK" -L "127.0.0.1:$OPORT:$OSOCK" "$HOST")

case "$COMMAND" in
  command) printf '%q ' "${FORWARD[@]}"; echo ;;
  open)
    if "$SSH" -S "$CONTROL" -O check "$HOST" >/dev/null 2>&1; then echo "The forward to $HOST is already open."
    else
      for port in "$RPORT" "$OPORT"; do
        if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then echo "Port $port on this machine is already in use, so the forward is not opened." >&2; exit 1; fi
      done
      ( umask 077; mkdir -p "$STATE" ) && chmod 700 "$STATE"
      printf '%q ' "${FORWARD[@]}"; echo
      "${FORWARD[@]}"
      echo "Forward to $HOST open (control socket $CONTROL)."
    fi
    echo "Reader:    http://localhost:$RPORT/setup/transcript-reader/out/live/index.html"
    echo "Organizer: http://localhost:$OPORT/apps/wip-herdr-workspace-organizer.html"
    ;;
  status)
    if "$SSH" -S "$CONTROL" -O check "$HOST" 2>&1; then
      for pair in "reader:$RPORT" "organizer:$OPORT"; do
        code="$(curl --max-time 3 -s -o /dev/null -w '%{http_code}' "http://localhost:${pair#*:}/" || true)"
        echo "${pair%%:*} answers on http://localhost:${pair#*:}: ${code:-no answer}"
      done
    else echo "No forward to $HOST is open."; exit 1; fi
    ;;
esac
