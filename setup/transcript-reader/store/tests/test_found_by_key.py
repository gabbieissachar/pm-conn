"""A row of this version's own that took in what a copy said is not the deployed writer's (the fifteenth Opus review, S3).

`telemetry.absorb` marks a row keyed from its attributes (an untimed request) with the key it was found by (`legacy_key`) once it has taken in an attribute a copy said, because its key can no longer
be worked out from the columns it holds. `row_view` read any `legacy_key` as the deployed writer's provenance, so the marks in that row became wildcards against this version's own records: with a request
that carried `curl -H "Authorization: <mark>"`, the same request again with a route (absorbed), and a distinct request whose command differs only after the mark, the third was told to be the first and one
row was kept where two belong. The provenance is now in the value (`telemetry.found_by`: a key with a prefix no key of the deployed writer has), and only the deployed writer's key reads as its mark. The
work took no schema level, so it is not a column of its own; the rows that remember a deployed key (an upgraded row, a row stored from a line the deployed receiver queued) are read as before.
Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry  # noqa: E402
from test_identity_proof import Mixed, T0  # noqa: E402
from test_retained_evidence import untimed_request  # noqa: E402

ONE = 'curl -H "Authorization: [masked:auth]'
OTHER = ONE + '" -H "Accept: x'   # the same mark, and more after it


def row(**columns) -> dict:
    return {"event_name": "api_request", "attrs": '{"command":"x"}', "resource": "{}", "at": None, "sequence": None, "key_version": 1, "legacy_key": None, "prompt_id": None, "tool_use_id": None,
            "source": "s", "session_id": "s-1", "session_digest": None, "ekey": "k" * 20, **{name: None for name in telemetry.STABLE_FIELDS}, **columns}


class TheMark(unittest.TestCase):
    def test_only_a_key_of_the_deployed_writer_says_it_wrote_the_record(self):
        self.assertFalse(telemetry.from_deployed_writer(None))
        self.assertFalse(telemetry.from_deployed_writer(telemetry.found_by("k" * 20)))
        self.assertTrue(telemetry.from_deployed_writer("k" * 20))
        self.assertNotEqual(telemetry.found_by("k" * 20), "k" * 20)

    def test_a_row_found_by_its_key_is_this_versions_own_a_row_with_a_deployed_key_is_not_and_a_late_row_is_the_deployed_writers(self):
        self.assertFalse(telemetry.row_view(row()).deployed)
        self.assertFalse(telemetry.row_view(row(legacy_key=telemetry.found_by("k" * 20))).deployed, "found by its key: no provenance")
        self.assertTrue(telemetry.row_view(row(legacy_key="j" * 20)).deployed, "the key the deployed writer made for it")
        self.assertTrue(telemetry.row_view(row(key_version=None)).deployed, "a row the deployed writer stored")
        self.assertTrue(telemetry.row_view(row(key_version=None, legacy_key=telemetry.found_by("k" * 20))).deployed, "a late row stays the deployed writer's whatever else it says")

    def test_a_row_found_by_its_key_is_still_keyed_from_the_text_it_holds(self):
        self.assertTrue(telemetry.keyed_from_text(row(legacy_key=telemetry.found_by("k" * 20), attrs='{"command":"x","route":"a"}')))
        self.assertFalse(telemetry.keyed_from_text(row(attrs='{"command":"x","route":"a"}', ekey="z" * 20)), "a row of this version keyed from something else is not found by what it says")


class TheRequests(Mixed):
    def command(self, text: str, **extra) -> dict:
        return untimed_request(command=text, **extra)

    def commands(self) -> list:
        return sorted(row[0] for row in self.conn.execute("SELECT json_extract(attrs, '$.command') FROM telemetry_events"))

    def test_a_distinct_request_that_differs_after_the_mark_is_not_the_request_that_took_in_a_route(self):
        self.head_stores(self.command(ONE))
        self.head_stores(self.command(ONE, route="route-a"))
        self.assertEqual(self.rows(), 1, "the same request again with a route is the row, which took the route in")
        self.head_stores(self.command(OTHER))
        self.assertEqual(self.rows(), 2, "two requests of this version that differ after a mark are two requests")
        self.assertEqual(self.commands(), sorted([ONE, OTHER]))
        first = self.one("SELECT legacy_key FROM telemetry_events WHERE json_extract(attrs, '$.route') = 'route-a'")
        self.assertIsNotNone(first, "the row that took the route in is found by what it says from then on")
        self.assertFalse(telemetry.from_deployed_writer(first))

    def test_it_is_the_same_when_the_distinct_request_comes_first_or_there_is_no_route(self):
        self.head_stores(self.command(ONE))
        self.head_stores(self.command(OTHER))
        self.assertEqual(self.rows(), 2)
        self.head_stores(self.command(ONE, route="route-a"))
        self.head_stores(self.command(OTHER, route="route-b"))
        self.assertEqual(self.rows(), 2, "each resend with a route is the row it is a copy of")
        self.assertEqual(self.billed(), (14, 1.0))

    def test_a_row_the_deployed_writer_stored_stays_the_deployed_writers_when_it_takes_in_a_copy_and_the_repair_settles_it(self):
        # the seventeenth Opus review, SF2: the deployed writer stores an untimed request (a mark of its own in the command), the head takes in a copy that says a route, the repair settles the row
        # (it has a key version then), and the request arrives again: it is still the row, because the row is still the deployed writer's and its mark still stands for what it replaced
        deployed, own = 'curl -H [masked:secret]', 'curl -H [masked:auth]'
        self.assertEqual(self.main_stores_masked(untimed_request(command=own), command=deployed), 1)
        self.head_stores(untimed_request(command=own, route="route-a"))
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)), "the copy that says a route is the row")
        self.assertEqual(self.one("SELECT legacy_key FROM telemetry_events"), self.one("SELECT ekey FROM telemetry_events"), "a late row is marked with its own key, which is the deployed writer's")
        self.repair()
        self.assertIsNotNone(self.one("SELECT key_version FROM telemetry_events"), "the repair settled the row")
        self.assertTrue(telemetry.row_view(self.conn.execute("SELECT * FROM telemetry_events").fetchone()).deployed, "it is still read as the deployed writer's")
        self.head_stores(untimed_request(command=own))
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)), "the request again is the row, not a second request")

    def test_a_resend_of_the_request_that_took_a_route_in_is_still_the_row(self):
        self.head_stores(self.command(ONE))
        self.head_stores(self.command(ONE, route="route-a"))
        for _ in range(2):
            self.head_stores(self.command(ONE, route="route-a"))
            self.head_stores(self.command(ONE))
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))


if __name__ == "__main__":
    unittest.main()
