"""Marks (S2b; README, "Open asks in the store"): what the person marked, kept in the store so the Mac and the phone agree.

Today Conn keeps an ask's read state in its own preferences. Here it is the `marks` table (level 13), `kind` `ask_read`, one row for each ask, keyed the way Conn
names an ask (the Herdr session, the pane and the asking turn, joined by the unit separator). The store has one writer, the daemon, so a client does not open the
database to write: it drops one small JSON file into the store's `marks-spool/` folder (written under a temporary name and renamed, so a half-written file is never
read) and the daemon applies it on its next tick, within about half a second.

  {"v": 1, "kind": "ask_read", "key": "<mark key>", "state": "read" | "unread", "at": <epoch seconds, the writer's clock>, "device": "mac" | "phone"}

The later `at` wins, whatever order the files arrive in, so a device that is behind never brings a read ask back. An unread mark stays as a row (state `unread`) for
that reason. Marks older than `RETENTION_DAYS` are dropped. A file that is not a mark is moved to `rejected/` and counted, never applied.
Readers: the feed `open-asks.json` carries the newest marks (Conn), `v1_marks` is the contract (the Node API's `marks` route, the phone).
"""

from __future__ import annotations

import json
import os
import time
import uuid
from pathlib import Path

from . import db

KINDS = ("ask_read",)
STATES = ("read", "unread")
DEVICES = ("mac", "phone", "")
MAX_KEY = 512
MAX_FILE = 4096
RETENTION_DAYS = 60
BATCH = 200


def write_spool(folder: Path, kind: str, key: str, state: str, at: float | None = None, device: str = "mac") -> Path:
    """One mark into the spool (what Conn's own writer does; the CLI and the tests use this one). Returns the file."""
    folder = Path(folder)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = f"{int((at if at is not None else time.time()) * 1000)}-{uuid.uuid4().hex[:8]}.json"
    partial = folder / f".{name}.partial"
    body = json.dumps({"v": 1, "kind": kind, "key": key, "state": state, "at": at if at is not None else time.time(), "device": device}, ensure_ascii=False)
    fd = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(body)
    final = folder / name
    os.replace(partial, final)
    return final


def parse(text: str) -> dict | None:
    """The mark in a spool file's text, or None when it is not one (wrong shape, an unknown kind or state, a key that is empty or too long, a time that is not a number)."""
    try:
        mark = json.loads(text)
    except ValueError:
        return None
    if not isinstance(mark, dict) or mark.get("v") != 1:
        return None
    kind, key, state, at, device = mark.get("kind"), mark.get("key"), mark.get("state"), mark.get("at"), mark.get("device", "")
    if kind not in KINDS or state not in STATES or device not in DEVICES:
        return None
    if not isinstance(key, str) or not key or len(key) > MAX_KEY or "\x00" in key:
        return None
    if isinstance(at, bool) or not isinstance(at, (int, float)) or at != at or at <= 0 or at > time.time() + 86400:
        return None
    return {"kind": kind, "key": key, "state": state, "at": float(at), "device": device}


def apply(conn, mark: dict, now: float) -> bool:
    """The mark into the table when it is newer than the one there. True when the table changed. Call inside a write transaction."""
    return conn.execute(
        "INSERT INTO marks(kind, mark_key, state, at, device, recorded_at) VALUES (?, ?, ?, ?, ?, ?) "
        "ON CONFLICT(kind, mark_key) DO UPDATE SET state = excluded.state, at = excluded.at, device = excluded.device, recorded_at = excluded.recorded_at "
        "WHERE excluded.at > marks.at", (mark["kind"], mark["key"], mark["state"], mark["at"], mark["device"], now)).rowcount > 0


def drain(conn, folder: Path, now: float, *, batch: int = BATCH) -> dict:
    """Apply what the spool holds (at most <batch> files a call) and remove the files taken. Returns {"files", "applied", "rejected"}."""
    folder = Path(folder)
    try:
        names = sorted(n for n in os.listdir(folder) if n.endswith(".json") and not n.startswith("."))
    except OSError:
        return {"files": 0, "applied": 0, "rejected": 0}
    names = names[:batch]
    if not names:
        return {"files": 0, "applied": 0, "rejected": 0}
    taken: list[Path] = []
    bad: list[Path] = []
    marks: list[dict] = []
    for name in names:
        path = folder / name
        try:
            if path.stat().st_size > MAX_FILE:
                bad.append(path)
                continue
            mark = parse(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError):
            bad.append(path)
            continue
        if mark is None:
            bad.append(path)
        else:
            marks.append(mark)
            taken.append(path)
    applied = 0
    with db.transaction(conn):
        for mark in marks:
            applied += int(apply(conn, mark, now))
        if bad:
            db.bump(conn, "capture", "marks_rejected", len(bad), now)
        conn.execute("DELETE FROM marks WHERE at < ?", (now - RETENTION_DAYS * 86400,))
    for path in taken:
        try:
            path.unlink()
        except OSError:
            pass
    if bad:
        rejected = folder / "rejected"
        rejected.mkdir(mode=0o700, exist_ok=True)
        for path in bad:
            try:
                os.replace(path, rejected / path.name)
            except OSError:
                pass
    return {"files": len(names), "applied": applied, "rejected": len(bad)}


class SpoolWatcher:
    """What the daemon calls every tick: a listing of the spool folder (nothing while it is empty or missing), and a drain when it holds a mark."""

    def __init__(self, conn, folder: Path, clock=time.time):
        self.conn, self.folder, self.clock = conn, Path(folder), clock

    def tick(self) -> dict | None:
        result = drain(self.conn, self.folder, self.clock())
        return result if result["files"] else None
