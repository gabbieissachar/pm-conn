"""The data steps that go with an additive level: what a store written by an older version needs once, before this version reads or writes it.

An additive level (`schema.ensure_additive`) adds tables, columns and views. Some of them also need the rows that are already there brought up to date, and that is Python,
not SQL (a digest is made with a hash SQLite does not have). Such a level is a function of the connection instead of a block of SQL; `ensure_additive` runs it inside the
level's own write transaction, after taking the lock and reading the level again, so two processes that open an old store at once apply it once.

  level 7  `event_keys`   the keys of `telemetry_events` and `hook_events` rows an older writer made (the deployed one, on Conn's main branch, hashed each event's masked
                          attributes or payload into its key; this version does not, so that a change to the masking rules never makes an event already read a new row).
                          Without this step an export the harness sends again after the upgrade, or a spool file read again, finds no row under the new key and is stored a
                          second time (tokens and cost counted twice). Each row of the older kind is given the key this version would make for the same event, from the
                          columns the row holds. Two rows that would share one key (two events that differ only in their attributes) both stay: the first takes the key and
                          the other keeps its old one, so nothing is merged and nothing is deleted; a repeat of such an event then matches the first and adds nothing.
  level 8  `session_digests`  the forget identity. A telemetry row's `session_id` column is masked and cut at 200 characters like any text, so two sessions whose ids differ only
                          past the cut (or only in a part masking replaces) hold one value there, and forgetting one deleted both and suppressed the other's next event. The
                          column `telemetry_events.session_digest` holds a digest of the whole id the harness gave, `forgotten.digest` the same for each tombstone, and
                          forget and the spool readers tell sessions apart by it. The rows already stored get theirs from the id they hold: made when that id is the one the
                          harness gave (the deployed writer stored it whole; the column is then rewritten to the display form a row of this version holds, so the same event read
                          again is the row that is there), and left NULL when it is a display form (it holds a masking or cut mark, no harness id does):
                          the owner of such a row cannot be established, and the step counts them (`capture/digest_unattributed:telemetry_events`).

  level 9  `exact_times`  `telemetry_events.at_ns`: the time an event carried, in whole nanoseconds, as text. The key keeps the time as a float of seconds (the key every row stored so
                          far has), which two records a nanosecond apart share; the exact time, with the stable fields (`telemetry.STABLE_FIELDS`), tells such records apart
                          (`telemetry.same_event`, `telemetry.beyond_first_key`). A row stored before this level has no exact time and is told by its stable fields alone.

  level 10 `ownership`   the forget guard and who a late row belongs to. The three triggers that stop an older writer from taking a forgotten session back (`TOMBSTONE_GUARD`) are
                          installed here, in a level of their own, so a store that an earlier build of this version created (it has levels 7 to 9 and, built before the guard, none of
                          the triggers) gets them on its next writable open. `forgotten.display` holds the display form of each tombstone's id (the form the `session_id` column of a
                          telemetry row holds: masked and cut at 200 characters): a row an older writer stores from a line this version's receiver wrote has that form and no digest
                          (the older writer does not know the column), so its owner cannot be verified, and it is told to be of a forgotten session by the display form of the tombstone,
                          as `forget` itself removes such a row. Where two sessions share a display form and one was forgotten, the older writer's rows of the form (which cannot say which
                          of them they belong to) are ignored and removed with it: a forget that leaves a session's text behind is the worse error.

  level 14 `machines`     a `machine` column on `sources` and `sessions` ('' is this machine, which every stored row is from) and the views that go with it
                          (`machines.py`). No stored row changes, so it takes no lock.
  level 15 `moved_copies` three columns on `sources` for a log that moved to another machine (`copies.py`), and `v1_instruction_items` and `v1_request_configs` again, so
                          what was read of this machine's file before the move stays listed. No stored row changes.

A data level (7 and 8, `schema.DATA_LEVELS`) is applied only while the process that opens the store holds the ingest lock (`db.apply_additive`): the ingest of an older version holds it for
its whole life and writes rows in the older form for as long as it lives, rows an upgrade beside it cannot see. A row such a writer stores after the upgrade anyway is repaired by
`repair_late_rows` (run before a `forget`, a `remask` write and an ingest start), and `preview` counts what the first open will do without doing it (`remask` reports it as `migration`).
A session that was forgotten stays forgotten against an older writer too: the store ignores that writer's insert of its rows (`TOMBSTONE_GUARD`) and the repair removes what got past it.

The step runs before any other code of this version touches the rows (a `remask` opens the store writable, which applies the level first), because the older key can be
proved only from the row as the older writer stored it: a `remask` that has already rewritten a row's attributes or name no longer shows it. A row whose key does not
match the older formula is not one the older writer made (this version's own rows, a row an earlier build of this version wrote) and is left as it is.
"""

from __future__ import annotations

import sqlite3

from . import capture, db, hooks, schema, telemetry

CHUNK = 2000


