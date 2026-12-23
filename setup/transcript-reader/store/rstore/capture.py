"""Shared upkeep of the capture sources (README, "Capture: more per agent turn"): the retention purge and the spool reader.

The text-carrying sources have a retention setting in days (`telemetry_retention_days`, `toolio_retention_days`, `hook_retention_days`; 0 keeps for
ever). `purge` removes the rows older than that, by the time of the event, in one small transaction per table (it returns the tables that lost rows); the
daemon runs it once an hour. The same pass deletes a spool file the receiver or the hook wrote once its UTC day is over and every line of it is in the
store (`sweep_spools`), so the text a spool holds is kept for about a day, not for ever.

`read_spool` is the one reader of both spools: a cursor per file, one savepoint per line (a line the store cannot take is counted and skipped, it never
stops the file), and no row for a session that was forgotten.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import time
from pathlib import Path

from . import db, mask

# table, the setting that holds its retention in days, the column its age is read from (an event with no time of its own is aged by `received_at`)
RETENTION = [("telemetry_events", "telemetry_retention_days", "at", "received_at"), ("tool_io", "toolio_retention_days", "at", None),
             ("hook_events", "hook_retention_days", "at", "received_at")]
SPOOL_NAME = re.compile(r"^(\d{8})\.jsonl$")
READ_WINDOW = 16_000_000   # the most bytes one read takes from one spool file in one pass (a file with more complete lines than that is read in several passes)
MAX_LINE = 100_000_000   # the longest single line (one export, one hook event) a pass will hold in memory; a longer one is counted and skipped through its newline
SPOOL_HOLD_SECONDS = 3600.0   # a spool file is deleted this long after its last write at the earliest (a hook that began before midnight UTC may still be writing)
# What a line that SQLite or the table cannot take raises: counted as a bad line. A locked database or a full disk (OperationalError) is not here on
# purpose: that one must stop the file and be tried again, not skip lines.
BAD_LINE_ERRORS = (ValueError, KeyError, TypeError, OverflowError, sqlite3.ProgrammingError, sqlite3.InterfaceError, sqlite3.DataError, sqlite3.IntegrityError)


def scalar(value):
    """A value a SQLite column can hold: None, a string, an int within 64 bits, a float; a bool as 0 or 1; anything else (a list, a map, a huge int) as JSON text."""
    if value is None or isinstance(value, (str, float)):
        return value
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value if -(2 ** 63) <= value < 2 ** 63 else str(value)
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True, default=str)


def pending_sources_sql(kind: str, harnesses: str) -> str:
    """The sources a backfill of <kind> has not read yet, in the order it should try them: a log it has not tried (or has not failed on) first, newest first, then the logs it
    failed on, the oldest failure first. A failed log stays eligible and is tried again once the others have had their turn, so one log that cannot be read does not take the
    place of every readable one when a pass reads only a few. `<kind>_failed` rows of `capture_progress` hold the time of the last failure."""
    return (f"SELECT s.source_id, s.session_id, s.harness, s.path FROM sources s "
            f"LEFT JOIN capture_progress f ON f.kind = '{kind}_failed' AND f.source_id = s.source_id "
            f"WHERE s.state = 'active' AND s.harness IN ({harnesses}) "
            f"AND NOT EXISTS (SELECT 1 FROM capture_progress p WHERE p.kind = '{kind}' AND p.source_id = s.source_id) "
            f"ORDER BY (f.source_id IS NOT NULL), f.done_at, s.last_ingested DESC LIMIT ?")


def note_failed(conn, kind: str, source_id: int, now: float) -> None:
    """Remember that a backfill of <kind> could not read the log of <source_id> (inside the caller's transaction)."""
    conn.execute("INSERT OR REPLACE INTO capture_progress(kind, source_id, done_at) VALUES (?, ?, ?)", (kind + "_failed", source_id, now))


def clear_failed(conn, kind: str, source_id: int) -> None:
    conn.execute("DELETE FROM capture_progress WHERE kind = ? AND source_id = ?", (kind + "_failed", source_id))


def mark_read(conn, kind: str, source_id: int, now: float) -> None:
    """Remember that a backfill of <kind> has nothing left to read from the log of <source_id> (it was read from its first byte, by the ingest or by the backfill), and drop the
    mark of an earlier failed try: a source that is read is not also a source that failed. Inside the caller's transaction."""
    conn.execute("INSERT OR REPLACE INTO capture_progress(kind, source_id, done_at) VALUES (?, ?, ?)", (kind, source_id, now))
    clear_failed(conn, kind, source_id)


def clean_value(value, counts: dict, cap: int | None = None):
    """<value> as a stored text column holds it, the one rule for every typed copy of a text (a telemetry column, a hook's display column, an instruction item's metadata):
    a string is masked (one that is a whole JSON object or array is read as values, so a quoted secret inside it is found and the text still parses), a list or a map is
    masked as values and written as compact JSON text, anything else (a number, a boolean, None) is left as it is. What masking found is added to <counts>; the text is cut
    to <cap> characters when one is given."""
    if not (isinstance(value, (dict, list, tuple)) or (isinstance(value, str) and value)):
        return value
    text, found = mask.stored_text(value)
    for kind, number in found.items():
        counts[kind] = counts.get(kind, 0) + number
    return mask.cap_text(text, cap)[0] if cap and len(text) > cap else text


# A text (`blobs`) that no session's instruction items, no request shape's system blocks and no request shape's tool definitions refer to. `forget` removes them once for every
# session that shared them; the guard against a tombstoned session's late insert (`upgrade.TOMBSTONE_GUARD`) and the repair remove the one that insert left.
UNREFERENCED = ("hash NOT IN (SELECT hash FROM instruction_items) AND hash NOT IN (SELECT j.value FROM request_shapes s, json_each(s.system_hashes) j) "
                "AND hash NOT IN (SELECT json_extract(j.value, '$[1]') FROM request_shapes s, json_each(s.tools) j)")


def drop_orphan_texts(conn) -> int:
    """Remove the stored texts nothing refers to any more (the rows removed)."""
    return conn.execute(f"DELETE FROM blobs WHERE {UNREFERENCED}").rowcount


def display_id(text: str, cap: int = 200) -> str:
    """The form an id takes in a column that is masked like any other text (a telemetry row's `session_id`). An id that masking leaves alone (every real one) is itself."""
    return clean_value(text, {}, cap) if isinstance(text, str) else text


def purge(conn, settings, now: float | None = None, *, spools=()) -> dict:
    """Remove the rows past their retention and the spool files that are fully read and a day old. <spools> is a list of (kind, folder)."""
    now = time.time() if now is None else now
    removed: dict = {}
    for table, setting, age, fallback in RETENTION:
        days = getattr(settings, setting, 0) or 0
        if days <= 0:
            continue
        existing = conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)).fetchone()
        if not existing:
            continue
        cutoff = now - days * 86400.0
        with db.transaction(conn):
            # One statement per column, so each can use its own index (a COALESCE of the two cannot).
            count = conn.execute(f"DELETE FROM {table} WHERE {age} < ?", (cutoff,)).rowcount
            if fallback:
                count += conn.execute(f"DELETE FROM {table} WHERE {age} IS NULL AND {fallback} < ?", (cutoff,)).rowcount
            if count:
                db.bump(conn, "capture", f"purged:{table}", count, now=now)
        if count:
            removed[table] = count
    for kind, folder in spools:
        swept = sweep_spools(conn, folder, kind, now)
        if swept:
            removed[f"spool:{kind}"] = swept
    return removed


