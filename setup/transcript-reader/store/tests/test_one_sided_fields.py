"""A row that takes in what a copy says is told from the next copy (the thirteenth Codex review, must-fix 2).

A stored row that names no service instance and no route is the same request as a delivery that names one: a writer drops and adds fields by rules of its own. Two later deliveries
that name two instances (or two routes) were each that request, and both were thrown away: the repair deleted both and kept 7 tokens and $0.50, an ingest did the same for a route.
The row now takes in the first delivery's value before the next is compared, so the second, which says another, is another request, and the two establish 14 tokens and $1.00.
Every id, number and text is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry, upgrade  # noqa: E402
from test_identity_proof import Mixed, T0, request, with_resource  # noqa: E402


def instance(name: str, at: int = T0):
    return with_resource(request(at=at), **{"service.instance.id": name})


class Repair(Mixed):
    def two_late_copies(self, first: str, second: str) -> None:
        self.assertEqual(self.head_stores(request()), 1)   # the current row names no instance
        self.assertEqual(self.main_stores_masked(instance(first, T0 + 1), note_one="x"), 1)   # two deliveries by the deployed writer, a nanosecond apart (its key hashes the attributes, so each has one the other lacks)
        self.assertEqual(self.main_stores_masked(instance(second, T0 + 2), note_two="x"), 1)
        self.assertEqual(self.rows(), 3)

    def instances(self) -> list:
        return sorted(json.loads(row[0]).get("service.instance.id", "") for row in self.conn.execute("SELECT resource FROM telemetry_events"))

    def test_the_first_copy_is_absorbed_and_the_second_copy_that_says_another_instance_stays(self):
        self.two_late_copies("instance-a", "instance-b")
        report = self.repair()
        self.assertEqual(report["duplicates"], 1, "one copy is the row again, the other says another instance")
        self.assertEqual(self.rows(), 2)
        self.assertEqual(self.billed(), (14, 1.0))
        self.assertEqual(self.instances(), ["instance-a", "instance-b"])

    def test_a_dry_run_predicts_the_same(self):
        self.two_late_copies("instance-a", "instance-b")
        predicted = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(predicted["duplicates"], 1)
        self.assertEqual(self.rows(), 3, "a dry run removes nothing")
        self.assertEqual(self.repair()["duplicates"], 1)

    def test_a_copy_that_says_the_instance_the_row_took_in_is_still_the_row_again(self):
        self.two_late_copies("instance-a", "instance-a")   # two copies of one request that names the same instance
        self.assertEqual(self.repair()["duplicates"], 2)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))
        self.assertEqual(self.instances(), ["instance-a"])


class Untimed(Mixed):
    """The thirteenth Opus review, N1: of two late copies of one untimed message the second had one more attribute, and the write kept the first and lost it."""

    def test_the_survivor_of_two_late_untimed_copies_keeps_the_attribute_only_the_other_held(self):
        from test_session_owner import progress   # an untimed progress message of a session
        from test_telemetry_simultaneous import export  # noqa: F401
        self.assertEqual(self.main_stores_masked(progress("s-1"), note_a="first"), 1)
        self.assertEqual(self.main_stores_masked(progress("s-1"), note_a="first", note_b="second"), 1)
        self.assertEqual(self.rows(), 2)
        predicted = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(predicted["duplicates"], 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        (attrs,) = [json.loads(row[0]) for row in self.conn.execute("SELECT attrs FROM telemetry_events")]
        self.assertEqual((attrs.get("note_a"), attrs.get("note_b")), ("first", "second"))
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))
        self.assertEqual(self.head_stores(progress("s-1")), 0, "the untimed message arriving again is still the row that is there")


class Ingest(Mixed):
    def routes(self) -> list:
        return sorted(json.loads(row[0]).get("route", "") for row in self.conn.execute("SELECT attrs FROM telemetry_events"))

    def test_two_deliveries_that_name_two_routes_are_two_requests_when_the_stored_row_names_none(self):
        self.assertEqual(self.head_stores(request()), 1)
        self.assertEqual(self.head_stores(request(route="route-x")), 0, "the request again, with a route the row lacks")
        self.assertEqual(self.head_stores(request(route="route-y")), 1, "another route is another request")
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))
        self.assertEqual(self.routes(), ["route-x", "route-y"], "the first row took in the first route")
        for body in (request(route="route-x"), request(route="route-y"), request()):
            self.assertEqual(self.head_stores(body), 0, "a resend adds nothing")
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_two_deliveries_that_name_two_instances_are_two_requests_when_the_stored_row_names_none(self):
        self.assertEqual(self.head_stores(request()), 1)
        self.assertEqual(self.head_stores(instance("instance-a")), 0)
        self.assertEqual(self.head_stores(instance("instance-b")), 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_what_a_row_keyed_from_its_attributes_holds_is_added_to_and_marked_so(self):
        row = {"source": "s", "session_id": "s-1", "event_name": "api_request", "at": None, "sequence": None, "attrs": "{}", "resource": "{}", "ekey": "k" * 20, "key_version": 1, "legacy_key": None}
        self.assertEqual(telemetry.additions(row, {"route": "route-x"}, {}), {"attrs": '{"route":"route-x"}', "legacy_key": telemetry.found_by("k" * 20)}, "a row keyed from its attributes takes in what a copy says, and is found by what it says from then on")
        row["key_version"] = None
        self.assertEqual(telemetry.additions(row, {"route": "route-x"}, {}), {"attrs": '{"route":"route-x"}', "legacy_key": "k" * 20}, "a late row is found by what it says, and is marked with its own key: the key the deployed writer made, which says it wrote the row")
        row.update(key_version=1, legacy_key="j" * 20, sequence=3)
        self.assertEqual(telemetry.additions(row, {"route": "route-x", "event.timestamp": "2026-12-05T00:00:00Z"}, {}), {"attrs": '{"route":"route-x"}'}, "the stamp is time evidence, not a field")

if __name__ == "__main__":
    unittest.main()
