"""Two events that one key cannot tell apart (the seventh review, must-fix 2).

An event's key keeps its time as a float of seconds, so two records a nanosecond apart have one time there. The deployed writer also hashed the attributes into the key and kept both;
this version does not hash them, and with no sequence number to tell the records apart the second of two requests with other models and other token counts was thrown away as a
repeat (main counted 13 tokens, this version 4). The exact time is now carried (`at_ns`, the spool line and the column), the first event of a key keeps the key itself (every row stored
so far is found as before), and an event that meets a stored row under its key is a repeat only when it is that event: its stable fields (`telemetry.STABLE_FIELDS`) and, where
both are known, its exact time agree. Another event goes under `telemetry.beyond_first_key`, and a rows the upgrade finds sharing a key with another is given that key the same way.
Every id and number is made up."""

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
from rstore import db, telemetry, upgrade  # noqa: E402
from test_telemetry import post  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

T0 = 1796261361000000000   # nanoseconds


def string(value: str) -> dict:
    return {"stringValue": value}


def number(value) -> dict:
    return {"intValue": str(value)} if isinstance(value, int) else {"doubleValue": value}


def record(at: int, session: str = "s-1", name: str = "api_request", **attrs) -> dict:
    """One OTLP log record at <at> nanoseconds with no sequence number."""
    values = {"event.name": string(name), "session.id": string(session), **{k: (string(v) if isinstance(v, str) else number(v)) for k, v in attrs.items()}}
    return {"timeUnixNano": str(at), "attributes": [{"key": k, "value": v} for k, v in values.items()]}


def export(*records: dict) -> dict:
    return {"resourceLogs": [{"resource": {"attributes": [{"key": "service.name", "value": string("claude-code")}]}, "scopeLogs": [{"logRecords": list(records)}]}]}


def two_requests() -> dict:
    """The review's case: two requests of one export, other models and tokens, a nanosecond apart, no sequence."""
    return export(record(T0, model="model-a", input_tokens=4, output_tokens=2, cost_usd=0.25),
                  record(T0 + 1, model="model-b", input_tokens=5, output_tokens=2, cost_usd=0.5))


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

    def test_two_requests_a_nanosecond_apart_are_two_rows_and_a_resend_adds_nothing(self):
        (first, second) = telemetry.normalize_logs(two_requests())
        self.assertEqual(first["at"], second["at"], "the float of seconds cannot tell them apart")
        self.assertNotEqual(first["at_ns"], second["at_ns"])
        self.assertEqual(first["ekey"], second["ekey"], "so the key does not either")
        self.send(two_requests())
        self.assertEqual(self.ingest(), 2)
        self.assertEqual(self.tokens(), (2, 13, 0.75))
        self.send(two_requests())
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.tokens(), (2, 13, 0.75))
        rows = self.rows("SELECT ekey, at_ns, model FROM telemetry_events ORDER BY event_id")
        self.assertEqual(rows[0]["ekey"], first["ekey"])   # the first of a key keeps it
        self.assertNotEqual(rows[1]["ekey"], first["ekey"])
        self.assertEqual([r["at_ns"] for r in rows], [str(T0), str(T0 + 1)])

    def test_and_in_the_other_order_and_when_the_spool_is_read_again(self):
        self.send(export(record(T0 + 1, model="model-b", input_tokens=5, output_tokens=2), record(T0, model="model-a", input_tokens=4, output_tokens=2)))
        self.assertEqual(self.ingest(), 2)
        self.conn.execute("DELETE FROM spool_files")
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.tokens()[:2], (2, 13))

    def test_three_records_that_share_one_key_are_three_rows(self):
        self.send(export(*[record(T0 + n, model=f"model-{n}", input_tokens=n + 1, output_tokens=1) for n in range(3)]))
        self.assertEqual(self.ingest(), 3)
        self.send(export(*[record(T0 + n, model=f"model-{n}", input_tokens=n + 1, output_tokens=1) for n in range(3)]))
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.tokens()[0], 3)

    def test_records_that_agree_in_every_stable_field_but_not_in_time_are_two_events(self):
        self.send(export(record(T0, name="skill_activated"), record(T0 + 1, name="skill_activated")))
        self.assertEqual(self.ingest(), 2)
        self.send(export(record(T0, name="skill_activated"), record(T0 + 1, name="skill_activated")))
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_the_same_record_sent_again_is_one_row(self):
        for _ in range(3):
            self.send(export(record(T0, model="model-a", input_tokens=4, output_tokens=2)))
            self.ingest()
        self.assertEqual(self.tokens()[:2], (1, 6))

    def test_a_record_with_a_sequence_number_is_told_by_the_key_alone(self):
        one = export(record(T0, **{"event.sequence": 3}, model="model-a", input_tokens=4, output_tokens=2))
        self.send(one)
        self.send(one)
        self.assertEqual(self.ingest(), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_a_line_an_earlier_build_wrote_has_no_exact_time_and_is_the_row_that_is_there(self):
        body = two_requests()
        events = telemetry.normalize_logs(body)
        for event in events:
            event.pop("at_ns")   # the spool line of the build before this one
        folder = self.root / "old-spool"
        folder.mkdir()
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": events, "dropped": {}}) + "\n")
        self.send(body)
        self.assertEqual(self.ingest(), 2)
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, 6.0)["events"], 0)   # the same two events, now without their exact times
        self.assertEqual(self.tokens()[:2], (2, 13))

    def test_an_old_line_that_arrives_first_leaves_the_resend_as_the_row_that_is_there(self):
        body = two_requests()
        events = telemetry.normalize_logs(body)
        for event in events:
            event.pop("at_ns")
        folder = self.root / "old-spool"
        folder.mkdir()
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": events, "dropped": {}}) + "\n")
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, 6.0)["events"], 2)   # both stored without an exact time
        self.send(body)
        self.assertEqual(self.ingest(), 0)
        self.assertEqual(self.tokens()[:2], (2, 13))

    def test_what_the_exact_time_is(self):
        read = telemetry.exact_nanos
        self.assertEqual(read({"timeUnixNano": "1796261361000000001"}), "1796261361000000001")
        self.assertEqual(read({"timeUnixNano": 1796261361000000001}), "1796261361000000001")
        self.assertEqual(read({"timeUnixNano": "0", "observedTimeUnixNano": "1796261361000000002"}), "1796261361000000002")
        self.assertIsNone(read({"timeUnixNano": 1.796261361e18}))   # a float is not exact
        self.assertIsNone(read({"timeUnixNano": True}))
        self.assertIsNone(read({"timeUnixNano": "12ab"}))
        self.assertIsNone(read({"timeUnixNano": "-5"}))
        self.assertIsNone(read({}))


