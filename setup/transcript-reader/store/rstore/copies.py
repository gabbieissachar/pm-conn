"""One session logged in several places: a session is one session, however many folders hold its log.

The case: a Claude session runs under one config folder (`~/.claude-personal-2`) until that account hits its usage limit; its log (and the `subagents` folder
beside it) is copied into another account's folder (`~/.claude-personal`) and resumed there. The session id is the same, so the store holds two files for one session. Read as two
sources each was ingested in full (17 MB twice), the session list and the pages showed whichever copy was ingested last, the session's `home` stayed the first account's, and every
table that lists a session's rows listed each of them twice. The rule now:

  The sources of one session id are told apart by what their files hold, with the test the store already applies to a file that grew (`fingerprint.py`: the first 4,096 bytes and the
  256 bytes before a boundary). Of two files, one is the other's *prefix* (or they are equal) or they *diverge*.

  prefix       the longer file (the one written last when they are equal) holds the session's rows; the other is a source the store does not read, in state `skipped` with the reason
               `copy`: no events, no turns, no search rows, nothing derived, only its stat, so a sweep that finds it unchanged does nothing. (It is a skipped source and not a state of
               its own because the ingest before this rule, which a daemon rolled back to runs, leaves a skipped source alone until its file changes, where it would read a state it does
               not know on every sweep and make the stale file the session's current source.) A copy that appears is not ingested: when it holds more than the store has, the row that
               holds the rows FOLLOWS it (`adopt`: the source's path, home and stat change, the rows stay) and only the bytes past the cursor are read; when it holds no more, a copy row
               is recorded. A copy row whose file changes is placed again: it may now hold more than the owner (the owner's row moves to it), still less (nothing changes) or something
               else (below).
  diverge      both are written, each with its own bytes past the common prefix: both keep their rows (what a replaced generation does: the store is the only holder of a tail the other
               copy lacks), each under its own source. The session reads the one written most recently (`current_source`): its turns, its counts, its home (the folder that log is in)
               and the scope that follows from it. The other's rows are archive, as a replaced generation's are, and no reader that follows `current_source_id` sees them.
  deleted      a deleted file goes `log_gone` as before when it held rows (the store is then the only copy); a copy row whose file goes needs nothing.

Two machines (`machines.py`): a log pulled from another machine is untrusted, so between logs of different machines nothing is taken on the two samples above. It is the same log only
when every byte of the shorter one is in the longer (`same_bytes`), or, with this machine's file gone, when the pulled log starts with exactly the bytes the store hashed
(`proven`). A local log takes a session over at equal length; another machine's only by being longer.
A source that moves to another machine remembers when the other machine began to go on (`left_at`) and how far this machine's file had been read (`left_offset`): a copy
written here later is read before the pulled one, and what was read up to there stays this machine's in the `v1_` views. `ingest` refuses a
pulled log that is neither a continuation nor a part of what another machine holds (a longer copy of this machine's copy rows, when it holds no rows of the session, is a
continuation: `continues_local_copies`), and sets the pulled logs aside when this machine's log turns out to differ from them. When this machine's log takes a pulled one over,
the other pulled logs of that session id are set aside too.

A store that already holds both copies in full (the live one did) is repaired by the sweep that follows its first start with this code: a source whose ingested prefix is provably
another's (`reconcile`) is folded into it: its rows that the other lacks move over, the rest are dropped, and it becomes a copy row.
"""

from __future__ import annotations

import os
import sqlite3
from pathlib import Path

from . import db
from .fingerprint import head_hash, read_hash, same_start, tail_hash

# What `fold` moves to the surviving source when the survivor lacks a row of it, and drops when the survivor has its own. Each is keyed by (source, something) so a row the survivor has
# is a collision that `UPDATE OR IGNORE` leaves and the delete after it removes.
KEPT_IF_LACKING = ("tool_calls", "tool_io", "request_configs", "instruction_items")
# What is derived from one source's records and is read through `sessions.current_source_id`: the survivor has its own, whole.
DERIVED = ("turn_lines", "events")


