"""The identity rule keeps what the stores retain (the eleventh Codex review, must-fix 2 to 4, and the eleventh Opus review, S1 and S2).

Two records are one record only when everything either of them retained says the same: the resource values, the body of a named event, a document held in a text whole (the same keys, every
value of a repeated key, every number as the text the document gave it), and a request that carries its own key must be a request that is stored under an old slot of it. Each case runs on
first delivery and on a resend, through an ingest and through the repair of a rollback, and checks what is billed, not only how many rows there are. Every id, number and text is made up."""

from __future__ import annotations

import json
import sqlite3
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import db, sameness, telemetry, upgrade  # noqa: E402
from test_repair_proof import codex_export  # noqa: E402
from test_telemetry_simultaneous import export, record  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

T0 = 1796261361000000000


def request(at: int = T0, tokens: int = 7, cost: float = 0.5, session: str = "s-1", **extra) -> dict:
    return export(record(at, session, **{"event.sequence": 5}, model="model-a", input_tokens=tokens, output_tokens=0, cost_usd=cost, **extra))


class Mixed(FromMain):
    """A store that this version and the deployed one (main) both write."""

    def main_stores(self, body: dict) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def main_stores_masked(self, body: dict, **masked) -> int:
        """The deployed writer's insert of an export whose attributes it masked as it masks them (the values in <masked>), which also changes the key it makes."""
        events = self.main_telemetry.normalize_logs(body)
        for event in events:
            event["attrs"].update(masked)
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, events, time.time())
        finally:
            raw.close()

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def head_stores(self, body: dict) -> int:
        self.head_send(body)
        return self.head_ingest()["events"]

    def one(self, sql: str, args=()):
        return self.conn.execute(sql, args).fetchone()[0]

    def rows(self) -> int:
        return self.one("SELECT COUNT(*) FROM telemetry_events")

    def billed(self) -> tuple:
        return tuple(self.conn.execute("SELECT COALESCE(SUM(input_tokens), 0) + COALESCE(SUM(output_tokens), 0), COALESCE(SUM(cost_usd), 0) FROM telemetry_events").fetchone())


# The arguments of a tool result as a text: the three ways two documents can differ that a parse into Python values loses.
ARGUMENT_PAIRS = (
    ("an extra property", '{"cmd": "ls", "cwd": "/work"}', '{"cmd": "ls", "cwd": "/work", "extra": 1}'),
    ("another first value of a repeated key", '{"cmd": "a", "cmd": "b"}', '{"cmd": "c", "cmd": "b"}'),
    ("another high-precision decimal", '{"n": 0.123456789012345671}', '{"n": 0.123456789012345679}'),
    ("one more value of a repeated key", '{"cmd": "a", "cmd": "a"}', '{"cmd": "a"}'),
    ("a number written another way", '{"n": 1}', '{"n": 1.0}'),
)


class TheComparison(unittest.TestCase):
    def test_a_document_is_compared_whole(self):
        for name, one, two in ARGUMENT_PAIRS:
            self.assertFalse(sameness.same_text(one, two), name)
            self.assertFalse(sameness.same_text(two, one), name)
        self.assertTrue(sameness.same_text('{"a": 1, "b": [1, 2.50]}', '{ "b":[1,2.50], "a":1 }'), "layout and key order are no difference")
        self.assertTrue(sameness.same_text('{"a": "[masked:secret]", "b": 2}', '{"a": "hunter2", "b": 2}'), "a mark stands for the value it replaced")

    def test_attributes_are_compared_by_the_keys_both_hold_and_a_nested_value_whole(self):
        self.assertTrue(sameness.same_attrs({"a": 1, "b": "x"}, {"a": 1, "c": "other"}))
        self.assertFalse(sameness.same_attrs({"a": {"x": 1}}, {"a": {"x": 1, "y": 2}}), "a value nested in an attribute is one thing")
        self.assertFalse(sameness.same_attrs({"a": 1}, {"a": 2}))