class FromTheDeployedWriter(FromMain):
    def test_two_requests_the_deployed_writer_kept_are_two_rows_through_the_upgrade_and_a_resend(self):
        body = two_requests()
        self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 2)
        self.assertEqual(self.totals(), (2, 13, 0.75))
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.totals(), (2, 13, 0.75))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_moved_aside:telemetry_events'"), 1)
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_kept_distinct:telemetry_events'"))
        keys = [r["ekey"] for r in self.rows("SELECT ekey FROM telemetry_events ORDER BY event_id")]
        self.assertEqual(keys[0], telemetry.normalize_logs(body)[0]["ekey"])   # the first has the key a fresh export makes
        self.assertNotEqual(keys[1], keys[0])
        self.head_send(body)   # the harness did not hear our 200
        self.assertEqual(self.head_ingest()["events"], 0)
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)   # the deployed receiver's own lines
        self.assertEqual(self.totals(), (2, 13, 0.75))

    def test_the_upgrade_is_idempotent_for_them(self):
        self.main_send(two_requests())
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        before = self.rows("SELECT event_id, ekey FROM telemetry_events ORDER BY event_id")
        with db.transaction(self.conn):
            report = upgrade.event_keys(self.conn)
        self.assertEqual(self.rows("SELECT event_id, ekey FROM telemetry_events ORDER BY event_id"), before)
        self.assertEqual(report["telemetry_events"]["moved_aside"], 0)

    def test_events_that_differ_only_in_an_attribute_both_stay_and_a_resend_of_either_adds_nothing(self):
        first = export(record(T0, name="skill_activated", **{"skill.name": "alpha"}))
        second = export(record(T0, name="skill_activated", **{"skill.name": "beta"}))
        self.main_send(first)
        self.main_send(second)
        self.assertEqual(self.main_ingest()["events"], 2)   # the deployed writer hashed the attributes, so it had two
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)   # nothing is merged and nothing is deleted
        for body in (first, second):
            self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)


if __name__ == "__main__":
    unittest.main()
