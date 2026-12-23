"""A forgotten session stays forgotten against an older writer (the ninth review, must-fix 3).

`forget` removes a session's rows, the rows that carried the replay keys among them, and writes a tombstone. This version's spool readers skip a tombstoned session's lines. The deployed
readers do not know the tombstone, so a rolled-back daemon that read the spool files again found nothing to skip and stored the session's events and prompts anew, and the repair then
gave them keys like any other row. The store now ignores an older writer's insert of a tombstoned session's telemetry row, hook row and instruction item (`upgrade.TOMBSTONE_GUARD`;
the text a hook line brought with an item is removed when no other item refers to it), and the repair removes what got past the guard. The writers here are the deployed `telemetry.py`
and `hooks.py` (`tests/fixtures/deployed_b90454a/`), called on a connection of their own, as a rolled-back ingest would, without the reader that checks the tombstone. Every id and text
is made up."""

from __future__ import annotations

import json
import sqlite3
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, db, forget, instructions, schema, upgrade  # noqa: E402
from test_telemetry import one_event_body  # noqa: E402
from test_upgrade_keys import FromMain, Hooks, api_request  # noqa: E402

OTHER = "s-2"


class Telemetry(FromMain):
    def main_stores(self, body: dict) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def migrated_and_forgotten(self, session: str = "s-1") -> None:
        """A store the deployed writer wrote two sessions into, opened by this version, and one session forgotten."""
        self.main_send(api_request(sequence=1, session=session))
        self.main_send(api_request(sequence=2, session=OTHER))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        forget.forget(self.conn, session, vacuum=False)
        self.assertEqual(self.rows("SELECT session_id, sequence FROM telemetry_events"), [{"session_id": OTHER, "sequence": 2}])

    def test_the_deployed_writer_that_reads_the_spool_again_does_not_take_the_forgotten_session_back(self):
        self.migrated_and_forgotten()
        self.assertEqual(self.main_stores(api_request(sequence=1, session="s-1")), 0)   # what it read before the forget
        self.assertEqual(self.main_stores(api_request(sequence=9, session="s-1")), 0)   # and an event of the session that goes on
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = 's-1'"), 0)

    def test_another_session_is_stored_as_ever_and_so_is_one_whose_id_only_looks_like_it(self):
        self.migrated_and_forgotten()
        self.assertEqual(self.main_stores(api_request(sequence=8, session=OTHER)), 1)
        self.assertEqual(self.main_stores(api_request(sequence=3, session="s-1x")), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 3)

    def test_a_row_that_got_past_the_guard_is_removed_by_the_repair_and_counted(self):
        self.migrated_and_forgotten()
        self.conn.execute("DROP TRIGGER telemetry_events_forgotten")   # (a store whose guard was not there yet)
        self.assertEqual(self.main_stores(api_request(sequence=9, session="s-1")), 1)
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["tombstoned"], {"telemetry_events": 1})
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = 's-1'"), 0)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'late_rows_forgotten:telemetry_events'"), 1)
        self.assertEqual(report["rekeyed"], 0, "a row of a forgotten session is not given a key")

    def test_this_version_s_own_reader_still_skips_the_session(self):
        self.migrated_and_forgotten()
        self.head_send(api_request(sequence=5, session="s-1"))
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = 's-1'"), 0)


