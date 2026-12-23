"""A request that is delivered twice keeps what either delivery said of where it came from (the twelfth Codex review, should-fix 1).

Two deliveries of one request, one with a service instance in the resource and one without, always left one row, and only the instance-first order kept the instance. The row that
is found again now takes the resource values it lacks. Every id and number is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from test_identity_proof import Mixed, request, with_resource  # noqa: E402


class Merge(Mixed):
    def resource(self, session: str | None = None) -> dict:
        if session is None:
            return json.loads(self.one("SELECT resource FROM telemetry_events"))
        return json.loads(self.one("SELECT resource FROM telemetry_events WHERE session_id = ?", (session,)))

    def test_the_instance_is_kept_whichever_delivery_came_first(self):
        for session, instance_first in (("s-first", True), ("s-second", False)):
            with_instance = lambda: with_resource(request(session=session), **{"service.instance.id": "instance-a"})  # noqa: E731
            without = lambda: request(session=session)  # noqa: E731
            first, second = (with_instance, without) if instance_first else (without, with_instance)
            self.assertEqual(self.head_stores(first()), 1, session)
            self.assertEqual(self.head_stores(second()), 0, f"{session}: the same request again adds no row")
            self.assertEqual(self.head_stores(first()), 0, session)
            self.assertEqual(self.resource(session).get("service.instance.id"), "instance-a", session)
        self.assertEqual((self.rows(), self.billed()[0]), (2, 14))

    def test_what_the_row_holds_is_kept_and_a_value_it_lacks_is_added_once(self):
        self.assertEqual(self.head_stores(with_resource(request(), **{"service.instance.id": "instance-a"})), 1)
        for _ in range(2):
            self.assertEqual(self.head_stores(with_resource(request(), **{"service.instance.id": "instance-a", "service.namespace": "north"})), 0)
        resource = self.resource()
        self.assertEqual((resource["service.instance.id"], resource["service.namespace"]), ("instance-a", "north"))
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))

    def test_a_delivery_that_says_another_value_of_a_key_the_row_holds_is_another_request(self):
        self.assertEqual(self.head_stores(with_resource(request(), **{"service.instance.id": "instance-a", "service.namespace": "north"})), 1)
        self.assertEqual(self.head_stores(with_resource(request(), **{"service.instance.id": "instance-a", "service.namespace": "south"})), 1)
        self.assertEqual((self.rows(), self.billed()[0]), (2, 14))


if __name__ == "__main__":
    unittest.main()