class Documents(Mixed):
    def test_two_tool_results_whose_arguments_differ_in_what_a_parse_loses_stay_two_rows_after_the_repair(self):
        for number, (name, one, two) in enumerate(ARGUMENT_PAIRS):
            self.assertEqual(self.head_stores(codex_export(T0 + number, "codex.tool_result", session=f"c-{number}", tool_name="shell", call_id=f"call-{number}", success="true", arguments=one, output="ok")), 1, name)
            self.assertEqual(self.main_stores(codex_export(T0 + number, "codex.tool_result", session=f"c-{number}", tool_name="shell", call_id=f"call-{number}", success="true", arguments=two, output="ok")), 1, name)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows(), 2 * len(ARGUMENT_PAIRS))

    def test_and_so_do_they_at_ingest_on_first_delivery_and_on_a_resend(self):
        for number, (name, one, two) in enumerate(ARGUMENT_PAIRS):
            first = codex_export(T0 + number, "codex.tool_result", session=f"c-{number}", tool_name="shell", call_id=f"call-{number}", success="true", arguments=one, output="ok")
            second = codex_export(T0 + number, "codex.tool_result", session=f"c-{number}", tool_name="shell", call_id=f"call-{number}", success="true", arguments=two, output="ok")
            self.assertEqual(self.head_stores(first), 1, name)
            self.assertEqual(self.head_stores(second), 1, f"{name}: another document is another record on its first delivery")
            self.assertEqual(self.head_stores(first), 0, f"{name}: a resend of either adds nothing")
            self.assertEqual(self.head_stores(second), 0, name)
        self.assertEqual(self.rows(), 2 * len(ARGUMENT_PAIRS))


def with_resource(body: dict, **values) -> dict:
    """<body> with more resource attributes (made up)."""
    resource = body["resourceLogs"][0]["resource"]["attributes"]
    resource.extend({"key": key, "value": {"stringValue": value}} for key, value in values.items())
    return body


class RetainedFields(Mixed):
    """Codex must-fix 2 of the eleventh review: a record that differs from another only in a field the store retains (a resource value, the `log.body` attribute of a named event) is
    another record, on first delivery, on a resend, and through the repair of a rollback: 14 tokens were billed as 7."""

    CASES = (
        ("the service instance", lambda: with_resource(request(), **{"service.instance.id": "instance-a"}), lambda: with_resource(request(), **{"service.instance.id": "instance-b"})),
        ("the body of a named event", lambda: request(**{"log.body": "first body of the request"}), lambda: request(**{"log.body": "second body of the request"})),
    )

    def test_each_case_is_two_records_on_first_delivery_and_a_resend(self):
        for name, one, two in self.CASES:
            for make in (one, two):
                self.assertEqual(self.head_stores(with_session(make(), name)), 1, name)
            self.assertEqual(self.head_stores(with_session(one(), name)), 0, f"{name}: a resend adds nothing")
            self.assertEqual(self.head_stores(with_session(two(), name)), 0, f"{name}: nor does a resend of the other")
        self.assertEqual(self.rows(), 2 * len(self.CASES))
        self.assertEqual(self.billed()[0], 14 * len(self.CASES))

    def test_each_case_survives_the_repair_of_a_rollback(self):
        for name, one, two in self.CASES:
            self.assertEqual(self.head_stores(with_session(one(), name)), 1, name)
            self.assertEqual(self.main_stores(with_session(two(), name)), 1, name)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows(), 2 * len(self.CASES))
        self.assertEqual(self.billed()[0], 14 * len(self.CASES))

    def test_the_same_record_written_by_both_is_still_one_record(self):
        for name, one, _two in self.CASES:
            self.assertEqual(self.head_stores(with_session(one(), name)), 1, name)
            self.assertEqual(self.main_stores(with_session(one(), name)), 1, name)
        self.assertEqual(self.repair()["duplicates"], len(self.CASES))
        self.assertEqual(self.rows(), len(self.CASES))
        self.assertEqual(self.billed()[0], 7 * len(self.CASES))


def with_session(body: dict, session: str) -> dict:
    for record_ in body["resourceLogs"][0]["scopeLogs"][0]["logRecords"]:
        for attribute in record_["attributes"]:
            if attribute["key"] == "session.id":
                attribute["value"] = {"stringValue": session}
    return body


NOTE_ONE = "Delivery note of the first request: the parcel goes to the side door of the depot, ring twice, leave nothing with the neighbours."
NOTE_TWO = "Delivery note of the second request: the parcel goes to the front desk of the depot, sign the sheet, keep a copy for the records."


class Claims(Mixed):
    def test_a_second_request_of_one_key_is_stored_on_its_first_arrival_not_only_on_its_resend(self):
        """Codex must-fix 4: a queued request of the deployed writer (no exact time) was claimed by another request of its key with other delivery text: 0 rows on arrival, 1 on a resend."""
        one, two = request(**{"delivery.note": NOTE_ONE}), request(**{"delivery.note": NOTE_TWO})
        self.main_send(one)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.head_stores(two), 1, "the second request is a new record on its first arrival")
        self.assertEqual(self.head_stores(two), 0)
        self.assertEqual(self.head_stores(one), 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))


