#!/usr/bin/env python3
"""A stand-in for `ssh`, for Conn's remote tunnel (multi-machine slice H1). It never speaks to a network.

Conn's tunnel supervisor starts this in place of /usr/bin/ssh (`CONN_REMOTE_SSH` for a scripted launch, a parameter in the tests). It accepts exactly the three command lines Conn
builds and exits 255 with "bad option" on anything else, so a drift in the argument builder shows up here:

  tunnel     -N -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no -o ForwardX11=no -o ExitOnForwardFailure=yes
             -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o ConnectTimeout=8 -o StreamLocalBindUnlink=yes
             -o ControlMaster=no -o ControlPath=none -o ControlPersist=no -o PermitLocalCommand=no -L LOCAL:FAR ALIAS
  discovery  -T <the same -o options> ALIAS HERDR session list --json
  config     -G <the same -o options> ALIAS

The config question is answered like `ssh -G` with a made-up user, port and host name: the word in the file FAKE_SSH_HOSTNAME_FILE names (so a test can change it while a tunnel runs), else FAKE_SSH_HOSTNAME, else `standin.invalid`. No mode below applies to it, because
the real `ssh -G` connects to nothing, and it does not write FAKE_SSH_ARGV_FILE.

The tunnel binds the unix socket LOCAL (unlinking a stale one first, as StreamLocalBindUnlink=yes does) and relays each accepted connection to the unix socket FAR on this Mac. When FAR
cannot be connected it closes the connection at once and says "channel N: open failed: connect failed: No such file or directory" on stderr, as OpenSSH does. SIGTERM removes the
socket and exits; SIGKILL leaves the socket behind (the stale-socket case).

The discovery answer is made up from the folder FAKE_SSH_FAR_DIR (`<dir>/<session>/herdr.sock`; a session is "running" when its socket accepts a connection).

Switches, read at every start (a word in the file named by FAKE_SSH_MODE_FILE if it exists, else FAKE_SSH_MODE, else "ok"):
  ok          relay
  permission  print "Permission denied (publickey,password)." and exit 255
  hostkey     print the strict-checking host key message and exit 255
  nobind      start, say nothing, never bind a socket, and stay alive until signalled
  unknown     print a line no pattern knows and exit 255

FAKE_SSH_ARGV_FILE, when set, receives the arguments as JSON (so a test can compare them with the builder's list). It reads nothing under ~/.ssh and holds no credential.
"""
import json
import os
import signal
import socket
import sys
import threading

OPTIONS = [
    "BatchMode=yes", "StrictHostKeyChecking=yes", "ForwardAgent=no", "ForwardX11=no", "ExitOnForwardFailure=yes",
    "ServerAliveInterval=10", "ServerAliveCountMax=3", "ConnectTimeout=8", "StreamLocalBindUnlink=yes",
    "ControlMaster=no", "ControlPath=none", "ControlPersist=no", "PermitLocalCommand=no",
]
OPTION_ARGS = [x for o in OPTIONS for x in ("-o", o)]
MAX_PATH = 100


def die(message, code=255):
    sys.stderr.write(message + "\n")
    sys.stderr.flush()
    sys.exit(code)


def parse(argv):
    """Returns ("tunnel", local, far, alias), ("discovery", alias, herdr) or ("config", alias); dies on anything else."""
    if argv[:1] == ["-G"] and argv[1:1 + len(OPTION_ARGS)] == OPTION_ARGS:
        rest = argv[1 + len(OPTION_ARGS):]
        if len(rest) == 1 and not rest[0].startswith("-"):
            return ("config", rest[0])
    if argv[:2] == ["-N", "-T"] and argv[2:2 + len(OPTION_ARGS)] == OPTION_ARGS:
        rest = argv[2 + len(OPTION_ARGS):]
        if len(rest) == 3 and rest[0] == "-L":
            spec, alias = rest[1], rest[2]
            if spec.count(":") == 1 and not alias.startswith("-") and not alias.startswith("/"):
                local, far = spec.split(":")
                if local.startswith("/") and far.startswith("/") and len(local.encode()) <= MAX_PATH:
                    return ("tunnel", local, far, alias)
        die("ssh: bad option in the tunnel command line: " + " ".join(argv))
    if argv[:1] == ["-T"] and argv[1:1 + len(OPTION_ARGS)] == OPTION_ARGS:
        rest = argv[1 + len(OPTION_ARGS):]
        if len(rest) == 5 and rest[2:] == ["session", "list", "--json"] and not rest[0].startswith("-"):
            return ("discovery", rest[0], rest[1])
    die("ssh: bad option: " + " ".join(argv))


