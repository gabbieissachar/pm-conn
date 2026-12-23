"""Herdr, as the store sees it: read-only inventory commands, and the `events.subscribe` stream.

Reads use the same commands the reader's builder uses (`session list`, `pane list`, `tab list`, `pane process-info`): nothing here
sends a key or a prompt to a pane, starts or stops a session, or changes Herdr in any way. The subscription is one unix-socket
connection per running Herdr session that asks Herdr to tell us when a pane is created, closed, updated, exits or has its agent
detected (`pane.created`, `pane.closed`, `pane.updated`, `pane.exited`, `pane.agent_detected`, `pane.moved`); the stream is only a
hint that something changed, and what a pane runs is always read again from the inventory (a reconcile read).

Wire shape (Herdr protocol 22, probed read-only on this machine): a request is one JSON line
  {"id": "...", "method": "events.subscribe", "params": {"subscriptions": [{"type": "pane.closed"}, ...]}}
and the first reply is {"id": "...", "result": {"type": "subscription_started"}}. Events follow as JSON lines
  {"event": "<kind>", "data": {"type": "<kind>", ...}}   (the schema's EventEnvelope).
Herdr's schema names no loss message. The plan's `events_lost` is handled three ways: an explicit {"event": "events_lost"} line (should
a Herdr ever send one), the connection ending or failing, and a quiet stream that fails a ping; each makes the identity engine read
the whole inventory again, so a missed event is never a silent one.
"""

from __future__ import annotations

import json
import os
import queue
import socket
import subprocess
import threading
import time
from dataclasses import dataclass, field

from . import identity

SUBSCRIBE_KINDS = ("pane.created", "pane.closed", "pane.updated", "pane.exited", "pane.agent_detected", "pane.moved")


class HerdrClient:
    """Read-only calls to a Herdr (`bin` is the executable; a test points it at a fake)."""

    def __init__(self, bin: str = "herdr", env: dict | None = None, timeout: float = 10.0):
        self.bin = bin
        self.env = env
        self.timeout = timeout

    def call(self, *argv):
        try:
            env = {k: v for k, v in (self.env if self.env is not None else os.environ).items() if k != "HOSTED_READER_PASSPHRASE"}
            done = subprocess.run([self.bin, *argv], capture_output=True, text=True, timeout=self.timeout, env=env)
            return json.loads(done.stdout) if done.returncode == 0 else None
        except (OSError, subprocess.SubprocessError, json.JSONDecodeError):
            return None

    def sessions(self) -> list[dict] | None:
        """Every running, named Herdr session, each with its `life` (the session folder's inode: a deleted and recreated session of the
        same name has a new one). None when Herdr cannot be asked at all."""
        listing = self.call("session", "list", "--json")
        if listing is None:
            return None
        found = []
        for item in listing.get("sessions") or []:
            name = item.get("name") or ""
            if not item.get("running") or name.startswith("-"):
                continue
            found.append({**item, "life": life_of(item)})
        return found

    def panes(self, name: str) -> list[dict] | None:
        reply = self.call("--session", name, "pane", "list")
        return None if reply is None else (reply.get("result") or {}).get("panes") or []

    def tabs(self, name: str) -> list[dict]:
        reply = self.call("--session", name, "tab", "list")
        return ((reply or {}).get("result") or {}).get("tabs") or []

    def process_info(self, name: str, pane_id: str) -> dict | None:
        reply = self.call("--session", name, "pane", "process-info", "--pane", pane_id)
        return (((reply or {}).get("result") or {}).get("process_info")) if reply else None


def life_of(session: dict) -> str:
    try:
        return str(os.stat(session.get("session_dir") or "").st_ino)
    except (OSError, ValueError):
        return ""