def rekey(conn, *, table: str, id_column: str, scope: tuple[str, ...], columns: str, new_key, proven=None, only: str = "1", fallback_keys=None, replay_of=None,
          display_scope=None, digestless=None, twin_of=None, spill_twin_of=None, learn=None, dry_run: bool = False) -> dict:
    """Give each row of <table> the key <new_key>(row) makes, when <proven>(row) says the row's present key is one the older writer made (always, when it is None), and no
    other row of the same <scope> (the leading columns of the table's unique index) already holds that key. The key the row had is kept in its `legacy_key` column: it is the
    identity the older writer gives the same event again (`the replay guard`, below). <only> is a condition on the table's columns that limits the rows read (`repair_late_rows`
    reads only the rows an older writer stored since: `key_version IS NULL`). A row whose new key another row holds takes the first free key of <fallback_keys>(row, the taken key)
    instead (an event the key cannot tell from another, `telemetry.beyond_first_key`: the tiers of an ingest, in the same order, so a record that arrives again finds the row where it
    would have stored it); with none free it keeps its old key. <replay_of>(held, row), given for the rows
    an older writer stored after the upgrade, says the row that holds the key is the very event this row is (the older writer stored it a second time because the row it would have
    found was given a new key): the row is then removed (`duplicates`). <display_scope>(row) is the scope a row will hold once its session id is given its display form, which
    is where another row of the same event lives. With <dry_run> nothing is written: the keys the pass would give are remembered with the rows that would hold them, so a row whose key an earlier row of the pass
    takes is compared with that row as a write compares it (the thirteenth Codex review: a preview that cannot ask whether the earlier row is the same event keeps both). Counts: `rows` seen, `rekeyed`, `moved_aside`, `kept_distinct` (a row whose new key another row holds: it keeps its old one),
    `unproven` (a key the older formula does not give for the row: left alone) and `duplicates` (removed). <digestless>(row) says whether a row would be given a session digest if it were
    kept (`NO_DIGEST`): `duplicates_digestless` counts the duplicates removed that were such rows, so a dry run can say how many digests the rows that stay will be given. With <dry_run>
    `removed_ids` lists the ids of the rows a write would remove (`remask`'s dry run leaves them out of what it counts). <twin_of>(row, removed), given for a table whose rows are found by what
    they say as well as by their key (a `log` message, an event with no time: `telemetry.stored_twin`), returns the other stored row that is the same event, which removes <row> (`duplicates`);
    <removed> holds the ids the pass has removed already (a dry run deletes nothing, so it is told: a row that is gone is no twin in a preview, as it is none in a write).
    <spill_twin_of>(row, removed) is asked when the only key left for <row> is its overflow key (`telemetry.Overflow`: every slot of the family is taken): it returns the stored row that is
    the same record under a key of its own, which removes <row> as a replay (`telemetry.stored_overflow_twin`). <learn>(held, row) says what the stored row <held> takes in of the row
    it is the replay of (({column: text}, kept), `telemetry.row_additions`; the row is kept when it says a field <held> cannot keep) before that row goes: a value only the copy holds is evidence of where the request came from, and the next copy is
    compared with the row that has it (a dry run keeps what it would have written, and reads the rows as the pass would leave them)."""
    stats = {"rows": 0, "rekeyed": 0, "moved_aside": 0, "kept_distinct": 0, "unproven": 0, "duplicates": 0, "duplicates_digestless": 0}
    if dry_run:
        stats["removed_ids"] = []
    claimed: dict = {}   # (dry run) {(scope, key): the row that would hold it}: the keys the pass would have given so far
    gone: set = set()   # (dry run) the ids of the rows the pass would have removed so far
    learned: dict = {}   # (dry run) {id: {column: text}} what the pass would have written into stored rows (`learn`)
    where = " AND ".join(f"{column} IS ?" for column in scope)

    def scopes(row) -> list:
        mine = tuple(row[column] for column in scope)
        other = display_scope(row) if display_scope is not None else mine
        return [mine] if other == mine else [mine, other]

    def claimant(taker, key):
        """(dry run) the row <taker> would be once the pass has given it <key>: it keeps the key it had (`legacy_key`), and holds what it has taken in of the copies it was the replay of."""
        return telemetry.Overlaid(taker, {**learned.get(taker["id"], {}), "ekey": key, "legacy_key": taker["ekey"], id_column: taker["id"]})

    def holder(row, key):
        """The row that holds <key> in a scope <row> lives in: in a dry run the row that an earlier row of the pass would have given it to (as that row will be), else None."""
        for scoped in scopes(row):
            if (scoped, key) in claimed:
                return claimant(claimed[(scoped, key)], key)
            found = conn.execute(f"SELECT * FROM {table} WHERE {where} AND ekey = ? AND {id_column} <> ?", (*scoped, key, row["id"])).fetchone()
            if found is not None:
                return telemetry.Overlaid(found, learned[found[id_column]]) if found[id_column] in learned else found
        return None

    def removed_as_replay(held, row, proved: bool = False) -> bool:
        if not proved and (replay_of is None or not replay_of(held, row)):
            return False
        sets, kept = learn(held, row) if learn is not None else (None, True)
        if not kept:
            return False   # the copy says a field the row cannot keep: it is not removed, so the field is not lost with it (the fourteenth Codex review, must-fix 4)
        if sets:   # what the copy says and the row lacks stays with the row, so the next copy is told from it
            if dry_run:
                learned.setdefault(held[id_column], {}).update(sets)
            else:
                conn.execute(f"UPDATE {table} SET {', '.join(f'{name} = ?' for name in sets)} WHERE {id_column} = ?", (*sets.values(), held[id_column]))
        if not dry_run:
            conn.execute(f"DELETE FROM {table} WHERE {id_column} = ?", (row["id"],))
        else:
            stats["removed_ids"].append(row["id"])
            gone.add(row["id"])
        stats["duplicates"] += 1
        stats["duplicates_digestless"] += bool(digestless is not None and digestless(row))
        return True

    last = 0
    while True:
        rows = conn.execute(f"SELECT {id_column} AS id, ekey, {', '.join(scope)}, {columns} FROM {table} WHERE {id_column} > ? AND ({only}) ORDER BY {id_column} LIMIT ?", (last, CHUNK)).fetchall()
        if not rows:
            return stats
        last = rows[-1]["id"]
        for row in rows:
            stats["rows"] += 1
            if proven is not None and not proven(row):
                stats["unproven"] += 1
                continue
            try:
                key = new_key(row)
            except (ValueError, TypeError):   # a column the key cannot be made from (text that is not JSON): the row keeps its key
                stats["unproven"] += 1
                continue
            if twin_of is not None:
                twin = twin_of(row, gone, learned)
                if twin is not None and removed_as_replay(twin, row, proved=True):
                    continue
            if key == row["ekey"]:
                continue
            moved = False
            held = holder(row, key)
            if held is not None:
                if removed_as_replay(held, row):
                    continue
                removed = False
                for other in (fallback_keys(row, key) if fallback_keys is not None else ()):
                    if other == row["ekey"]:
                        break   # the row is under that tier already
                    taken = holder(row, other)
                    if taken is None:
                        if spill_twin_of is not None and isinstance(other, telemetry.Overflow):
                            twin = spill_twin_of(row, gone, learned)
                            if twin is not None and removed_as_replay(twin, row, proved=True):
                                removed = True
                                break
                        key, moved = other, True
                        break
                    if removed_as_replay(taken, row):
                        removed = True
                        break
                if removed:
                    continue
                if not moved:
                    stats["kept_distinct"] += 1
                    continue
            if dry_run:
                claimed[(scopes(row)[0], key)] = row
            elif conn.execute(f"UPDATE OR IGNORE {table} SET ekey = ?, legacy_key = ? WHERE {id_column} = ?", (key, row["ekey"], row["id"])).rowcount == 0:
                stats["kept_distinct"] += 1   # a row of another scope took the key between the look and the write: this one keeps its old key
                continue
            stats["moved_aside"] += moved
            stats["rekeyed"] += 1


