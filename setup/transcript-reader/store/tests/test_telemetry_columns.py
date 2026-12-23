"""Telemetry text is masked before it is copied into a column (rstore/telemetry.py `sanitize_event`; found by the independent review of the capture work): a free-form
log body is not an event name, a resource value is masked before the spool and the table, the typed columns copied from attributes are masked, a line a spool took
under older rules is stored masked, and `remask` repairs the rows that are already there. Every value is made up and plain (letters and digits in a row)."""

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
from rstore import config, remask, telemetry  # noqa: E402

VALUE = "aaaabbbb1111"
GONE = "[masked:secret]"
NOW = 1796284800.0


def record(attributes: dict, body=None, resource: dict | None = None) -> dict:
    def value(v):
        return {"boolValue": v} if isinstance(v, bool) else {"intValue": str(v)} if isinstance(v, int) else {"stringValue": str(v)}
    rec = {"timeUnixNano": "1796261361000000000", "attributes": [{"key": k, "value": value(v)} for k, v in attributes.items()]}
    if body is not None:
        rec["body"] = {"stringValue": body}
    res = {"service.name": "claude-code", **(resource or {})}
    return {"resourceLogs": [{"resource": {"attributes": [{"key": k, "value": value(v)} for k, v in res.items()]}, "scopeLogs": [{"logRecords": [rec]}]}]}


class Names(unittest.TestCase):
    def one(self, attributes, body=None, resource=None):
        (event,) = telemetry.normalize_logs(record(attributes, body, resource))
        return event

    def test_the_harnesss_own_names_are_kept_with_or_without_the_prefix(self):
        for attributes, body in (({"event.name": "api_request"}, None), ({"event.name": "codex.tool_result"}, None), ({}, "claude_code.user_prompt"),
                                 ({"event.name": "skill_activated"}, "claude_code.skill_activated")):
            event = self.one({"session.id": "s", **attributes}, body)
            self.assertNotEqual(event["name"], "log", (attributes, body))
            self.assertNotIn("log.body", event["attrs"])

    def test_a_free_form_log_body_is_not_a_name_it_is_a_log_event_and_its_text_is_masked(self):
        event = self.one({"session.id": "s"}, body="request failed with api_key=%s while retrying" % VALUE)
        self.assertEqual(event["name"], "log")
        self.assertEqual(event["attrs"]["log.body"], "request failed with api_key=%s while retrying" % GONE)
        self.assertEqual(event["masked"], {"secret": 1})
        self.assertNotIn(VALUE, json.dumps(event))

    def test_a_body_that_has_the_shape_of_a_name_but_not_the_harnesss_prefix_is_text(self):
        event = self.one({"session.id": "s"}, body="hunter2")
        self.assertEqual((event["name"], event["attrs"]["log.body"]), ("log", "hunter2"))

    def test_an_event_name_attribute_that_is_text_is_a_log_event_too(self):
        event = self.one({"event.name": "failed: api_key=%s" % VALUE, "session.id": "s"})
        self.assertEqual((event["name"], event["attrs"]["log.body"]), ("log", "failed: api_key=%s" % GONE))
        self.assertNotIn(VALUE, json.dumps(event))

    def test_a_name_that_masking_would_change_is_not_a_name(self):
        event = self.one({"event.name": "xoxb-1234567890-abcdefghij", "session.id": "s"})
        self.assertEqual(event["name"], "log")
        self.assertNotIn("xoxb-1234567890", json.dumps(event))


class ResourceAndTypedColumns(unittest.TestCase):
    def test_a_resource_value_is_masked_and_capped_before_the_event_leaves_the_receiver(self):
        (event,) = telemetry.normalize_logs(record({"event.name": "api_request", "session.id": "s"},
                                                   resource={"service.version": "1.2 token=%s" % VALUE, "os.description": "x" * 900, "env": "api_key=%s" % VALUE}))
        self.assertEqual(event["resource"]["service.version"], "1.2 token=%s" % GONE)
        self.assertLessEqual(len(event["resource"]["os.description"]), 200)
        self.assertNotIn("env", event["resource"])   # not one of the keys that are kept at all
        self.assertNotIn(VALUE, json.dumps(event))
        self.assertEqual(event["masked"], {"secret": 1})

    def test_the_typed_columns_copied_from_attributes_are_masked(self):
        (event,) = telemetry.normalize_logs(record({"event.name": "tool_result", "session.id": "s", "model": "m password=%s" % VALUE, "tool_name": "Bash api_key=%s" % VALUE,
                                                    "decision": "accept token=%s" % VALUE, "tool_use_id": "call_1 secret=%s" % VALUE, "prompt.id": "p1 token=%s" % VALUE}))
        for column in ("model", "tool_name", "decision", "tool_use_id", "prompt_id"):
            self.assertIn(GONE, event[column], column)
            self.assertNotIn(VALUE, event[column], column)
        self.assertEqual(event["masked"]["secret"], 5 + 5)   # five in the columns, five more in the same attributes the table keeps whole

    def test_a_clean_event_is_unchanged_by_sanitizing_and_a_second_pass_changes_nothing(self):
        (event,) = telemetry.normalize_logs(record({"event.name": "api_request", "session.id": "s", "model": "m", "input_tokens": 5}))
        self.assertEqual(telemetry.sanitize_event(event), event)
        dirty = telemetry.sanitize_event({**event, "model": "m api_key=%s" % VALUE})
        self.assertEqual(telemetry.sanitize_event(dirty), dirty)


