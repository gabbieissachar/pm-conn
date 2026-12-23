"""A copy removed by the repair leaves its time with the row that stays (the fourteenth Codex review, must-fix 3).

A migrated request has no exact time (the deployed writer never kept one). Two late deliveries by a daemon rolled back to main carried the stamp of their record, a nanosecond apart: each was
the migrated request as far as the comparison could tell (a row with no time objects to nothing), so both were removed, and the two stamps, which prove two requests, left one row of 7 tokens
where 14 were billed. The row that stays now takes in the time of the copy it replaces before the next copy is compared, as an ingest does (`telemetry.learn_time`), and the dry run does the
same. Every id, number and text is made up."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import db, remask, telemetry, upgrade  # noqa: E402
from test_identity_proof import T0, Mixed, request  # noqa: E402

NOW = 1796284800.0


def stamped(nanos: int) -> str:
    """The ISO stamp of the record at T0 plus <nanos> nanoseconds (Z), to the nanosecond."""
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(T0 // 1_000_000_000)) + f".{nanos:09d}Z"


class Stamps(Mixed):
    def migrated_request_with_two_late_deliveries(self) -> None:
        self.assertEqual(self.main_stores(request()), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.main_stores(request(**{"event.timestamp": stamped(1)})), 1)
        self.assertEqual(self.main_stores(request(**{"event.timestamp": stamped(2)})), 1)
        self.assertEqual(self.rows(), 3)

    def dry(self) -> dict:
        peek = db.connect(self.where.db, readonly=True)
        try:
            return remask.run(peek, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        finally:
            peek.close()

    def test_two_late_copies_whose_stamps_differ_are_two_requests_after_the_repair(self):
        self.migrated_request_with_two_late_deliveries()
        self.repair()
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_and_the_preview_and_the_write_of_the_remask_say_the_same(self):
        self.migrated_request_with_two_late_deliveries()
        preview = self.dry()
        written = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(preview["late_rows"], written["late_rows"])
        self.assertEqual(written["late_rows"]["telemetry_events"]["removed"], 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_the_row_that_stays_has_the_time_of_the_copy_it_took_in(self):
        self.migrated_request_with_two_late_deliveries()
        self.repair()
        times = sorted(str(row[0]) for row in self.conn.execute("SELECT at_ns FROM telemetry_events WHERE at_ns IS NOT NULL"))
        self.assertEqual(len(times), 1, "the migrated row took in the first stamp, and the second copy, which says another time, stayed")
        self.assertIn(times[0], (telemetry.iso_nanos(stamped(1)), telemetry.iso_nanos(stamped(2))))

    def test_two_late_copies_with_one_stamp_are_one_request(self):
        self.assertEqual(self.main_stores(request()), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.main_stores(request(**{"event.timestamp": stamped(1)})), 1)
        self.assertEqual(self.main_stores(request(**{"event.timestamp": stamped(1), "delivery.note": "again"})), 1)
        self.repair()
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))


if __name__ == "__main__":
    unittest.main()
