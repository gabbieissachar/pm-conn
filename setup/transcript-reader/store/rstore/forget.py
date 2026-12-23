"""`forget <session>`: a session removed from the store everywhere, and never taken again.

W1 made the store an archive, so a person needs a way to take something out of it. Forgetting a session removes, in one transaction,
its sources, events, turns, search rows, tool steps, links, every identity fact and binding that names it, its Send checks, the Herdr id a pane last reported for it, and its
parity rows, and its sub-agents with it. It writes a tombstone (`forgotten`), so the next scan does not read the still-present log
again (it is counted as skipped: forgotten). Then the search index is rebuilt from the remaining rows (so no token of the session is left
in it), and the file is rewritten (`secure_delete` is on, the WAL is truncated and the file is vacuumed) so the text is out of the file,
not only out of the index. FTS5's own `secure-delete` option is off: it corrupted the index (see `schema.ensure_fts_settings`).

"Backups from that point on" (plan S1 check 5): the next snapshot is taken from this file, so it holds nothing of the session. Earlier
snapshots already staged or uploaded still do; this code lists them (`older_snapshots`) and never deletes a file. Removing those is a
decision for the person (move them aside; never rm).

The rows are removed in one transaction and that is committed whatever happens next. The text leaves the FILE only when the write-ahead log has been checkpointed and the
file vacuumed, and a reader that holds an older snapshot of the store (a CLI, a diff job) makes the checkpoint busy. The report says so: `disk_cleanup` is `complete` or
`pending`, with the checkpoint's own answer under `checkpoint` (`db.checkpoint`, the same bounded helper `remask` uses). A pending cleanup is not an error and nothing needs
undoing: `finish_cleanup` (`reader_store.py forget --finish`) retries the checkpoint and the vacuum once the reader is done, and changes no row.
"""

from __future__ import annotations

import sqlite3
import time

from . import capture, db, machines, upgrade


# The capture tables (README, "Capture: more per agent turn") that hold a session's own text or a row about it: forgotten with it. Each capture
# option adds its tables here. (`outcome_tasks` is about a task, not a session, and stays.)
CAPTURE_TABLES = [("session_outcomes", "session_id"), ("outcome_events", "session_id"), ("instruction_items", "session_id"), ("request_configs", "session_id"),
                  ("telemetry_events", "session_id"), ("tool_io", "session_id"), ("hook_events", "session_id"), ("turn_lines", "session_id")]


def family(conn: sqlite3.Connection, session_id: str) -> list[str]:
    """The session and its sub-agents: any session whose parent column, source or sub-agent link points at it, however deep. What another machine's logs say of parents is not
    trusted (`machines.py`): a pulled log that was refused names no child, and only a log of this machine can put a session of this machine under another machine's session."""
    theirs = f"{machines.column(conn, 'sources')} != ''"
    mine = lambda sid: conn.execute(f"SELECT 1 FROM sessions WHERE session_id = ? AND {machines.column(conn, 'sessions')} = ''", (sid,)).fetchone() is not None
    far = conn.execute(f"SELECT 1 FROM sessions WHERE session_id = ? AND {machines.column(conn, 'sessions')} != ''", (session_id,)).fetchone() is not None
    found = [session_id]
    frontier = [session_id]
    while frontier:
        marks = ",".join("?" * len(frontier))
        ours, named = [], []   # children a log of this machine names; every other claim
        for child, theirs_, refused in conn.execute(f"SELECT DISTINCT session_id, {theirs}, state = 'skipped' AND COALESCE(skip_reason, '') != 'copy' FROM sources "
                                                    f"WHERE parent_session_id IN ({marks})", frontier):
            if not theirs_:
                ours.append(child)
            elif not (refused or mine(child)):
                named.append(child)
        named += [r[0] for r in conn.execute(f"SELECT session_id FROM sessions WHERE parent_session_id IN ({marks})", frontier)]
        named += [r[0] for r in conn.execute(f"SELECT to_session FROM links WHERE kind = 'subagent' AND from_session IN ({marks})", frontier)]
        frontier = [c for c in dict.fromkeys([*ours, *(c for c in named if not (far and mine(c)))]) if c not in found]
        found += frontier
    return found