def current_source(conn: sqlite3.Connection, session_id: str) -> sqlite3.Row | None:
    """The source a session is read from: of the sources that hold rows (`active`, `log_gone`; a copy row holds none), the one written most recently, then the one that has read more, then
    the newer row. A source that has read nothing yet (an empty file) never takes a session from one that has. Before all of those goes a log of this machine that was written after
    another copy of the session went on on another machine (`left_at`): it is this machine's newest work, whenever the other machine's log is pulled next."""
    return conn.execute(
        "SELECT * FROM sources WHERE session_id = :sid AND state IN ('active', 'log_gone') ORDER BY (cursor_offset > 0) DESC, "
        "COALESCE(machine = '' AND last_change > (SELECT MAX(left_at) FROM sources WHERE session_id = :sid AND state IN ('active', 'log_gone') AND machine != ''), 0) DESC, "
        "last_change DESC, cursor_offset DESC, source_id DESC LIMIT 1",
        {"sid": session_id}).fetchone()


COPY = "state = 'skipped' AND skip_reason = 'copy'"   # the rows of `sources` that are a copy, as SQL


def is_copy(row: sqlite3.Row | None) -> bool:
    """Whether a source row is a copy row: a file the store does not read because it holds nothing another source of its session does not (`skipped`, reason `copy`)."""
    return row is not None and row["state"] == "skipped" and row["skip_reason"] == "copy"


def held_elsewhere(conn: sqlite3.Connection, session_id: str, machine: str) -> bool:
    """Whether a machine other than <machine> holds a log of the session: a source with rows, or a copy of one."""
    return conn.execute(f"SELECT 1 FROM sources WHERE session_id = ? AND machine != ? AND (state IN ('active', 'log_gone') OR ({COPY}))", (session_id, machine)).fetchone() is not None


def held_by(conn: sqlite3.Connection, session_id: str, machine: str) -> bool:
    """Whether <machine> holds a log of the session that was taken."""
    return conn.execute(f"SELECT 1 FROM sources WHERE session_id = ? AND machine = ? AND (state IN ('active', 'log_gone') OR ({COPY}))", (session_id, machine)).fetchone() is not None


def left_here(conn: sqlite3.Connection, session_id: str) -> bool:
    """Whether a log of the session was this machine's before the source that holds it moved to another machine. With this machine's file deleted before that, no other row says so."""
    return conn.execute("SELECT 1 FROM sources WHERE session_id = ? AND left_offset IS NOT NULL", (session_id,)).fetchone() is not None


def holds(row: sqlite3.Row) -> bool:
    """Whether the file at a source's path is still the file its rows came from, as far as the store looks (the store's own test of a file that grew): it is at least as long as the
    source read of it and starts with the bytes the source hashed. A file that was replaced since, or one that cannot be read, shows nothing about what the source holds."""
    stat = stat_of(row["path"])
    cursor = row["cursor_offset"]
    return stat is not None and stat.st_size >= cursor > 0 and head_hash(Path(row["path"]), cursor) == row["head_hash"] and tail_hash(Path(row["path"]), cursor) == row["tail_hash"]


def latest_row(conn: sqlite3.Connection, path: str) -> sqlite3.Row | None:
    return conn.execute("SELECT * FROM sources WHERE path = ? ORDER BY generation DESC LIMIT 1", (path,)).fetchone()


def next_generation(conn: sqlite3.Connection, path: str, besides: int | None = None) -> int:
    row = conn.execute("SELECT MAX(generation) FROM sources WHERE path = ? AND source_id IS NOT ?", (path, besides)).fetchone()
    return (row[0] or 0) + 1


def stat_of(path: str) -> os.stat_result | None:
    try:
        return os.stat(path)
    except OSError:
        return None