# A telemetry row that has no digest and a session id that is not a display form: the deployed writer wrote it (this version always sets the digest of a row that has a session).
NO_DIGEST = "session_digest IS NULL AND session_id <> '' AND instr(session_id, '[masked:') = 0 AND instr(session_id, 'characters cut ...]') = 0"


def owner_unproven(row) -> bool:
    """Whether a telemetry row has no digest and an id that is not a display form: the repair gives it its digest (`NO_DIGEST`, `digest_rows`) if it stays."""
    session = row["session_id"]
    return row["session_digest"] is None and bool(session) and "[masked:" not in session and "characters cut ...]" not in session


def telemetry_replay_of(held, late) -> bool:
    """Whether the stored telemetry row <held> is the very event the row <late> an older writer stored after the upgrade is. The row that was given a new key kept the key the older
    writer had made for it (`legacy_key`), which is the key the older writer makes for the same event again: when it is the late row's key, the older writer was shown the same event a
    second time. A key that differs proves nothing either way (the older writer masks a counter in the attributes it hashes and the receiver of this version keeps the number, so the same
    retransmission gets two keys): the rows are then the same event when they say the same of themselves (`telemetry.same_stored_event`: the counters, the exact time, the text of a
    message, the attributes, the resource values). A key and a sequence number are not proof, so what cannot be proved is kept."""
    if held["legacy_key"] is not None and held["legacy_key"] == late["ekey"]:
        return True
    return telemetry.same_stored_event(held, late)


def hook_replay_of(held, late, conn=None) -> bool:
    """The same for a hook row. A row that was given a new key is the event again when the key it had is the late row's; otherwise (a key proves nothing when it differs) a row is the line
    again when the late row's payload, read as this version reads a line, is the one it holds (`hooks.same_stored_line`: the key holds no text, so two prompts of one moment share it). A tool
    field only the late row holds goes with it only when <conn>'s `tool_io` holds the same content under the call (`hooks.backed_by`)."""
    if held["legacy_key"] is not None and held["legacy_key"] == late["ekey"]:
        return True
    return hooks.same_stored_line(held, late, hooks.backed_by(conn, late["session_id"], late["tool_use_id"]) if conn is not None else None)


def tiers(row, key: str) -> list[str]:
    """The keys beyond <key> a telemetry row may take when another row holds it, in the order an ingest tries them (`telemetry.key_to_store`): the slots of the key's family
    (`telemetry.family_keys`), then the overflow key of what the row says (`telemetry.overflow_key_of_row`: the record an ingest keeps when every slot is taken). The slots hold the key and
    the row's stable fields and nothing else, so a row is found by the event that is its resend whatever clock stamped it; a row that no slot has room for is found by what it says."""
    return list(telemetry.family_keys(key, telemetry.stable_digest(row)))[1:] + [telemetry.Overflow(telemetry.overflow_key_of_row(row, key))]


def hook_tiers(row, key: str, conn=None) -> list[str]:
    """The same for a hook row: the slots of its key's family (`hooks.family_keys`), then the overflow key of the line it holds (`hooks.overflow_key_of_row`, read from <conn> when given)."""
    spill = hooks.overflow_key_of_row(conn, row["id"], key) if conn is not None else None
    return list(hooks.family_keys(key))[1:] + ([spill] if spill is not None else [])


def event_keys(conn, *, late_only: bool = False, dry_run: bool = False) -> dict:
    """The keys of the telemetry rows and the hook rows an older writer made (level 7: all the rows; see the module docstring). Returns the counts of each table. <late_only>
    reads only the rows an older writer stored since (`key_version IS NULL`; `repair_late_rows`, and level 8 for what was stored between the two levels): a late row whose event
    is stored already under the new key is removed (`telemetry_replay_of`, `hook_replay_of`). Every row read is then settled (`key_version` set), whatever key it kept.
    <dry_run> writes nothing (`preview`)."""
    only = {table: "key_version IS NULL" if late_only else "1" for table in ("telemetry_events", "hook_events")}
    if late_only and dry_run:
        for table in only:   # a write run removes the rows of a forgotten session first (`tombstoned_rows`), so they are not given a key: nor are they counted as if they were
            only[table] += f" AND NOT {forgotten_sql(conn, table)}"
    report = {}
    report["telemetry_events"] = rekey(conn, table="telemetry_events", id_column="event_id", scope=("source", "session_id"),
                                       columns="event_name, at, sequence, prompt_id, tool_use_id, attrs, resource, " + digest_column(conn) + ", " + ", ".join(telemetry.STABLE_FIELDS),
                                       new_key=telemetry.key_from_row, proven=telemetry.is_legacy_key, only=only["telemetry_events"],
                                       fallback_keys=tiers,
                                       replay_of=telemetry_replay_of if late_only else None,
                                       twin_of=(lambda row, removed, learned: telemetry.stored_twin(conn, row, removed, learned=learned)) if late_only else None,
                                       spill_twin_of=(lambda row, removed, learned: telemetry.stored_overflow_twin(conn, row, removed, learned=learned)) if late_only else None,
                                       learn=telemetry.row_additions if late_only else None,
                                       display_scope=lambda row: (row["source"], capture.display_id(row["session_id"])), digestless=owner_unproven, dry_run=dry_run)
    report["hook_events"] = rekey(conn, table="hook_events", id_column="hook_id", scope=("session_id", "event"),
                                  columns="at, tool_use_id, file_path, prompt_id, agent_id" + (", payload, hidden, duration_ms, " + ", ".join(hooks.DISPLAY_COLUMNS) if late_only else ""),
                                  new_key=hooks.key_from_row, only=only["hook_events"], fallback_keys=lambda row, key: hook_tiers(row, key, conn), replay_of=(lambda held, row: hook_replay_of(held, row, conn)) if late_only else None, dry_run=dry_run)
    if not dry_run:
        for table, stats in report.items():
            stats.pop("removed_ids", None)
            stats.pop("duplicates_digestless", None)   # the repair's own bookkeeping for a dry run, not a figure of the record
            conn.execute(f"UPDATE {table} SET key_version = {KEY_VERSION} WHERE key_version IS NULL")
            for name in ("rekeyed", "moved_aside", "kept_distinct", "unproven", "duplicates"):
                if stats[name]:
                    db.bump(conn, "capture", f"keys_{name}:{table}", stats[name])
    return report