def forget_telemetry(conn: sqlite3.Connection, ids: list[str]) -> int:
    """Remove the telemetry rows of the sessions <ids> (inside the caller's transaction). A row says which session it belongs to by `session_digest`, made from the whole id the
    harness gave, so two ids that share the display form their `session_id` column holds (it is masked and cut at 200 characters) are two sessions: forgetting one keeps the
    other's rows. A row with no digest is one whose owner is not established: an older build stored only the display form (it has a mark no harness id has), or the deployed
    writer stored a row after the upgrade (it holds the id the harness gave, whole). Such a row is removed when its column holds a forgotten id or the display form of one, because
    a forget that leaves the session's text behind is the worse error; it is counted and returned so the report says how many rows were removed on that evidence alone."""
    digests = [capture.owner_digest(i) for i in ids]
    conn.execute(f"DELETE FROM telemetry_events WHERE session_digest IN ({','.join('?' * len(digests))})", digests)
    held = [d for d in dict.fromkeys([*ids, *(capture.display_id(i) for i in ids)]) if d]
    if not held:
        return 0
    return conn.execute(f"DELETE FROM telemetry_events WHERE session_digest IS NULL AND session_id IN ({','.join('?' * len(held))})", held).rowcount


def finish_cleanup(conn: sqlite3.Connection, *, vacuum: bool = True, tries: int = 3, wait_ms: int = 2000) -> dict:
    """The disk part of a forget: checkpoint the write-ahead log (bounded, its answer read), vacuum the file, checkpoint again. Returns `disk_cleanup` (`complete` when the final
    checkpoint was not busy and the vacuum, when asked for, ran) and `pending` otherwise, `checkpoint` (the last answer) and `vacuumed`. Never raises for a busy file.
    The vacuum waits for the first checkpoint: with a reader still holding an older snapshot the checkpoint is busy, and a vacuum then rewrites the whole file into the write-ahead
    log, which cannot be truncated while the reader is there (a store of 2.5 MB left 2.6 MB of log after the forget and 5.1 MB after one retry). A busy first checkpoint returns
    `pending` at once, with `vacuumed` false; the retry vacuums once the reader is done."""
    first = db.checkpoint(conn, tries=tries, wait_ms=wait_ms)
    if not first["complete"]:
        return {"disk_cleanup": "pending", "checkpoint": first, "vacuumed": False}
    vacuumed = False
    last = first
    if vacuum:
        try:
            conn.execute("VACUUM")
            vacuumed = True
        except sqlite3.OperationalError:   # a reader or a writer took the file after the checkpoint: the cleanup is pending, the rows are already gone
            pass
        last = db.checkpoint(conn, tries=tries, wait_ms=wait_ms)
    done = last["complete"] and (vacuumed or not vacuum)
    return {"disk_cleanup": "complete" if done else "pending", "checkpoint": last, "vacuumed": vacuumed}