# ------------------------------------------------------------------------------------------------------------- a file that appeared or changed

def owners(conn: sqlite3.Connection, harness: str, session_id: str, path: str) -> list[sqlite3.Row]:
    """The other sources of the session that hold rows and have read something: the ones a file at <path> may be a copy of, a continuation of, or neither."""
    return conn.execute(
        "SELECT * FROM sources WHERE harness = ? AND session_id = ? AND path != ? AND state IN ('active', 'log_gone') AND cursor_offset > 0 AND COALESCE(head_hash, '') != '' "
        "ORDER BY (state = 'active') DESC, cursor_offset DESC, source_id", (harness, session_id, path)).fetchall()


def same_bytes(first: str, second: str, length: int, chunk: int = 1 << 20) -> bool:
    """Whether the first <length> bytes of two files are equal, all of them. False when either is shorter or cannot be read."""
    try:
        with open(first, "rb") as a, open(second, "rb") as b:
            while length > 0:
                size = min(chunk, length)
                data = a.read(size)
                if len(data) != size or data != b.read(size):
                    return False
                length -= size
    except OSError:
        return False
    return True


def proven(path: str, owner: sqlite3.Row) -> bool:
    """Whether the file at <path> starts with exactly the bytes the store read of <owner>: every one of them, by the hash it kept. False when it kept none, or one of fewer bytes."""
    kept = owner["read_hash"]
    return bool(kept) and read_hash(Path(path), owner["cursor_offset"]) == kept


def continues_local_copies(conn: sqlite3.Connection, session_id: str, path: str, size: int) -> bool:
    """Whether this machine holds no rows of the session, only copy rows, and the file at <path> is, byte for byte, a longer copy of every one of their files that is there and not empty."""
    if conn.execute("SELECT 1 FROM sources WHERE session_id = ? AND machine = '' AND state IN ('active', 'log_gone')", (session_id,)).fetchone():
        return False
    found = [(row["path"], stat_of(row["path"])) for row in conn.execute(f"SELECT path FROM sources WHERE session_id = ? AND machine = '' AND {COPY}", (session_id,))]
    local = [(other, stat.st_size) for other, stat in found if stat is not None and stat.st_size > 0]
    return bool(local) and all(size > length and same_bytes(path, other, length) for other, length in local)


def relation(path: str, stat: os.stat_result, owner: sqlite3.Row, machine: str = "") -> str | None:
    """How the file at <path> stands to the log <owner> holds the rows of. `adopt`: it is what the store read of <owner> and more (or the same, written later): the rows follow it.
    `covered`: it is the start of what <owner>'s file holds (an older copy): it needs no rows. None: neither; the two diverge, or nothing proves them one log."""
    cursor = owner["cursor_offset"]
    size = stat.st_size
    other = stat_of(owner["path"])
    # what the store read of the owner is what this file starts with (the test of a file that grew, between two paths)
    extends = size >= cursor and head_hash(Path(path), cursor) == owner["head_hash"] and tail_hash(Path(path), cursor) == owner["tail_hash"]
    if other is None:
        if not extends:
            return None   # the owner's file is gone and this one does not start with what the store read of it: nothing proves them one log
        longer = cursor
    else:
        if not holds(owner) or not same_start(Path(path), Path(owner["path"]), min(size, other.st_size)):
            return None   # (the owner's file is not what its rows came from, or this file does not start like it)
        longer = other.st_size
    across = owner["machine"] != machine
    # Between machines the two samples are not enough: every byte counts. With the owner's file there the two files are compared. With it gone, a pulled log must give the hash of
    # the bytes the store read; this machine's own log is trusted.
    if across:
        if other is not None:
            if not same_bytes(path, owner["path"], min(size, longer)):
                return None
        elif machine and not proven(path, owner):
            return None
    if size > longer:
        return "adopt" if extends else None
    if size < longer:
        return "covered"
    if across:
        return "adopt" if extends and not machine else "covered"   # equal: the session is this machine's
    if not extends:
        return None
    return "adopt" if (other is None or stat.st_mtime_ns > other.st_mtime_ns) else "covered"