# `key_version` is KEY_VERSION on every row this version wrote or settled (a row stored before the upgrade, once level 7 has read it). A row an older writer stores afterwards has none:
# that is how the rows it stored are found (`repair_late_rows`), whatever session they hold (a row of no session has no digest to tell it by) and whichever table they are in.
KEY_VERSION = schema.KEY_VERSION

# The replay guard: what keeps an older writer that comes back (a rollback of the daemon, the old build started again) from storing an event twice. The row that was given a new key
# remembers the key it had, and the older writer's insert of the same event (its key is that one) is skipped by the store itself, as the writer's own unique index skipped it before the
# upgrade. Only the older writer's inserts are looked at (`key_version IS NULL`), so this version's own writes pay nothing for it.
REPLAY_GUARD = (
    "CREATE INDEX IF NOT EXISTS telemetry_events_late ON telemetry_events (event_id) WHERE key_version IS NULL",
    "CREATE INDEX IF NOT EXISTS telemetry_events_legacy ON telemetry_events (source, session_id, legacy_key) WHERE legacy_key IS NOT NULL",
    "CREATE INDEX IF NOT EXISTS hook_events_late ON hook_events (hook_id) WHERE key_version IS NULL",
    "CREATE INDEX IF NOT EXISTS hook_events_legacy ON hook_events (session_id, event, legacy_key) WHERE legacy_key IS NOT NULL",
    "CREATE TRIGGER IF NOT EXISTS telemetry_events_replay BEFORE INSERT ON telemetry_events "
    "WHEN NEW.key_version IS NULL AND EXISTS (SELECT 1 FROM telemetry_events WHERE source = NEW.source AND session_id = NEW.session_id AND legacy_key = NEW.ekey) "
    "BEGIN SELECT RAISE(IGNORE); END",
    "CREATE TRIGGER IF NOT EXISTS hook_events_replay BEFORE INSERT ON hook_events "
    "WHEN NEW.key_version IS NULL AND EXISTS (SELECT 1 FROM hook_events WHERE session_id = NEW.session_id AND event = NEW.event AND legacy_key = NEW.ekey) "
    "BEGIN SELECT RAISE(IGNORE); END",
)


# The tombstone guard: what keeps an older writer from taking a forgotten session back. The deployed spool readers know nothing of `forgotten` (the check is in this version's
# `capture.read_spool`), and `forget` removes the rows that carried the replay keys with the session, so an older writer that comes back and reads the spool files again finds nothing
# to skip and stores the session's events and prompts anew. The store itself ignores such an insert: an older writer's row (no `key_version`) of a session that has a tombstone, and an
# instruction item of a tombstoned session, which a hook line also creates (the text it came with is removed when no other item refers to it, as `forget` removes it). A row is told to
# be of the session by the id the older writer stores, the whole id the harness gave, which is the id the tombstone holds.
TOMBSTONE_GUARD = (
    "CREATE TRIGGER IF NOT EXISTS telemetry_events_forgotten BEFORE INSERT ON telemetry_events "
    "WHEN NEW.key_version IS NULL AND (NEW.session_id IN (SELECT session_id FROM forgotten) "
    "OR (NEW.session_digest IS NULL AND NEW.session_id IN (SELECT display FROM forgotten WHERE display IS NOT NULL))) BEGIN SELECT RAISE(IGNORE); END",
    "CREATE TRIGGER IF NOT EXISTS hook_events_forgotten BEFORE INSERT ON hook_events "
    "WHEN NEW.key_version IS NULL AND NEW.session_id IN (SELECT session_id FROM forgotten) BEGIN SELECT RAISE(IGNORE); END",
    # The item only: the text it came with is not removed here (the older writer remembers the hashes it has put, and a live session's item that arrives next in the same tick would find
    # no text): `repair_late_rows` removes the text no item refers to.
    "CREATE TRIGGER IF NOT EXISTS instruction_items_forgotten BEFORE INSERT ON instruction_items "
    "WHEN NEW.session_id IN (SELECT session_id FROM forgotten) BEGIN SELECT RAISE(IGNORE); END",
)
TOMBSTONE_TRIGGERS = ("telemetry_events_forgotten", "hook_events_forgotten", "instruction_items_forgotten")


def rekey_level(conn) -> dict:
    """Level 7 (see the module docstring): the columns that hold a row's key version and the key it had, every row given its new key, and the replay and tombstone guards."""
    for table in ("telemetry_events", "hook_events"):
        add_column(conn, table, "key_version INTEGER")
        add_column(conn, table, "legacy_key TEXT")
    report = event_keys(conn)   # before the indexes: they hold nothing until the rows are settled
    for statement in REPLAY_GUARD:
        conn.execute(statement)
    return report


def add_column(conn, table: str, definition: str) -> bool:
    """`ALTER TABLE <table> ADD COLUMN <definition>` unless the table already has the column (a level that was applied and rolled back by a later failure, or a store that
    already has it, is safe to apply again). True when it added it."""
    name = definition.split()[0]
    if any(row[1] == name for row in conn.execute(f"PRAGMA table_info({table})")):
        return False
    try:
        conn.execute(f"ALTER TABLE {table} ADD COLUMN {definition}")
    except sqlite3.OperationalError as error:   # another process added it between the check and the statement
        if "duplicate column" not in str(error):
            raise
        return False
    return True