# ------------------------------------------------------------------------------------------------------------------------- spools

def sweep_spools(conn, folder: Path, kind: str, now: float, *, hold: float = SPOOL_HOLD_SECONDS) -> int:
    """Delete the spool files in <folder> whose UTC day is over, whose last write is older than <hold>, and whose lines are all in the store (the cursor is at
    the end; a tail with no newline is a half-written line nobody will finish and does not count). Returns how many were deleted."""
    folder = Path(folder)
    today = time.strftime("%Y%m%d", time.gmtime(now))
    removed = 0
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return 0
    for name in names:
        match = SPOOL_NAME.match(name)
        if not match or match.group(1) >= today:
            continue
        path = folder / name
        try:
            info = path.stat()
        except OSError:
            continue
        if now - info.st_mtime < hold:
            continue
        row = conn.execute("SELECT inode, cursor FROM spool_files WHERE kind = ? AND path = ?", (kind, str(path))).fetchone()
        if info.st_size and (row is None or row["inode"] != info.st_ino):
            continue   # never read (or a different file under the same name): the reader takes it first
        if row is not None and row["cursor"] < info.st_size:
            with open(path, "rb") as handle:
                handle.seek(row["cursor"])
                if b"\n" in handle.read():
                    continue   # complete lines the reader has not taken yet
        try:
            os.unlink(path)
        except OSError:
            continue
        with db.transaction(conn):
            conn.execute("DELETE FROM spool_files WHERE kind = ? AND path = ?", (kind, str(path)))
            db.bump(conn, "capture", f"spool_deleted:{kind}", now=now)
        removed += 1
    return removed


