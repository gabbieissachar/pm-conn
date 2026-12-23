"""A telemetry event's identity (the fourth review, must-fix 3, and the sixth review, must-fix 1): a free-form log line is the text it said, not the word `log` it is stored under,
and the key it gets does not hash its attributes, so two messages that share a session and a moment are two rows, a resend of one is one row, and a change to the masking rules
never makes an event already read a new row. The key is a digest made from the record before any of it is masked, and it travels with the event. The rows the deployed writer
stored were keyed with their attributes hashed in; level 7 (`upgrade.event_keys`, tests/test_upgrade_keys.py) gives them the key this version makes, and the tests here that
start from such rows run it. Every value is made up and plain."""

from __future__ import annotations

import hashlib
import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from base import StoreCase  # noqa: E402
from rstore import config, db, remask, telemetry, upgrade  # noqa: E402
from test_copies import body_with, string  # noqa: E402
from test_telemetry import post  # noqa: E402

VALUE = "aaaabbbb1111"
NOW = 1796284800.0
AT = "1796261361000000000"


def log_export(*messages: str, session: str = "s-1", at: str = AT, extra: dict | None = None) -> dict:
    """An export with one free-form log record per message, all at the same moment of the same session."""
    records = [{"timeUnixNano": at, "body": {"stringValue": text},
                "attributes": [{"key": "session.id", "value": string(session)}, *[{"key": k, "value": v} for k, v in (extra or {}).items()]]} for text in messages]
    return {"resourceLogs": [{"resource": {"attributes": [{"key": "service.name", "value": string("claude-code")}]}, "scopeLogs": [{"logRecords": records}]}]}


