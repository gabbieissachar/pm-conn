#!/bin/bash
# The transcript reader's own server: start, stop, restart and status, on its own port.
# It serves only the reader's pages and /api/transcript-reader/* (server.js), apart
# from the separate organizer server.
#
# Usage: bash setup/transcript-reader/serve.sh [start|stop|restart|status|passcode|cert] [--port <port>] [--socket <path>] [--peer-socket <path>] [--tailnet] [--tailnet-https] [--no-tailnet] [--no-tailnet-https] [--https-port <port>] [--fresh]
#   start    start it if it is not running (the default command)
#   stop     stop this copy's server on the port; never another copy's or another app's
#   restart  stop, then start (after changing api.js or server.js)
#   status   say whether the port serves this copy, another copy of the repo, or nothing,
#            whether it also serves the Tailscale address, which switches the running reader has on,
#            and which settings the next start or restart keeps (see "Kept settings")
#   passcode set the passcode for the Tailscale address: typed twice on the terminal without
#            echo, stored only as a salted hash in out/passcode.json (never an argument)
#   cert     fetch or renew the Tailscale HTTPS certificate for this machine's name (tailscale cert); a
#            running server picks a renewed one up within the hour
# Port: --port, else CONN_READER_PORT, else 8768 (18768 on a socket). 8765, 8766 and 8767 belong to other pages.
# --socket <path> (or CONN_READER_SOCKET): serve on that unix socket and nowhere else (setup/node/README.md). No loopback TCP, no tailnet address (but the phone's, below),
#   and the store-dependent switches (the Tasks board, the Send recorder) and the offline copy stay off; Claude's asks have their own switch (node.sh asks). The socket is owner-only
#   (0600 in a 0700 folder). --port is then the port in the address the browser uses (the SSH forward on the owner's machine), which the server's Host and
#   Origin checks expect; nothing binds it. A machine whose tier is shared (setup/node/machine.js: its machine file, and any Linux machine without one)
#   serves on the socket $CONN_NODE_DIR/reader.sock (default ~/.local/state/conn-node/reader.sock) whether or not --socket is given, and refuses the
#   tailnet flags while the phone switch is off. status and stop find the server by its socket.
# The phone on a shared machine (setup/node/README.md, "The phone"): off unless the owner switched it on (node.sh phone on --owner <login>, kept in
#   ~/.config/fleet/phone.json). On, the socket stays and the reader also serves the Tailscale address over HTTPS only (no certificate, no phone address),
#   behind a gate that lets in the owner's Tailscale login alone and then the passcode. --no-tailnet, --no-tailnet-https or either variable set to 0 leaves it off for one start.
#   Its passcode and certificate are the node's own, in $CONN_NODE_DIR/phone/; CONN_READER_PASSCODE_FILE and CONN_READER_CERT_DIR are not read there.
# --peer-socket <path> (or CONN_READER_PEER_SOCKET): also answer other machines' nodes on a second owner-only unix socket, the peer lane (setup/transcript-reader/peerlane.js;
#   README "One list"). It serves routes of its own and none of the page's. It needs the machine file's id (node.sh init --id). setup/node/node.sh passes it on a node. A
#   machine whose links file (setup/node/links.js) lists other machines needs nothing here: its reader links to them when it starts.
# --tailnet (or CONN_READER_TAILNET=1), on start and restart: also listen on this Mac's Tailscale
#   IPv4 address (tailscale ip -4), same port, so a phone on the tailnet opens it by that address
#   after typing the passcode. Loopback stays as it is. Without Tailscale up or without a passcode
#   it starts loopback only and says why. Never 0.0.0.0 or another interface.
# --tailnet-https (or CONN_READER_TAILNET_HTTPS=1), on start and restart: also serve HTTPS on that address, on port
#   8443 (--https-port or CONN_READER_HTTPS_PORT; macOS lets only root bind 443), under this machine's Tailscale
#   name, <machine>.<tailnet>.ts.net, which Tailscale reports (status --json, Self.DNSName) and is never typed in.
#   It implies --tailnet: the plain http address keeps working. The certificate comes from `tailscale cert` and is
#   kept owner-only in out/tailnet-cert/ (CONN_READER_CERT_DIR). The same passcode gates it. When HTTPS certificates
#   are off for the tailnet, or no certificate can be had, it starts as before and says why in one line.
# The passcode file is CONN_READER_PASSCODE_FILE, else out/passcode.json.
#
# Kept settings: a start or restart remembers the switches it started the reader with, in out/serve-settings-<port>.conf
#   (CONN_READER_SETTINGS_FILE names another file; owner-only, gitignored with the rest of out/; one file per port, so a
#   lab reader on a spare port never inherits or changes the live reader's). A later start or restart with no flags comes
#   back with the same switches, so a restart by anyone, or by reader.py, never drops the Tasks board or the phone's address.
#   What is kept: --tailnet, --tailnet-https and --https-port (CONN_READER_TAILNET, _TAILNET_HTTPS, _HTTPS_PORT) and the
#   switches CONN_READER_BOARD, _BOARD_SEND, _BOARD_MARKS, _BOARD_ANSWER, _BOARD_REVIEW, _BOARD_TAILNET, _FLEET_TIMELINE, _PERMISSIONS (Claude's permission asks answered from the page, README) and
#   _PERMISSIONS_DENY_CONTINUES, _LIVE_ALIAS and _SKIP_EMBEDDED_PAGE (the old address answers with the lite page, and the build writes no embedded page: README "The live page at the old address"), and _STORE_RECORDER (a path).
#   The phone's limits (README "What the phone may do"): CONN_READER_PHONE_READONLY=1 (a phone on the tailnet can read but not Send, upload or change a setting) and CONN_READER_PHONE_ROOTS (the folders the
#   phone is held to, separated by ":"; "@default" in it stands for ~/workspace and the Firstmate data folders; empty, the phone opens what this computer opens; the word "default" clears a kept list).
#   Anything else in the environment (folders, caches, the passcode file) is not kept.
#   Precedence, highest first: a flag, a set environment variable, the kept file, off. An explicit off: --no-tailnet,
#   --no-tailnet-https, or the variable set to 0 (CONN_READER_BOARD_SEND=0 serve.sh restart; for the recorder: off).
#   --fresh ignores the kept file for this start (flags and environment only); that start is then what is kept.
#   The first restart of a reader that was started before this existed (so no file is kept) takes over the switches and
#   addresses the running reader has, then keeps them. Nothing is written unless a reader was started by this command.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
PORT="${CONN_READER_PORT:-}"; PORT_GIVEN=0   # --port with an empty word is a given port that is not a number: it is refused below, as it always was
COMMAND="start"
# What this machine is (setup/node/machine.js). Without node the answer is the safe one for the system: private on macOS, shared elsewhere.
NODE_DIR="${CONN_NODE_DIR:-$HOME/.local/state/conn-node}"
TIER="$(node "$REPO_ROOT/setup/node/machine.js" tier 2>/dev/null)" || TIER=""
if [[ "$TIER" != private && "$TIER" != shared ]]; then if [[ "$(uname -s)" == Darwin ]]; then TIER=private; else TIER=shared; fi; fi
SOCKET="${CONN_READER_SOCKET:-}"
PEER_SOCKET="${CONN_READER_PEER_SOCKET:-}"
PASSCODE_FILE="${CONN_READER_PASSCODE_FILE:-$HERE/out/passcode.json}"
CERT_DIR="${CONN_READER_CERT_DIR:-$HERE/out/tailnet-cert}"
# Explicit flags only ("" = not given); the effective TAILNET, HTTPS and HTTPS_PORT come from resolve_settings below.
FLAG_TAILNET=""; FLAG_HTTPS=""; FLAG_HTTPS_PORT=""; FRESH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    start|stop|restart|status|passcode|cert) COMMAND="$1"; shift ;;
    --port) PORT="${2:-}"; PORT_GIVEN=1; shift 2 || { echo "$1 needs a value."; exit 2; } ;;
    --socket) SOCKET="${2:-}"; shift 2 || { echo "$1 needs a value."; exit 2; } ;;
    --peer-socket) PEER_SOCKET="${2:-}"; shift 2 || { echo "$1 needs a value."; exit 2; } ;;
    --tailnet) FLAG_TAILNET=1; shift ;;
    --no-tailnet) FLAG_TAILNET=0; FLAG_HTTPS=0; shift ;;
    --tailnet-https) FLAG_TAILNET=1; FLAG_HTTPS=1; shift ;;
    --no-tailnet-https) FLAG_HTTPS=0; shift ;;
    --https-port) FLAG_HTTPS_PORT="${2:-}"; shift 2 || { echo "$1 needs a value."; exit 2; } ;;
    --fresh) FRESH=1; shift ;;
    *) echo "Unknown option: $1"; exit 2 ;;
  esac