DIGEST_FORMAT = re.compile(r"^[0-9a-f]{32}$")


def owner_digest(session_id: str) -> str:
    """A digest of the id a harness gave a session, as it gave it: what says which session a telemetry row or a spooled event belongs to. A masked column holds the id in its
    display form (masked and cut at 200 characters), and two ids can share one display form; the digest is made from the whole id before any of that, so it never does. It is a
    digest and never the text."""
    return hashlib.sha256(session_id.encode("utf-8", "surrogatepass")).hexdigest()[:32]


def is_shown_form(session_id: str) -> bool:
    """Whether <session_id> can only be a display form (it holds a masking mark or a cut mark: no harness gave a session such an id). A row that holds one and no digest is a row
    whose owner cannot be established from the row."""
    return "[masked:" in session_id or "characters cut ...]" in session_id


class Forgotten:
    """What the spool readers know of the sessions that were forgotten: the ids the log gave them, a digest of each, and the display forms of the ids that have one."""

    def __init__(self, ids: set, digests: set, shown: set):
        self.ids, self.digests, self.shown = ids, digests, shown

    def __bool__(self) -> bool:
        return bool(self.ids)

    def covers(self, entry: dict) -> bool:
        """Whether an event or a hook line is of a forgotten session. A line with a digest is told by the digest alone (two ids that share a display form are two sessions); a
        line without one (a hook's, which holds the id itself, or one the first receiver wrote) by its id, and, when the id is itself a display form, by the display forms."""
        session = str(entry.get("session_id") or "")
        if not session:
            return False
        digest = entry.get("session_digest")
        if isinstance(digest, str) and DIGEST_FORMAT.match(digest):
            return digest in self.digests
        return session in self.ids or (is_shown_form(session) and session in self.shown)


def forgotten_marks(conn) -> Forgotten:
    """The sessions that were forgotten (`forget`'s tombstones), as the spool readers check them."""
    rows = conn.execute("SELECT session_id, digest FROM forgotten").fetchall()
    ids = {r["session_id"] for r in rows}
    digests = {r["digest"] or owner_digest(r["session_id"]) for r in rows}
    shown = {form for form in map(display_id, ids) if form and form not in ids}
    return Forgotten(ids, digests, shown)


