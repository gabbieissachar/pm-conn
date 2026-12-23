"""A preview says every removal a write makes, once (the thirteenth Codex review, should-fix 2).

Two late copies of one request that differ only in the layout of a JSON text were counted as two rows to keep (a dry run cannot ask a key that an earlier row would take whether that row is
the same event), and a write removed one. A row of a forgotten session that a store left at level 7 holds was counted as removed at level 8 and again at level 11, and as given a digest,
where the write removes it once (before it has a digest) and the later level finds nothing. Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import schema, upgrade  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402
from test_owner_authority import TwoOwners  # noqa: E402


class LateCopies(Mixed):
    def test_two_late_copies_that_differ_in_the_layout_of_a_json_text_are_one_removal_in_a_preview_and_in_a_write(self):
        self.assertEqual(self.main_stores(request(arguments='{"a": 1, "b": 2}')), 1)
        self.assertEqual(self.main_stores(request(arguments='{"b":2,"a":1}')), 1)
        self.assertEqual(self.rows(), 2)
        predicted = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual((predicted["duplicates"], predicted["rekeyed"]), (1, 1))
        self.assertEqual(len(predicted["removed_ids"]["telemetry_events"]), 1)
        written = self.repair()
        self.assertEqual((written["duplicates"], written["rekeyed"]), (1, 1))
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))

    def test_two_late_copies_that_say_two_things_stay_two_in_both(self):
        self.assertEqual(self.main_stores(request(arguments='{"a": 1}')), 1)
        self.assertEqual(self.main_stores(request(arguments='{"a": 2}')), 1)
        self.assertEqual(upgrade.repair_late_rows(self.conn, dry_run=True)["duplicates"], 0)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows(), 2)


class Phases(TwoOwners):
    def test_a_late_row_of_a_forgotten_session_is_removed_once_and_given_no_digest_in_a_preview_as_in_a_write(self):
        self.assertEqual(self.main_stores(request(session="s-forgotten")), 1)
        self.assertEqual(self.main_stores(request(session="s-kept")), 1)
        self.tombstone("s-forgotten", as_deployed=True)
        self.left_at(7)
        self.assertEqual(schema.pending_data_levels(self.conn), [8, 11])
        preview = upgrade.preview(self.conn)
        self.assertEqual(preview["late_rows"]["telemetry_events"]["removed"], 1, "removed at level 8, before it has a digest")
        self.assertEqual(preview["forgotten_rows"], {}, "and not found again at level 11")
        self.assertEqual(preview["rows_digested"], 1, "only the other session's row is given a digest")
        schema.ensure_additive(self.conn)
        written = upgrade.applied(self.conn, preview)
        for name in ("late_rows", "forgotten_rows", "rows_digested", "session_ids_rewritten"):
            self.assertEqual(written[name], preview[name], name)
        self.assertEqual(self.rows(), 1)

    def test_two_layout_only_late_copies_are_one_digest_in_a_preview_as_in_a_write(self):
        """The fourteenth Codex review, should-fix 2: with two late copies that differ only in layout in a store left at level 7, both modes removed one, and the preview counted both for a digest."""
        self.assertEqual(self.main_stores(request(arguments='{"a": 1, "b": 2}')), 1)
        self.assertEqual(self.main_stores(request(arguments='{"b":2,"a":1}')), 1)
        self.left_at(7)
        preview = upgrade.preview(self.conn)
        self.assertEqual(preview["late_rows"]["telemetry_events"]["removed"], 1)
        schema.ensure_additive(self.conn)
        written = upgrade.applied(self.conn, preview)
        self.assertEqual(written["rows_digested"], 1)
        self.assertEqual(preview["rows_digested"], written["rows_digested"], "every projected removal is left out of the digest count")
        self.assertEqual(self.rows(), 1)


if __name__ == "__main__":
    unittest.main()