class Subscription(threading.Thread):
    """One Herdr session's event stream, kept connected. Items go to <out>:
      ("event", name, life, kind, data)   a Herdr event
      ("lost",  name, life, reason)       events may have been missed (explicit message, disconnect, a failed ping): read the inventory
      ("started", name, life, None)       the subscription is live (also after every reconnect)
    """

    def __init__(self, name: str, life: str, socket_path: str, out: "queue.Queue", kinds=SUBSCRIBE_KINDS, *, backoff: float = 1.0,
                 max_backoff: float = 30.0, idle_ping: float = 120.0, connect=None):
        super().__init__(daemon=True, name=f"herdr-sub-{name}")
        self.session_name, self.life, self.socket_path, self.out, self.kinds = name, life, socket_path, out, kinds
        self.backoff, self.max_backoff, self.idle_ping = backoff, max_backoff, idle_ping
        self.connect = connect or self._connect
        self.stop_flag = threading.Event()
        self.sock = None

    def _connect(self):
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(10)
        sock.connect(self.socket_path)
        return sock

    def stop(self) -> None:
        self.stop_flag.set()
        sock = self.sock
        if sock is not None:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                sock.close()
            except OSError:
                pass

    def run(self) -> None:
        delay = self.backoff
        while not self.stop_flag.is_set():
            try:
                self.sock = sock = self.connect()
                request = {"id": f"rstore-{os.getpid()}", "method": "events.subscribe",
                           "params": {"subscriptions": [{"type": kind} for kind in self.kinds]}}
                sock.sendall((json.dumps(request) + "\n").encode())
                sock.settimeout(self.idle_ping)
                buffer = b""
                live = False
                while not self.stop_flag.is_set():
                    try:
                        chunk = sock.recv(65536)
                    except socket.timeout:
                        # A quiet stream proves nothing: ask Herdr something. A failed ping is a lost stream.
                        sock.sendall((json.dumps({"id": "ping", "method": "ping", "params": {}}) + "\n").encode())
                        continue
                    if not chunk:
                        break
                    buffer += chunk
                    while b"\n" in buffer:
                        line, buffer = buffer.split(b"\n", 1)
                        if not line.strip():
                            continue
                        try:
                            message = json.loads(line)
                        except json.JSONDecodeError:
                            continue
                        live = self._deliver(message, live)
                        delay = self.backoff
                if not self.stop_flag.is_set():
                    self.out.put(("lost", self.session_name, self.life, "disconnect"))
            except (OSError, socket.error) as error:
                if not self.stop_flag.is_set():
                    self.out.put(("lost", self.session_name, self.life, f"connect: {type(error).__name__}"))
            finally:
                try:
                    if self.sock:
                        self.sock.close()
                except OSError:
                    pass
            if self.stop_flag.wait(delay):
                return
            delay = min(self.max_backoff, delay * 2)

    def _deliver(self, message: dict, live: bool) -> bool:
        result = message.get("result")
        if isinstance(result, dict) and result.get("type") == "subscription_started":
            self.out.put(("started", self.session_name, self.life, None))
            return True
        kind = message.get("event") or (message.get("data") or {}).get("type") or message.get("type")
        if kind == "events_lost":
            self.out.put(("lost", self.session_name, self.life, "events_lost"))
            return live
        if isinstance(kind, str) and "error" not in message:
            data = message.get("data") if isinstance(message.get("data"), dict) else message
            self.out.put(("event", self.session_name, self.life, kind.replace("_", ".", 1) if "." not in kind else kind, data))
        return live


class Feed:
    """The subscriptions of every running Herdr session, one queue. `sync` starts a subscription for a new session (or a new life of
    one), and stops the one of a session that is no longer running."""

    def __init__(self, client: HerdrClient, *, subscription_factory=Subscription):
        self.client = client
        self.queue: "queue.Queue" = queue.Queue()
        self.subs: dict[str, Subscription] = {}
        self.factory = subscription_factory

    def sync(self, sessions: list[dict]) -> None:
        running = {s["name"]: s for s in sessions}
        for name, sub in list(self.subs.items()):
            if name not in running or running[name]["life"] != sub.life:
                sub.stop()
                del self.subs[name]
        for name, item in running.items():
            if name not in self.subs and item.get("socket_path"):
                sub = self.factory(name, item["life"], item["socket_path"], self.queue)
                self.subs[name] = sub
                sub.start()

    def drain(self, wait: float = 0.0, limit: int = 1000) -> list[tuple]:
        items: list[tuple] = []
        try:
            items.append(self.queue.get(timeout=wait) if wait > 0 else self.queue.get_nowait())
            while len(items) < limit:
                items.append(self.queue.get_nowait())
        except queue.Empty:
            pass
        return items

    def stop(self) -> None:
        for sub in self.subs.values():
            sub.stop()
        self.subs.clear()