def head_key(source: str, session: str, name: str, at: float, sequence=None, prompt_id=None, tool_use_id=None) -> str:
    """The key this version makes for a record: the identifying columns and nothing of its attributes, hashed from the name the record carried, whatever text that was."""
    basis = [source, session, name, sequence, at, prompt_id, tool_use_id]
    return hashlib.sha1(json.dumps(basis, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()).hexdigest()[:20]


def deployed_key(source: str, session: str, name: str, at: float, sequence=None, prompt_id=None, tool_use_id=None, attrs: dict | None = None) -> str:
    """The key the deployed writer made (Conn's main branch `ekey_of`): the same list with the event's attributes as JSON text added."""
    basis = [source, session, name, sequence, at, prompt_id, tool_use_id, json.dumps(attrs or {}, ensure_ascii=False, separators=(",", ":"), sort_keys=True)]
    return hashlib.sha1(json.dumps(basis, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode()).hexdigest()[:20]


class Keys(unittest.TestCase):
    def events(self, *messages, **kw):
        return telemetry.normalize_logs(log_export(*messages, **kw))

    def test_two_messages_at_the_same_moment_have_two_keys_and_a_repeat_has_one(self):
        started, finished = self.events("Upload started.", "Upload finished.")
        again = self.events("Upload started.")[0]
        self.assertEqual((started["name"], finished["name"]), ("log", "log"))
        self.assertNotEqual(started["ekey"], finished["ekey"])
        self.assertEqual(started["ekey"], again["ekey"])

    def test_the_key_is_a_digest_made_before_masking_and_the_text_is_nowhere_in_it(self):
        (event,) = self.events("failed with api_key=%s" % VALUE)
        self.assertRegex(event["ekey"], r"^[0-9a-f]{20}$")
        self.assertNotIn(VALUE, json.dumps(event))
        self.assertNotEqual(event["ekey"], self.events("failed with api_key=%sx" % VALUE)[0]["ekey"])   # a different secret is a different message, though both mask to the same text

    def test_the_key_is_made_from_the_name_the_record_carried_and_not_from_its_attributes(self):
        (event,) = self.events("Upload started.")
        self.assertEqual(event["ekey"], head_key("claude_code", "s-1", "Upload started.", 1796261361.0))
        (named,) = telemetry.normalize_logs(body_with({"event.name": string("api_request"), "session.id": string("s-1")}))
        self.assertEqual(named["ekey"], head_key("claude_code", "s-1", "api_request", 1796261361.0))
        (with_attrs,) = telemetry.normalize_logs(body_with({"event.name": string("api_request"), "session.id": string("s-1"), "note": string("changed")}))
        self.assertEqual(with_attrs["ekey"], named["ekey"])

    def test_the_harness_prefix_is_not_part_of_the_name_the_key_was_made_from(self):
        (event,) = self.events("claude_code.Upload started.")
        self.assertEqual(event["ekey"], head_key("claude_code", "s-1", "Upload started.", 1796261361.0))

    def test_a_given_key_is_used_and_a_malformed_one_is_not(self):
        base = {"source": "claude_code", "name": "api_request", "at": 5.0, "session_id": "s", "sequence": 1, "attrs": {}}
        self.assertEqual(telemetry.ekey_of({**base, "ekey": "0123456789abcdef0123"}), "0123456789abcdef0123")
        self.assertEqual(telemetry.ekey_of({**base, "ekey": "not a key"}), telemetry.ekey_of(base))
        self.assertEqual(telemetry.ekey_of(base), head_key("claude_code", "s", "api_request", 5.0, sequence=1))

    def test_a_line_written_after_the_free_form_rule_without_a_key_is_told_apart_by_its_text(self):
        one = {"source": "claude_code", "name": "log", "at": 5.0, "session_id": "s", "attrs": {"log.body": "Upload started."}}
        two = {**one, "attrs": {"log.body": "Upload finished."}}
        self.assertNotEqual(telemetry.ekey_of(one), telemetry.ekey_of(two))
        self.assertEqual(telemetry.ekey_of(one), telemetry.ekey_of(dict(one)))


class InTheTable(StoreCase):
    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)

    def send(self, body: dict) -> None:
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body).encode())[0], 200)

    def ingest(self) -> dict:
        return telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())

    def test_distinct_messages_are_distinct_rows_and_identical_retries_are_one(self):
        body = log_export("Upload started.", "Upload finished.")
        self.send(body)
        self.assertEqual(self.ingest()["events"], 2)
        self.send(body)   # a harness that did not hear our 200
        self.assertEqual(self.ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        texts = sorted(json.loads(r["attrs"])["log.body"] for r in self.rows("SELECT attrs FROM telemetry_events"))
        self.assertEqual(texts, ["Upload finished.", "Upload started."])

    def test_the_key_goes_through_the_spool_and_is_stored_and_the_text_stays_masked(self):
        self.send(log_export("failed with api_key=%s" % VALUE))
        (spool_file,) = (self.root / "otel-spool").glob("*.jsonl")
        line = json.loads(spool_file.read_text().splitlines()[0])
        self.assertRegex(line["events"][0]["ekey"], r"^[0-9a-f]{20}$")
        self.ingest()
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events"), line["events"][0]["ekey"])
        self.assertNotIn(VALUE, json.dumps(self.rows("SELECT * FROM telemetry_events")) + spool_file.read_text())

    def legacy_row(self, text: str, at: float = 1796261361.0, session: str = "s-1") -> None:
        """A row as the deployed writer wrote it: the event named by the text it said, and its key made from that text and its attributes."""
        self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, attrs, resource, masked, ekey) VALUES ('claude_code', ?, ?, ?, 1.0, '{}', '{}', '{}', ?)",
                          (session, text, at, deployed_key("claude_code", session, text, at)))

    def upgrade(self) -> None:
        """What opening the store with this version does to such rows (level 7)."""
        with db.transaction(self.conn):
            upgrade.event_keys(self.conn)

    def test_an_export_that_arrives_again_after_the_upgrade_is_the_row_that_is_already_there(self):
        self.legacy_row("Upload started.")
        self.legacy_row("Upload finished.")
        self.upgrade()
        self.send(log_export("Upload started.", "Upload finished."))
        self.assertEqual(self.ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_and_so_is_it_once_remask_has_turned_those_rows_into_log_events(self):
        self.legacy_row("Upload started.")
        self.legacy_row("Upload finished.")
        self.upgrade()
        report = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(report["tables"]["telemetry_events"]["changed"], 2)
        self.assertEqual({r["event_name"] for r in self.rows("SELECT event_name FROM telemetry_events")}, {"log"})
        self.send(log_export("Upload started.", "Upload finished."))
        self.assertEqual(self.ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_a_message_the_old_rows_did_not_have_is_added_beside_them(self):
        self.legacy_row("Upload started.")
        self.upgrade()
        self.send(log_export("Upload started.", "Upload retried."))
        self.assertEqual(self.ingest()["events"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_an_old_spool_line_that_names_its_event_by_its_text_is_keyed_as_before(self):
        folder = self.root / "old-spool"
        folder.mkdir()
        old = {"source": "claude_code", "name": "Upload started.", "at": 1796261361.0, "session_id": "s-1", "attrs": {}, "resource": {}, "masked": {}}
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": [old], "dropped": {}}) + "\n")
        self.legacy_row("Upload started.")
        self.upgrade()
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, NOW)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_events_with_a_sequence_number_are_keyed_by_it(self):
        self.send(body_with({"event.name": string("api_request"), "session.id": string("s-1"), "event.sequence": {"intValue": "3"}}))
        self.ingest()
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events"), head_key("claude_code", "s-1", "api_request", 1796261361.0, sequence=3))


if __name__ == "__main__":
    unittest.main()