def digest_rows(conn, rewritten: list | None = None) -> int:
    """The digest of the session of every telemetry row that has none and whose id is the one a harness gave (not a display form), and the display form in the column from then
    on. Returns the rows given a digest; <rewritten> (a one-item list) takes the number of rows whose `session_id` column was rewritten to the display form. Inside a write
    transaction."""
    rows = 0
    while True:   # one pass per batch of ids: a session's rows are updated together. The ids that hold a masking or cut mark are display forms: not digested, and not selected
        ids = [r[0] for r in conn.execute("SELECT DISTINCT session_id FROM telemetry_events WHERE session_digest IS NULL AND session_id <> '' "
                                          "AND instr(session_id, '[masked:') = 0 AND instr(session_id, 'characters cut ...]') = 0 LIMIT ?", (CHUNK,))]
        if not ids:
            break
        for session in ids:
            rows += conn.execute("UPDATE telemetry_events SET session_digest = ? WHERE session_id = ? AND session_digest IS NULL", (capture.owner_digest(session), session)).rowcount
            shown = capture.display_id(session)   # the column holds the display form from now on, as a row written by this version does, so the same event read again is this row
            if shown != session:
                changed = conn.execute("UPDATE OR IGNORE telemetry_events SET session_id = ? WHERE session_id = ? AND session_digest IS NOT NULL", (shown, session)).rowcount
                if rewritten is not None:
                    rewritten[0] += changed
    return rows


def session_digests(conn) -> dict:
    """Level 8 (see the module docstring): the digest columns, and the digest of every stored telemetry row's session and every tombstone."""
    add_column(conn, "telemetry_events", "session_digest TEXT")
    add_column(conn, "forgotten", "digest TEXT")
    conn.execute("CREATE INDEX IF NOT EXISTS telemetry_events_digest ON telemetry_events (session_digest) WHERE session_digest IS NOT NULL")
    conn.execute("CREATE INDEX IF NOT EXISTS telemetry_events_nodigest ON telemetry_events (event_id) WHERE session_digest IS NULL AND session_id <> ''")
    tombstoned = tombstoned_rows(conn)   # rows an older writer stored since level 7 (an upgrade that was interrupted between the two levels, and the writer came back): a forgotten session's are removed,
    late = event_keys(conn, late_only=True)   # the rest given their key first
    rewritten = [0]
    rows = digest_rows(conn, rewritten)
    for row in conn.execute("SELECT session_id FROM forgotten WHERE digest IS NULL").fetchall():
        conn.execute("UPDATE forgotten SET digest = ? WHERE session_id = ?", (capture.owner_digest(row[0]), row[0]))
    unowned = conn.execute("SELECT COUNT(*) FROM telemetry_events WHERE session_digest IS NULL AND session_id <> ''").fetchone()[0]
    if unowned:
        db.bump(conn, "capture", "digest_unattributed:telemetry_events", unowned)
    return {"digested": rows, "session_ids_rewritten": rewritten[0], "unattributed": unowned, "late_rows": late_figures(late, tombstoned)}


FORGOTTEN = "session_id IN (SELECT session_id FROM forgotten)"


def digest_column(conn) -> str:
    """`session_digest` when `telemetry_events` has the column (level 8), else a null of the same name (level 7 reads the rows before it exists)."""
    return "session_digest" if any(row[1] == "session_digest" for row in conn.execute("PRAGMA table_info(telemetry_events)")) else "NULL AS session_digest"


def has_display(conn) -> bool:
    """Whether `forgotten` has the column of display forms (level 10) and `telemetry_events` the digest column the condition reads (level 8)."""
    return any(row[1] == "display" for row in conn.execute("PRAGMA table_info(forgotten)")) and any(row[1] == "session_digest" for row in conn.execute("PRAGMA table_info(telemetry_events)"))


def has_digest(conn) -> bool:
    """Whether `telemetry_events` has the column of session digests (level 8)."""
    return any(row[1] == "session_digest" for row in conn.execute("PRAGMA table_info(telemetry_events)"))


def projected_marks(conn) -> capture.Forgotten:
    """What the readers know of the forgotten sessions (`capture.Forgotten`), read from a store at any level: a tombstone that has no digest yet (the deployed `forget` wrote it, or the level
    that gives it one has not run) is read as it will be given it (`capture.owner_digest` of its id), as its display form is (`capture.display_id`), so a preview and a write that has
    not yet given the tombstone its fields ask the same question of every row."""
    has = any(row[1] == "digest" for row in conn.execute("PRAGMA table_info(forgotten)"))
    rows = conn.execute("SELECT session_id, " + ("digest" if has else "NULL") + " FROM forgotten").fetchall()
    ids = {row[0] for row in rows}
    return capture.Forgotten(ids, {row[1] or capture.owner_digest(row[0]) for row in rows}, {form for form in map(capture.display_id, ids) if form and form not in ids})


def forgotten_sql(conn, table: str) -> str:
    """The condition that says a row of <table> is of a forgotten session. A telemetry row says whose it is by its digest, made from the whole id the harness gave, and a known digest is
    authoritative: two sessions that share the display form their `session_id` column holds (it is masked and cut) are two sessions, and a tombstone whose digest is not theirs is not theirs
    (the thirteenth Codex review, must-fix 1: the column alone deleted both). Only a row with no digest (an older build stored the display form, or the deployed writer the whole id after
    the upgrade) is told by the id column, which holds a forgotten id or the display form of one: `capture.Forgotten.covers`, the question the spool readers and `forget` ask. It is a
    function of the connection, read from the tombstones at the time of the call (a condition is made and used at once). The other tables hold the id the harness gave."""
    if table == "telemetry_events" and has_digest(conn):
        known = projected_marks(conn)
        conn.create_function("fm_session_forgotten", 2, lambda session, digest: known.covers({"session_id": session, "session_digest": digest}))
        return "fm_session_forgotten(session_id, session_digest)"
    return f"({FORGOTTEN})"


def forgotten_ids(conn, table: str, *, settled: bool = False) -> set:
    """The ids (rowids) of the rows of <table> that are of a forgotten session: every row with <settled>, else the rows an older writer stored since the upgrade (no key version)."""
    late = "" if settled or table == "instruction_items" else "key_version IS NULL AND "
    return {row[0] for row in conn.execute(f"SELECT rowid FROM {table} WHERE {late}{forgotten_sql(conn, table)}")}


