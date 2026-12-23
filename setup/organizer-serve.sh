#!/bin/bash
# Conn's local Herdr organizer server.
#
# This is a small, organizer-only server. It owns port 8767 by default.
# Usage: bash setup/organizer-serve.sh [status|stop] [--port <port>] [--socket <path>] [--restart] [--tailnet] [--no-tailnet]
#   stop  stop this organizer server (never another server on the port or the socket)
#
# --socket <path> (or CONN_ORGANIZER_SOCKET): serve on that unix socket and nowhere else (setup/node/README.md): no loopback TCP, no tailnet address (but the phone's, below).
#   The socket is owner-only (0600 in a 0700 folder). --port is then the port in the address the browser uses (the SSH forward on the owner's
#   machine), which the server's Host and Origin checks expect; nothing binds it. A machine whose tier is shared (setup/node/machine.js: its machine file,
#   and any Linux machine without one) serves on $CONN_NODE_DIR/organizer.sock (default ~/.local/state/conn-node/organizer.sock) whether or not
#   --socket is given, with the port defaulting to 18767, and refuses --tailnet while the phone switch is off. status and --restart find the server by its socket.
# The phone on a shared machine (setup/node/README.md, "The phone"): when the owner switched it on (node.sh phone on), the socket stays and the organizer also
#   serves the Tailscale address on that port, over HTTPS only, behind the same gate and passcode as the node's reader. --no-tailnet or CONN_ORGANIZER_TAILNET=0 leaves it off for one start.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# A node on a shared machine has setup/ copied there with no git: the folder above this one is then the root.
REPO_ROOT="$(git -C "$HERE/.." rev-parse --show-toplevel 2>/dev/null || (cd "$HERE/.." && pwd -P))"
PORT="${CONN_ORGANIZER_PORT:-}"; PORT_GIVEN=0   # --port with an empty word is a given port that is not a number: it is refused below, as it always was
# What this machine is (setup/node/machine.js). Without node the answer is the safe one for the system: private on macOS, shared elsewhere.
NODE_DIR="${CONN_NODE_DIR:-$HOME/.local/state/conn-node}"
TIER="$(node "$REPO_ROOT/setup/node/machine.js" tier 2>/dev/null)" || TIER=""
if [[ "$TIER" != private && "$TIER" != shared ]]; then if [[ "$(uname -s)" == Darwin ]]; then TIER=private; else TIER=shared; fi; fi
SOCKET="${CONN_ORGANIZER_SOCKET:-}"
RESTART=0
COMMAND="start"
NO_TAILNET=0
case "${CONN_ORGANIZER_TAILNET:-}" in 1|true|yes|on) TAILNET=1 ;; '') TAILNET=0 ;; *) TAILNET=0; NO_TAILNET=1 ;; esac
PASSCODE_FILE="${CONN_READER_PASSCODE_FILE:-$REPO_ROOT/setup/transcript-reader/out/passcode.json}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    status)
      COMMAND="status"
      shift
      ;;
    stop)
      COMMAND="stop"
      shift
      ;;
    --port)
      PORT="${2:-}"; PORT_GIVEN=1
      shift 2 || { echo "$1 needs a value." >&2; exit 2; }
      ;;
    --socket)
      SOCKET="${2:-}"
      shift 2 || { echo "$1 needs a value." >&2; exit 2; }
      ;;
    --restart)
      RESTART=1
      shift
      ;;
    --tailnet)
      TAILNET=1
      shift
      ;;
    --no-tailnet)
      TAILNET=0
      NO_TAILNET=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

