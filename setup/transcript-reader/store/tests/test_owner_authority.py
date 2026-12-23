"""A known digest says whose a row is, and a display form never deletes another session's rows (the thirteenth Codex review, must-fix 1).

Two sessions whose ids differ only where the 200-character display cap cuts share one display form in the `session_id` column and have two digests. A tombstone for the displayed form (or any
tombstone whose digest is neither of theirs) is theirs by no evidence: level 11 matched the column alone and deleted both, and so did the repair that gives a tombstone the deployed `forget` wrote
its fields. A row with no digest is still told by the id column and by the display form of a forgotten id (`forget` does the same). A dry run says every deletion a write makes, and the two
agree. Every id and text is made up."""

from __future__ import annotations

import sqlite3
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, db, schema, upgrade  # noqa: E402
from test_forget_identity import ONE, TWO  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402

SHARED = capture.display_id(ONE)


class TwoOwners(Mixed):
    def two_sessions(self) -> None:
        for session in (ONE, TWO):
            self.assertEqual(self.head_stores(request(session=session)), 1)
        self.assertEqual(self.rows(), 2)
        self.assertEqual(self.one("SELECT COUNT(DISTINCT session_id) FROM telemetry_events"), 1, "one display form")
        self.assertEqual(self.one("SELECT COUNT(DISTINCT session_digest) FROM telemetry_events"), 2, "two digests")

    def tombstone(self, session: str, *, as_deployed: bool) -> None:
        """A tombstone: as this version's `forget` writes it (digest and display form), or as the deployed `forget` does (neither)."""
        self.conn.execute("INSERT OR REPLACE INTO forgotten(session_id, at, note, digest, display) VALUES (?, 1.0, 'forgotten', ?, ?)",
                          (session, None if as_deployed else capture.owner_digest(session), None if as_deployed else capture.display_id(session)))

    def left_at(self, level: int) -> None:
        self.conn.close()
        raw = sqlite3.connect(self.where.db)
        raw.execute("UPDATE meta SET value = ? WHERE key = 'additive_level'", (str(level),))
        raw.commit()
        raw.close()
        self.conn = sqlite3.connect(self.where.db, isolation_level=None)
        self.conn.row_factory = sqlite3.Row
        self.addCleanup(self.conn.close)

    def kept(self) -> list:
        return sorted(row[0] for row in self.conn.execute("SELECT session_digest FROM telemetry_events"))


class TheDisplayedId(TwoOwners):
    def test_level_11_keeps_both_owners_of_a_display_form_that_was_forgotten_as_such(self):
        for as_deployed in (False, True):
            for level in (9, 10):
                with self.subTest(as_deployed=as_deployed, level=level):
                    self.conn.execute("DELETE FROM telemetry_events")
                    self.conn.execute("DELETE FROM forgotten")
                    self.two_sessions()
                    self.tombstone(SHARED, as_deployed=as_deployed)
                    self.left_at(level)
                    self.assertEqual(upgrade.preview(self.conn)["forgotten_rows"], {}, "no row is theirs by their digest")
                    schema.ensure_additive(self.conn)
                    self.assertEqual(schema.additive_level(self.conn), max(level for level, _name, _sql in schema.ADDITIVE))   # the top level the store has now: a later level does not change what these upgrades do
                    self.assertEqual(self.rows(), 2)
                    self.assertEqual(self.one("SELECT COUNT(*) FROM counters WHERE name = 'capture' AND key LIKE 'late_rows_forgotten:%'"), 0)

    def test_the_repair_that_gives_a_deployed_tombstone_its_fields_keeps_both_owners_and_says_so(self):
        self.two_sessions()
        self.tombstone(SHARED, as_deployed=True)
        predicted = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(predicted.get("tombstoned", {}), {})
        written = self.repair()
        self.assertEqual(written.get("tombstoned", {}), {})
        self.assertEqual(self.rows(), 2)

    def test_a_row_that_has_no_digest_is_still_told_by_the_display_form_of_a_forgotten_id(self):
        self.two_sessions()
        self.conn.execute("UPDATE telemetry_events SET session_digest = NULL")   # what an earlier build stored: the display form and no owner
        self.tombstone(ONE, as_deployed=False)
        self.assertEqual(upgrade.tombstoned_rows(self.conn, dry_run=True, settled=True), {"telemetry_events": 2})
        self.assertEqual(upgrade.tombstoned_rows(self.conn, settled=True), {"telemetry_events": 2})
        self.assertEqual(self.rows(), 0)


class TheDeployedForgetOfOneOwner(TwoOwners):
    def test_a_dry_run_names_the_one_row_a_write_removes_and_both_keep_the_other_owner(self):
        self.two_sessions()
        first = self.one("SELECT event_id FROM telemetry_events WHERE session_digest = ?", (capture.owner_digest(ONE),))
        self.tombstone(ONE, as_deployed=True)
        predicted = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(predicted["tombstoned"], {"telemetry_events": 1})
        self.assertEqual(predicted["late_rows"]["telemetry_events"]["removed"], 1, "the report names the deletion")
        self.assertEqual(predicted["removed_ids"]["telemetry_events"], {first})
        self.assertEqual(self.rows(), 2, "a dry run removes nothing")
        written = self.repair()
        self.assertEqual(written["tombstoned"], {"telemetry_events": 1})
        self.assertEqual(written["late_rows"]["telemetry_events"]["removed"], 1, "the write's report names it too")
        self.assertEqual(self.kept(), [capture.owner_digest(TWO)])


if __name__ == "__main__":
    unittest.main()
