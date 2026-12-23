#!/bin/bash
# Shared by setup/serve.sh, setup/transcript-reader/serve.sh and setup/organizer-serve.sh (source it): finding this machine's
# Tailscale address, name and certificate and telling whether a running server listens on the address. Defines functions only.

# The tailscale command, on PATH or inside the Mac app.
tailscale_bin() {
  local bin
  bin="$(command -v tailscale || true)"
  [[ -z "$bin" && -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]] && bin=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  [[ -n "$bin" ]] && echo "$bin"
}

# This Mac's Tailscale IPv4 address, when Tailscale is up and gives one in its 100.64.0.0/10 range.
tailnet_ip() {
  local bin ip
  bin="$(tailscale_bin)" || return 1
  ip="$("$bin" ip -4 2>/dev/null | head -1)"
  [[ "$ip" =~ ^100\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$ ]] && (( BASH_REMATCH[1] >= 64 && BASH_REMATCH[1] <= 127 )) || return 1
  echo "$ip"
}

# The Tailscale address the process <pid> listens on at <port>, if any (read from the process itself).
tailnet_listening() {
  local pid="$1" port="$2"
  [[ -n "$pid" ]] || return 1
  lsof -nP -a -p "$pid" -iTCP:"$port" -sTCP:LISTEN -Fn 2>/dev/null | sed -n "s/^n\(100\.[0-9.]*\):$port\$/\1/p" | head -1 | grep .
}

# This machine's name on the tailnet, <machine>.<tailnet>.ts.net, as Tailscale itself reports it (Self.DNSName of
# `tailscale status --json`), never typed in anywhere: renaming the machine in Tailscale changes it.
tailnet_dns_name() {
  local bin name
  bin="$(tailscale_bin)" || return 1
  name="$("$bin" status --json 2>/dev/null | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(String((JSON.parse(s).Self||{}).DNSName||"").replace(/\.$/,""))}catch(e){}})' 2>/dev/null)"
  [[ "$name" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] || return 1
  echo "$name"
}

# Fetches or renews the Tailscale certificate for <name> into $CERT_DIR (owner-only; the caller sets it, and CERT_RETRY). Prints nothing on success;
# on failure one plain reason, returned as status 1. Never changes anything else in Tailscale.
get_cert() {
  local name="$1" bin out
  bin="$(tailscale_bin)" || { echo "Tailscale is not installed."; return 1; }
  ( umask 077; mkdir -p "$CERT_DIR" ) && chmod 700 "$CERT_DIR"
  if ! out="$( umask 077; "$bin" cert --cert-file "$CERT_DIR/$name.crt" --key-file "$CERT_DIR/$name.key" "$name" 2>&1 )"; then
    case "$out" in
      # Linux gives the certificate to root, or to the account Tailscale was told may ask.
      *[Aa]ccess\ denied*|*[Pp]ermission\ denied*)
        echo "Tailscale refused this account the certificate. Run once: sudo tailscale set --operator=$(id -un), then: $CERT_RETRY" ;;
      *[Hh][Tt][Tt][Pp][Ss]*|*[Cc]ert*|*TLS*)
        echo "HTTPS certificates are not turned on for this tailnet (or Tailscale refused one for $name). Turn on HTTPS Certificates in the Tailscale admin console (DNS page), then run: $CERT_RETRY" ;;
      *) echo "Could not get a Tailscale certificate: $(printf %s "$out" | tail -1 | cut -c1-160)" ;;
    esac
    return 1
  fi
  chmod 600 "$CERT_DIR/$name.key" "$CERT_DIR/$name.crt" 2>/dev/null
  return 0
}