def place(conn: sqlite3.Connection, harness: str, session_id: str, path: str, stat: os.stat_result, machine: str = "") -> tuple[str, sqlite3.Row | None]:
    """Where the file at <path> belongs among the session's other sources: ('adopt', owner), ('covered', owner) or ('own', None)."""
    if stat.st_size <= 0:
        return "own", None
    for owner in owners(conn, harness, session_id, path):
        found = relation(path, stat, owner, machine)
        if found:
            return found, owner
    return "own", None


def adopt(conn: sqlite3.Connection, owner: sqlite3.Row, desc, stat: os.stat_result, here: sqlite3.Row | None, now: float) -> None:
    """The rows of <owner> follow the log to <desc>'s path (inside the caller's transaction): the source's path, home, folder of sub-agents and stat change, nothing it holds does. The
    path it leaves is still a file on disk: it becomes the session's copy row (an existing copy row of <desc>'s path is reused for it). <here> is the row <desc>'s path had: a copy row
    is that reuse; any other row there is a log that was replaced by this one and is marked so."""
    old_path = owner["path"]
    old = stat_of(old_path)
    if here is not None and here["state"] in ("active", "log_gone"):
        conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))
    generation = next_generation(conn, desc.path, owner["source_id"])
    left_at, left_offset = owner["left_at"], owner["left_offset"]
    if not desc.machine:
        left_at = left_offset = None
    elif not owner["machine"]:   # it leaves this machine now (`ingest` moves `left_at` on to the first record the other machine added)
        left_at, left_offset = owner["last_change"], owner["cursor_offset"]
    conn.execute("UPDATE sources SET path = ?, generation = ?, home = ?, parent_session_id = ?, machine = ?, dev = ?, inode = ?, size = ?, mtime_ns = ?, left_at = ?, left_offset = ? "
                 "WHERE source_id = ?", (desc.path, generation, desc.home, desc.parent_session_id, desc.machine, stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, left_at,
                                         left_offset, owner["source_id"]))
    if old is not None:
        reused = here if is_copy(here) else None
        if reused is not None:
            conn.execute("UPDATE sources SET path = ?, generation = ?, home = ?, parent_session_id = ?, machine = ?, dev = ?, inode = ?, size = ?, mtime_ns = ?, cursor_offset = ?, head_hash = ?, "
                         "tail_hash = ?, last_ingested = ?, last_change = ? WHERE source_id = ?",
                         (old_path, next_generation(conn, old_path, reused["source_id"]), owner["home"], owner["parent_session_id"], owner["machine"], old.st_dev, old.st_ino, old.st_size,
                          old.st_mtime_ns, old.st_size, head_hash(Path(old_path), old.st_size), tail_hash(Path(old_path), old.st_size), now, old.st_mtime, reused["source_id"]))
        else:
            insert_copy(conn, owner["harness"], owner["home"], old_path, owner["session_id"], owner["parent_session_id"], owner["kind"], old, now, owner["machine"])
    elif is_copy(here):
        conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))   # its file is gone and the owner took its path
    db.file_event(conn, "copy_followed", owner["source_id"], {"from": old_path, "to": desc.path}, now=now)


def insert_copy(conn: sqlite3.Connection, harness: str, home: str, path: str, session_id: str, parent: str | None, kind: str, stat: os.stat_result, now: float, machine: str = "") -> int:
    """A copy row (`is_copy`): a file that holds nothing the session's rows do not. Its cursor is the length that was compared, its hashes are the store's usual two."""
    return conn.execute(
        "INSERT INTO sources(harness, home, path, generation, session_id, parent_session_id, kind, state, skip_reason, dev, inode, size, mtime_ns, cursor_offset, head_hash, tail_hash, "
        "first_seen, last_ingested, last_change, machine) VALUES (?, ?, ?, ?, ?, ?, ?, 'skipped', 'copy', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (harness, home, path, next_generation(conn, path), session_id, parent, kind, stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_size,
         head_hash(Path(path), stat.st_size), tail_hash(Path(path), stat.st_size), now, now, stat.st_mtime, machine)).lastrowid