# ------------------------------------------------------------------------------------------------------ reads done off the loop

@dataclass
class Inventory:
    """What one read of Herdr returned: the sessions, and for each what was asked about it. Applied later, on the loop, by `Identity.reconcile` and
    `process_dirty` through an `InventoryClient`; nothing in it is read again while it is applied."""

    kind: str                                   # reconcile | dirty | audit
    request: dict
    started: float
    finished: float = 0.0
    sessions: list[dict] | None = None          # None: Herdr could not be asked at all
    panes: dict[str, list[dict] | None] = field(default_factory=dict)
    tabs: dict[str, list[dict]] = field(default_factory=dict)
    info: dict[tuple[str, str], dict | None] = field(default_factory=dict)
    starts: dict[int, str | None] = field(default_factory=dict)   # when each foreground harness process started (the `ps` read `observe_pane` would make)
    complete: bool = True                       # False: the read ran out of its time and stopped; what it has is still true, it is only less
    unchanged: int = 0                          # panes a light read did not ask `process-info` about (see InventoryReader.read)

    @property
    def reached(self) -> bool:
        """Herdr answered the question that every read starts with. A read that did not reach it says nothing about the panes."""
        return self.sessions is not None

    @property
    def answered(self) -> bool:
        """Herdr told the store something about its panes: it answered `session list` and either runs no session at all or answered at least one `pane list`. A Herdr
        whose `session list` answers while every `pane list` fails (a wedged session server) reached but did not answer: the identity read age must not restart."""
        return self.sessions is not None and (not self.sessions or any(panes is not None for panes in self.panes.values()))


class InventoryClient:
    """The reads of a `HerdrClient`, answered from an `Inventory`. What the inventory does not hold reads as a failed read (None, or no tabs), which the
    identity code treats as "unknown", never as "gone"."""

    def __init__(self, inventory: Inventory):
        self.inventory = inventory

    def sessions(self) -> list[dict] | None:
        return self.inventory.sessions

    def panes(self, name: str) -> list[dict] | None:
        return self.inventory.panes.get(name)

    def tabs(self, name: str) -> list[dict]:
        return self.inventory.tabs.get(name, [])

    def process_info(self, name: str, pane_id: str) -> dict | None:
        return self.inventory.info.get((name, pane_id))