def backfill_display(conn) -> int:
    """The display form and the digest of every tombstone that has none (written by an older build, or by the deployed `forget`, which knows neither), as `capture.display_id` and
    `capture.owner_digest` make them. Inside a write transaction."""
    if not has_display(conn):
        return 0
    rows = 0
    for (session,) in conn.execute("SELECT session_id FROM forgotten WHERE display IS NULL OR digest IS NULL").fetchall():
        rows += conn.execute("UPDATE forgotten SET display = COALESCE(display, ?), digest = COALESCE(digest, ?) WHERE session_id = ? AND (display IS NULL OR digest IS NULL)",
                             (capture.display_id(session), capture.owner_digest(session), session)).rowcount
    return rows


def late_figures(stats: dict, tombstoned: dict | None = None) -> dict:
    """What the repair of the rows an older writer stored since did, or would do, per table: {table: {`rekeyed` (given the key a fresh export gets), `moved_aside` (of them, those that
    took a tier beyond it), `kept_distinct` (left under their own key: two events the key cannot tell apart, or one that cannot be proved a copy), `removed` (a late copy proved to be
    a row that is there, and the rows of a forgotten session)}}. The same shape in a preview, a write run, a forget and level 8."""
    tombstoned = tombstoned or {}
    out = {}
    for table in (*stats, *(t for t in tombstoned if t not in stats)):
        counts = stats.get(table, {})
        out[table] = {"rekeyed": counts.get("rekeyed", 0), "moved_aside": counts.get("moved_aside", 0), "kept_distinct": counts.get("kept_distinct", 0),
                      "removed": counts.get("duplicates", 0) + tombstoned.get(table, 0)}
    return out


def tombstoned_rows(conn, *, dry_run: bool = False, settled: bool = False, exclude: dict | None = None) -> dict:
    """Remove what an older writer stored of a session that was forgotten (the guard, `TOMBSTONE_GUARD`, stops it at the insert; this removes what got past it: a row stored before the
    guard was there, by a writer that held an older connection) and the text no item refers to any more. {table: rows removed}. Inside a write transaction. A repair reads only the rows an
    older writer stored since the upgrade (no key version); with <settled> every row is read, the ones the first upgrade settled included (level 10: the deployed `forget` and the deployed
    readers know nothing of each other, so a store the deployed version wrote can hold rows of a session it forgot, and level 7 gave every row its key version). A dry run counts what
    a write would remove; <exclude> ({table: ids}) holds the rows it has counted already (a dry run removes nothing, so a row an earlier step would remove is told to it)."""
    removed = {}
    late = "" if settled else "key_version IS NULL AND "
    for table, only in (("telemetry_events", late), ("hook_events", late), ("instruction_items", "")):
        condition = forgotten_sql(conn, table)
        if dry_run and exclude:
            count = len(forgotten_ids(conn, table, settled=settled) - exclude.get(table, set()))
        elif dry_run:
            count = conn.execute(f"SELECT COUNT(*) FROM {table} WHERE {only}{condition}").fetchone()[0]
        else:
            count = conn.execute(f"DELETE FROM {table} WHERE {only}{condition}").rowcount
        if count:
            removed[table] = count
            if not dry_run:
                db.bump(conn, "capture", f"late_rows_forgotten:{table}", count)
    if removed and not dry_run:
        capture.drop_orphan_texts(conn)
    return removed


def repair_late_rows(conn, *, dry_run: bool = False) -> dict:
    """The rows an older writer stored after the upgrade (an ingest of the deployed version started again, or one that outlived the upgrade because the upgrade ran without the ingest
    lock, or a rollback of the daemon): the telemetry rows and the hook rows with no key version, and the telemetry rows with no digest and a session id that is not a display form.
    Each gets the key this version makes for it, when no other row holds that key (a row whose event is stored under the new key already is removed: the writer stored it a second time),
    and a telemetry row its session's digest, with the display form in the column (`digest_rows`), so `forget` and the spool readers find it like any other. Inside a write transaction;
    the call is cheap when there are none (a partial index holds the rows that have no key version and the rows that have no digest). A store that has not had the levels yet has no late
    rows to repair."""
    if schema.additive_level(conn) < 9:
        return {"repaired": 0}
    settled: dict = {}
    settled_ids: dict = {}
    if schema.additive_level(conn) >= 10 and conn.execute("SELECT 1 FROM forgotten LIMIT 1").fetchone():
        if not dry_run:
            if backfill_display(conn):   # a tombstone the deployed `forget` wrote has no display form yet: its session's rows are found by it, the settled ones (events under a shortened id) too
                settled = tombstoned_rows(conn, settled=True)
            capture.drop_orphan_texts(conn)   # the text of an instruction item the guard ignored (the older writer put it, no item refers to it)
        elif conn.execute("SELECT 1 FROM forgotten WHERE display IS NULL OR digest IS NULL").fetchone():   # a dry run says what that backfill will remove (the tombstone read as it will be given its fields)
            settled_ids = {table: forgotten_ids(conn, table, settled=True) for table in ("telemetry_events", "hook_events", "instruction_items")}
            settled = {table: len(ids) for table, ids in settled_ids.items() if ids}
    if not (conn.execute("SELECT 1 FROM telemetry_events WHERE key_version IS NULL LIMIT 1").fetchone() or conn.execute("SELECT 1 FROM hook_events WHERE key_version IS NULL LIMIT 1").fetchone()
            or conn.execute(f"SELECT 1 FROM telemetry_events WHERE {NO_DIGEST} LIMIT 1").fetchone()
            or conn.execute(f"SELECT 1 FROM instruction_items WHERE {FORGOTTEN} LIMIT 1").fetchone()):
        if not settled:
            return {"repaired": 0}
        out = {"repaired": 0, "tombstoned": settled, "late_rows": late_figures({}, settled)}
        if dry_run:
            out["removed_ids"] = {table: ids for table, ids in settled_ids.items() if table != "instruction_items"}
        return out
    tombstoned = tombstoned_rows(conn, dry_run=dry_run, exclude=settled_ids)   # first: a row of a forgotten session is not given a key
    for table, number in settled.items():
        tombstoned[table] = tombstoned.get(table, 0) + number
    stats = event_keys(conn, late_only=True, dry_run=dry_run)
    removed_ids = None
    if dry_run:   # the rows a write would remove (a late copy, a row of a forgotten session), for a dry run that counts what a write will find
        removed_ids = {table: set(stats[table].get("removed_ids", ())) for table in ("telemetry_events", "hook_events")}
        for table, key in (("telemetry_events", "event_id"), ("hook_events", "hook_id")):
            removed_ids[table] |= forgotten_ids(conn, table) | settled_ids.get(table, set())
    if dry_run:   # the rows that have no digest and are not removed above
        repaired = max(0, conn.execute(f"SELECT COUNT(*) FROM telemetry_events WHERE {NO_DIGEST} AND NOT {forgotten_sql(conn, 'telemetry_events')}").fetchone()[0]
                       - stats["telemetry_events"]["duplicates_digestless"])   # only a copy that would have been given a digest is a digest the write does not give
    else:
        repaired = digest_rows(conn)
        if repaired:
            db.bump(conn, "capture", "late_rows_repaired", repaired)
    out = {"repaired": repaired, "rekeyed": sum(t["rekeyed"] for t in stats.values()), "duplicates": sum(t["duplicates"] for t in stats.values()),
           "kept_distinct": sum(t["kept_distinct"] for t in stats.values()), "tombstoned": tombstoned, "late_rows": late_figures(stats, tombstoned)}
    if removed_ids is not None:
        out["removed_ids"] = removed_ids
    return out