class SpoolAndTable(StoreCase):
    def setUp(self):
        super().setUp()
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)

    def test_nothing_of_a_free_form_body_or_a_resource_value_reaches_the_spool_file_or_the_table(self):
        from test_telemetry import post
        body = record({"session.id": "s", "model": "m"}, body="token=%s expired" % VALUE, resource={"service.version": "1 secret=%s" % VALUE})
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body).encode())[0], 200)
        (spool_file,) = (self.root / "otel-spool").glob("*.jsonl")
        self.assertNotIn(VALUE.encode(), spool_file.read_bytes())
        telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())
        dump = json.dumps([dict(r) for r in self.conn.execute("SELECT * FROM telemetry_events")])
        self.assertNotIn(VALUE, dump)
        self.assertEqual(self.one("SELECT event_name FROM telemetry_events"), "log")

    def test_a_line_an_older_receiver_wrote_is_stored_masked_and_is_one_row_however_often_it_is_read(self):
        folder = self.root / "old-spool"
        folder.mkdir()
        old = {"source": "claude_code", "name": "token=%s expired" % VALUE, "at": 5.0, "session_id": "s", "sequence": 1, "model": "m api_key=%s" % VALUE,
               "attrs": {"event.name": "x"}, "resource": {"service.version": "1 secret=%s" % VALUE}, "masked": {"secret": 2}}
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": [old], "dropped": {}}) + "\n")
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, NOW)["events"], 1)
        row = self.rows("SELECT * FROM telemetry_events")[0]
        self.assertNotIn(VALUE, json.dumps(row))
        self.assertEqual(row["event_name"], "log")
        self.assertEqual(json.loads(row["attrs"])["log.body"], "token=%s expired" % GONE)
        self.assertEqual(row["ekey"], telemetry.ekey_of(old))   # the key is the raw line's, so an earlier read of this line is this row
        self.assertGreater(json.loads(row["masked"])["secret"], 2)
        self.conn.execute("DELETE FROM spool_files")
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, NOW)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)


class Repair(StoreCase):
    """`remask` on rows an older receiver wrote: the name, the resource and the typed columns, not only the attributes."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, model, tool_name, decision, resource, attrs, masked, ekey) "
                          "VALUES ('claude_code', 's1', ?, 1.0, 1.0, ?, ?, ?, ?, '{\"event.name\":\"x\"}', '{}', 'k1')",
                          ("token=%s expired" % VALUE, "m api_key=%s" % VALUE, "Bash password=%s" % VALUE, "accept secret=%s" % VALUE,
                           json.dumps({"service.name": "claude-code", "service.version": "1 secret=%s" % VALUE})))
        self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, model, resource, attrs, masked, ekey) "
                          "VALUES ('codex', 's1', 'api_request', 2.0, 1.0, 'm', '{\"service.name\":\"codex\"}', '{\"model\":\"m\"}', '{}', 'k2')")

    def test_a_dry_run_counts_the_rows_and_a_write_run_masks_every_column_the_review_named(self):
        dry = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        self.assertEqual((dry["tables"]["telemetry_events"]["rows"], dry["tables"]["telemetry_events"]["changed"]), (2, 1))
        self.assertIn(VALUE, json.dumps(self.rows("SELECT * FROM telemetry_events")))
        remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        first, second = self.rows("SELECT * FROM telemetry_events ORDER BY event_id")
        self.assertNotIn(VALUE, json.dumps(first))
        self.assertEqual(first["event_name"], "log")
        self.assertEqual(json.loads(first["attrs"])["log.body"], "token=%s expired" % GONE)
        self.assertEqual(json.loads(first["resource"])["service.version"], "1 secret=%s" % GONE)
        self.assertEqual((first["model"], first["tool_name"], first["decision"]), ("m api_key=%s" % GONE, "Bash password=%s" % GONE, "accept secret=%s" % GONE))
        self.assertEqual(first["ekey"], "k1")   # the key never changes: a replay of the raw line is still this row
        self.assertEqual(json.loads(first["masked"])["secret"], 5)
        self.assertEqual(second["event_name"], "api_request")
        again = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(again["tables"]["telemetry_events"]["changed"], 0)


if __name__ == "__main__":
    unittest.main()
