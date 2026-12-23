"""The rows of a session the deployed version forgot are gone once the store is opened by this version (the eleventh Codex review, must-fix 5).

The deployed `forget` writes a tombstone and removes the session's rows; the deployed readers know nothing of the tombstone and store the session's events again from the spool files. The first
upgrade (level 7) gave every row its key version, so the cleanup that looks for the rows an older writer stored since (`key_version IS NULL`) never saw them, and level 10 installed the guards
without looking at what was there. Level 10 now removes the rows of every forgotten session, settled or not, and gives a tombstone the deployed `forget` wrote its display form and its digest.
Every id and text is made up."""

from __future__ import annotations

import sqlite3
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, upgrade  # noqa: E402
from test_identity_proof import request  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402


class SettledRows(FromMain):
    def test_the_rows_of_a_session_the_deployed_version_forgot_are_removed_by_the_upgrade_and_another_session_keeps_its_own(self):
        for session in ("s-forgotten", "s-kept"):
            self.main_send(request(session=session))
        self.assertEqual(self.main_ingest()["events"], 2)
        self.as_main_store()
        raw = sqlite3.connect(self.where.db)
        raw.execute("INSERT INTO forgotten(session_id, at, note) VALUES ('s-forgotten', 1.0, 'forgotten by the deployed version')")   # its readers stored the session again afterwards
        raw.commit()
        raw.close()
        self.upgrade()
        self.assertEqual([r[0] for r in self.conn.execute("SELECT session_id FROM telemetry_events")], ["s-kept"])
        row = self.conn.execute("SELECT display, digest FROM forgotten").fetchone()
        self.assertEqual((row["display"], row["digest"]), (capture.display_id("s-forgotten"), capture.owner_digest("s-forgotten")), "the tombstone is given what the deployed forget did not write")
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'late_rows_forgotten:telemetry_events'"), 1)

    def test_a_row_whose_id_column_holds_the_display_form_is_of_the_session_whose_digest_the_tombstone_holds(self):
        long_id = "session-" + "x" * 300
        self.main_send(request(session=long_id))
        self.main_send(request(session="s-kept"))
        self.main_ingest()
        self.as_main_store()
        raw = sqlite3.connect(self.where.db)
        raw.execute("INSERT INTO forgotten(session_id, at, note) VALUES (?, 1.0, 'forgotten by the deployed version')", (long_id,))
        raw.commit()
        raw.close()
        self.upgrade()
        self.assertEqual([r[0] for r in self.conn.execute("SELECT session_id FROM telemetry_events")], ["s-kept"])

    def test_nothing_is_removed_when_no_session_was_forgotten(self):
        self.main_send(request(session="s-1"))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_the_repair_gives_a_tombstone_written_after_the_upgrade_its_display_form_and_digest(self):
        self.conn.execute("INSERT INTO forgotten(session_id, at, note) VALUES ('s-late', 1.0, 'forgotten by a rolled-back deployed version')")
        self.conn.execute("UPDATE forgotten SET display = NULL, digest = NULL")
        self.conn.commit() if self.conn.in_transaction else None
        with self.conn:
            upgrade.repair_late_rows(self.conn)
        row = self.conn.execute("SELECT display, digest FROM forgotten").fetchone()
        self.assertEqual((row["display"], row["digest"]), ("s-late", capture.owner_digest("s-late")))


if __name__ == "__main__":
    unittest.main()