def ownership(conn) -> dict:
    """Level 10 (see the module docstring): the display form of each tombstone, and the guards that keep an older writer from taking a forgotten session back, installed again in their
    present form (a store an earlier build created has them in an older form or not at all)."""
    add_column(conn, "forgotten", "display TEXT")
    shown = backfill_display(conn)
    for name in TOMBSTONE_TRIGGERS:
        conn.execute(f"DROP TRIGGER IF EXISTS {name}")
    for statement in REPLAY_GUARD + TOMBSTONE_GUARD:
        conn.execute(statement)
    return {"display_forms": shown, "guards": len(TOMBSTONE_TRIGGERS)}


def tombstone_rows(conn) -> dict:
    """Level 11 (see the module docstring): the rows of every session that was forgotten and are there, whatever their key version says (the guards of level 10 stop the next), and the display
    form and digest of each tombstone that has none, which the condition for a session's rows reads. A data level, a level of its own so that a store that is at level 10 already (an earlier
    build wrote it without this cleanup) is cleaned too, and so that a preview says how many rows it will remove (the twelfth Codex review, should-fix 4)."""
    shown = backfill_display(conn)
    removed = tombstoned_rows(conn, settled=True)
    return {"display_forms": shown, "forgotten_rows_removed": sum(removed.values()), "forgotten_rows": removed}


def forgotten_preview(conn, exclude: dict | None = None) -> dict:
    """{table: rows} that level 11 would remove, counted and not removed: the rows of every tombstoned session, where a tombstone that has no display form or digest yet (the deployed `forget`
    wrote it, or level 10 has not run) is read as it will be given them (`projected_marks`), by the condition the write uses (`forgotten_sql`). <exclude> ({table: ids}) holds the rows an
    earlier level removes first (level 8 removes the rows an older writer stored of a forgotten session: they are not there for level 11 to count again). A read-only connection is enough."""
    if not conn.execute("SELECT 1 FROM forgotten LIMIT 1").fetchone():
        return {}
    out: dict = {}
    for table in ("telemetry_events", "hook_events", "instruction_items"):
        if exclude and exclude.get(table):
            count = len(forgotten_ids(conn, table, settled=True) - exclude[table])
        else:
            count = conn.execute(f"SELECT COUNT(*) FROM {table} WHERE {forgotten_sql(conn, table)}").fetchone()[0]
        if count:
            out[table] = count
    return out


def exact_times(conn) -> dict:
    """Level 9 (see the module docstring): the column that holds an event's exact time in nanoseconds. A row stored before it has none."""
    return {"added": add_column(conn, "telemetry_events", "at_ns TEXT")}


# The views of level 14. The version 1 views keep their columns and list this machine's sessions only, which is what they listed before another machine's logs could be read; the
# version 2 views list every machine and say which.
_SESSION_COLUMNS = ("session_id, harness, kind, home, scope, cwd, title, parent_session_id, first_at, last_at, turn_count, event_count, log_state, gone_at, account_uuid, org_uuid")
_TURN_COLUMNS = ("t.session_id, t.idx, t.uid, t.source, t.kind, t.label, t.input, t.at, t.absorbed, t.reply, t.reply_at, t.reply_words, t.tools, t.verdict, t.rule, t.asks, "
                 "t.signal_task, t.cwd")
_TURNS_FROM = "FROM turns t JOIN sessions s ON s.session_id = t.session_id AND s.current_source_id = t.source_id"
_MACHINE = "CASE WHEN {0}machine = '' THEN 'local' ELSE {0}machine END AS machine"


def _local(table: str) -> str:
    """A row of this machine: of a session read from this machine, and not from a log of another one that was set aside."""
    return (f"NOT EXISTS (SELECT 1 FROM sessions s WHERE s.session_id = {table}.session_id AND s.machine <> '') "
            f"AND NOT EXISTS (SELECT 1 FROM sources src WHERE src.source_id = {table}.source_id AND src.machine <> '')")


MACHINE_VIEWS = {
    "v1_sessions": f"SELECT {_SESSION_COLUMNS} FROM sessions WHERE machine = ''",
    "v1_turns": f"SELECT {_TURN_COLUMNS} {_TURNS_FROM} WHERE s.machine = ''",
    "v1_tool_io": ("SELECT session_id, tool_use_id, tool_name, call_at, result_at, args, args_len, args_cut, result, result_len, result_cut, is_error, hidden, masked FROM tool_io "
                   f"WHERE {_local('tool_io')}"),
    "v1_instruction_items": f"SELECT session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s FROM instruction_items WHERE {_local('instruction_items')}",
    "v1_request_configs": ("SELECT c.session_id, c.at, c.query_source, c.model, c.effort, c.version, c.shape_hash, s.system_hashes, s.tool_count, c.params "
                           f"FROM request_configs c LEFT JOIN request_shapes s ON s.shape_hash = c.shape_hash WHERE {_local('c')}"),
    "v2_sessions": f"SELECT {_SESSION_COLUMNS}, {_MACHINE.format('')} FROM sessions",
    "v2_turns": f"SELECT {_TURN_COLUMNS}, {_MACHINE.format('s.')} {_TURNS_FROM}",
}