# A shared machine serves on a socket only; an explicit --socket is also honoured anywhere.
if [[ "$TIER" == shared && -z "$SOCKET" ]]; then SOCKET="$NODE_DIR/organizer.sock"; fi
if [[ -z "$PORT" && "$PORT_GIVEN" != 1 ]]; then if [[ -n "$SOCKET" ]]; then PORT=18767; else PORT=8767; fi; fi
if [[ -n "$SOCKET" && "$SOCKET" != /* ]]; then echo "The socket path must be absolute: $SOCKET" >&2; exit 2; fi
# A shared machine's phone: its switch decides the phone address, and its passcode is the node's own (never the one an environment variable names).
PHONE=0
PASSCODE_HOW="bash setup/transcript-reader/serve.sh passcode"
if [[ "$TIER" == shared ]]; then
  PASSCODE_FILE="$NODE_DIR/phone/passcode.json"
  PASSCODE_HOW="bash setup/node/node.sh phone passcode"
  CERT_DIR="$NODE_DIR/phone/cert"; CERT_RETRY="bash setup/node/node.sh restart"
  if node "$REPO_ROOT/setup/node/phoneswitch.js" is-on >/dev/null 2>&1; then PHONE=1; fi
fi
if [[ -n "$SOCKET" && "$TAILNET" == 1 && "$PHONE" != 1 ]]; then
  echo "An organizer on a socket serves no tailnet address: the owner reaches it through an SSH forward (setup/node/README.md). Leave out --tailnet." >&2
  exit 2
fi
if [[ "$PHONE" == 1 && "$NO_TAILNET" != 1 ]]; then TAILNET=1; fi
if [[ ! "$PORT" =~ ^[0-9]{2,5}$ ]] || (( PORT < 1 || PORT > 65535 )); then
  echo "Invalid port: $PORT" >&2
  exit 2
fi

# On a socket the log goes beside it, in the owner-only folder: a log in /tmp could be a link another account planted, and a shared machine has such accounts.
if [[ -n "$SOCKET" ]]; then LOG_PATH="${CONN_ORGANIZER_LOG:-$(dirname "$SOCKET")/organizer-$PORT.log}"
else LOG_PATH="${CONN_ORGANIZER_LOG:-/tmp/conn-organizer-serve-$PORT.log}"; fi

# The process that listens: on the TCP port, or on the socket (lsof lists the processes that hold the socket file open: the server, never a client).
listener_pids() {
  if [[ -n "$SOCKET" ]]; then lsof -t -- "$SOCKET" 2>/dev/null
  else lsof -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null; fi
}
listening() { [[ -n "$(listener_pids | head -1)" ]]; }
is_organizer_server() {
  if [[ -n "$SOCKET" ]]; then curl --max-time 2 -fsS -D - -o /dev/null --unix-socket "$SOCKET" "http://localhost:$PORT/api/conn-organizer-health" 2>/dev/null
  else curl --max-time 2 -fsS -D - -o /dev/null "http://localhost:$PORT/api/conn-organizer-health" 2>/dev/null; fi \
    | tr -d '\r' | grep -qi '^X-Conn-Organizer-Serve: 1$'
}

source "$HERE/tailnet-lib.sh"
tailnet_served() {
  tailnet_listening "$(lsof -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | head -1)" "$PORT"
}

if [[ "$COMMAND" == "status" ]]; then
  if ! listening; then
    if [[ -n "$SOCKET" ]]; then echo "Nothing serves the socket $SOCKET."; else echo "Nothing listens on port $PORT."; fi
    exit 1
  fi
  if ! is_organizer_server; then
    if [[ -n "$SOCKET" ]]; then echo "The socket $SOCKET is held by a different server."; else echo "Port $PORT is used by a different server."; fi
    exit 1
  fi
  if [[ -n "$SOCKET" ]]; then
    PID="$(listener_pids | head -1)"
    echo "The Conn Herdr organizer server runs on the socket $SOCKET, pid $PID, as http://localhost:$PORT in the browser's address."
    # With the phone off, the proof that nothing here is on the network: the process holds no TCP listener at all. On, only the Tailscale address may be there.
    TCP="$(lsof -nP -a -p "$PID" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | sed -n 's/^n//p' || true)"
    OTHER="$(printf '%s\n' "$TCP" | grep -Ev "^100\.[0-9.]+:$PORT\$" | grep . | head -1 || true)"
    if [[ -z "$TCP" ]]; then
      if [[ "$PHONE" == 1 ]]; then echo "The phone is switched on, but no phone address is served (the log says why; a restart tries again)."; else echo "No TCP listener, no tailnet address."; fi
    elif [[ "$PHONE" == 1 && -z "$OTHER" ]]; then echo "Phone address served on $(printf '%s' "$TCP" | tr '\n' ' ') (the owner's Tailscale login, then the passcode)."
    else echo "WARNING: it also listens on TCP ${OTHER:-$(printf '%s\n' "$TCP" | head -1)}."; fi
    exit 0
  fi
  echo "The Conn Herdr organizer server runs on port $PORT (http://localhost:$PORT)."
  if SERVED="$(tailnet_served)"; then
    echo "Tailnet address served: http://$SERVED:$PORT/apps/wip-herdr-workspace-organizer.html (the organizer page only, passcode required)."
  else
    echo "Tailnet address not served (loopback only)."
  fi
  exit 0
fi

if [[ "$COMMAND" == "stop" ]]; then
  if ! listening; then
    if [[ -n "$SOCKET" ]]; then echo "Nothing serves the socket $SOCKET."; else echo "Nothing listens on port $PORT."; fi
    exit 0
  fi
  if ! is_organizer_server; then
    if [[ -n "$SOCKET" ]]; then echo "The socket $SOCKET is held by a different server, so it is not stopped." >&2; else echo "Port $PORT is used by a different server, so it is not stopped." >&2; fi
    exit 1
  fi
  PIDS="$(listener_pids | tr '\n' ' ' || true)"
  # shellcheck disable=SC2086
  kill $PIDS 2>/dev/null || true
  sleep 0.3
  if [[ -n "$SOCKET" ]]; then echo "Stopped the organizer server on the socket $SOCKET."; else echo "Stopped the organizer server on port $PORT."; fi
  exit 0
fi

if listening; then
  if ! is_organizer_server; then
    if [[ -n "$SOCKET" ]]; then echo "The socket $SOCKET is held by a different server. Choose another with --socket <path>." >&2
    else echo "Port $PORT is occupied by a different server. Choose another port with --port <port>." >&2; fi
    exit 1
  fi
  if [[ "$RESTART" == "1" ]]; then
    PIDS="$(listener_pids | tr '\n' ' ' || true)"
    if [[ -n "$PIDS" ]]; then
      if [[ -n "$SOCKET" ]]; then echo "Restarting organizer server on the socket $SOCKET (killing pid(s): $PIDS)"
      else echo "Restarting organizer server on port $PORT (killing pid(s): $PIDS)"; fi
      # shellcheck disable=SC2086
      kill $PIDS 2>/dev/null || true
      sleep 0.2
    fi
  else
    if [[ -n "$SOCKET" ]]; then echo "Organizer server already running on the socket $SOCKET"; else echo "Organizer server already running on port $PORT"; fi
    echo "Tip: run 'bash setup/organizer-serve.sh --restart' if you changed server code."
    exit 0
  fi
fi

if ! command -v node &>/dev/null; then
  echo "Node.js not found." >&2
  exit 1
fi

if [[ -n "$SOCKET" ]]; then
  # The folder of the socket and the log is the owner's alone (the server tightens it too, setup/node/unix-listen.js); made here because the log is opened before the server runs.
  ( umask 077; mkdir -p "$(dirname "$SOCKET")" ) && chmod 700 "$(dirname "$SOCKET")" || { echo "The folder for the socket and its log could not be made private: $(dirname "$SOCKET")" >&2; exit 1; }
  ( umask 077; : >> "$LOG_PATH" ) && chmod 600 "$LOG_PATH" || { echo "The log could not be made private: $LOG_PATH" >&2; exit 1; }
fi

TAILNET_IP=""
TAILNET_NOTE=""
if [[ "$TAILNET" == "1" ]]; then
  if ! TAILNET_IP="$(tailnet_ip)"; then
    TAILNET_NOTE="Tailnet address not served: Tailscale is not running or gave no IPv4 address."
  elif [[ ! -s "$PASSCODE_FILE" ]]; then
    TAILNET_IP=""
    TAILNET_NOTE="Tailnet address not served: no passcode is set. Set one with: $PASSCODE_HOW"
  fi
fi

# A node serves its phone over HTTPS only, with the certificate its reader uses; without one there is no phone address. A private machine's is plain http, as it was.
HTTPS_NAME=""; CERT_FILE=""; KEY_FILE=""
if [[ -n "$SOCKET" && -n "$TAILNET_IP" ]]; then
  if ! HTTPS_NAME="$(tailnet_dns_name)"; then TAILNET_IP=""; TAILNET_NOTE="Phone address not served: this machine has no Tailscale name (MagicDNS is off)."
  elif ! CERT_REASON="$(get_cert "$HTTPS_NAME")"; then TAILNET_IP=""; HTTPS_NAME=""; TAILNET_NOTE="Phone address not served: $CERT_REASON"
  else CERT_FILE="$CERT_DIR/$HTTPS_NAME.crt"; KEY_FILE="$CERT_DIR/$HTTPS_NAME.key"; fi
fi

CONN_SERVE_TAILNET_IP="$TAILNET_IP" CONN_READER_PASSCODE_FILE="$PASSCODE_FILE" \
CONN_SERVE_HTTPS_HOST="$HTTPS_NAME" CONN_SERVE_HTTPS_CERT="$CERT_FILE" CONN_SERVE_HTTPS_KEY="$KEY_FILE" \
  nohup node - "$REPO_ROOT" "$PORT" "$SOCKET" >"$LOG_PATH" 2>&1 <<'NODE' &
const fs = require('fs');
const http = require('http');
const path = require('path');
const { URL } = require('url');

const root = path.resolve(process.argv[2]);
const port = Number(process.argv[3]);
// With a socket the server listens there and nowhere else (setup/node/unix-listen.js); the port is the one in the browser's address, which the guard expects.
const socketPath = process.argv[4] || '';
const pagePath = '/apps/wip-herdr-workspace-organizer.html';
const snapshotPath = '/api/herdr-workspace-organizer/snapshot';
const healthPath = '/api/conn-organizer-health';
const phone = require(path.join(root, 'setup', 'herdr-organizer', 'phone.js'));
const apiModule = require(path.join(root, 'setup', 'herdr-organizer', 'api.js'));
const { pageHeaders } = require(path.join(root, 'setup', 'herdr-organizer', 'page-policy.js'));
// The machines this one is linked to (~/.config/fleet/links.json), and who this one is (its machine file): the page may name one of them, and this server then
// asks that machine's own organizer through the owner's SSH forward. A shared machine reaches no other machine, whatever a links file there says.
const peers = require(path.join(root, 'setup', 'herdr-organizer', 'peers.js')).fromEnvironment({ root, toolRoot: process.env.HERDR_ORGANIZER_TOOL_ROOT || path.join(root, 'setup', 'herdr') });
const { refreshSnapshot } = require(path.join(root, 'setup', 'herdr-organizer', 'snapshot-refresh.js'));

let tailnet = null;
let refreshing = null;
try { tailnet = phone.tailnetFromEnv(process.env, root); }
catch (error) { process.stdout.write(`Tailnet: not served, ${error.message}\n`); }
// Beside a socket there is a phone address only on a shared machine whose owner switched the phone on, and then only behind the gate.
let gate = null;
if (socketPath && tailnet) {
  if (require(path.join(root, 'setup', 'node', 'phoneswitch.js')).phoneOn()) {
    gate = require(path.join(root, 'setup', 'transcript-reader', 'phonewire.js')).phoneGate({ log: (line) => process.stdout.write(line + '\n') });
    tailnet = { ...tailnet, words: { where: 'server', passcodeCommand: 'node.sh phone passcode' } };
  } else {
    process.stdout.write('Tailnet: not served, a server on a socket serves no tailnet address.\n');
    tailnet = null;
  }
}

const api = apiModule.create({ root, port, peers, ...(tailnet ? { tailnet } : {}) });

function plain(res, status, body) {
  res.writeHead(status, { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' });
  res.end(body);
}

function json(res, status, body, extra = {}) {
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', ...extra });
  res.end(JSON.stringify(body));
}

function servePage(res) {
  fs.readFile(path.join(root, 'apps', 'wip-herdr-workspace-organizer.html'), (error, data) => {
    if (error) { plain(res, 404, 'Not found'); return; }
    // The script policy names the page's one script by its hash (setup/herdr-organizer/page-policy.js), made from the file as it is served.
    res.writeHead(200, pageHeaders(data));
    res.end(data);
  });
}

function onRequest(req, res) {
  let url;
  try { url = new URL(req.url, 'http://localhost'); }
  catch { plain(res, 400, 'Bad request'); return; }

  if (api.handle(req, res)) return;
  if (url.pathname === healthPath && req.method === 'GET') {
    json(res, 200, { status: 'ok' }, { 'X-Conn-Organizer-Serve': '1' });
    return;
  }
  if (url.pathname === pagePath) {
    if (req.method !== 'GET') { plain(res, 405, 'GET required'); return; }
    servePage(res);
    return;
  }
  if (url.pathname === snapshotPath) {
    if (req.method !== 'POST') { plain(res, 405, 'POST required'); return; }
    // The route runs the snapshot tool, so it answers only what the other routes answer: the organizer page itself (Host, Origin, Fetch-Metadata, JSON, token).
    const verdict = api.guard.check(req);
    if (!verdict.ok) { json(res, verdict.status, { status: 'error', code: 'refused', message: verdict.message }); return; }
    // One refresh at a time: a request that arrives while it runs shares its answer instead of starting another.
    if (!refreshing) refreshing = refreshSnapshot(root).finally(() => { refreshing = null; });
    refreshing.then(({ status, body }) => json(res, status, body));
    return;
  }
  plain(res, 404, 'Not found');
}

const listenPhone = () => phone.listen({ root, api, tailnet, port, gate }).then((result) => {
  if (result.error) process.stdout.write(`Tailnet: not served, ${result.error}\n`);
  else process.stdout.write(`Tailnet: also serving ${result.host ? `https://${result.host}` : `http://${result.ip}`}:${result.port} (the organizer page only, passcode required)\n`);
});

if (socketPath) {
  require(path.join(root, 'setup', 'node', 'unix-listen.js')).listenUnix(http.createServer(onRequest), socketPath).then(
    (listener) => {
      process.stdout.write(`Organizer serving on socket ${socketPath} (the address a browser uses: http://localhost:${port})\n`);
      // The phone's listener, only with the switch on (decided above) and behind its gate.
      if (tailnet && gate) listenPhone();
      // Stopped (TERM, from this script's stop or --restart), it takes its socket file with it.
      const leave = () => { setTimeout(() => process.exit(0), 3000).unref(); listener.close().finally(() => process.exit(0)); };
      process.once('SIGTERM', leave);
      process.once('SIGINT', leave);
    },
    (error) => { process.stdout.write(`${error.message}\n`); process.exit(1); },
  );
} else {
  http.createServer(onRequest).listen(port, '127.0.0.1');
  const loopbackV6 = http.createServer(onRequest);
  loopbackV6.on('error', () => {});
  loopbackV6.listen(port, '::1');

  if (tailnet) listenPhone();
}
NODE

if [[ -n "$SOCKET" ]]; then
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do sleep 0.3; is_organizer_server && break; done
else
  sleep 1
fi
if [[ -n "$SOCKET" ]] && is_organizer_server; then
  echo "Organizer server started on the socket $SOCKET (http://localhost:$PORT in the browser's address)"
  if [[ -n "$TAILNET_IP" ]]; then
    PID="$(listener_pids | head -1)"
    for _ in 1 2 3 4 5 6 7 8 9 10; do tailnet_listening "$PID" "$PORT" >/dev/null && break; sleep 0.3; done
    if tailnet_listening "$PID" "$PORT" >/dev/null; then
      echo "HTTPS address served: https://$HTTPS_NAME:$PORT/apps/wip-herdr-workspace-organizer.html (the organizer page only, passcode required)"
    else
      echo "Phone address not served: $TAILNET_IP:$PORT could not be bound or has no valid passcode or certificate. See the log."
    fi
  elif [[ -n "$TAILNET_NOTE" ]]; then
    echo "$TAILNET_NOTE"
  fi
  echo "Logs: $LOG_PATH"
elif [[ -z "$SOCKET" ]] && listening && is_organizer_server; then
  echo "Organizer server started at http://localhost:$PORT"
  if [[ -n "$TAILNET_IP" ]]; then
    for _ in 1 2 3 4 5 6 7 8 9 10; do tailnet_served >/dev/null && break; sleep 0.3; done
    if tailnet_served >/dev/null; then
      echo "Tailnet address served: http://$TAILNET_IP:$PORT/apps/wip-herdr-workspace-organizer.html (the organizer page only, passcode required)"
    else
      echo "Tailnet address not served: $TAILNET_IP:$PORT could not be bound or has no valid passcode. See the log."
    fi
  elif [[ -n "$TAILNET_NOTE" ]]; then
    echo "$TAILNET_NOTE"
  fi
  echo "Logs: $LOG_PATH"
else
  echo "Organizer server failed to start. Check that Node.js is working: node --version" >&2
  echo "Logs (if any): $LOG_PATH" >&2
  exit 1
fi
