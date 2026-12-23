"""Test support: stand-ins for the two serve scripts of the Conn repo.

Used by test-workspace-organizer.py and test-archive-all-cli.py, which run as scripts from this folder. The stand-ins
answer `status` with the real scripts' exit codes and lines and `start` opens a real listener on the port, so a server
"runs" exactly when its port accepts connections. Nothing here touches a real server or a port nobody asked for.
"""
import json
import os
import socket
import subprocess
import sys
import time
from pathlib import Path

# Stand-ins for the two serve scripts (setup/transcript-reader/serve.sh and setup/organizer-serve.sh): they answer
# `status` with the real scripts' exit codes and lines, and `start` opens a real listener on the port, so "running" is a
# port that really accepts connections. $FAKE_SERVE_DIR holds their state and the log of every start.
FAKE_SERVE = r'''
import json, os, socket, subprocess, sys, time

kind, args = sys.argv[1], sys.argv[2:]
base = os.environ["FAKE_SERVE_DIR"]
state_file = os.path.join(base, "state.json")
state = json.load(open(state_file)) if os.path.exists(state_file) else {}
port = int(args[args.index("--port") + 1]) if "--port" in args else (8768 if kind == "reader" else 8767)
def save():
    json.dump(state, open(state_file + ".tmp", "w"))
    os.replace(state_file + ".tmp", state_file)  # whole or not at all: a test reads this file while a stand-in writes it
def listening():
    try:
        socket.create_connection(("127.0.0.1", port), timeout=1).close()
        return True
    except OSError:
        return False
mine = state.get(f"{kind}:{port}")
def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False
if mine and not alive(mine["pid"]):
    mine = None  # its process is gone: whatever listens on the port now is somebody else
if args[:1] == ["status"]:
    if not listening():
        print(f"Nothing listens on port {port}.")
        sys.exit(1)
    if not mine:
        if kind == "reader":
            print(f"Port {port} is used by another server (pid 1), not a transcript reader.")
            sys.exit(3)
        print(f"Port {port} is used by a different server.")
        sys.exit(1)
    print(f"Port {port} serves this copy of the repo (/stand-in), pid {mine['pid']}." if kind == "reader" else f"The Conn Herdr organizer server runs on port {port} (http://localhost:{port}).")
    print(f"Tailnet address served: http://100.64.0.1:{port} (passcode required)." if mine["tailnet"] else "Tailnet address not served (loopback only).")
    if kind == "reader" and mine["https"]:
        print("HTTPS address served: https://stand-in.example.ts.net:8443 (passcode required).")
    sys.exit(0)
# anything else is a start (the reader says `start`, the organizer starts by default)
state.setdefault("starts", []).append({"kind": kind, "args": args, "herdr_variables": sorted(k for k in os.environ if k.startswith("HERDR_")), "in_use": listening()})
if state.get("fail_" + kind):
    save()
    print("The server did not start.")
    sys.exit(1)
if listening():
    save()
    print(f"Server already running on port {port}")
    sys.exit(0)
child = subprocess.Popen([sys.executable, "-c", "import socket,sys\ns=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind(('127.0.0.1',int(sys.argv[1])));s.listen(8)\nwhile True: s.accept()[0].close()", str(port)], start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(50):
    if listening():
        break
    time.sleep(0.1)
state[f"{kind}:{port}"] = {"pid": child.pid, "tailnet": "--tailnet" in args or "--tailnet-https" in args, "https": "--tailnet-https" in args}
save()
print(f"Server started at http://localhost:{port}")
'''


# A stand-in for the reader store's ingest service (setup/transcript-reader/store/reader_store.py): `run` takes the exclusive lock on
# <store>/ingest.lock the way the real single-writer rule does, writes its pid there, and keeps a heartbeat row (status starting, ok,
# then stopped on SIGTERM) in <store>/reader-store.sqlite. Every start is logged in $FAKE_SERVE_DIR/store-starts.log, outside the
# store. Files in $FAKE_SERVE_DIR switch behaviour: store-fail (exit 3 at once), store-slow (seconds before the first heartbeat).
FAKE_STORE = r'''#!/usr/bin/env python3
import fcntl, json, os, signal, sqlite3, sys, time

args = sys.argv[1:]
folder, base = os.environ["CONN_READER_STORE_DIR"], os.environ["FAKE_SERVE_DIR"]
with open(os.path.join(base, "store-starts.log"), "a") as log:
    log.write(json.dumps({"args": args, "cwd": os.getcwd(), "store": folder, "nice": os.nice(0), "sid": os.getsid(0),
                          "herdr_variables": sorted(k for k in os.environ if k.startswith("HERDR_")), "stdin_is_tty": os.isatty(0)}) + "\n")
if args != ["run"]:
    sys.exit(2)
if os.path.exists(os.path.join(base, "store-fail")):
    sys.stderr.write("stand-in store: cannot start (as told)\n")
    sys.exit(3)
os.makedirs(folder, mode=0o700, exist_ok=True)
fd = os.open(os.path.join(folder, "ingest.lock"), os.O_RDWR | os.O_CREAT, 0o600)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    sys.stderr.write("stand-in store: another ingest holds the lock\n")
    sys.exit(4)
os.ftruncate(fd, 0)
os.write(fd, f"{os.getpid()}\n".encode())
with open(os.path.join(base, "store-pids.log"), "a") as pids:
    pids.write(f"{os.getpid()}\n")
stop = []
signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
slow = os.path.join(base, "store-slow")
if os.path.exists(slow):
    end = time.time() + float(open(slow).read())
    while time.time() < end and not stop:
        time.sleep(0.1)
db = sqlite3.connect(os.path.join(folder, "reader-store.sqlite"), isolation_level=None)
db.execute("PRAGMA journal_mode = WAL")
db.execute("CREATE TABLE IF NOT EXISTS ingest_heartbeat (id INTEGER PRIMARY KEY CHECK (id = 1), at REAL NOT NULL, pid INTEGER, status TEXT NOT NULL DEFAULT 'ok')")
def beat(status):
    db.execute("INSERT INTO ingest_heartbeat(id, at, pid, status) VALUES (1, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET at = excluded.at, pid = excluded.pid, status = excluded.status", (time.time(), os.getpid(), status))
beat("starting")
while not stop:
    beat("ok")
    time.sleep(0.3)
beat("stopped")
'''