def machines(conn) -> dict:
    """Level 14: which machine a log and a session came from ('' is this one, so every row already there is right), and the views that go with it."""
    for table in ("sources", "sessions"):
        add_column(conn, table, "machine TEXT NOT NULL DEFAULT ''")
    for name, select in MACHINE_VIEWS.items():
        conn.execute(f"DROP VIEW IF EXISTS {name}")
        conn.execute(f"CREATE VIEW {name} AS {select}")
    return {}


# Level 15: a row of a source that moved to another machine is still this machine's when it was read before the move (`sources.left_offset`).
def _read_here(table: str) -> str:
    return (f"NOT EXISTS (SELECT 1 FROM sessions s WHERE s.session_id = {table}.session_id AND s.machine <> '') "
            f"AND NOT EXISTS (SELECT 1 FROM sources src WHERE src.source_id = {table}.source_id AND src.machine <> '' AND COALESCE({table}.offset >= src.left_offset, 1))")


MOVED_VIEWS = {
    "v1_instruction_items": f"SELECT session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s FROM instruction_items WHERE {_read_here('instruction_items')}",
    "v1_request_configs": ("SELECT c.session_id, c.at, c.query_source, c.model, c.effort, c.version, c.shape_hash, s.system_hashes, s.tool_count, c.params "
                           f"FROM request_configs c LEFT JOIN request_shapes s ON s.shape_hash = c.shape_hash WHERE {_read_here('c')}"),
}


def moved_copies(conn) -> dict:
    """Level 15: what the store keeps about a log that moved to another machine (`copies.py`): the hash of the bytes read, when the other machine began to go on and how far
    this machine's file had been read. No row is changed."""
    for column in ("read_hash TEXT", "left_at REAL", "left_offset INTEGER"):
        add_column(conn, "sources", column)
    for name, select in MOVED_VIEWS.items():
        conn.execute(f"DROP VIEW IF EXISTS {name}")
        conn.execute(f"CREATE VIEW {name} AS {select}")
    return {}


def preview(conn) -> dict:
    """What the first writable open of a store by this version would do to the rows already there, counted and not done (a read-only connection is enough): `levels` (the data
    levels it lacks), the keys of the telemetry rows and the hook rows it would give a new key (`telemetry_events`, `hook_events`: `rekeyed`, `moved_aside`, `kept_distinct`,
    `unproven`), the telemetry rows it would give a session digest (`rows_digested`), and those among them whose `session_id` column it would rewrite to the form masking gives it
    (`session_ids_rewritten`: the very rows a `remask` preview counts as changed for that column alone, which the open has already done by the time a `remask --go` runs). {} when
    nothing is pending."""
    levels = schema.pending_data_levels(conn)
    if not levels:
        return {}
    out: dict = {"levels": levels}
    if 7 in levels:
        out.update(event_keys(conn, dry_run=True))
        for table in ("telemetry_events", "hook_events"):
            for name in ("removed_ids", "duplicates_digestless"):
                out[table].pop(name, None)
    removed_first: dict = {}   # what level 8 removes before it gives any row a digest: the rows an older writer stored since level 7 of a forgotten session (a store left at level 7)
    if 8 in levels and 7 not in levels:
        removed_first = {table: forgotten_ids(conn, table) for table in ("telemetry_events", "hook_events", "instruction_items")}
    if 11 in levels:
        out["forgotten_rows"] = forgotten_preview(conn, removed_first)
    late = None
    if 8 in levels and 7 not in levels:   # a store left at level 7: the rows an older writer stored since are the ones level 8 gives their key first (when level 7 is pending too, every row is read there)
        late = event_keys(conn, late_only=True, dry_run=True)
    if 8 in levels:
        digested = rewritten = 0
        for session, number in conn.execute("SELECT session_id, COUNT(*) FROM telemetry_events WHERE session_id <> '' AND instr(session_id, '[masked:') = 0 "
                                            "AND instr(session_id, 'characters cut ...]') = 0 GROUP BY session_id").fetchall():
            digested += number
            if capture.display_id(session) != session:
                rewritten += number
        removed_ids = list(removed_first.get("telemetry_events", ())) + (list(late["telemetry_events"].get("removed_ids", ())) if late is not None else [])   # every projected removal (a forgotten session's row, a late copy of a row that is there)
        for event_id in dict.fromkeys(removed_ids):   # a row level 8 removes is given no digest
            session = conn.execute("SELECT session_id FROM telemetry_events WHERE event_id = ?", (event_id,)).fetchone()[0]
            if session and "[masked:" not in session and "characters cut ...]" not in session:
                digested -= 1
                rewritten -= capture.display_id(session) != session
        out["rows_digested"], out["session_ids_rewritten"] = digested, rewritten
        if late is not None:
            out["late_rows"] = late_figures(late, tombstoned_rows(conn, dry_run=True))
    return out


def applied(conn, expected: dict) -> dict:
    """What the upgrade this store has just had did to its rows, as the transactions that applied it recorded it (`schema.level_report`), in the shape of `preview` (<expected>, which
    was counted before the open). The two differ when a row was stored between the count and the open: the figures a write run reports are the transaction's own, not the count's.
    The count when a level has no record (applied by a build that kept none)."""
    out: dict = {"levels": expected["levels"]}
    if 7 in expected["levels"]:
        seven = schema.level_report(conn, 7)
        if seven is None:
            return expected
        out.update({table: seven[table] for table in ("telemetry_events", "hook_events") if table in seven})
    if 11 in expected["levels"]:
        eleven = schema.level_report(conn, 11)
        if eleven is None:
            return expected
        out["forgotten_rows"] = eleven.get("forgotten_rows", {})
    if 8 in expected["levels"]:
        eight = schema.level_report(conn, 8)
        if eight is None:
            return expected
        out["rows_digested"], out["session_ids_rewritten"] = eight["digested"], eight["session_ids_rewritten"]
        if "late_rows" in expected:
            out["late_rows"] = eight.get("late_rows", expected["late_rows"])   # the rows the writer stored between the count and the open are in the transaction's figures
    return out
