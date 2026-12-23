"""Every repair of the rows an older writer stored after the upgrade is shown, by table, before and after (the ninth review, should-fix 1, and the Opus review, nit 4).

A `remask` dry run predicted no change for two prompt hooks that the write run then reduced to one, and the write report said `late_rows_repaired: 0` because it counted only the
digests given. The repair now has a dry run (`upgrade.repair_late_rows(dry_run=True)`) that counts what a write would do, and both runs report per table the rows re-keyed, kept apart
and removed (`upgrade.late_figures`): a late copy proved to be a row that is there, and the rows of a forgotten session. The same figures are in a `forget`, and in the level-8 record and
the preview of a store an interrupted upgrade left at level 7 (a late row that level 8 re-keyed was in neither). Every id and text is made up."""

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

from rstore import db, forget, hooks, remask, schema, telemetry, upgrade  # noqa: E402
from test_repair_proof import LateHooks, codex_export  # noqa: E402
from test_telemetry import one_event_body  # noqa: E402
from test_upgrade_keys import FromMain, api_request  # noqa: E402

NOW = 1796284800.0
ZERO = {"rekeyed": 0, "moved_aside": 0, "kept_distinct": 0, "removed": 0}


def figures(**kw) -> dict:
    return {**ZERO, **kw}


def late(telemetry_events: dict | None = None, hook_events: dict | None = None) -> dict:
    """The report of the repair: both tables, always (a table the repair did nothing to has the zeros)."""
    return {"telemetry_events": telemetry_events or ZERO, "hook_events": hook_events or ZERO}


class Hooks(LateHooks):
    def remask(self, dry_run: bool) -> dict:
        if dry_run:
            conn = db.connect(self.where.db, readonly=True)
            try:
                return remask.run(conn, self.where, tables=("hook_events",), dry_run=True, now=NOW)
            finally:
                conn.close()
        return remask.run(self.conn, self.where, tables=("hook_events",), dry_run=False, now=NOW)

    def test_two_prompts_the_preview_and_the_write_both_keep_are_both_reported_as_kept(self):
        self.head_reads(self.line("alpha text"))
        self.main_reads(self.line("beta text"))
        preview = self.remask(dry_run=True)
        self.assertEqual(preview["late_rows"], late(hook_events=figures(rekeyed=1, moved_aside=1)))
        written = self.remask(dry_run=False)
        self.assertEqual(written["late_rows"], preview["late_rows"])
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)
        self.assertNotIn("late_rows", self.remask(dry_run=False), "nothing is left to repair the second time")

    def test_a_late_copy_the_write_removes_is_in_the_preview_as_removed(self):
        self.head_reads(self.line("alpha text"))
        self.main_reads(self.line("alpha text"), self.line("gamma text", at=1796261399.5))
        preview = self.remask(dry_run=True)
        self.assertEqual(preview["late_rows"], late(hook_events=figures(rekeyed=1, removed=1)))
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3, "a dry run removes and re-keys nothing")
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE key_version IS NULL"), 2)
        written = self.remask(dry_run=False)
        self.assertEqual(written["late_rows"], preview["late_rows"])
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)

    def test_a_forget_reports_what_the_repair_did_to_the_late_rows_by_table(self):
        self.head_reads(self.line("alpha text"))
        self.main_reads(self.line("alpha text"), self.line("gamma text", at=1796261399.5))
        report = forget.forget(self.conn, "s-other", vacuum=False)
        self.assertEqual(report["late_rows"], late(hook_events=figures(rekeyed=1, removed=1)))


