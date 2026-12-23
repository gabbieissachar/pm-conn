"""Rows of a forgotten session are removed by a data level, counted by a preview and reported by a write (the twelfth Codex review, should-fix 4).

Level 10 removed them, but it was no data level: a preview of a store at level 9 said nothing would change, a write reported nothing while it removed a row, and a store that was at level 10
already skipped the cleanup. Level 11 is the data level of the reconciliation: a preview counts the rows, the write's record says how many it removed, and a store at level 10 gets it too.
A repair that gives a tombstone its display form removes the settled rows of its session as well (events stored under a shortened id). Every id and text is made up."""

from __future__ import annotations

import sqlite3
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, schema, upgrade  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402

LONG = "session-" + "y" * 300


class Levels(Mixed):
    def forgotten_by_the_deployed_version(self, session: str) -> None:
        """A tombstone as the deployed `forget` writes it: the whole id, no display form, no digest."""
        self.conn.execute("INSERT INTO forgotten(session_id, at, note) VALUES (?, 1.0, 'forgotten by the deployed version')", (session,))
        self.conn.execute("UPDATE forgotten SET display = NULL, digest = NULL WHERE session_id = ?", (session,))

    def left_at(self, level: int) -> None:
        self.conn.close()
        raw = sqlite3.connect(self.where.db)
        raw.execute("UPDATE meta SET value = ? WHERE key = 'additive_level'", (str(level),))
        raw.commit()
        raw.close()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)

    def test_a_preview_counts_the_rows_of_a_forgotten_session_and_the_write_reports_them_from_level_9_and_from_level_10(self):
        for level in (9, 10):
            with self.subTest(level=level):
                self.conn.execute("DELETE FROM telemetry_events")
                self.conn.execute("DELETE FROM forgotten")
                for session in (LONG, "s-kept"):
                    self.assertEqual(self.head_stores(request(session=session)), 1)
                self.forgotten_by_the_deployed_version(LONG)
                self.left_at(level)
                self.assertEqual(schema.pending_data_levels(self.conn), [11])
                preview = upgrade.preview(self.conn)
                self.assertEqual(preview["levels"], [11])
                self.assertEqual(preview["forgotten_rows"], {"telemetry_events": 1}, "the rows a write will remove, counted from the tombstone as it will be given its digest")
                schema.ensure_additive(self.conn)
                self.assertEqual(schema.additive_level(self.conn), max(level for level, _name, _sql in schema.ADDITIVE))   # the top level the store has now: a later level does not change what these upgrades do
                self.assertEqual(upgrade.applied(self.conn, preview)["forgotten_rows"], {"telemetry_events": 1})
                self.assertEqual([r[0] for r in self.conn.execute("SELECT session_id FROM telemetry_events")], ["s-kept"])

    def test_a_store_with_no_forgotten_session_has_nothing_to_count(self):
        self.head_stores(request(session="s-kept"))
        self.left_at(10)
        self.assertEqual(upgrade.preview(self.conn), {"levels": [11], "forgotten_rows": {}})
        schema.ensure_additive(self.conn)
        self.assertEqual(self.rows(), 1)


class Repair(Mixed):
    def test_the_repair_that_gives_a_tombstone_its_display_form_removes_the_settled_rows_of_its_session(self):
        self.assertEqual(self.head_stores(request(session=LONG)), 1)
        self.assertEqual(self.head_stores(request(session="s-kept")), 1)
        self.assertEqual(self.one("SELECT session_id FROM telemetry_events WHERE session_digest = ?", (capture.owner_digest(LONG),)), capture.display_id(LONG), "stored under the shortened id, settled")
        self.conn.execute("INSERT INTO forgotten(session_id, at, note) VALUES (?, 1.0, 'forgotten by a rolled-back deployed version')", (LONG,))
        self.conn.execute("UPDATE forgotten SET display = NULL, digest = NULL")
        report = self.repair()
        self.assertEqual(report["tombstoned"], {"telemetry_events": 1})
        self.assertEqual([r[0] for r in self.conn.execute("SELECT session_id FROM telemetry_events")], ["s-kept"])
        self.assertEqual(self.one("SELECT display FROM forgotten"), capture.display_id(LONG))


if __name__ == "__main__":
    unittest.main()
