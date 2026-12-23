"""An older writer that comes back to an upgraded store (the eighth review, must-fix 1): the daemon rolled back to Conn's main branch, or an upgrade that stopped between two levels.

The deployed writer keys an event by a digest that holds the event's masked attributes; this version's key does not (so a change to the masking rules never makes an event a new row).
The upgrade gives each stored row the new key, so an older writer that is shown an event again finds no row under its own key and stores it a second time: a billed request counted
twice. Two things stop that. The row that was given a new key remembers the key it had (`legacy_key`), and a guard in the store skips the older writer's insert of that key: the
writer's own unique index did the same before the upgrade. And a row the older writer stores that is a new event (it has no `key_version`, which every row of this version has) is
found by that and given the key a fresh export of the event gets (`upgrade.repair_late_rows`), in both tables, whatever session it holds, and also by level 8, which an upgrade that
stopped after level 7 runs later. Every id and number is made up.
"""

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

from rstore import capture, db, hooks, schema, telemetry, upgrade  # noqa: E402
from test_telemetry import one_event_body  # noqa: E402
from test_upgrade_keys import FromMain, Hooks, api_request  # noqa: E402

LONG_ID = "session-" + "d" * 260   # longer than the 200 characters a display form keeps


class Rollback(FromMain):
    """A store the deployed version wrote and this version upgraded, and the deployed writer writes to it again."""

    def main_stores(self, body: dict) -> int:
        """The deployed writer takes an export's events into the store through a connection of its own, as a rolled-back ingest does (it knows none of this version's columns)."""
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def upgraded(self, *bodies: dict) -> None:
        """A store the deployed writer wrote `bodies` into (a request of seven tokens by default), opened by this version."""
        for body in bodies or (api_request(sequence=1),):
            self.main_send(body)
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def test_the_original_request_the_deployed_writer_is_shown_again_is_not_stored_a_second_time(self):
        body = api_request()
        self.upgraded(body)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.main_stores(body), 0)   # its own key is the one the row had: the store skips the insert, as the writer's unique index did
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.repair(), {"repaired": 0})   # nothing was stored, so nothing is left to repair
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))

    def test_the_guard_looks_only_at_the_older_writers_inserts_and_only_at_the_key_the_row_had(self):
        body = api_request()
        self.upgraded(body)
        self.assertEqual(self.main_stores(api_request(sequence=8)), 1)   # a new event is stored, as it must be
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.head_send(body)   # this version's own insert of the key the row has now is its own business
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_request_the_deployed_writer_stored_in_a_store_without_the_guard_is_found_to_be_the_row_it_repeats(self):
        """A late row that repeats a row of this version's own (it has no `legacy_key`: the key the deployed writer would give is worked out from the row) is removed too."""
        body = api_request(sequence=9)
        self.upgraded()
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))   # the row of the first upgrade and this one: two requests
        self.conn.execute("DELETE FROM telemetry_events WHERE sequence = 1")
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.main_stores(body), 1)   # nothing remembers the key the deployed writer makes for it: stored
        self.assertEqual(self.totals(), (2, 14, 1.0))
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"]), (1, 0))
        self.assertEqual(self.totals(), (1, 7, 0.5))   # it was the row that was there
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_duplicates:telemetry_events'"), 1)

    def test_a_resend_stored_by_the_deployed_writer_of_a_request_this_version_stored_is_removed(self):
        """The eighth Opus review, N4: head stored a request, the deployed writer ran again (a revert) and stored a resend of it, head started again: five rows and 27 tokens
        instead of four and 20. A late row whose key is held by this version's row of the same event (it has a sequence number, which is in the key) is that event."""
        request = api_request(sequence=9)
        self.upgraded()
        self.head_send(request)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.conn.execute("DROP TRIGGER telemetry_events_replay")   # (the guard remembers what the migrated rows had; this row was never given an older key)
        self.assertEqual(self.main_stores(request), 1)
        self.assertEqual(self.totals(), (3, 21, 1.5))
        report = self.repair()
        self.assertEqual((report["duplicates"], report["kept_distinct"]), (1, 0))
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_an_event_the_deployed_writer_tells_apart_by_its_attributes_is_kept_when_the_row_it_shares_a_key_with_has_another_key(self):
        first = one_event_body("claude_code.api_request", "s-1", **{"event.sequence": 7, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "request.note": "one"})
        other = one_event_body("claude_code.api_request", "s-1", **{"event.sequence": 7, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "request.note": "two"})
        self.upgraded(first)
        self.assertEqual(self.main_stores(other), 1)   # a different event to the writer: another key, so the guard lets it in
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"], report["kept_distinct"]), (0, 1, 0))
        self.assertEqual(self.totals(), (2, 14, 1.0))   # nothing is merged and nothing is deleted
        self.assertEqual(self.main_stores(other), 0)   # and the guard still skips the writer's insert of it, under the key the row remembers
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_new_request_the_deployed_writer_stores_is_given_the_key_a_fresh_export_gets(self):
        self.upgraded()
        later = api_request(sequence=8)
        self.assertEqual(self.main_stores(later), 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.assertIsNone(self.one("SELECT key_version FROM telemetry_events WHERE sequence = 8"))   # the deployed writer does not know the column
        report = self.repair()
        self.assertEqual((report["repaired"], report["rekeyed"]), (1, 1))
        self.assertEqual(self.one("SELECT key_version FROM telemetry_events WHERE sequence = 8"), schema.KEY_VERSION)
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events WHERE sequence = 8"), telemetry.normalize_logs(later)[0]["ekey"])
        self.head_send(later)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_an_upgrade_that_stopped_after_level_7_gives_the_request_stored_in_between_its_key_at_level_8(self):
        """The writer came back after level 7 and before level 8: the row it stored kept its obsolete key, and sending the request again made a third row."""
        self.main_send(api_request(sequence=7))
        self.main_ingest()
        self.as_main_store()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)
        self.assertEqual(schema.ensure_additive(self.conn, below=8), [6, 7])   # the upgrade stops after level 7 (level 6 is the SQL one the deployed version does not have)
        self.assertEqual(schema.additive_level(self.conn), 7)
        later = api_request(sequence=8)
        self.assertEqual(self.main_stores(later), 1)   # the deployed writer is running again
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.assertEqual(schema.ensure_additive(self.conn), list(range(8, max(level for level, _name, _sql in schema.ADDITIVE) + 1)))   # the next open applies the rest
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events WHERE sequence = 8"), telemetry.normalize_logs(later)[0]["ekey"])
        self.assertEqual(self.one("SELECT key_version FROM telemetry_events WHERE sequence = 8"), schema.KEY_VERSION)
        self.assertEqual(self.one("SELECT session_digest FROM telemetry_events WHERE sequence = 8"), capture.owner_digest("s-1"))
        self.head_send(later)   # sent again to this version
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        zero = {"rekeyed": 0, "moved_aside": 0, "kept_distinct": 0, "removed": 0}
        self.assertEqual(self.one("SELECT value FROM meta WHERE key = 'additive_8_report'") and json.loads(self.one("SELECT value FROM meta WHERE key = 'additive_8_report'"))["late_rows"],
                         {"telemetry_events": {**zero, "rekeyed": 1}, "hook_events": zero})

    def test_a_request_with_no_session_the_deployed_writer_stores_later_is_given_its_key_too(self):
        """A row of no session has no digest, so it was never found as a late row; the key version finds it."""
        sessionless = one_event_body("claude_code.api_request", "", **{"event.sequence": 5, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5})
        self.upgraded()
        self.assertEqual(self.main_stores(sessionless), 1)
        self.assertIsNone(self.one("SELECT key_version FROM telemetry_events WHERE session_id = ''"))
        report = self.repair()
        self.assertEqual(report["rekeyed"], 1)
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events WHERE session_id = ''"), telemetry.normalize_logs(sessionless)[0]["ekey"])
        self.head_send(sessionless)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_id = ''"), 1)

    def test_a_late_row_of_a_session_whose_id_is_cut_is_compared_with_the_row_under_the_display_form(self):
        body = one_event_body("claude_code.api_request", LONG_ID, **{"event.sequence": 2, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5})
        self.upgraded()
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        shown = capture.display_id(LONG_ID)
        self.assertNotEqual(shown, LONG_ID)
        self.assertEqual(self.one("SELECT session_id FROM telemetry_events WHERE sequence = 2"), shown)
        self.conn.execute("DELETE FROM telemetry_events WHERE session_id = 's-1'")   # (the row of the first upgrade is not the one under test)
        self.assertEqual(self.main_stores(body), 1)   # the deployed writer stores the whole id: another scope than the row's, which holds the display form
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        report = self.repair()
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_the_repair_is_idempotent_and_cheap_when_there_is_nothing_to_do(self):
        self.upgraded()
        self.assertEqual(self.main_stores(api_request(sequence=8)), 1)
        self.assertEqual(self.repair()["rekeyed"], 1)
        self.assertEqual(self.repair(), {"repaired": 0})
        plan = " ".join(r[3] for r in self.conn.execute("EXPLAIN QUERY PLAN SELECT 1 FROM telemetry_events WHERE key_version IS NULL LIMIT 1"))
        self.assertIn("telemetry_events_late", plan)   # the rows with no key version are an index lookup, not a scan