class Telemetry(FromMain):
    def main_stores(self, body: dict) -> None:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def migrated(self) -> None:
        self.main_send(api_request(sequence=1))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def test_the_preview_of_the_repair_is_what_the_write_run_does(self):
        self.migrated()
        self.main_stores(api_request(sequence=8))
        self.main_stores(api_request(sequence=1, session="s-gone"))
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES ('s-gone', 1.0)")
        peek = db.connect(self.where.db, readonly=True)
        try:
            preview = remask.run(peek, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        finally:
            peek.close()
        expected = late(telemetry_events=figures(rekeyed=1, removed=1))
        self.assertEqual(preview["late_rows"], expected)
        self.assertEqual(preview["late_rows_repaired"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 3, "nothing was written")
        written = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(written["late_rows"], expected)
        self.assertEqual(written["late_rows_repaired"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_a_dry_run_changes_no_row_and_no_counter(self):
        self.migrated()
        self.main_stores(api_request(sequence=8))
        before = (self.rows("SELECT event_id, ekey, key_version, session_digest FROM telemetry_events ORDER BY event_id"), self.rows("SELECT name, key, count FROM counters ORDER BY name, key"))
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(report["late_rows"], late(telemetry_events=figures(rekeyed=1)))
        self.assertEqual((self.rows("SELECT event_id, ekey, key_version, session_digest FROM telemetry_events ORDER BY event_id"), self.rows("SELECT name, key, count FROM counters ORDER BY name, key")), before)

    def test_a_store_with_nothing_late_reports_no_late_rows(self):
        self.migrated()
        peek = db.connect(self.where.db, readonly=True)
        try:
            report = remask.run(peek, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        finally:
            peek.close()
        self.assertNotIn("late_rows", report)
        self.assertEqual(report["late_rows_repaired"], 0)


class TheDryRunAddsUp(FromMain):
    """The tenth Codex review, should-fix 1, and the Opus review, nit 4: a sessionless late copy that the repair removes has no digest to give, so a dry run that took it off the count of
    digests to give said 0 where the write said 1; and a late copy the write removes before it masks was counted as a row the masking would change."""

    def main_stores(self, body: dict) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def dry(self, tables=("telemetry_events",)) -> dict:
        peek = db.connect(self.where.db, readonly=True)
        try:
            return remask.run(peek, self.where, tables=tables, dry_run=True, now=NOW)
        finally:
            peek.close()

    def test_a_sessionless_copy_beside_a_new_session_owned_row_gives_the_same_digest_count_in_the_dry_run_and_the_write(self):
        sessionless = codex_export(1796261361000000000, "codex.sse_event", session="", **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 100, "model": "model-a"})
        self.head_send(sessionless)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.main_stores(sessionless)   # the same request, stored again by the deployed writer: a copy that has no session, so no digest to give
        self.main_stores(api_request(sequence=3, session="s-9"))   # a new request of a session: the repair gives it its digest
        preview = self.dry()
        written = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual((preview["late_rows_repaired"], written["late_rows_repaired"]), (1, 1))
        self.assertEqual(preview["late_rows"], written["late_rows"])

    def test_a_late_copy_the_write_removes_is_not_counted_as_a_row_the_masking_would_change(self):
        body = api_request(sequence=3, session="s-9")
        self.head_send(body)
        self.head_ingest()
        self.main_stores(body)
        # the older writer's copy still holds a plain address in an attribute the present rules mask: the write removes the copy before it masks anything
        self.conn.execute("UPDATE telemetry_events SET attrs = json_set(attrs, '$.note', 'mail nobody@example.org') WHERE key_version IS NULL")
        self.conn.execute("UPDATE telemetry_events SET attrs = json_set(attrs, '$.note', 'mail [masked:email]') WHERE key_version IS NOT NULL")
        late_row = self.conn.execute("SELECT * FROM telemetry_events WHERE key_version IS NULL").fetchone()
        self.conn.execute("UPDATE telemetry_events SET ekey = ? WHERE event_id = ?", (telemetry.legacy_key(late_row), late_row["event_id"]))   # the key the older writer would have made of it: still its row
        preview = self.dry()
        written = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(preview["late_rows"]["telemetry_events"]["removed"], 1)
        self.assertEqual(preview["tables"]["telemetry_events"]["changed"], written["rows_changed"])
        self.assertEqual(preview["tables"]["telemetry_events"]["rows"], written["tables"]["telemetry_events"]["rows"])
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)


class LevelEight(FromMain):
    """An upgrade that stopped after level 7, and the older writer that stored a request in between."""

    def interrupted(self) -> None:
        self.main_send(api_request(sequence=7))
        self.main_ingest()
        self.as_main_store()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)
        self.assertEqual(schema.ensure_additive(self.conn, below=8), [6, 7])
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(api_request(sequence=8)), time.time())   # stored in between: no key version
        finally:
            raw.close()

    def test_the_preview_counts_the_late_row_level_8_will_re_key_and_the_record_says_it_did(self):
        self.interrupted()
        self.assertEqual(schema.pending_data_levels(self.conn), [8, 11])
        preview = upgrade.preview(self.conn)
        self.assertEqual(preview["levels"], [8, 11])
        self.assertEqual(preview["late_rows"]["telemetry_events"], figures(rekeyed=1))
        schema.ensure_additive(self.conn)
        done = upgrade.applied(self.conn, preview)
        self.assertEqual(done["late_rows"], preview["late_rows"])
        self.assertEqual(json.loads(self.one("SELECT value FROM meta WHERE key = 'additive_8_report'"))["late_rows"]["telemetry_events"], figures(rekeyed=1))

    def test_a_late_row_between_the_count_and_the_open_is_in_the_transaction_s_figures_not_the_count(self):
        self.interrupted()
        preview = upgrade.preview(self.conn)
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(api_request(sequence=9)), time.time())
        finally:
            raw.close()
        schema.ensure_additive(self.conn)
        self.assertEqual(preview["late_rows"]["telemetry_events"]["rekeyed"], 1)
        self.assertEqual(upgrade.applied(self.conn, preview)["late_rows"]["telemetry_events"]["rekeyed"], 2)

    def test_a_store_that_lacks_level_7_too_has_no_late_rows_in_its_preview(self):
        self.main_send(api_request(sequence=7))
        self.main_ingest()
        self.as_main_store()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)
        self.assertNotIn("late_rows", upgrade.preview(self.conn))


if __name__ == "__main__":
    unittest.main()