def note_covered(conn: sqlite3.Connection, desc, stat: os.stat_result, here: sqlite3.Row | None, owner: sqlite3.Row, now: float) -> None:
    """Record that the file at <desc>'s path is a copy of part of <owner>'s log (inside the caller's transaction): a new copy row, or the stat of the one it had. A row that held
    another log at this path (the file was replaced by a copy) is marked replaced."""
    if is_copy(here):
        conn.execute("UPDATE sources SET size = ?, mtime_ns = ?, inode = ?, dev = ?, cursor_offset = ?, head_hash = ?, tail_hash = ?, last_ingested = ?, last_change = ?, home = ?, "
                     "parent_session_id = ?, machine = ? WHERE source_id = ?",
                     (stat.st_size, stat.st_mtime_ns, stat.st_ino, stat.st_dev, stat.st_size, head_hash(Path(desc.path), stat.st_size), tail_hash(Path(desc.path), stat.st_size), now,
                      stat.st_mtime, desc.home, desc.parent_session_id, desc.machine, here["source_id"]))
        return
    if here is not None and here["state"] in ("active", "log_gone"):
        conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))
    source_id = insert_copy(conn, desc.harness, desc.home, desc.path, desc.session_id, desc.parent_session_id, desc.kind, stat, now, desc.machine)
    db.file_event(conn, "copy_noted", source_id, {"of": owner["path"]}, now=now)


# ------------------------------------------------------------------------------------------------------------------ a store that holds both

def covers(owner: sqlite3.Row, other: sqlite3.Row) -> bool:
    """Whether what the store read of <other> is provably the start of what it read of <owner> (or the same): <owner> has read at least as far, and the bytes of <owner>'s file at
    <other>'s cursor are what <other>'s hashes say it read. Equal cursors need no file: the two sets of hashes are then the same text."""
    if not other["head_hash"] or not owner["head_hash"] or other["cursor_offset"] <= 0 or other["cursor_offset"] > owner["cursor_offset"]:
        return False
    if other["cursor_offset"] == owner["cursor_offset"]:
        return other["head_hash"] == owner["head_hash"] and other["tail_hash"] == owner["tail_hash"]
    if not holds(owner):
        return False   # the owner's file is not what its rows came from (replaced since, or gone): it cannot show that those rows hold <other>'s bytes
    cursor = other["cursor_offset"]
    return head_hash(Path(owner["path"]), cursor) == other["head_hash"] and tail_hash(Path(owner["path"]), cursor) == other["tail_hash"]


def groups(conn: sqlite3.Connection) -> list[tuple[str, str]]:
    """(harness, session id) of every session that more than one source holds rows for."""
    return [(r[0], r[1]) for r in conn.execute(
        "SELECT harness, session_id FROM sources WHERE state IN ('active', 'log_gone') AND cursor_offset > 0 GROUP BY harness, session_id HAVING COUNT(*) > 1")]


def signature(conn: sqlite3.Connection, harness: str, session_id: str) -> tuple:
    """What a look at a group depends on: each source's state, how far it was read and its file's stat as the store has it. The same signature gives the same answer."""
    return tuple(tuple(r) for r in conn.execute(
        "SELECT source_id, state, cursor_offset, size, mtime_ns, head_hash, tail_hash FROM sources WHERE harness = ? AND session_id = ? AND state IN ('active', 'log_gone') "
        "ORDER BY source_id", (harness, session_id)))


