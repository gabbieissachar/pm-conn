"""The count must not depend on the order a migrated store's events arrive in (the ninth review, must-fix 2).

A row the deployed writer stored has no exact time. Two things made the bill depend on which export came first once the harness sent them again. A request a nanosecond after a migrated
row's own stamp that arrived before the row's replay was taken for the row and gave it its own time (the store then held one request of the two: $0.50 of $1.00). And three migrated
neighbours, whose keys the upgrade found taken, kept the key the deployed writer had made for them while an ingest looked for them under the tiers: replayed together they were
three requests and a fourth (and $2.00 of $1.50).

The row's time is now what its column says or, failing that, what its own attributes still say (`telemetry.row_time`: the ISO stamp the record carried). The upgrade gives a row the same
tiers an ingest tries (`upgrade.tiers`), and an event that is about to be stored under a tier of its own first looks for a row no tier reaches that it is (`telemetry.claim_unreached`).
Every id, number and time is made up."""

from __future__ import annotations

import itertools
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry  # noqa: E402
from test_telemetry_precision import FIRST, SECOND, stamped  # noqa: E402
from test_telemetry_simultaneous import T0, export, record  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

THIRD = "2026-12-04T10:00:00.123456791Z"
STAMPS = (FIRST, SECOND, THIRD)


class TheTimeARowHolds(unittest.TestCase):
    def row(self, **values) -> dict:
        return {"at_ns": None, "at": None, "attrs": "{}", **values}

    def test_the_column_is_the_time_when_the_row_has_it(self):
        self.assertEqual(telemetry.row_time(self.row(at_ns="1796378400123456789")), "1796378400123456789")

    def test_a_row_without_the_column_reads_its_time_from_the_stamp_it_kept_when_the_stamp_is_what_gave_it_its_float(self):
        from rstore.outcomes import iso_epoch
        row = self.row(at=iso_epoch(FIRST), attrs=json.dumps({"event.timestamp": FIRST}))
        self.assertEqual(telemetry.row_time(row), telemetry.iso_nanos(FIRST))
        self.assertEqual(telemetry.row_time({"at": iso_epoch(FIRST), "attrs": json.dumps({"event.timestamp": FIRST})}), telemetry.iso_nanos(FIRST), "(a row with no `at_ns` column at all)")

    def test_a_stamp_to_the_millisecond_or_one_that_is_not_the_row_s_own_time_is_no_evidence(self):
        from rstore.outcomes import iso_epoch
        millis = "2026-12-04T10:00:00.123Z"
        self.assertIsNone(telemetry.row_time(self.row(at=iso_epoch(millis), attrs=json.dumps({"event.timestamp": millis}))))
        self.assertIsNone(telemetry.row_time(self.row(at=1.5, attrs=json.dumps({"event.timestamp": FIRST}))), "the row's time came from somewhere else")
        self.assertIsNone(telemetry.row_time(self.row(at=None, attrs=json.dumps({"event.timestamp": FIRST}))))
        self.assertIsNone(telemetry.row_time(self.row(at=iso_epoch(FIRST), attrs=json.dumps({"event.timestamp": 5}))))
        self.assertIsNone(telemetry.row_time(self.row(at=iso_epoch(FIRST), attrs="not json")))
        self.assertIsNone(telemetry.row_time(self.row()))