done

# A shared machine serves on a socket only; an explicit --socket is also honoured anywhere.
if [[ "$TIER" == shared && -z "$SOCKET" ]]; then SOCKET="$NODE_DIR/reader.sock"; fi
if [[ -z "$PORT" && "$PORT_GIVEN" != 1 ]]; then if [[ -n "$SOCKET" ]]; then PORT=18768; else PORT=8768; fi; fi
if [[ -n "$SOCKET" && "$SOCKET" != /* ]]; then echo "The socket path must be absolute: $SOCKET"; exit 2; fi
if [[ -n "$PEER_SOCKET" && "$PEER_SOCKET" != /* ]]; then echo "The peer socket path must be absolute: $PEER_SOCKET"; exit 2; fi
if [[ -n "$PEER_SOCKET" && "$PEER_SOCKET" == "$SOCKET" ]]; then echo "The peer socket must not be the reader's own socket."; exit 2; fi
# A shared machine's phone: its switch, and its own passcode and certificate (never the ones an environment variable names). PHONE is 1 when switched on.
PHONE=0
PASSCODE_HOW="bash $HERE/serve.sh passcode"; CERT_RETRY="bash $HERE/serve.sh restart --tailnet-https"
if [[ "$TIER" == shared ]]; then
  PASSCODE_FILE="$NODE_DIR/phone/passcode.json"; CERT_DIR="$NODE_DIR/phone/cert"
  PASSCODE_HOW="bash setup/node/node.sh phone passcode"; CERT_RETRY="bash setup/node/node.sh restart"
  if node "$REPO_ROOT/setup/node/phoneswitch.js" is-on >/dev/null 2>&1; then PHONE=1; fi
fi
if [[ ! "$PORT" =~ ^[0-9]{2,5}$ ]] || (( PORT < 1 || PORT > 65535 )); then
  echo "Invalid port: $PORT"
  exit 2
fi
if [[ "$PORT" == "8765" || "$PORT" == "8766" || "$PORT" == "8767" ]]; then
  echo "Port $PORT belongs to other pages. Pick another with --port or CONN_READER_PORT (default 8768)."
  exit 2
fi

LOG_PATH="$HERE/out/server-$PORT.log"
# Same value as copyId in api.js: a hash of this copy's real path.
# (macOS has shasum; a Linux machine may have only sha256sum.)
COPY="$(printf %s "$REPO_ROOT" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-16)"

# The process that listens: on the TCP port, or on the socket (lsof lists the processes that hold the socket file open: the server, never a client).
listener() {
  if [[ -n "$SOCKET" ]]; then lsof -t -- "$SOCKET" 2>/dev/null | head -1
  else lsof -tiTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | head -1; fi
}
# The copy header of whatever answers on the port (or the socket, under the address the browser would use): this copy's id, another's, or empty (not a reader server).
served_copy() {
  if [[ -n "$SOCKET" ]]; then curl --max-time 2 -sI --unix-socket "$SOCKET" "http://localhost:$PORT/" 2>/dev/null
  else curl --max-time 2 -sI "http://localhost:$PORT/" 2>/dev/null; fi | tr -d '\r' | awk -F': ' 'tolower($1)=="x-transcript-reader-copy" {print $2}'
}
# Where the process listening on the port was started (server.js runs from its repo copy's root).
where() { lsof -a -d cwd -p "$1" -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; }

# tailnet_ip and tailnet_listening: setup/tailnet-lib.sh, shared with setup/organizer-serve.sh.
source "$REPO_ROOT/setup/tailnet-lib.sh"
# The Tailscale address the reader's phone listener is on, if any: the port's, or on a socket the HTTPS one (a node serves its phone over HTTPS only).
tailnet_served() { local port="$PORT"; [[ -n "$SOCKET" ]] && port="$HTTPS_PORT"; tailnet_listening "$(listener)" "$port"; }

# ---- Kept settings (see the header) ----
BOOL_KEYS=(CONN_READER_BOARD CONN_READER_BOARD_SEND CONN_READER_BOARD_MARKS CONN_READER_BOARD_ANSWER CONN_READER_BOARD_REVIEW CONN_READER_BOARD_TAILNET CONN_READER_FLEET_TIMELINE CONN_READER_PERMISSIONS CONN_READER_PERMISSIONS_DENY_CONTINUES CONN_READER_LIVE_ALIAS CONN_READER_SKIP_EMBEDDED_PAGE CONN_READER_PHONE_READONLY)
SETTINGS_FILE="${CONN_READER_SETTINGS_FILE:-$HERE/out/serve-settings-$PORT.conf}"
ALL_KEYS=("${BOOL_KEYS[@]}" CONN_READER_STORE_RECORDER CONN_READER_PHONE_ROOTS CONN_READER_TAILNET CONN_READER_TAILNET_HTTPS CONN_READER_HTTPS_PORT)

# 1 for on, true, yes or 1 (any case); anything else is 0.
bool_of() { case "$(printf %s "$1" | tr 'A-Z' 'a-z')" in 1|true|yes|on) echo 1 ;; *) echo 0 ;; esac; }
# A value that means "no recorder".
is_off_word() { case "$(printf %s "$1" | tr 'A-Z' 'a-z')" in 0|off|no|false|none) return 0 ;; *) return 1 ;; esac; }

# Reads the kept file into SAVED_<key> (only the keys this script knows; never evaluated).
load_saved() {
  local line key k
  [[ "$FRESH" == 1 || ! -f "$SETTINGS_FILE" ]] && return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == \#* || "$line" != *=* ]] && continue
    key="${line%%=*}"
    for k in "${ALL_KEYS[@]}"; do
      [[ "$k" == "$key" ]] && printf -v "SAVED_$key" '%s' "${line#*=}"
    done
  done < "$SETTINGS_FILE"
}

# The value of <key> by precedence: <flag> (if non-empty), the environment, the kept file.
pick() {
  local key="$1" flag="${2:-}" e s
  e="${!key:-}"; s="SAVED_$key"; s="${!s:-}"
  if [[ -n "$flag" ]]; then printf %s "$flag"; elif [[ -n "$e" ]]; then printf %s "$e"; else printf %s "$s"; fi
}

# Sets TAILNET, HTTPS, HTTPS_PORT, EFF_<switch> (1 or 0) and EFF_RECORDER (a path or empty) from flags, environment and the kept file.
resolve_settings() {
  local k v rec
  for k in "${BOOL_KEYS[@]}"; do printf -v "EFF_$k" '%s' "$(bool_of "$(pick "$k")")"; done
  rec="$(pick CONN_READER_STORE_RECORDER)"
  EFF_RECORDER=""; RECORDER_NOTE=""
  if [[ -n "$rec" ]] && ! is_off_word "$rec"; then
    if [[ -f "$rec" ]]; then EFF_RECORDER="$rec"
    else RECORDER_NOTE="The kept store recorder ($rec) no longer exists, so it is left off."; fi
  fi
  # The folders the phone is held to: a list, or the word "default" for none set, which leaves the phone unnarrowed ("@default" in a list is the audit's folders).
  EFF_PHONE_ROOTS="$(pick CONN_READER_PHONE_ROOTS)"
  if [[ "$(printf %s "$EFF_PHONE_ROOTS" | tr 'A-Z' 'a-z')" == default ]]; then EFF_PHONE_ROOTS=""; fi
  TAILNET="$(bool_of "$(pick CONN_READER_TAILNET "$FLAG_TAILNET")")"
  HTTPS="$(bool_of "$(pick CONN_READER_TAILNET_HTTPS "$FLAG_HTTPS")")"
  # HTTPS rides on the tailnet address: asking for it turns the tailnet on, unless the tailnet was explicitly turned off here and HTTPS was not asked for.
  if [[ "$HTTPS" == 1 && "$TAILNET" == 0 ]]; then
    if [[ -n "$FLAG_TAILNET${CONN_READER_TAILNET:-}" && -z "$FLAG_HTTPS${CONN_READER_TAILNET_HTTPS:-}" ]]; then HTTPS=0; else TAILNET=1; fi
  fi
  v="$(pick CONN_READER_HTTPS_PORT "$FLAG_HTTPS_PORT")"
  HTTPS_PORT="${v:-8443}"
}

# Writes the kept file from the effective settings (atomically, owner-only).
save_settings() {
  local tmp="$SETTINGS_FILE.tmp.$$" k
  mkdir -p "$(dirname "$SETTINGS_FILE")" 2>/dev/null || return 1
  (
    umask 077
    {
      echo "# Kept by serve.sh on a start or restart; read on the next one. Flags and environment variables win. See the header of serve.sh."
      for k in "${BOOL_KEYS[@]}"; do local e="EFF_$k"; echo "$k=${!e}"; done
      echo "CONN_READER_STORE_RECORDER=$EFF_RECORDER"
      echo "CONN_READER_PHONE_ROOTS=$EFF_PHONE_ROOTS"
      echo "CONN_READER_TAILNET=$([[ -n "$SOCKET" ]] && echo 0 || echo "$TAILNET")"
      echo "CONN_READER_TAILNET_HTTPS=$([[ -n "$SOCKET" ]] && echo 0 || echo "$HTTPS")"
      echo "CONN_READER_HTTPS_PORT=$HTTPS_PORT"
    } > "$tmp"
  ) && mv "$tmp" "$SETTINGS_FILE"
}

# The CONN_READER_* lines (and HOME, as proof the environment could be read) of a running process, one per line.
running_env() { ps eww -p "$1" 2>/dev/null | tr ' ' '\n' | grep -E '^(HOME|CONN_READER_[A-Z_0-9]+)=' ; }
# The switches (short names) on in the running reader <pid>, space separated; empty and status 1 when its environment cannot be read.
running_switches() {
  local env k out=""
  env="$(running_env "$1")"
  printf %s "$env" | grep -q '^HOME=' || return 1
  for k in "${BOOL_KEYS[@]}"; do
    printf %s "$env" | grep -Eq "^$k=(1|[Oo][Nn]|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss])\$" && out="$out ${k#CONN_READER_}"
  done
  printf %s "$env" | grep -Eq '^CONN_READER_STORE_RECORDER=.' && out="$out STORE_RECORDER"
  printf %s "$env" | grep -Eq '^CONN_READER_PHONE_ROOTS=.' && out="$out PHONE_ROOTS"
  printf %s "${out# }"
}
# The same list for the settings the next start would use.
effective_switches() {
  local k e out=""
  for k in "${BOOL_KEYS[@]}"; do e="EFF_$k"; [[ "${!e}" == 1 ]] && out="$out ${k#CONN_READER_}"; done
  [[ -n "$EFF_RECORDER" ]] && out="$out STORE_RECORDER"
  [[ -n "$EFF_PHONE_ROOTS" ]] && out="$out PHONE_ROOTS"
  printf %s "${out# }"
}
sorted_words() { printf %s "$1" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//'; }

# First restart of a reader that was started before settings were kept: take over what the running one has.
adopt_running() {
  local pid env k v
  [[ "$FRESH" == 0 && ! -f "$SETTINGS_FILE" ]] || return 0
  pid="$(listener)"
  [[ -n "$pid" && "$(served_copy)" == "$COPY" ]] || return 0
  env="$(running_env "$pid")"
  printf %s "$env" | grep -q '^HOME=' || return 0
  for k in "${BOOL_KEYS[@]}"; do
    if printf %s "$env" | grep -Eq "^$k=(1|[Oo][Nn]|[Tt][Rr][Uu][Ee]|[Yy][Ee][Ss])\$"; then printf -v "EFF_$k" 1; else printf -v "EFF_$k" 0; fi
  done
  EFF_RECORDER="$(printf %s "$env" | sed -n 's/^CONN_READER_STORE_RECORDER=//p' | head -1)"
  EFF_PHONE_ROOTS="$(printf %s "$env" | sed -n 's/^CONN_READER_PHONE_ROOTS=//p' | head -1)"
  TAILNET=0; HTTPS=0
  if tailnet_listening "$pid" "$PORT" >/dev/null; then TAILNET=1; fi
  if [[ "$TAILNET" == 1 ]] && tailnet_listening "$pid" "$HTTPS_PORT" >/dev/null; then HTTPS=1; fi
  if save_settings; then echo "Kept the running reader's settings for restarts from now on: $(effective_switches | sed 's/^$/no switches/')$([[ $TAILNET == 1 ]] && echo ", tailnet address")$([[ $HTTPS == 1 ]] && echo ", HTTPS address") ($SETTINGS_FILE)."; fi
}

describe() {
  local pid copy
  pid="$(listener)"
  if [[ -z "$pid" ]]; then
    if [[ -n "$SOCKET" ]]; then echo "Nothing serves the socket $SOCKET."; else echo "Nothing listens on port $PORT."; fi
    return 1
  fi
  copy="$(served_copy)"
  if [[ "$copy" == "$COPY" ]]; then
    if [[ -n "$SOCKET" ]]; then
      # With the phone off, the proof that nothing here is on the network: the process holds no TCP listener at all. On, only the Tailscale address may be there.
      local tcp other
      tcp="$(lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | sed -n 's/^n//p')"
      other="$(printf '%s\n' "$tcp" | grep -Ev "^100\.[0-9.]+:$HTTPS_PORT\$" | grep . | head -1)"
      echo "The reader serves this copy of the repo ($REPO_ROOT) on the socket $SOCKET, pid $pid, as http://localhost:$PORT in the browser's address."
      if [[ -z "$tcp" ]]; then
        if [[ "$PHONE" == 1 ]]; then echo "The phone is switched on, but no phone address is served (the log says why; a restart tries again)."; else echo "No TCP listener, no tailnet address."; fi
      elif [[ "$PHONE" == 1 && -z "$other" ]]; then echo "Phone address served on $(printf '%s' "$tcp" | tr '\n' ' ') (the owner's Tailscale login, then the passcode)."
      else echo "WARNING: it also listens on TCP ${other:-$(printf '%s\n' "$tcp" | head -1)}."; fi
      if [[ "${1:-}" == show ]]; then show_switches "$pid"; fi
      return 0
    fi
    echo "Port $PORT serves this copy of the repo ($REPO_ROOT), pid $pid."
    local served
    if served="$(tailnet_served)"; then echo "Tailnet address served: http://$served:$PORT (passcode required)."
    else echo "Tailnet address not served (loopback only)."; fi
    local secure name
    if secure="$(tailnet_listening "$pid" "$HTTPS_PORT")" && name="$(tailnet_dns_name)"; then echo "HTTPS address served: https://$name:$HTTPS_PORT (passcode required)."
    elif [[ "$HTTPS" == 1 ]]; then echo "HTTPS address not served. Restart with: bash $0 restart --tailnet-https"; fi
    if [[ "${1:-}" == show ]]; then show_switches "$pid"; fi
    return 0
  fi
  if [[ -n "$SOCKET" ]]; then
    if [[ -n "$copy" ]]; then echo "The socket $SOCKET serves another copy of the repo ($(where "$pid")), pid $pid."; return 2; fi
    echo "The socket $SOCKET is held by another process (pid $pid), not a transcript reader."
    return 3
  fi
  if [[ -n "$copy" ]]; then echo "Port $PORT serves another copy of the repo ($(where "$pid")), pid $pid."; return 2; fi
  echo "Port $PORT is used by another server (pid $pid), not a transcript reader."
  return 3
}

# The switches on in the running reader <pid> and the settings kept for the next start (status).
show_switches() {
  local have kept
  if have="$(running_switches "$1")"; then echo "Switches on in the running reader: ${have:-none}."
  else have="?"; echo "Switches on in the running reader: unknown (its environment could not be read)."; fi
  kept="$(effective_switches)"
  if [[ -f "$SETTINGS_FILE" ]]; then
    echo "Kept for the next start or restart: ${kept:-no switches}$([[ $TAILNET == 1 ]] && echo "; tailnet address")$([[ $HTTPS == 1 ]] && echo "; HTTPS address on port $HTTPS_PORT") ($SETTINGS_FILE)."
    [[ "$have" != "?" && "$(sorted_words "$have")" != "$(sorted_words "$kept")" ]] && echo "The running reader's switches differ from the kept ones; restart to apply the kept ones: bash $0 restart"
  else
    echo "Nothing kept yet: the next start or restart keeps the switches it is given (a restart of this reader keeps the ones it has now)."
  fi
  [[ -n "$RECORDER_NOTE" ]] && echo "$RECORDER_NOTE"
  return 0
}

cert() {
  local name reason
  name="$(tailnet_dns_name)" || { echo "This machine has no Tailscale name (Tailscale is not running, or MagicDNS is off)."; return 1; }
  if ! reason="$(get_cert "$name")"; then echo "$reason"; return 1; fi
  node -e 'const c=new (require("crypto").X509Certificate)(require("fs").readFileSync(process.argv[1]));console.log("Certificate for "+process.argv[2]+" is valid until "+new Date(c.validTo).toISOString().slice(0,10)+". A running reader picks it up within the hour.")' "$CERT_DIR/$name.crt" "$name"
}

stop() {
  describe >/dev/null; local state=$?
  case $state in
    0) kill "$(listener)" 2>/dev/null; sleep 0.3; if [[ -n "$SOCKET" ]]; then echo "Stopped the reader server on the socket $SOCKET."; else echo "Stopped the reader server on port $PORT."; fi ;;
    1) if [[ -n "$SOCKET" ]]; then echo "Nothing serves the socket $SOCKET."; else echo "Nothing listens on port $PORT."; fi ;;
    *) describe; echo "Not stopping it."; return 1 ;;
  esac
}

# The tailnet address is opt-in, and needs Tailscale up and a passcode set: otherwise it is not served, with the reason. Sets tailnet_args (server.js's options,
# empty for none), ip, https_name, tailnet_note and https_note from TAILNET and HTTPS.
phone_args() {
  tailnet_args=(); tailnet_note=""; ip=""; https_note=""; https_name=""
  if [[ "$TAILNET" == 1 ]]; then
    if ! ip="$(tailnet_ip)"; then tailnet_note="Tailnet address not served: Tailscale is not running or gave no IPv4 address."
    elif [[ ! -s "$PASSCODE_FILE" ]]; then tailnet_note="Tailnet address not served: no passcode is set. Set one with: $PASSCODE_HOW"
    else tailnet_args=(--tailnet-ip "$ip" --passcode-file "$PASSCODE_FILE"); fi
  fi
  # HTTPS beside it: the machine's name and certificate from Tailscale, or one line saying why not.
  if [[ "$HTTPS" == 1 && ${#tailnet_args[@]} -gt 0 ]]; then
    if ! https_name="$(tailnet_dns_name)"; then https_note="HTTPS address not served: this machine has no Tailscale name (MagicDNS is off)."
    elif https_note="$(get_cert "$https_name")"; then
      https_note=""
      tailnet_args+=(--https-host "$https_name" --https-port "$HTTPS_PORT" --cert-file "$CERT_DIR/$https_name.crt" --key-file "$CERT_DIR/$https_name.key")
    else https_note="HTTPS address not served: $https_note"; fi
  elif [[ "$HTTPS" == 1 ]]; then https_note="HTTPS address not served: it needs the tailnet address first (see above)."; fi
  # A node serves its phone over HTTPS only (server.js), so without a certificate it is given no phone address at all.
  [[ -n "$SOCKET" && -n "$https_note" ]] && tailnet_args=()
  return 0
}

# After a start: waits for the phone's listeners and says what is served, from what phone_args set.
phone_report() {
  if [[ ${#tailnet_args[@]} -gt 0 ]]; then
    if [[ -z "$SOCKET" ]]; then
      for _ in 1 2 3 4 5 6 7 8 9 10; do tailnet_served >/dev/null && break; sleep 0.3; done
      if tailnet_served >/dev/null; then echo "Tailnet address served: http://$ip:$PORT (passcode required)"
      else echo "Tailnet address not served: $ip:$PORT could not be bound. See the log."; fi
    fi
    if [[ -n "$https_name" && -z "$https_note" ]]; then
      for _ in 1 2 3 4 5 6 7 8 9 10; do tailnet_listening "$(listener)" "$HTTPS_PORT" >/dev/null && break; sleep 0.3; done
      if tailnet_listening "$(listener)" "$HTTPS_PORT" >/dev/null; then echo "HTTPS address served: https://$https_name:$HTTPS_PORT (passcode required)"
      else https_note="HTTPS address not served: $(grep 'Tailnet HTTPS: not served' "$LOG_PATH" | tail -1 | sed 's/.*not served, //')"; fi
    fi
  elif [[ -n "$tailnet_note" ]]; then echo "$tailnet_note"; fi
  [[ -n "$https_note" ]] && echo "$https_note"
  return 0
}

# The reader on an owner-only unix socket (--socket, or any shared machine): no TCP port, and no tailnet address unless the phone is switched on; the switches that need the reader store off.
start_socket() {
  describe >/dev/null; local state=$?
  case $state in
    0) echo "Reader server already running on the socket $SOCKET (http://localhost:$PORT in the browser's address)"
       if [[ "$TAILNET" == 1 ]] && ! tailnet_served >/dev/null; then echo "It is not serving the phone address. To add it: $CERT_RETRY"; fi
       return 0 ;;
    2|3) describe; echo "Stop that one first, or give this one another socket with --socket."; return 1 ;;
  esac
  if ! command -v node &>/dev/null; then echo "Node.js not found."; return 1; fi
  mkdir -p "$HERE/out" && chmod 700 "$HERE/out"
  [[ -f "$LOG_PATH" ]] && chmod 600 "$LOG_PATH"
  local k e
  for k in "${BOOL_KEYS[@]}"; do e="EFF_$k"; if [[ "${!e}" == 1 ]]; then export "$k=1"; else unset "$k"; fi; done
  # The reader store is not on a socket node: nothing here may reach for it, whatever the environment of the shell that started this holds.
  unset CONN_READER_STORE_RECORDER CONN_READER_STORE_API CONN_READER_STORE_API_COMPAT CONN_READER_STORE_DIR
  phone_args
  if [[ -n "$EFF_PHONE_ROOTS" ]]; then export CONN_READER_PHONE_ROOTS="$EFF_PHONE_ROOTS"; else unset CONN_READER_PHONE_ROOTS; fi
  ( cd "$REPO_ROOT" || exit 1; umask 077; nohup node "$HERE/server.js" --port "$PORT" --root "$REPO_ROOT" --socket "$SOCKET" ${PEER_SOCKET:+--peer-socket "$PEER_SOCKET"} ${tailnet_args[@]+"${tailnet_args[@]}"} >> "$LOG_PATH" 2>&1 < /dev/null & )
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    sleep 0.3
    if [[ "$(served_copy)" == "$COPY" ]]; then
      echo "Reader server started on the socket $SOCKET (http://localhost:$PORT in the browser's address)"
      save_settings || echo "Could not keep the settings in $SETTINGS_FILE."
      [[ -n "$LIMIT_NOTE" ]] && echo "$LIMIT_NOTE"
      phone_report
      echo "Log: $LOG_PATH"
      return 0
    fi
  done
  echo "The reader server did not start. Log: $LOG_PATH"
  tail -n 3 "$LOG_PATH" 2>/dev/null
  return 1
}

start() {
  if [[ -n "$SOCKET" ]]; then start_socket; return; fi
  describe >/dev/null; local state=$?
  case $state in
    0) echo "Reader server already running on port $PORT: http://localhost:$PORT"
       if [[ "$TAILNET" == 1 ]] && ! tailnet_served >/dev/null; then echo "It is not serving the tailnet address. To add it: bash $0 restart --tailnet"; fi
       return 0 ;;
    2|3) describe; echo "Pick another port with --port or CONN_READER_PORT."; return 1 ;;
  esac
  if ! command -v node &>/dev/null; then echo "Node.js not found. Run: bash setup/check.sh"; return 1; fi
  # out/ holds private transcript text, so it and the server's log are the owner's alone, like Claude's logs.
  mkdir -p "$HERE/out" && chmod 700 "$HERE/out"
  [[ -f "$LOG_PATH" ]] && chmod 600 "$LOG_PATH"
  phone_args
  # The switches reach the server (and the worker it starts) through its environment: on is 1, off is unset.
  local k e
  for k in "${BOOL_KEYS[@]}"; do e="EFF_$k"; if [[ "${!e}" == 1 ]]; then export "$k=1"; else unset "$k"; fi; done
  if [[ -n "$EFF_RECORDER" ]]; then export CONN_READER_STORE_RECORDER="$EFF_RECORDER"; else unset CONN_READER_STORE_RECORDER; fi
  if [[ -n "$EFF_PHONE_ROOTS" ]]; then export CONN_READER_PHONE_ROOTS="$EFF_PHONE_ROOTS"; else unset CONN_READER_PHONE_ROOTS; fi
  # node alone goes to the background (not a "cd && node" list, whose subshell would keep this script's output open).
  ( cd "$REPO_ROOT" || exit 1; umask 077; nohup node "$HERE/server.js" --port "$PORT" --root "$REPO_ROOT" ${PEER_SOCKET:+--peer-socket "$PEER_SOCKET"} ${tailnet_args[@]+"${tailnet_args[@]}"} >> "$LOG_PATH" 2>&1 < /dev/null & )
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    sleep 0.3
    if [[ "$(served_copy)" == "$COPY" ]]; then
      echo "Reader server started: http://localhost:$PORT"
      save_settings || echo "Could not keep the settings in $SETTINGS_FILE."
      [[ -n "$RECORDER_NOTE" ]] && echo "$RECORDER_NOTE"
      phone_report
      echo "Log: $LOG_PATH"
      return 0
    fi
  done
  echo "The reader server did not start. Log: $LOG_PATH"
  return 1
}

passcode() {
  if ! command -v node &>/dev/null; then echo "Node.js not found. Run: bash setup/check.sh"; return 1; fi
  if [[ "$TIER" == shared ]]; then ( umask 077; mkdir -p "$(dirname "$PASSCODE_FILE")" ) && chmod 700 "$NODE_DIR" "$(dirname "$PASSCODE_FILE")" || { echo "The folder for the passcode could not be made private: $(dirname "$PASSCODE_FILE")"; return 1; }
  else mkdir -p "$(dirname "$PASSCODE_FILE")" && chmod 700 "$HERE/out" 2>/dev/null; fi
  ( umask 077; node "$HERE/passcode.js" "$PASSCODE_FILE" ) || return $?
  local retry="bash $0 restart --tailnet"; [[ "$TIER" == shared ]] && retry="bash setup/node/node.sh restart"
  echo "Devices signed in under an earlier passcode are signed out. If the phone address is not served yet: $retry"
}

# ---- Settings for this run: the kept ones, then the environment, then the flags ----
resolve_settings                                                    # (first without the kept file: adopt_running needs HTTPS_PORT)
[[ "$COMMAND" == restart ]] && adopt_running
load_saved
resolve_settings
if [[ ! "$HTTPS_PORT" =~ ^[0-9]{2,5}$ ]] || (( HTTPS_PORT < 1024 || HTTPS_PORT > 65535 )) || [[ "$HTTPS_PORT" == "$PORT" || "$HTTPS_PORT" == "8765" || "$HTTPS_PORT" == "8766" || "$HTTPS_PORT" == "8767" ]]; then
  echo "Invalid HTTPS port: $HTTPS_PORT (1024 to 65535, not the reader's own port or 8765/8766/8767)"
  exit 2
fi

# A socket node serves what only its owner reaches, so what is limited here is told in one line and never silently ignored.
LIMIT_NOTE=""
# Was it turned off for this start: by the flag <$1>, or, with no flag, by the variable <$2>?
said_off() { local value="${1:-${!2:-}}"; [[ -n "$value" && "$(bool_of "$value")" == 0 ]]; }
socket_limits() {
  [[ -n "$SOCKET" ]] || return 0
  local k e wanted=""
  if [[ "$PHONE" != 1 && ( "$COMMAND" == start || "$COMMAND" == restart ) ]]; then
    if [[ "$FLAG_TAILNET" == 1 || "$FLAG_HTTPS" == 1 || "$(bool_of "${CONN_READER_TAILNET:-}")" == 1 || "$(bool_of "${CONN_READER_TAILNET_HTTPS:-}")" == 1 ]]; then
      echo "A reader on a socket serves no tailnet address: the owner reaches it through an SSH forward (setup/node/README.md). Leave out --tailnet and --tailnet-https."
      exit 2
    fi
  fi
  # The phone address of a socket node follows the phone switch alone, never a kept setting. It is HTTPS only, so turning either one off (a flag, or a variable
  # set to 0) leaves the phone off for this start.
  TAILNET=0; HTTPS=0
  if [[ "$PHONE" == 1 ]] && ! said_off "$FLAG_TAILNET" CONN_READER_TAILNET && ! said_off "$FLAG_HTTPS" CONN_READER_TAILNET_HTTPS; then TAILNET=1; HTTPS=1; fi
  for k in CONN_READER_BOARD CONN_READER_BOARD_SEND CONN_READER_BOARD_MARKS CONN_READER_BOARD_ANSWER CONN_READER_BOARD_REVIEW CONN_READER_BOARD_TAILNET CONN_READER_PERMISSIONS CONN_READER_PERMISSIONS_DENY_CONTINUES; do
    e="EFF_$k"
    if [[ "${!e}" == 1 ]]; then wanted="$wanted ${k#CONN_READER_}"; fi
    printf -v "$e" '%s' 0
  done
  if [[ -n "$EFF_RECORDER" ]]; then wanted="$wanted STORE_RECORDER"; fi
  EFF_RECORDER=""; RECORDER_NOTE=""
  # The route for Conn is on unless CONN_READER_CONN_ROUTE=0 (server.js), so only a start that asked for it by name is told; server.js leaves it off on a socket whatever is asked.
  if [[ -n "${CONN_READER_CONN_ROUTE:-}" && "${CONN_READER_CONN_ROUTE}" != 0 ]]; then wanted="$wanted CONN_ROUTE"; fi
  [[ -n "$wanted" ]] && LIMIT_NOTE="Left off on a socket node (it reads no reader store and holds no key file for Conn; Claude's asks have their own switch there, node.sh asks):${wanted}."
  return 0
}
socket_limits

case "$COMMAND" in
  passcode|cert)
    if [[ -n "$SOCKET" && "$PHONE" != 1 ]]; then echo "A reader on a socket has no phone address, so it has no passcode or certificate (setup/node/README.md)."; exit 2; fi
    "$COMMAND" ;;
  start) start ;;
  stop) stop ;;
  restart) stop && start ;;
  status) describe show ;;
esac
