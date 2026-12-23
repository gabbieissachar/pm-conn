"""A record past the last slot is found by what it says, not by the hash that places it (the thirteenth Opus review, S1, and the thirteenth Codex review, should-fix 1).

The deployed writer masks an attribute the key of a row hashes (`input_tokens` becomes `[masked:secret]` on almost every real request), so the hash of a migrated overflow row never equals
the hash of the same request arriving again, and the 33rd request of a family was stored a second time ($17.00 for 33 requests of $0.50). A resend that says more of where it came from
(a service instance) got a key of its own too. A family that is full now looks for a row of the same moment and sequence under no slot that says what the event says. Every id, number and text
is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry  # noqa: E402
from test_identity_proof import Mixed, with_resource  # noqa: E402
from test_overflow_rule import noted  # noqa: E402

LIMIT = telemetry.FAMILY_LIMIT


class Migrated(Mixed):
    def family(self) -> list:
        return [noted(number) for number in range(LIMIT + 1)]

    def test_a_family_the_deployed_writer_masked_is_not_doubled_by_the_replay_of_its_records(self):
        bodies = self.family()
        for body in bodies:
            self.assertEqual(self.main_stores_masked(body, input_tokens="[masked:secret]"), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual((self.rows(), self.billed()[0]), (len(bodies), 7 * len(bodies)))
        for number, body in enumerate(bodies):
            self.assertEqual(self.head_stores(body), 0, number)
        self.assertEqual((self.rows(), self.billed()), (len(bodies), (7 * len(bodies), 0.5 * len(bodies))))

    def test_a_replay_that_says_more_of_where_it_came_from_is_the_row_again(self):
        bodies = self.family()
        for body in bodies:
            self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.rows(), len(bodies))
        last = noted(LIMIT)
        self.assertEqual(self.head_stores(with_resource(last, **{"service.instance.id": "instance-a"})), 0)
        self.assertEqual(self.rows(), len(bodies))
        resources = [json.loads(row[0]).get("service.instance.id") for row in self.conn.execute("SELECT resource FROM telemetry_events WHERE json_extract(attrs, '$.\"delivery.note\"') = ?", (f"distinct note number {LIMIT}",))]
        self.assertEqual(resources, ["instance-a"], "the row took in what only the resend said")
        self.assertEqual(self.billed()[0], 7 * len(bodies))

    def test_a_record_that_no_row_holds_is_still_stored_under_its_overflow_key(self):
        for body in self.family():
            self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.head_stores(noted(0, "a record no row holds")), 1)
        self.assertEqual(self.rows(), LIMIT + 2)


if __name__ == "__main__":
    unittest.main()