def read_spool(conn, folder: Path, now: float, kind: str, handle, *, max_lines: int = 5000, on_forgotten=None) -> dict:
    """Take the complete lines the spool files in <folder> gained since their cursors, calling handle(entry) (a decoded JSON object) for each inside one
    transaction per file with the cursor, so a line is read once. Each line runs in a savepoint of its own: a line that is not a JSON object, that handle
    cannot read (ValueError, KeyError, TypeError) or that the store cannot take (a value SQLite cannot bind) is counted (`capture/<kind>_bad_line`) and
    skipped, and the lines before and after it are kept. An entry of a session that was forgotten is skipped and counted (`capture/<kind>_forgotten`);
    a half-written last line waits for its newline. handle returns the number of rows it wrote.
    `more` in the result is true when a file still has a complete line this pass did not take (the line limit or the read window was reached), so the caller reads
    again at once instead of waiting for the file to change.
    The forget markers are read inside each file's write transaction, after it has the write lock, so a `forget` that committed a moment earlier is seen and its session's queued
    lines are not stored; <on_forgotten>, when given, is called with that `Forgotten` at the start of each file's transaction (a handler that filters inside a line, as the telemetry one
    does for the several sessions of one export, takes it from there)."""
    folder = Path(folder)
    stats = {"files": 0, "lines": 0, "events": 0, "bad": 0, "forgotten": 0, "oversized": 0, "more": False}
    try:
        names = sorted(n for n in os.listdir(folder) if n.endswith(".jsonl"))
    except OSError:
        return stats
    for name in names:
        path = folder / name
        try:
            info = path.stat()
        except OSError:
            continue
        row = conn.execute("SELECT inode, cursor FROM spool_files WHERE kind = ? AND path = ?", (kind, str(path))).fetchone()
        cursor = row["cursor"] if row and row["inode"] == info.st_ino and row["cursor"] <= info.st_size else 0
        if row and cursor == info.st_size:
            continue
        stats["files"] += 1
        skipped = False
        with open(path, "rb") as handle_file:
            handle_file.seek(cursor)
            data = handle_file.read(READ_WINDOW)
            end = data.rfind(b"\n") + 1
            spans = end == 0 and len(data) >= READ_WINDOW   # not one newline in a whole window: one line longer than the window, which no pass could otherwise ever finish
            if spans:
                data, end, skipped = long_line(handle_file, cursor, data, info.st_size)
        lines = data[:end].splitlines()[:max_lines] if end else []
        consumed = end if skipped else sum(len(line) + 1 for line in lines)
        left = cursor + consumed < info.st_size if spans else cursor + len(data) < info.st_size
        if consumed and (consumed < end or left):   # complete lines are left: the line limit, or the window, cut this pass short
            stats["more"] = True
        with db.transaction(conn):
            forgotten = forgotten_marks(conn)   # inside the write transaction: a forget that committed before this point is seen
            if on_forgotten is not None:
                on_forgotten(forgotten)
            if skipped:
                stats["oversized"] += 1
                db.bump(conn, "capture", f"{kind}_oversized_line", now=now)
            for raw in lines:
                stats["lines"] += 1
                try:
                    entry = json.loads(raw)
                    if not isinstance(entry, dict):
                        raise ValueError("not an object")
                    if forgotten and forgotten.covers(entry):
                        stats["forgotten"] += 1
                        db.bump(conn, "capture", f"{kind}_forgotten", now=now)
                        continue
                    with db.savepoint(conn, "spool_line"):
                        stats["events"] += handle(entry)
                except BAD_LINE_ERRORS:
                    stats["bad"] += 1
                    db.bump(conn, "capture", f"{kind}_bad_line", now=now)
            conn.execute("INSERT OR REPLACE INTO spool_files(kind, path, inode, cursor, size, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
                         (kind, str(path), info.st_ino, cursor + consumed, info.st_size, now))
    return stats


def long_line(handle, cursor: int, first: bytes, size: int) -> tuple[bytes, int, bool]:
    """The one line that starts at <cursor> when the window <first> holds no newline, read on in bounded chunks: (the line with its newline, its length, False) when it is
    complete and at most MAX_LINE long (the pass takes it as its only line); (b"", its length through the newline, True) when it is longer than that (the caller counts it and
    moves past it, and none of it is kept in memory); (b"", 0, False) when the file ends before the line does (a half-written line: it waits for its newline). The reads are the
    window's size, so the cost of a long line is the line, never more."""
    line = bytearray(first)
    total = len(first)
    kept = True
    while cursor + total < size:
        chunk = handle.read(READ_WINDOW)
        if not chunk:
            break
        at = chunk.find(b"\n")
        if at >= 0:
            total += at + 1
            if kept and total <= MAX_LINE:   # the last chunk counts too: a line of 3,429 bytes is over a 3,000-byte limit however the reads fall
                line += chunk[:at + 1]
                return bytes(line), total, False
            return b"", total, True
        total += len(chunk)
        if kept:
            if total > MAX_LINE:
                kept, line = False, bytearray()
            else:
                line += chunk
    return b"", 0, False


class SpoolWatcher:
    """What the daemon calls every tick: a stat of the spool folder, and the ingest only when a file changed. The folder's stamp is remembered only once a pass has taken
    every complete line (`more` is false): a pass cut short by the line limit or the read window leaves the stamp alone, so the next tick reads on even if the file
    has not changed since (a quiet file with a long backlog was otherwise skipped for good)."""

    def __init__(self, conn, folder: Path, kind: str, ingest, clock=time.time):
        self.conn, self.folder, self.kind, self.ingest, self.clock = conn, Path(folder), kind, ingest, clock
        self.stamp: tuple | None = None

    def tick(self) -> dict | None:
        try:
            stamp = tuple(sorted((n, s.st_size, s.st_mtime_ns) for n in os.listdir(self.folder) if n.endswith(".jsonl") for s in [os.stat(self.folder / n)]))
        except OSError:
            return None
        if stamp == self.stamp:
            return None
        result = self.ingest(self.conn, self.folder, self.clock())
        if not result.get("more", result.get("lines", 0) >= 5000):  # a long backlog is taken in several ticks
            self.stamp = stamp
        return result