class LegacyKeys(Mixed):
    def test_a_retransmission_head_wrote_and_main_read_after_a_revert_is_the_request_main_stored(self):
        """Opus S1: main masks a counter in the attributes and head keeps the number, so main's key for the line head's receiver wrote is not the key main made for its own row (the legacy key
        the migrated row remembers): the repair took the two for two events and kept both."""
        body = codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 100, "model": "model-a"})
        self.assertEqual(self.main_stores_masked(body, input_token_count="[masked:secret]", output_token_count="[masked:secret]"), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.main_stores(body), 1, "after a revert main stores the line with the counters as head's receiver wrote them: another key, so its guard lets it in")
        self.assertEqual(self.rows(), 2)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()[0]), (1, 300))

    def test_two_events_main_told_apart_by_a_counter_are_still_two_events(self):
        body = codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 100, "model": "model-a"})
        other = codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 40, "model": "model-a"})
        self.main_stores_masked(body, input_token_count="[masked:secret]", output_token_count="[masked:secret]")
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.main_stores(other), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual((self.rows(), self.billed()[0]), (2, 540))


def log_record(text: str, at: int | None = T0, **extra) -> dict:
    made = record(at or 0, "s-1", "log", **{"log.body": text}, **extra)
    if at is None:
        del made["timeUnixNano"]
    return made


class Logs(Mixed):
    def test_a_timed_log_the_deployed_writer_stores_again_is_the_row_head_stored(self):
        """Opus S2: head keys a producer's log by its unmasked body and the repair re-keys main's row by its masked one."""
        body = export(log_record("Mailed carol.example@mailbox.test the summary", input_tokens=7))
        self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.main_stores(body), 1)
        self.assertEqual(self.rows(), 2)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))

    def test_an_untimed_log_without_tokens_too(self):
        body = export(log_record("Mailed carol.example@mailbox.test the summary", at=None))
        self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.main_stores(body), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.rows(), 1)

    def test_an_untimed_log_with_a_token_count_the_deployed_writer_stored_is_not_stored_again_at_ingest(self):
        """Codex must-fix 3 of the tenth review, second half: `masked_body_key` is made from head's attributes and the upgrade keyed the row from main's (`input_tokens` masked)."""
        body = export(log_record("Mailed carol.example@mailbox.test the summary", at=None, input_tokens=7))
        self.assertEqual(self.main_stores_masked(body, input_tokens="[masked:secret]"), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(body), 0)
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))

    def test_two_logs_that_say_different_things_are_two_rows(self):
        self.assertEqual(self.head_stores(export(log_record("Mailed the summary to the depot", input_tokens=7))), 1)
        self.assertEqual(self.main_stores(export(log_record("Mailed the summary to the harbour", input_tokens=7))), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows(), 2)


class Slots(Mixed):
    def test_one_request_written_by_main_and_head_with_a_long_model_name_is_one_request(self):
        """Codex should-fix 1: head cuts a model name to 200 characters and main keeps it: the two were told apart by the stable fields."""
        model = "model-" + "x" * 280
        body = export(record(T0, "s-1", **{"event.sequence": 5}, model=model, input_tokens=7, output_tokens=0, cost_usd=0.5))
        self.assertEqual(self.head_stores(body), 1)
        self.assertEqual(self.main_stores(body), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()[0]), (1, 7))

    def test_a_row_the_third_tier_of_an_earlier_build_holds_is_found_by_its_resend(self):
        """Codex should-fix 1: three adjacent requests of the previous writer became four on replay (the third tier hashed the exact time in)."""
        bodies = [request(at=T0 + number, **{"delivery.note": f"note {number}"}) for number in range(3)]
        for body in bodies:
            self.assertEqual(self.head_stores(body), 1)
        event = telemetry.sanitize_event(telemetry.normalize_logs(bodies[2])[0])
        key = telemetry.ekey_of(telemetry.normalize_logs(bodies[2])[0])
        stable = telemetry.stable_digest(event)
        slots = list(telemetry.family_keys(key, stable))
        held = self.one("SELECT COUNT(*) FROM telemetry_events WHERE ekey = ?", (slots[2],))
        moved = self.conn.execute("UPDATE telemetry_events SET ekey = ? WHERE ekey = ?", (telemetry.historical_key(key, stable, event), slots[2])).rowcount
        self.assertEqual((held, moved), (1, 1), "the third request sat in slot 2; it now sits where the previous writer put it")
        for body in bodies:
            self.assertEqual(self.head_stores(body), 0)
        self.assertEqual((self.rows(), self.billed()), (3, (21, 1.5)))

    def test_the_thirty_third_distinct_record_of_a_key_is_kept_and_a_replay_adds_nothing(self):
        """Codex should-fix 2: with 32 slots taken the 33rd record was only counted, and the spool cursor moved on."""
        for number in range(33):
            self.assertEqual(self.head_stores(request(**{"delivery.note": f"distinct note number {number}"})), 1, number)
        self.assertEqual((self.rows(), self.billed()), (33, (231, 16.5)))
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.rows(), 33)


if __name__ == "__main__":
    unittest.main()