class HookRows(Hooks):
    def both(self) -> list[dict]:
        """The three lines of s-1 and one of the other session."""
        base = self.lines()
        return base + [{**base[0], "session_id": OTHER, "at": 1796261370.5}]

    def main_stores(self, lines) -> int:
        """The deployed writer's own insert of each line (its reader, which does not know the tombstone), on a connection of its own."""
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            blobs = instructions.Blobs(raw)
            return sum(self.main_hooks.insert(raw, {**line, "received_at": 5.0}, time.time(), blobs) for line in lines)
        finally:
            raw.close()

    def migrated_and_forgotten(self) -> None:
        self.write_spool(self.both())
        self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs"), 1)
        forget.forget(self.conn, "s-1", vacuum=False)
        self.assertEqual(self.rows("SELECT session_id FROM hook_events"), [{"session_id": OTHER}])
        self.assertEqual((self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM blobs")), (0, 0))

    def test_the_deployed_writer_that_reads_the_hook_spool_again_does_not_take_the_forgotten_session_back(self):
        self.migrated_and_forgotten()
        self.assertEqual(self.main_stores(self.lines()), 0)   # none of the three rows
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE session_id = 's-1'"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), 0, "the instruction item a hook line also creates is not stored either")
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs"), 1, "the guard only ignores the item: the text is not deleted under a live session that the older writer's cache would not put again")
        with db.transaction(self.conn):
            upgrade.repair_late_rows(self.conn)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs"), 0, "and the repair removes the text no item refers to")

    def test_the_text_another_session_has_is_kept_when_the_forgotten_session_s_item_is_ignored(self):
        self.write_spool(self.lines())
        self.upgrade()
        self.main_stores(self.lines())
        self.main_stores([{**self.lines()[2], "session_id": OTHER}])   # the other session loaded the same file
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), 2)
        forget.forget(self.conn, "s-1", vacuum=False)
        self.assertEqual((self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM blobs")), (1, 1))
        self.main_stores([self.lines()[2]])
        self.assertEqual((self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM blobs")), (1, 1))

    def test_what_got_past_the_guard_is_removed_by_the_repair_with_the_text_nothing_refers_to(self):
        self.migrated_and_forgotten()
        for name in ("hook_events_forgotten", "instruction_items_forgotten"):
            self.conn.execute(f"DROP TRIGGER {name}")
        self.main_stores(self.lines())
        self.assertEqual((self.one("SELECT COUNT(*) FROM hook_events WHERE session_id = 's-1'"), self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM blobs")),
                         (3, 1, 1))
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["tombstoned"], {"hook_events": 3, "instruction_items": 1})
        self.assertEqual((self.one("SELECT COUNT(*) FROM hook_events WHERE session_id = 's-1'"), self.one("SELECT COUNT(*) FROM instruction_items"), self.one("SELECT COUNT(*) FROM blobs")),
                         (0, 0, 0))
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 1, "the other session's row stays")

    def test_the_guard_ignores_nothing_when_no_session_was_forgotten(self):
        self.write_spool(self.lines())
        self.upgrade()
        self.assertEqual(self.main_stores(self.both()), 4)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), 1)


class CachingBlobs(instructions.Blobs):
    """The deployed `Blobs` remembered the hashes it had put and did not ask the store again: a text that a trigger removed afterwards was not put a second time."""

    def __init__(self, conn):
        super().__init__(conn)
        self.seen: set = set()

    def put(self, text, kind, now, *, full_hash=None):
        digest = full_hash or instructions.sha256_text(text)
        if digest in self.seen:
            return digest
        self.seen.add(digest)
        return super().put(text, kind, now, full_hash=full_hash)


class TheItemsText(Hooks):
    """The tenth Opus review, nit 1: the guard deleted the text a forgotten session's ignored item had brought, and the deployed cache then skipped the put for a live session that loads the
    same file in the same tick: its item stayed without a text. The guard only ignores the item now; the repair removes the text no item refers to."""

    def test_a_live_session_that_loads_the_file_next_keeps_its_text(self):
        lines = self.lines()
        self.write_spool(lines)
        self.upgrade()
        forget.forget(self.conn, "s-1", vacuum=False)
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            blobs = CachingBlobs(raw)
            self.main_hooks.insert(raw, {**lines[2], "received_at": 5.0}, time.time(), blobs)                           # the forgotten session's line: its item is ignored
            self.main_hooks.insert(raw, {**lines[2], "session_id": OTHER, "received_at": 5.0}, time.time(), blobs)      # the live session's line: its cache skips the put
        finally:
            raw.close()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE hash NOT IN (SELECT hash FROM blobs)"), 0, "the live item has its text")
        with db.transaction(self.conn):
            upgrade.repair_late_rows(self.conn)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE hash NOT IN (SELECT hash FROM blobs)"), 0, "and the repair leaves the text a live item refers to")


LONG = "session-" + "x" * 130 + "m" * 200 + "y" * 60   # an id masking cuts at 200 characters (the head and the tail are kept): its display form is not the id


def long_id(middle: str) -> str:
    """An id that differs from another only in the part the cut takes out: two sessions that share a display form."""
    return "session-" + "x" * 130 + middle * 200 + "y" * 60


class Ownership(FromMain):
    """The tenth Codex review, must-fix 4: two forget paths still lacked protection. A store an earlier build created had none of the three triggers after a writable open (level 7 had
    installed them only in the build that had them), and a row the deployed writer stores from a line this version's receiver wrote holds the display form of the session id and no digest,
    so the guard and the cleanup, which compared it to the whole id of the tombstone, did not see it (level 10)."""

    def main_stores(self, body: dict) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def triggers(self) -> set:
        return {row[0] for row in self.conn.execute("SELECT name FROM sqlite_master WHERE type = 'trigger'")}

    def test_a_store_an_earlier_build_made_gets_the_three_forget_triggers_on_its_next_writable_open(self):
        """An empty store at level 9 that has none of them (created by the build before the guard): a writable open installs them in a level of their own."""
        self.conn.close()
        raw = sqlite3.connect(self.where.db)
        for name in upgrade.TOMBSTONE_TRIGGERS:
            raw.execute(f"DROP TRIGGER IF EXISTS {name}")
        raw.execute("ALTER TABLE forgotten DROP COLUMN display")
        raw.execute("UPDATE meta SET value = '9' WHERE key = 'additive_level'")
        raw.commit()
        raw.close()
        self.upgrade()
        self.assertTrue(set(upgrade.TOMBSTONE_TRIGGERS) <= self.triggers())
        self.assertEqual(schema.additive_level(self.conn), max(level for level, _name, _sql in schema.ADDITIVE))   # the top level the store has now: a later level does not change what these upgrades do
        self.assertTrue(upgrade.has_display(self.conn))

    def test_a_store_that_has_the_guard_of_an_earlier_form_gets_the_present_one(self):
        self.conn.execute("DROP TRIGGER instruction_items_forgotten")
        self.conn.execute("CREATE TRIGGER instruction_items_forgotten BEFORE INSERT ON instruction_items WHEN NEW.session_id IN (SELECT session_id FROM forgotten) "
                          "BEGIN DELETE FROM blobs WHERE hash = NEW.hash; SELECT RAISE(IGNORE); END")
        self.conn.execute("UPDATE meta SET value = '9' WHERE key = 'additive_level'")
        self.conn.close()
        self.upgrade()
        self.assertNotIn("DELETE", self.one("SELECT sql FROM sqlite_master WHERE name = 'instruction_items_forgotten'"))

    def test_a_row_the_deployed_writer_stores_with_the_display_form_of_a_forgotten_id_is_ignored(self):
        self.assertNotEqual(capture.display_id(LONG), LONG)
        body = one_event_body("claude_code.api_request", LONG, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "model": "model-a"})
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        forget.forget(self.conn, LONG, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)
        self.assertEqual(self.one("SELECT display FROM forgotten"), capture.display_id(LONG))
        self.read_again_from_the_start()
        self.main_ingest()   # the deployed reader takes the line this version's receiver wrote: the display form of the id, no digest
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)

    def test_two_sessions_that_share_a_display_form_are_both_ignored_when_one_was_forgotten_and_the_other_s_own_rows_stay(self):
        a, b = long_id("A"), long_id("B")
        self.assertEqual(capture.display_id(a), capture.display_id(b))
        for session in (a, b):
            self.head_send(one_event_body("claude_code.api_request", session, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "model": "model-a"}))
        self.assertEqual(self.head_ingest()["events"], 2)
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.rows("SELECT session_digest FROM telemetry_events"), [{"session_digest": capture.owner_digest(b)}], "the other session's row has its own digest and stays")
        self.read_again_from_the_start()
        self.main_ingest()   # the older writer's rows of the form say neither session: they are not stored (the forgotten one's text is the worse thing to leave)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)
        self.assertEqual(self.rows("SELECT session_digest FROM telemetry_events"), [{"session_digest": capture.owner_digest(b)}])

    def test_a_row_that_got_past_the_guard_is_removed_by_the_repair_by_the_display_form(self):
        a, b = long_id("A"), long_id("B")
        for session in (a, b):
            self.head_send(one_event_body("claude_code.api_request", session, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "model": "model-a"}))
        self.head_ingest()
        forget.forget(self.conn, a, vacuum=False)
        self.conn.execute("DROP TRIGGER telemetry_events_forgotten")
        self.read_again_from_the_start()
        self.main_ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 3, "the other session's row and the older writer's two (one for each line: they say neither session)")
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["tombstoned"], {"telemetry_events": 2})
        self.assertEqual(self.rows("SELECT session_digest FROM telemetry_events"), [{"session_digest": capture.owner_digest(b)}])

    def test_a_row_with_the_display_form_is_stored_as_ever_when_no_session_was_forgotten(self):
        self.head_send(one_event_body("claude_code.api_request", LONG, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "model": "model-a"}))
        self.head_ingest()
        self.read_again_from_the_start()
        self.main_ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_a_tombstone_the_deployed_forget_wrote_gets_its_display_form_from_the_repair(self):
        self.conn.execute("INSERT INTO forgotten(session_id, at, note) VALUES (?, 1.0, NULL)", (LONG,))
        with db.transaction(self.conn):
            upgrade.repair_late_rows(self.conn)
        self.assertEqual(self.one("SELECT display FROM forgotten WHERE session_id = ?", LONG), capture.display_id(LONG))


if __name__ == "__main__":
    unittest.main()
