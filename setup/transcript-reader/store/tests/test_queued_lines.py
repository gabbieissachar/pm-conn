"""A line the deployed receiver queued is a deployed record, whoever reads it (the fourteenth Codex review, must-fix 1 and 2).

The deployed receiver masks a counter in the attributes (`input_tokens` becomes `[masked:secret]` on almost every real request) and writes no key and no session digest. Its line, still in
the spool when this version takes over, was stored as a row of this version that carried the deployed writer's marks as if they were its own, so the retry of the request (this version's
receiver, the counter in the clear) was another record: 7 tokens and $0.50 became 14 and $1.00. And the line holds the whole session id: sanitizing it into its display form lost whose
the line was before the comparison, so a second owner's untimed message that shares a display form was the first owner's row. Every id, number and text is made up."""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, forget, telemetry  # noqa: E402
from test_identity_proof import T0, Mixed, request  # noqa: E402
from test_repair_proof import codex_export  # noqa: E402
from test_telemetry_identity import log_export  # noqa: E402
from test_telemetry_simultaneous import export, record  # noqa: E402
from test_upgrade_keys import untimed_log_export  # noqa: E402


class Queued(Mixed):
    def main_queues(self, body: dict, **masked) -> None:
        """The deployed receiver's line for <body>, with the attributes <masked> as it masks them, appended to the spool the daemon reads."""
        events = self.main_telemetry.normalize_logs(body)
        for event in events:
            event["attrs"].update(masked)
        self.main_telemetry.Spool(self.root / "otel-spool").append({"v": 1, "received_at": time.time(), "events": events, "dropped": {}})

    def test_a_request_the_deployed_receiver_queued_is_not_billed_again_by_its_retry(self):
        body = request()
        self.main_queues(body, input_tokens="[masked:secret]")
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.head_stores(body), 0, "the retry of the request is the row the queued line made")
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))

    def test_and_so_is_the_retry_that_came_first(self):
        body = request()
        self.assertEqual(self.head_stores(body), 1)
        self.main_queues(body, input_tokens="[masked:secret]")
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))

    def test_two_requests_the_queued_line_cannot_tell_apart_by_a_mark_are_still_two(self):
        self.main_queues(request(tokens=7), input_tokens="[masked:secret]")
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.head_stores(request(tokens=9)), 1, "another counter is another request, whatever the mark stands for")
        self.assertEqual((self.rows(), self.billed()[0]), (2, 16))

    def test_the_row_of_a_queued_line_remembers_the_key_the_deployed_writer_made(self):
        body = request()
        self.main_queues(body, input_tokens="[masked:secret]")
        self.head_ingest()
        row = self.conn.execute("SELECT ekey, legacy_key, key_version FROM telemetry_events").fetchone()
        self.assertIsNotNone(row["legacy_key"], "a row stored from a deployed line is a deployed record: a mark in it stands for what it replaced")
        self.assertNotEqual(row["legacy_key"], row["ekey"])
        line = json.loads(next((self.root / "otel-spool").glob("*.jsonl")).read_text().splitlines()[0])
        self.assertEqual(row["legacy_key"], self.main_telemetry.ekey_of(line["events"][0]), "the key the deployed writer's own reader makes for the line")
        self.assertEqual(row["key_version"], telemetry.schema.KEY_VERSION)

    def test_a_line_this_versions_receiver_wrote_is_no_deployed_record(self):
        self.assertEqual(self.head_stores(request()), 1)
        self.assertIsNone(self.conn.execute("SELECT legacy_key FROM telemetry_events").fetchone()[0])


def string_request(tokens: str = "7", session: str = "s-1", **extra) -> dict:
    """A request as Claude Code sends it (every attribute a string): the deployed masker takes the counters of its attributes for secrets and writes `[masked:secret]`, where this version keeps them."""
    return export(record(T0, session, **{"event.sequence": 5}, model="model-a", input_tokens=tokens, output_tokens="0", cost_usd="0.5", **extra))