class HooksRollback(Hooks):
    """The same for the hook table."""

    def test_a_line_the_deployed_writer_is_shown_again_is_not_stored_a_second_time(self):
        self.write_spool(self.lines())
        self.assertEqual(self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 3)
        self.as_main_store()
        self.upgrade()
        self.read_again_from_the_start()
        self.assertEqual(self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)   # a rolled-back daemon reads the files again
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)
        self.read_again_from_the_start()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)

    def test_a_new_line_the_deployed_writer_stores_is_given_the_key_its_line_gets_and_a_replay_adds_nothing(self):
        self.write_spool(self.lines()[:2])
        self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())
        self.as_main_store()
        self.upgrade()
        self.write_spool(self.lines()[2:])
        self.assertEqual(self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 1)   # the rolled-back daemon reads the new line
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE key_version IS NULL"), 1)
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["rekeyed"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE key_version IS NULL"), 0)
        self.read_again_from_the_start()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)   # this version reads every line again: all three are rows already
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)

    def test_a_late_line_whose_row_is_stored_under_this_versions_key_is_removed_as_the_second_copy(self):
        self.write_spool(self.lines())
        self.upgrade()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 3)
        self.conn.execute("DROP TRIGGER hook_events_replay")   # (no guard: a store whose rows were never given an older key to remember)
        self.read_again_from_the_start()
        self.assertEqual(self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 6)
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["duplicates"], 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)


if __name__ == "__main__":
    unittest.main()