def forget(conn: sqlite3.Connection, session_id: str, note: str | None = None, clock=time.time, vacuum: bool = True, checkpoint_tries: int = 3,
           checkpoint_wait_ms: int = 2000) -> dict:
    now = clock()
    ids = family(conn, session_id)
    marks = ",".join("?" * len(ids))
    removed = {"sessions": 0, "turns": 0, "events": 0}
    with db.transaction(conn):
        late = upgrade.repair_late_rows(conn)   # rows the deployed writer stored after the upgrade get their digests first: nothing of the session is left behind
        removed["late_rows_repaired"] = late["repaired"]
        if late.get("late_rows"):
            removed["late_rows"] = late["late_rows"]   # and what the repair did to them, per table (re-keyed, kept apart, removed)
        source_ids = [r[0] for r in conn.execute(f"SELECT source_id FROM sources WHERE session_id IN ({marks})", ids)]
        removed["sessions"] = conn.execute(f"SELECT COUNT(*) FROM sessions WHERE session_id IN ({marks})", ids).fetchone()[0]
        removed["turns"] = conn.execute(f"SELECT COUNT(*) FROM turns WHERE session_id IN ({marks})", ids).fetchone()[0]
        removed["events"] = conn.execute(f"SELECT COUNT(*) FROM events WHERE session_id IN ({marks})", ids).fetchone()[0]
        conn.execute(f"DELETE FROM search WHERE rowid IN (SELECT turn_id FROM turns WHERE session_id IN ({marks}))", ids)
        for table in ("turns", "events"):
            conn.execute(f"DELETE FROM {table} WHERE session_id IN ({marks})", ids)
        if source_ids:
            src_marks = ",".join("?" * len(source_ids))
            conn.execute(f"DELETE FROM tool_calls WHERE source_id IN ({src_marks})", source_ids)
        conn.execute(f"DELETE FROM sources WHERE session_id IN ({marks})", ids)
        conn.execute(f"DELETE FROM sessions WHERE session_id IN ({marks})", ids)
        conn.execute(f"DELETE FROM links WHERE from_session IN ({marks}) OR to_session IN ({marks})", ids + ids)
        for table, column in (("facts", "session_id"), ("bindings", "session_id"), ("send_checks", "session_id"), ("send_checks", "store_session"),
                              ("parity_mismatches", "session_id"), ("disagreement_rows", "store_session"), ("disagreement_rows", "builder_session"),
                              ("builder_pane_map", "session_id")):
            conn.execute(f"DELETE FROM {table} WHERE {column} IN ({marks})", ids)
        # The open asks of the conversations the session was in (their lines are its text), and which sessions they held: derived again, without it, on the next change.
        # (and the parity job's stored values for those conversations: they hold the lines too, and the builder's chain, which can be longer than the store's: a row whose
        # builder chain names any of the family goes as well, and so does a row whose store chain, as it was when the row was written, does: the store's head moves and its
        # conversations are pruned, and `ask_chain` no longer says)
        conn.execute(f"DELETE FROM ask_parity_mismatches WHERE conv_id IN (SELECT conv_id FROM ask_chain WHERE session_id IN ({marks})) OR conv_id IN ({marks}) "
                     f"OR EXISTS (SELECT 1 FROM json_each(ask_parity_mismatches.builder_chain) AS chain WHERE chain.value IN ({marks})) "
                     f"OR EXISTS (SELECT 1 FROM json_each(ask_parity_mismatches.store_chain) AS chain WHERE chain.value IN ({marks}))", ids + ids + ids + ids)
        if conn.execute(f"DELETE FROM ask_state WHERE conv_id IN (SELECT conv_id FROM ask_chain WHERE session_id IN ({marks})) OR conv_id IN ({marks})", ids + ids).rowcount:
            db.bump_meta(conn, "asks_version")   # what the open asks say changed (the stream's reader watches this row: rstore/asks.py, ASKS_VERSION)
        conn.execute(f"DELETE FROM ask_chain WHERE conv_id IN (SELECT conv_id FROM ask_chain WHERE session_id IN ({marks})) OR conv_id IN ({marks})", ids + ids)
        for table, column in CAPTURE_TABLES:
            if table == "telemetry_events":
                continue   # below: found by the session's digest, not by an id that is masked and cut in this table
            conn.execute(f"DELETE FROM {table} WHERE {column} IN ({marks})", ids)
        removed["telemetry_by_display_id"] = forget_telemetry(conn, ids)
        conn.execute(f"UPDATE panes SET herdr_value = NULL WHERE herdr_value IN ({marks})", ids)
        conn.execute(f"UPDATE identity_events SET before_session = NULL WHERE before_session IN ({marks})", ids)
        conn.execute(f"UPDATE identity_events SET after_session = NULL WHERE after_session IN ({marks})", ids)
        for forgotten_id in ids:
            conn.execute("INSERT OR REPLACE INTO forgotten(session_id, at, note, digest, display) VALUES (?, ?, ?, ?, ?)",
                         (forgotten_id, now, note, capture.owner_digest(forgotten_id), capture.display_id(forgotten_id)))
        # What the capture options keep once for every session that shares it: a request shape nobody's settings name any more, and an
        # instruction text no session's items and no remaining shape refer to. Text that another session still has stays.
        conn.execute("DELETE FROM request_shapes WHERE shape_hash NOT IN (SELECT shape_hash FROM request_configs WHERE shape_hash IS NOT NULL)")
        capture.drop_orphan_texts(conn)
        conn.execute("INSERT INTO search(search) VALUES ('rebuild')")  # the index keeps a deleted row's tokens until it is rewritten
        older = [r[0] for r in conn.execute("SELECT snapshot FROM backups WHERE at <= ? ORDER BY at", (now,))]
    return {**removed, "forgotten": ids, "older_snapshots": older, **finish_cleanup(conn, vacuum=vacuum, tries=checkpoint_tries, wait_ms=checkpoint_wait_ms)}