class RealWriter(Queued):
    """The fourteenth Opus review, M1 (a regression of the round-14 mark rule): a request main's receiver queued, head's reader stored and the same request through head's receiver again was a
    second row. The deployed receiver's own masking of an argument and of a message with an address in it is the real one; the counters of a request are given the mark it writes on them."""

    def delivered_twice(self, body: dict, **masked) -> None:
        self.main_queues(body, **masked)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.head_stores(body), 0, "the request through head's receiver is the row the queued line made")
        self.assertEqual(self.rows(), 1)

    def test_a_request_as_claude_code_sends_it(self):
        self.delivered_twice(string_request(), input_tokens="[masked:secret]", output_tokens="[masked:secret]")
        self.assertEqual(self.billed(), (7, 0.5))

    def test_a_tool_result_whose_argument_holds_an_authorization_header(self):
        body = codex_export(T0, "codex.tool_result", session="c-1", tool_name="shell", call_id="call-1", success="true",
                            arguments='{"cmd": "curl -H \\"Authorization: Bearer placeholder-value\\" https://api.example.test/v1", "cwd": "/work"}', output="ok")
        line = self.main_telemetry.normalize_logs(body)[0]
        self.assertIn("[masked:", line["attrs"]["arguments"], "the deployed masker's own mark")
        self.delivered_twice(body)

    def test_a_timed_message_with_an_address_in_it(self):
        self.delivered_twice(log_export("mail from person@example.test about the parcel at the depot", at=str(T0)))

    def test_an_untimed_message_with_an_address_in_it(self):
        self.delivered_twice(untimed_log_export("mail from person@example.test about the parcel at the depot"))

    def test_codex_round_11_m4_head_takes_a_queued_a_then_b_twice_then_a_through_its_own_receiver(self):
        a, b = string_request("7", session="s-a"), string_request("9", session="s-a", **{"delivery.note": "another request"})
        self.main_queues(a, input_tokens="[masked:secret]")
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.head_stores(b), 1)
        self.assertEqual(self.head_stores(b), 0)
        self.assertEqual(self.head_stores(a), 0, "the first request through head's receiver is the row the queued line made")
        self.assertEqual((self.rows(), self.billed()[0]), (2, 16))


def untimed_message(session: str, text: str = "the parcel is at the side door", attribute: str = "session.id") -> dict:
    """An untimed free-form message of <session>, the id under <attribute> (a harness names it `session.id` or `conversation.id`: two attributes no comparison of attributes can set against each other)."""
    body = untimed_log_export(text, session=session)
    for log in body["resourceLogs"][0]["scopeLogs"][0]["logRecords"]:
        for item in log["attributes"]:
            if item["key"] == "session.id":
                item["key"] = attribute
    return body


class Owners(Mixed):
    OWNER_A = "s" * 150 + "-A-" + "s" * 150
    OWNER_B = "s" * 150 + "-B-" + "s" * 150   # past the display cap, which keeps the two ends: one display form, two sessions

    def first_owners_row(self) -> None:
        """The first owner's untimed message is a row that carries its owner's digest and the display form of its id, and that is found by what it says (a row an upgrade re-keyed: it remembers
        the key the deployed writer made)."""
        self.assertEqual(capture.display_id(self.OWNER_A), capture.display_id(self.OWNER_B), "the two ids share a display form")
        self.head_send(untimed_message(self.OWNER_A))
        self.assertEqual(self.head_ingest()["events"], 1)
        self.conn.execute("UPDATE telemetry_events SET legacy_key = ?", ("0" * 20,))

    def test_a_queued_untimed_message_of_a_second_owner_is_not_the_first_owners_row(self):
        self.first_owners_row()
        self.main_send(untimed_message(self.OWNER_B, attribute="conversation.id"))
        self.assertEqual(self.head_ingest()["events"], 1, "the second owner's message is its own row: the line holds the whole id, and the digest of it says whose it is")
        owners = {row[0] for row in self.conn.execute("SELECT session_digest FROM telemetry_events")}
        self.assertEqual(owners, {capture.owner_digest(self.OWNER_A), capture.owner_digest(self.OWNER_B)})

    def test_forgetting_the_first_owner_leaves_the_second_owners_row(self):
        self.first_owners_row()
        self.main_send(untimed_message(self.OWNER_B, attribute="conversation.id"))
        self.head_ingest()
        forget.forget(self.conn, self.OWNER_A)
        left = {row[0] for row in self.conn.execute("SELECT session_digest FROM telemetry_events")}
        self.assertEqual(left, {capture.owner_digest(self.OWNER_B)})

    def test_the_same_owners_message_arriving_again_through_a_queued_line_is_still_one_row(self):
        self.first_owners_row()
        self.main_send(untimed_message(self.OWNER_A))
        self.assertEqual(self.head_ingest()["events"], 0)


if __name__ == "__main__":
    unittest.main()