class InventoryReader:
    """Reads Herdr on a thread of its own, one request at a time, so the ingest loop never waits for it. Herdr is asked by running its command line, and a
    command line that cannot reach its socket waits for its whole timeout, once per call: a read of fifty panes could hold the loop for minutes. The loop
    starts a read (`start`), goes on with the logs, and takes the finished inventory (`take`) when it is there.

    A light read (a reconcile whose request has no `deep`) leaves a pane alone when `pane list` reports it exactly as the store holds it and its recorded foreground
    process is alive: one `process-info` is a process start, most of the daemon's Herdr cost, and an idle pane has nothing new to say. A deep read asks about every pane.

    A read stops asking when it has run for <deadline> seconds and says so (`complete` False). `busy_for` is how long the current read has run: a read that
    does not end shows as a number that keeps growing. With <inline> the read runs inside `start`, on the caller's thread, and `take` has it at once: the
    same steps in one thread, for a test or a command that wants them in order."""

    def __init__(self, client: HerdrClient, *, proc_start=identity.process_start, alive=identity.pid_alive, deadline: float = 30.0, inline: bool = False, clock=time.time):
        self.client, self.proc_start, self.alive, self.deadline, self.inline, self.clock = client, proc_start, alive, deadline, inline, clock
        self.lock = threading.Lock()
        self.thread: threading.Thread | None = None
        self.started_at = 0.0
        self.done: Inventory | None = None

    @property
    def busy(self) -> bool:
        with self.lock:
            return self.thread is not None

    def busy_for(self) -> float | None:
        with self.lock:
            return (self.clock() - self.started_at) if self.thread is not None else None

    def start(self, kind: str, request: dict) -> bool:
        """Begin a read. False when one is still running (its answer has not been taken yet either way)."""
        with self.lock:
            if self.thread is not None or self.done is not None:
                return False
            self.started_at = self.clock()
            if not self.inline:
                self.thread = threading.Thread(target=self.run, args=(kind, request), daemon=True, name="herdr-inventory")
                self.thread.start()
                return True
        self.run(kind, request)
        return True

    def take(self) -> Inventory | None:
        """The finished inventory, once; None while the read still runs or there is none."""
        with self.lock:
            done, self.done = self.done, None
            return done

    def run(self, kind: str, request: dict) -> None:
        inventory = Inventory(kind=kind, request=request, started=self.clock())
        try:
            self.read(inventory)
        except Exception:  # noqa: BLE001 - whatever went wrong, the loop gets what was read so far and a read that says it is not whole
            inventory.complete = False
        inventory.finished = self.clock()
        with self.lock:
            self.done, self.thread = inventory, None

    def out_of_time(self, inventory: Inventory) -> bool:
        if self.clock() - inventory.started <= self.deadline:
            return False
        inventory.complete = False
        return True

    def read(self, inventory: Inventory) -> None:
        request = inventory.request
        inventory.sessions = self.client.sessions()
        if inventory.sessions is None:
            return
        listing = {item["name"]: item for item in inventory.sessions}
        if inventory.kind == "audit":
            for name, pane_id in request.get("panes", []):
                if self.out_of_time(inventory):
                    return
                inventory.info[(name, pane_id)] = self.client.process_info(name, pane_id)
            return
        if inventory.kind == "dirty":
            wanted = {name: set(pane_ids) for name, pane_ids in request["panes"].items()}
        else:
            only = request.get("only")
            wanted = {name: None for name in listing if not only or name == only}
        known = request.get("known_foreground", set())
        stored = {} if request.get("deep") else request.get("stored", {})  # (session, pane) -> (fingerprint, foreground pid) the store holds
        for name, pane_ids in wanted.items():
            if name not in listing:
                continue
            if self.out_of_time(inventory):
                return
            panes = self.client.panes(name)
            inventory.panes[name] = panes
            if panes is None:
                continue
            inventory.tabs[name] = self.client.tabs(name)
            for pane in panes:
                pane_id = pane.get("pane_id")
                if not pane_id or (pane_ids is not None and pane_id not in pane_ids):
                    continue
                if inventory.kind == "reconcile" and not identity.pane_needs_info(pane, (name, pane_id) in known):
                    continue
                held = stored.get((name, pane_id))
                if inventory.kind == "reconcile" and held is not None and held[0] == identity.pane_fingerprint(pane) and held[1] and self.alive(held[1]):
                    inventory.unchanged += 1  # as the store has it, and its process is still there: left unread, which `reconcile` takes as "no news", never as "gone"
                    continue
                if self.out_of_time(inventory):
                    return
                info = self.client.process_info(name, pane_id)
                inventory.info[(name, pane_id)] = info
                pid = self.foreground_pid(info, pane)
                if pid is not None and pid not in inventory.starts:
                    inventory.starts[pid] = self.proc_start(pid)

    def foreground_pid(self, info: dict | None, pane: dict) -> int | None:
        fg = identity.foreground_harness(info, pane.get("agent"))
        return fg["pid"] if fg else None