class AfterTheUpgrade(FromMain):
    def migrated(self, *bodies: dict) -> None:
        """A store the deployed writer wrote `bodies` into, opened by this version."""
        for body in bodies:
            self.main_send(body)
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def test_a_request_a_nanosecond_after_a_migrated_row_that_arrives_first_is_a_new_request_and_the_row_keeps_its_own_time(self):
        self.migrated(export(stamped(FIRST)))
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(export(stamped(SECOND)))   # the harness's next request, before it sends the first again
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.head_send(export(stamped(FIRST)))
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.assertEqual(sorted(r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events")), [telemetry.iso_nanos(FIRST), telemetry.iso_nanos(SECOND)])

    def test_and_the_same_for_the_deployed_writer_s_row_with_a_later_neighbour(self):
        self.migrated(export(stamped(SECOND)))
        self.head_send(export(stamped(FIRST)))   # a request before the row, arriving first
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_record_with_a_time_of_its_own_and_no_stamp_is_still_told_by_its_stable_fields(self):
        """No evidence of the row's time (the record had `timeUnixNano`, and the stamp is to the millisecond): the first record that arrives is taken for the row."""
        self.migrated(export(record(T0, model="model-a", input_tokens=4, output_tokens=3, cost_usd=0.5)))
        self.head_send(export(record(T0 + 1, model="model-a", input_tokens=4, output_tokens=3, cost_usd=0.5)))
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.one("SELECT at_ns FROM telemetry_events"), str(T0 + 1))


def arrival_tests(cls):
    """One test per order the three events arrive in (six), for the two ways the neighbours can be told apart: by the stamps they kept, and by nothing."""
    for order in itertools.permutations(range(3)):
        def stamped_order(self, order=order):
            self.migrated(*[export(stamped(stamp)) for stamp in STAMPS])
            self.assertEqual(self.totals(), (3, 21, 1.5))
            for index in order:
                self.head_send(export(stamped(STAMPS[index])))
                self.assertEqual(self.head_ingest()["events"], 0, f"arrival {order}: the replay of {index} is a row that is there")
            self.assertEqual(self.totals(), (3, 21, 1.5))
            self.assertEqual(sorted(r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events")), sorted(telemetry.iso_nanos(s) for s in STAMPS))
        setattr(cls, "test_three_migrated_neighbours_with_stamps_replayed_in_order_" + "".join(map(str, order)), stamped_order)

        def unmarked_order(self, order=order):
            notes = ("one", "two", "three")
            bodies = [export(record(T0 + n, model="model-a", input_tokens=4, output_tokens=3, cost_usd=0.5, **{"request.note": notes[n]})) for n in range(3)]
            self.migrated(*bodies)
            self.assertEqual(self.totals(), (3, 21, 1.5))
            for index in order:
                self.head_send(bodies[index])
                self.assertEqual(self.head_ingest()["events"], 0, f"arrival {order}: the replay of {index} is a row that is there")
            self.assertEqual(self.totals(), (3, 21, 1.5))
            self.assertEqual(sorted(r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events")), [str(T0 + n) for n in range(3)])
        setattr(cls, "test_three_migrated_neighbours_with_no_stamp_replayed_in_order_" + "".join(map(str, order)), unmarked_order)
    return cls


arrival_tests(AfterTheUpgrade)


class TheTiersAreTheSame(FromMain):
    def test_the_upgrade_gives_three_neighbours_with_stamps_the_keys_an_ingest_would_give_them(self):
        for stamp in STAMPS:
            self.main_send(export(stamped(stamp)))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        fresh = telemetry.normalize_logs(export(stamped(FIRST), stamped(SECOND), stamped(THIRD)))
        first = fresh[0]["ekey"]
        stable = telemetry.stable_digest(fresh[0])
        expected = [first, telemetry.slot_key(first, stable, 1), telemetry.slot_key(first, stable, 2)]   # the slots of the family: no clock in them
        self.assertEqual([r["ekey"] for r in self.rows("SELECT ekey FROM telemetry_events ORDER BY event_id")], expected)
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_kept_distinct:telemetry_events'"))

    def test_a_late_row_is_kept_apart_from_a_stored_neighbour_by_its_stamp(self):
        """A request the deployed writer stores after the upgrade, a nanosecond from a row of this version's with the same counters: two requests, told apart by the stamp the late row kept."""
        import sqlite3
        import time
        from rstore import db, upgrade
        self.head_send(export(stamped(FIRST)))
        self.head_ingest()
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.assertEqual(self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(export(stamped(SECOND))), time.time()), 1)
        finally:
            raw.close()
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual((report["duplicates"], report["rekeyed"]), (0, 1))
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.head_send(export(stamped(FIRST), stamped(SECOND)))
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))


if __name__ == "__main__":
    unittest.main()
