"""Telemetry records that still merged (the eighth review, must-fix 2): the exact time of a record that has only an ISO stamp, the time of a row stored before the exact time was kept,
and a message the producer itself named.

A record with no `timeUnixNano` carries its time in the `event.timestamp` attribute, and Python's `datetime` keeps six fractional digits, so two stamps a nanosecond apart had one float
of seconds and no exact time: the second request was taken for a resend. `telemetry.iso_nanos` reads the digits themselves. A row the deployed writer stored has no exact time, and
every record of its key was taken for it: the exact replay of the row now tells the row its time (`telemetry.learn_time`), so a record a nanosecond later with the same counters is
another event. A free-form message put in `log.body` by the producer, under the event name `log`, is the identity of its line, as the text of an unnamed message is. Every id and number
is made up."""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from base import StoreCase  # noqa: E402
from rstore import telemetry  # noqa: E402
from test_telemetry import post  # noqa: E402
from test_telemetry_simultaneous import export, number, string  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

T0 = 1796261361000000000


def stamped(stamp: str, session: str = "s-1", **attrs) -> dict:
    """One request record that has no `timeUnixNano`: its time is the ISO stamp in `event.timestamp`. No sequence number; the counters are the same for every call."""
    values = {"event.name": string("api_request"), "session.id": string(session), "event.timestamp": string(stamp), "model": string("model-a"),
              "input_tokens": number(4), "output_tokens": number(3), "cost_usd": number(0.5), **attrs}
    return {"attributes": [{"key": k, "value": v} for k, v in values.items()]}


FIRST, SECOND = "2026-12-04T10:00:00.123456789Z", "2026-12-04T10:00:00.123456790Z"


def two_stamped() -> dict:
    return export(stamped(FIRST), stamped(SECOND))


class TheExactTimeOfAnIsoStamp(unittest.TestCase):
    def test_the_digits_of_the_fraction_are_read_one_by_one_and_two_stamps_a_nanosecond_apart_differ(self):
        self.assertEqual(telemetry.iso_nanos(FIRST), "1796378400123456789")
        self.assertEqual(telemetry.iso_nanos(SECOND), "1796378400123456790")
        self.assertEqual(telemetry.iso_nanos("2026-12-04T10:00:00Z"), "1796378400000000000")
        self.assertEqual(telemetry.iso_nanos("2026-12-04T10:00:00.5Z"), "1796378400500000000")

    def test_a_zone_is_applied_and_digits_past_the_ninth_are_cut(self):
        self.assertEqual(telemetry.iso_nanos("2026-12-04T18:00:00.5+08:00"), telemetry.iso_nanos("2026-12-04T10:00:00.5Z"))
        self.assertEqual(telemetry.iso_nanos("2026-12-04T18:00:00.5+0800"), telemetry.iso_nanos("2026-12-04T10:00:00.5Z"))
        self.assertEqual(telemetry.iso_nanos("2026-12-04T10:00:00.1234567891234Z"), telemetry.iso_nanos("2026-12-04T10:00:00.123456789Z"))

    def test_text_that_is_not_a_stamp_has_no_exact_time(self):
        for value in ("yesterday", "", "2026-12-04", "2026-13-45T10:00:00Z", "1970-01-01T00:00:00Z", 5, None, "2026-12-04T10:00:00." + "1" * 80):
            self.assertIsNone(telemetry.iso_nanos(value), value)

    def test_a_record_that_has_only_a_stamp_carries_its_exact_time_and_one_that_has_a_time_keeps_that(self):
        first, second = telemetry.normalize_logs(two_stamped())
        self.assertEqual((first["at"], first["at_ns"]), (second["at"], "1796378400123456789"), "the float cannot tell them apart")
        self.assertEqual(second["at_ns"], "1796378400123456790")
        (timed,) = telemetry.normalize_logs(export({"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("api_request")},
                                                                                           {"key": "event.timestamp", "value": string(FIRST)}]}))
        self.assertEqual(timed["at_ns"], str(T0))


