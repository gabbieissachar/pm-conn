"""A delivery is dropped as a copy only when the row it is a copy of keeps everything the delivery says (the fourteenth Codex review, must-fix 4).

A row takes in what a later delivery of the same request says and the row lacks (a route, a service instance: `telemetry.additions`), so that the next delivery, which says another route, is told
from it. Two cases the row could not take in were dropped all the same: a row of this version keyed from its own attributes (an untimed request: the attributes are how it is found) and a row whose
attributes would pass the cap with the new value. Deliveries with no route, then route A, then route B left one row with neither route. The delivery now stays a row of its own when the row it is
the copy of cannot keep what it says; what is kept never grows by a resend. Every id, number and text is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry, upgrade  # noqa: E402
from test_identity_proof import Mixed, T0, request  # noqa: E402
from test_telemetry_simultaneous import export, record  # noqa: E402


def untimed_request(tokens: int = 7, cost: float = 0.5, session: str = "s-1", **extra) -> dict:
    """A request with neither a time nor a sequence number: its attributes are how it is found."""
    body = export(record(T0, session, model="model-a", input_tokens=tokens, output_tokens=0, cost_usd=cost, **extra))
    for log in body["resourceLogs"][0]["scopeLogs"][0]["logRecords"]:
        log.pop("timeUnixNano")
    return body


def big(count: int, size: int = 3700) -> dict:
    """<count> attributes of <size> characters each: a set of attributes near the cap on the whole (24,000)."""
    return {f"big{number}": "x" * size for number in range(count)}


class Routes(Mixed):
    def routes(self) -> list:
        return sorted(json.loads(row[0]).get("route", "") for row in self.conn.execute("SELECT attrs FROM telemetry_events"))

    def deliver(self, bodies) -> None:
        for body in bodies:
            self.head_stores(body)

    def test_no_route_then_route_a_then_route_b_loses_no_route_for_an_untimed_request(self):
        self.deliver([untimed_request(), untimed_request(route="route-a"), untimed_request(route="route-b")])
        self.assertTrue({"route-a", "route-b"} <= set(self.routes()), "a route a delivery said is in the store, in the row that took it in or in a row of its own")
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)), "the first row took in route A, so route B, which says another, is a second request")

    def test_a_resend_of_any_of_them_adds_nothing(self):
        bodies = [untimed_request(), untimed_request(route="route-a"), untimed_request(route="route-b")]
        self.deliver(bodies)
        rows, billed = self.rows(), self.billed()
        for body in bodies:
            self.assertEqual(self.head_stores(body), 0)
        self.assertEqual((self.rows(), self.billed()), (rows, billed))

    def test_a_delivery_with_no_extra_field_is_still_the_row_again(self):
        self.assertEqual(self.head_stores(untimed_request()), 1)
        self.assertEqual(self.head_stores(untimed_request()), 0)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))

    def test_a_timed_row_that_cannot_take_in_the_route_without_passing_the_cap_does_not_swallow_the_delivery(self):
        full = big(6)   # about 22,300 characters of attributes
        self.assertLess(len(telemetry.jdump(telemetry.clean_attrs({**full, "model": "model-a"})[0])), telemetry.TOTAL_CAP)
        self.deliver([request(**full), request(big0="x" * 3700, route="a" * 2500), request(big0="x" * 3700, route="b" * 2500)])
        routes = {route[:1] for route in self.routes()}
        self.assertTrue({"a", "b"} <= routes, "both routes are kept: the row cannot hold them, so each delivery is a row of its own")
        self.assertGreaterEqual(self.billed()[0], 14)

    def test_and_a_resend_of_those_adds_nothing(self):
        bodies = [request(**big(6)), request(big0="x" * 3700, route="a" * 2500), request(big0="x" * 3700, route="b" * 2500)]
        self.deliver(bodies)
        rows = self.rows()
        for body in bodies:
            self.assertEqual(self.head_stores(body), 0)
        self.assertEqual(self.rows(), rows)

    def test_the_repair_does_not_remove_a_late_copy_whose_route_the_row_cannot_keep(self):
        self.assertEqual(self.head_stores(request(**big(6))), 1)
        self.assertEqual(self.main_stores(request(big0="x" * 3700, route="a" * 2500)), 1)
        self.repair()
        self.assertEqual(self.rows(), 2, "the copy says a route the row cannot hold: removing it would lose the route")
        self.assertEqual(self.billed()[0], 14)


if __name__ == "__main__":
    unittest.main()