def mode():
    path = os.environ.get("FAKE_SSH_MODE_FILE")
    if path and os.path.exists(path):
        with open(path) as f:
            word = f.read().strip()
        if word:
            return word
    return os.environ.get("FAKE_SSH_MODE", "ok")


def failure_for(m):
    if m == "permission":
        die("user@host: Permission denied (publickey,password).")
    if m == "hostkey":
        die("No ED25519 host key is known for host and you have requested strict checking.\nHost key verification failed.")
    if m == "unknown":
        die("ssh: something went wrong that no pattern knows")


def config_dump():
    host = os.environ.get("FAKE_SSH_HOSTNAME") or "standin.invalid"
    path = os.environ.get("FAKE_SSH_HOSTNAME_FILE")
    if path and os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            host = f.read().strip() or host
    sys.stdout.write("user standin\nhostname %s\nport 22\n" % host)
    sys.stdout.flush()


def discovery():
    far_dir = os.environ.get("FAKE_SSH_FAR_DIR", "")
    rows = [{"name": "default", "default": True, "running": False, "session_dir": far_dir, "socket_path": far_dir + "/herdr.sock"}]
    try:
        names = sorted(os.listdir(far_dir))
    except OSError:
        names = []
    for name in names:
        sock = "%s/%s/herdr.sock" % (far_dir, name)
        if not os.path.exists(sock):
            continue
        running = False
        probe = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            probe.connect(sock)
            running = True
        except OSError:
            pass
        finally:
            probe.close()
        rows.append({"name": name, "default": False, "running": running, "session_dir": "%s/%s" % (far_dir, name), "socket_path": sock})
    sys.stdout.write(json.dumps({"result": {"type": "session_list", "sessions": rows}}) + "\n")
    sys.stdout.flush()


def pipe(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def relay(local, far):
    if os.path.exists(local):
        os.unlink(local)          # StreamLocalBindUnlink=yes
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(local)
    os.chmod(local, 0o600)
    server.listen(16)

    def cleanup(*_):
        try:
            os.unlink(local)
        except OSError:
            pass
        os._exit(0)

    signal.signal(signal.SIGTERM, cleanup)
    signal.signal(signal.SIGINT, cleanup)
    channel = 0
    while True:
        client, _ = server.accept()
        channel += 1
        upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            upstream.connect(far)
        except OSError:
            sys.stderr.write("channel %d: open failed: connect failed: No such file or directory\n" % channel)
            sys.stderr.flush()
            client.close()
            upstream.close()
            continue
        threading.Thread(target=pipe, args=(client, upstream), daemon=True).start()
        threading.Thread(target=pipe, args=(upstream, client), daemon=True).start()


def main():
    argv = sys.argv[1:]
    parsed = parse(argv)
    if parsed[0] == "config":
        config_dump()
        return
    path = os.environ.get("FAKE_SSH_ARGV_FILE")
    if path:
        with open(path, "w") as f:
            json.dump(argv, f)
    m = mode()
    failure_for(m)
    if parsed[0] == "discovery":
        discovery()
        return
    _, local, far, _alias = parsed
    if m == "nobind":
        signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
        while True:
            signal.pause()
    relay(local, far)


if __name__ == "__main__":
    main()