class Head(StoreCase):
    def setUp(self):
        super().setUp()
        self.receiver = telemetry.Receiver(telemetry.Spool(self.root / "otel-spool"), 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)

    def send(self, body: dict) -> None:
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body).encode())[0], 200)

    def ingest(self) -> int:
        return telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())["events"]

    def tokens(self) -> tuple:
        return tuple(self.conn.execute("SELECT COUNT(*), SUM(input_tokens) + SUM(output_tokens), SUM(cost_usd) FROM telemetry_events").fetchone())

    def test_two_requests_a_nanosecond_apart_in_their_stamps_are_two_rows_and_a_resend_adds_nothing(self):
        self.send(two_stamped())
        self.assertEqual(self.ingest(), 2)
        self.assertEqual(self.tokens(), (2, 14, 1.0))
        self.send(two_stamped())
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.tokens(), (2, 14, 1.0))
        self.assertEqual([r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events ORDER BY event_id")], ["1796378400123456789", "1796378400123456790"])

    def test_two_messages_the_producer_named_in_log_body_at_one_moment_are_two_rows(self):
        def message(text: str) -> dict:
            return {"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("log")}, {"key": "session.id", "value": string("s-1")},
                                                             {"key": "log.body", "value": string(text)}]}
        body = export(message("Upload started."), message("Upload finished."))
        self.send(body)
        self.assertEqual(self.ingest(), 2)
        self.send(body)
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(sorted(json.loads(r["attrs"])["log.body"] for r in self.rows("SELECT attrs FROM telemetry_events")), ["Upload finished.", "Upload started."])

    def test_two_messages_with_other_secrets_that_mask_to_one_text_are_still_two_rows(self):
        def message(text: str) -> dict:
            return {"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("log")}, {"key": "session.id", "value": string("s-1")},
                                                             {"key": "log.body", "value": string(text)}]}
        a, b = "failed with api_key=aaaabbbb1111", "failed with api_key=ccccdddd2222"
        self.send(export(message(a), message(b)))
        self.assertEqual(self.ingest(), 2)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_a_message_the_producer_sent_with_the_event_name_log_and_no_text_is_one_row_however_often_it_is_sent(self):
        body = export({"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("log")}, {"key": "session.id", "value": string("s-1")}]})
        for _ in range(3):
            self.send(body)
            self.ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)


class FromTheDeployedWriter(FromMain):
    def test_two_stamped_requests_the_deployed_writer_kept_are_two_rows_through_the_upgrade_and_a_resend(self):
        body = two_stamped()
        self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 2)   # its key holds the attributes, the stamp among them
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.assertEqual([r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events ORDER BY event_id")], [None, None])   # the rows say nothing of their exact time
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.assertEqual([r["at_ns"] for r in self.rows("SELECT at_ns FROM telemetry_events ORDER BY event_id")], ["1796378400123456789", "1796378400123456790"])   # and the replay tells them

    def test_a_replay_of_a_row_the_deployed_writer_stored_tells_it_its_time_and_a_record_a_nanosecond_later_is_then_another_event(self):
        self.main_send(export(stamped(FIRST)))
        self.assertEqual(self.main_ingest()["events"], 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(export(stamped(FIRST)))   # the harness sends the request again: it is the row that is there, and the row learns its time
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT at_ns FROM telemetry_events"), "1796378400123456789")
        self.head_send(export(stamped(SECOND)))   # a request a nanosecond later with the same counters
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        self.head_send(two_stamped())
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_row_that_has_a_sequence_number_learns_its_time_like_any_other(self):
        """One rule for every row (the eleventh round): the exact time takes part in whether a record is the row again, so a row that has a sequence number keeps the time of the
        record that is its resend, and a record a nanosecond later with the same fields is another."""
        self.main_send(export({"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("api_request")}, {"key": "session.id", "value": string("s-1")},
                                                                      {"key": "event.sequence", "value": number(4)}]}))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        self.head_send(export({"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("api_request")}, {"key": "session.id", "value": string("s-1")},
                                                                      {"key": "event.sequence", "value": number(4)}]}))
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT at_ns FROM telemetry_events"), str(T0))

    def test_two_messages_the_producer_named_the_deployed_writer_kept_stay_two_rows_through_the_upgrade(self):
        def message(text: str) -> dict:
            return {"timeUnixNano": str(T0), "attributes": [{"key": "event.name", "value": string("log")}, {"key": "session.id", "value": string("s-1")},
                                                             {"key": "log.body", "value": string(text)}]}
        body = export(message("Upload started."), message("Upload finished."))
        self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 2)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        self.assertEqual(self.one("SELECT COUNT(DISTINCT ekey) FROM telemetry_events"), 2)


if __name__ == "__main__":
    unittest.main()
