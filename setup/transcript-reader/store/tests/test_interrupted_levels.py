"""An upgrade that stopped after level 7 can be finished, whatever the older writer stored in between (the twelfth Codex review, should-fix 3).

Level 8 looks for the twin of an untimed or free-form row an older writer stored since level 7, and the lookup read `at_ns`, a column level 9 adds: a store left at level 7 with such a row
failed to open ("no such column: at_ns"), and both remask modes exited 1 with the row and level 7 still there. Every id, number and text is made up."""

from __future__ import annotations

import sqlite3
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import schema, upgrade  # noqa: E402
from test_identity_proof import Mixed, log_record  # noqa: E402
from test_telemetry_simultaneous import export  # noqa: E402


class LevelSeven(Mixed):
    def left_at_level_7(self, *bodies: dict) -> None:
        """A store the deployed writer wrote, whose upgrade stopped after level 7, and the older writer that stored <bodies> in between (no key version)."""
        self.as_main_store()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)
        self.assertEqual(schema.ensure_additive(self.conn, below=8), [6, 7])
        for body in bodies:
            self.assertEqual(self.main_stores(body), 1)
        self.assertNotIn("at_ns", [r[1] for r in self.conn.execute("PRAGMA table_info(telemetry_events)")])

    def test_an_untimed_log_stored_after_level_7_is_found_by_a_preview_and_by_the_open(self):
        self.left_at_level_7(export(log_record("Progress: the parcel is on its way to the harbour", at=None, input_tokens=7)))
        preview = upgrade.preview(self.conn)
        self.assertEqual(preview["levels"], [8, 11])
        self.assertEqual(preview["late_rows"]["telemetry_events"]["rekeyed"], 1)
        schema.ensure_additive(self.conn)
        self.assertEqual(schema.additive_level(self.conn), max(level for level, _name, _sql in schema.ADDITIVE))   # the top level the store has now: a later level does not change what these upgrades do
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))

    def test_two_such_rows_that_say_one_thing_are_one_row_after_the_open_and_the_preview_said_so(self):
        text = "Progress: the parcel is on its way to the harbour"
        self.left_at_level_7(export(log_record(text, at=None, input_tokens=7, note_a="first")), export(log_record(text, at=None, input_tokens=7, note_b="second")))
        preview = upgrade.preview(self.conn)
        self.assertEqual(preview["late_rows"]["telemetry_events"]["removed"], 1)
        schema.ensure_additive(self.conn)
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))


if __name__ == "__main__":
    unittest.main()