def fold_pairs(conn: sqlite3.Connection, harness: str, session_id: str) -> list[tuple[sqlite3.Row, sqlite3.Row]]:
    """[(source to fold, the source it folds into)] for a session whose sources include one that is provably the start of another. The survivor of two that read the same is the one
    the session is read from now, else the one written last."""
    rows = conn.execute("SELECT * FROM sources WHERE harness = ? AND session_id = ? AND state IN ('active', 'log_gone') AND cursor_offset > 0 ORDER BY source_id", (harness, session_id)).fetchall()
    current = conn.execute("SELECT current_source_id FROM sessions WHERE session_id = ?", (session_id,)).fetchone()
    current_id = current[0] if current else None

    def rank(row):   # the survivor of two equal sources is the greater
        return (row["source_id"] == current_id, row["last_change"] or 0, row["source_id"])

    pairs: list[tuple[sqlite3.Row, sqlite3.Row]] = []
    gone: set[int] = set()
    for a in sorted(rows, key=lambda r: (r["cursor_offset"], rank(r))):   # the shortest first: it folds into the longest source that provably holds it
        if a["source_id"] in gone:
            continue
        best = None
        for b in rows:
            if b["source_id"] == a["source_id"] or b["source_id"] in gone or not covers(b, a):
                continue
            if b["machine"] and not a["machine"]:
                continue   # this machine's rows never fold into another machine's
            if b["machine"] != a["machine"] and not same_bytes(b["path"], a["path"], a["cursor_offset"]):
                continue   # between machines, only every byte counts
            if a["cursor_offset"] == b["cursor_offset"] and rank(b) <= rank(a):
                continue   # equal sources: only the greater survives
            if best is None or (b["cursor_offset"], rank(b)) > (best["cursor_offset"], rank(best)):
                best = b
        if best is not None:
            pairs.append((a, best))
            gone.add(a["source_id"])
    return pairs


def fold(conn: sqlite3.Connection, prefix: sqlite3.Row, owner: sqlite3.Row, now: float) -> dict:
    """<prefix> becomes a copy of <owner> (inside the caller's transaction): what the owner lacks of <prefix>'s rows moves to it, every other row of <prefix> goes, and the source row
    stays as a copy row with its stat. Returns the number of rows that went from each table."""
    gone, kept = prefix["source_id"], owner["source_id"]
    removed: dict[str, int] = {}
    for table in KEPT_IF_LACKING:
        moved = conn.execute(f"UPDATE OR IGNORE {table} SET source_id = ? WHERE source_id = ?", (kept, gone)).rowcount
        left = conn.execute(f"DELETE FROM {table} WHERE source_id = ?", (gone,)).rowcount
        removed[table] = left
        if moved:
            removed[f"{table}_moved"] = moved
    turn_ids = [r[0] for r in conn.execute("SELECT turn_id FROM turns WHERE source_id = ?", (gone,))]
    if turn_ids:
        for start in range(0, len(turn_ids), 500):
            marks = ",".join("?" * len(turn_ids[start:start + 500]))
            conn.execute(f"DELETE FROM search WHERE rowid IN ({marks})", turn_ids[start:start + 500])
    removed["turns"] = conn.execute("DELETE FROM turns WHERE source_id = ?", (gone,)).rowcount
    for table in DERIVED:
        removed[table] = conn.execute(f"DELETE FROM {table} WHERE source_id = ?", (gone,)).rowcount
    conn.execute("DELETE FROM capture_progress WHERE source_id = ?", (gone,))
    conn.execute("UPDATE sources SET state = 'skipped', skip_reason = 'copy', turn_start_offset = 0, turn_start_idx = 0, carry = '{}', rules = NULL WHERE source_id = ?", (gone,))
    db.file_event(conn, "copy_folded", gone, {"into": kept, "into_path": owner["path"], "rows": {k: v for k, v in removed.items() if v}}, now=now)
    return removed