class StandInServers:
    """A stand-in repo holding both serve scripts, with its state folder. Close it to stop every listener it started."""

    def __init__(self, root, repo=None):
        """`root` holds the state; the scripts go into `repo` (a copy of the organizer script finds them there), else a repo of their own."""
        self.root = Path(repo) if repo else Path(root) / "stand-in-repo"
        self.state_dir = Path(root) / "stand-in-state"
        self.state_dir.mkdir(parents=True, exist_ok=True)
        (self.root / "setup" / "transcript-reader").mkdir(parents=True, exist_ok=True)
        (self.root / "setup" / "fake_serve.py").write_text(FAKE_SERVE)
        for relative, kind, prefix in (
            ("setup/transcript-reader/serve.sh", "reader", "../"),
            ("setup/organizer-serve.sh", "organizer", ""),
        ):
            (self.root / relative).write_text(
                f'#!/bin/bash\nexec python3 "$(dirname "${{BASH_SOURCE[0]}}")/{prefix}fake_serve.py" {kind} "$@"\n'
            )
        store_script = self.root / "setup" / "transcript-reader" / "store" / "reader_store.py"
        store_script.parent.mkdir(parents=True, exist_ok=True)
        store_script.write_text(FAKE_STORE)
        self.store = Path(root) / "stand-in-store"
        self.environment = {"FAKE_SERVE_DIR": str(self.state_dir)}

    def script(self, kind):
        return self.root / ("setup/transcript-reader/serve.sh" if kind == "reader" else "setup/organizer-serve.sh")

    def run(self, kind, *arguments):
        return subprocess.run(
            ["bash", str(self.script(kind)), *arguments],
            capture_output=True,
            text=True,
            env={**os.environ, **self.environment},
        )

    def state(self):
        path = self.state_dir / "state.json"
        return json.loads(path.read_text()) if path.exists() else {}

    def set_state(self, **values):
        state = self.state()
        state.update(values)
        (self.state_dir / "state.json").write_text(json.dumps(state))

    def starts(self):
        return self.state().get("starts", [])

    def store_starts(self):
        """Every start of the stand-in store service, one dict each (what it was started with)."""
        path = self.state_dir / "store-starts.log"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def start_store(self, folder=None):
        """Start the stand-in store service by hand, as a person would: a process of its own, detached."""
        return subprocess.Popen(
            [sys.executable, str(self.root / "setup" / "transcript-reader" / "store" / "reader_store.py"), "run"],
            env={**os.environ, **self.environment, "CONN_READER_STORE_DIR": str(folder or self.store)},
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
        )

    def store_pids(self):
        path = self.state_dir / "store-pids.log"
        return [int(line) for line in path.read_text().split()] if path.exists() else []

    def stop_store(self):
        """The computer restarts: every stand-in store service is gone (SIGTERM, then wait for the process to end)."""
        for pid in self.store_pids():
            # Only a process that is still this stand-in (a pid can be given out again after it ends).
            command = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True).stdout
            if str(self.root) not in command:
                continue
            try:
                os.kill(pid, 15)
            except ProcessLookupError:
                continue
            for _ in range(100):
                # A process of ours that has ended but is not yet waited for is a zombie: gone for this purpose.
                stat = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True).stdout.strip()
                if not stat or stat.startswith("Z"):
                    break
                time.sleep(0.1)

    def stop(self, kind, port):
        """The computer restarts: the server's process is gone."""
        pid = self.state().get(f"{kind}:{port}", {}).get("pid")
        if pid:
            try:
                os.kill(pid, 15)
            except ProcessLookupError:
                pass
            for _ in range(50):
                try:
                    os.kill(pid, 0)
                except OSError:
                    break
                time.sleep(0.1)

    def close(self):
        self.stop_store()
        for value in self.state().values():
            if isinstance(value, dict) and "pid" in value:
                try:
                    os.kill(value["pid"], 15)
                except ProcessLookupError:
                    pass


def port_listening(port):
    try:
        socket.create_connection(("127.0.0.1", port), timeout=1).close()
        return True
    except OSError:
        return False


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]
