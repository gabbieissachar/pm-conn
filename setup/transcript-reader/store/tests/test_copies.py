"""Every stored copy of a text follows the same privacy rule (the fourth review, must-fix 2): the typed telemetry columns when an attribute holds a list or a map, the
label a dropped event is counted under, a telemetry row's `source` and `session_id` when `remask` repairs it and when `forget` looks for it, and an instruction item's metadata
beside the hook event's own copy. Identity and lookups keep the raw values. Every value is made up and plain (letters and digits in a row)."""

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
from rstore import capture, config, forget, hooks, remask, telemetry  # noqa: E402
from test_telemetry import post  # noqa: E402

VALUE = "aaaabbbb1111"
GONE = "[masked:secret]"
NOW = 1796284800.0


def string(value: str) -> dict:
    return {"stringValue": value}


def kvlist(**pairs) -> dict:
    return {"kvlistValue": {"values": [{"key": k, "value": string(v)} for k, v in pairs.items()]}}


def array(*items) -> dict:
    return {"arrayValue": {"values": [string(item) for item in items]}}


def body_with(attributes: dict, resource: dict | None = None) -> dict:
    """An OTLP/JSON export of one record whose attributes are given as raw AnyValues."""
    res = {"service.name": string("claude-code"), **(resource or {})}
    return {"resourceLogs": [{"resource": {"attributes": [{"key": k, "value": v} for k, v in res.items()]},
                              "scopeLogs": [{"logRecords": [{"timeUnixNano": "1796261361000000000", "attributes": [{"key": k, "value": v} for k, v in attributes.items()]}]}]}]}


class StructuredColumns(StoreCase):
    def setUp(self):
        super().setUp()
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)

    def test_a_list_or_a_map_in_a_typed_column_is_masked_as_values_before_the_event_leaves_the_receiver(self):
        attributes = {"event.name": string("tool_result"), "session.id": string("s-1"), "model": kvlist(name="m", api_key=VALUE, note="x token=%s y" % VALUE),
                      "tool_name": array("Bash", "password=%s" % VALUE), "decision": array("accept"), "prompt.id": kvlist(id="p1")}
        (event,) = telemetry.normalize_logs(body_with(attributes))
        self.assertNotIn(VALUE, json.dumps(event))
        self.assertEqual(json.loads(event["model"]), {"api_key": GONE, "name": "m", "note": "x token=%s y" % GONE})
        self.assertEqual(json.loads(event["tool_name"]), ["Bash", "password=%s" % GONE])
        self.assertEqual((json.loads(event["decision"]), json.loads(event["prompt_id"])), (["accept"], {"id": "p1"}))
        self.assertGreaterEqual(event["masked"]["secret"], 3)

    def test_nothing_of_it_reaches_the_spool_file_or_a_column_of_the_table(self):
        attributes = {"event.name": string("tool_result"), "session.id": string("s-1"), "model": kvlist(api_key=VALUE), "tool_use_id": array("call_1", "secret=%s" % VALUE)}
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body_with(attributes)).encode())[0], 200)
        (spool_file,) = (self.root / "otel-spool").glob("*.jsonl")
        self.assertNotIn(VALUE.encode(), spool_file.read_bytes())
        telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())
        self.assertNotIn(VALUE, json.dumps([dict(r) for r in self.conn.execute("SELECT * FROM telemetry_events")]))

    def test_a_line_an_older_receiver_wrote_with_a_map_in_a_column_is_stored_masked(self):
        folder = self.root / "old-spool"
        folder.mkdir()
        old = {"source": "claude_code", "name": "api_request", "at": 5.0, "session_id": "s", "sequence": 1, "model": {"api_key": VALUE}, "tool_name": ["Bash", "token=%s" % VALUE],
               "attrs": {}, "resource": {}, "masked": {}}
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": [old], "dropped": {}}) + "\n")
        self.assertEqual(telemetry.ingest_spool(self.conn, folder, NOW)["events"], 1)
        row = self.rows("SELECT * FROM telemetry_events")[0]
        self.assertNotIn(VALUE, json.dumps(row))
        self.assertEqual(json.loads(row["model"]), {"api_key": GONE})

    def test_the_cleaner_is_the_same_rule_for_every_copy_and_a_second_pass_changes_nothing(self):
        counts: dict = {}
        first = capture.clean_value({"a": ["x", "token=%s" % VALUE]}, counts)
        self.assertEqual((json.loads(first), counts), ({"a": ["x", "token=%s" % GONE]}, {"secret": 1}))
        self.assertEqual(capture.clean_value(first, {}), first)
        self.assertEqual(capture.clean_value(7, {}), 7)
        self.assertIsNone(capture.clean_value(None, {}))
        self.assertEqual(capture.clean_value("", {}), "")
        self.assertLessEqual(len(capture.clean_value("x" * 900, {}, 200)), 200)


class DroppedLabels(StoreCase):
    def setUp(self):
        super().setUp()
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=200_000).start()
        self.addCleanup(self.receiver.stop)

    def counters(self):
        return {r["key"]: r["count"] for r in self.conn.execute("SELECT key, count FROM counters WHERE name = 'telemetry_dropped'")}

    def test_a_stream_kind_that_is_text_is_counted_as_other_and_a_real_kind_keeps_its_name(self):
        for kind in ("token=%s" % VALUE, "response.output_text.delta", "Some Text"):
            attributes = {"event.name": string("codex.sse_event"), "session.id": string("s-1"), "event.kind": string(kind)}
            self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body_with(attributes, {"service.name": string("codex_cli_rs")})).encode())[0], 200)
        (spool_file,) = (self.root / "otel-spool").glob("*.jsonl")
        self.assertNotIn(VALUE.encode(), spool_file.read_bytes())
        telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())
        self.assertEqual(self.counters(), {"sse_event:other": 2, "sse_event:response.output_text.delta": 1})

    def test_a_kind_that_is_only_shaped_like_a_name_is_other_and_only_a_documented_kind_keeps_its_name(self):
        for kind in ("response.output_text.delta", "response.web_search_call.searching", "error"):
            self.assertEqual(telemetry.drop_label("sse_event", kind), "sse_event:" + kind)
        for kind in ("api_key.value", "alice.said.hello", "response.made_up.delta", "response.output_text.delta.extra.part", "x" * 60, "", None, ["response.created"]):
            self.assertEqual(telemetry.drop_label("sse_event", kind), "sse_event:other", kind)
        attributes = {"event.name": string("codex.sse_event"), "session.id": string("s-1"), "event.kind": string("customer.secret.words")}
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body_with(attributes, {"service.name": string("codex_cli_rs")})).encode())[0], 200)
        telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())
        self.assertEqual(self.counters(), {"sse_event:other": 1})
        self.assertNotIn(b"customer", next((self.root / "otel-spool").glob("*.jsonl")).read_bytes())

    def test_a_label_an_older_receiver_wrote_for_a_name_shaped_kind_is_other_when_read(self):
        self.assertEqual([telemetry.clean_drop_label(label) for label in ("sse_event:customer.secret.words", "sse_event:response.created", "sse_event:", "sse_event:response.created.x.y")],
                         ["sse_event:other", "sse_event:response.created", "sse_event:other", "sse_event:other"])

    def test_a_kind_that_is_a_list_does_not_stop_the_request(self):
        attributes = {"event.name": string("codex.sse_event"), "session.id": string("s-1"), "event.kind": array("a", "b")}
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(body_with(attributes, {"service.name": string("codex_cli_rs")})).encode())[0], 200)
        telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())
        self.assertEqual(self.counters(), {"sse_event:other": 1})

    def test_the_kept_stream_kind_and_a_noise_name_are_as_they_were(self):
        self.assertEqual([telemetry.drop_label("hook_registered"), telemetry.drop_label("sse_event", "response.created"), telemetry.drop_label("sse_event", None),
                          telemetry.drop_label("anything else")], ["hook_registered", "sse_event:response.created", "sse_event:other", "other"])

    def test_a_label_an_older_receiver_wrote_into_a_spool_line_is_cleaned_when_it_is_read(self):
        folder = self.root / "old-spool"
        folder.mkdir()
        line = {"v": 1, "received_at": 5.0, "events": [], "dropped": {"hook_registered": 2, "sse_event:password=%s" % VALUE: 1, "weird text": 3, "sse_event:response.created": 4}}
        (folder / "20261201.jsonl").write_text(json.dumps(line) + "\n")
        telemetry.ingest_spool(self.conn, folder, NOW)
        self.assertEqual(self.counters(), {"hook_registered": 2, "other": 3, "sse_event:other": 1, "sse_event:response.created": 4})
        self.assertNotIn(VALUE, json.dumps(self.rows("SELECT * FROM counters")))


class Repair(StoreCase):
    """`remask` on rows and counters an earlier version wrote: the text columns that were skipped, a JSON text in a column, an instruction item's metadata, a hook's display
    columns and a counter key that holds attribute text."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        # a row this version stored holds its session's digest (a row with none is the deployed writer's, and a remask write repairs those first: `upgrade.repair_late_rows`)
        self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, model, tool_name, resource, attrs, masked, ekey, session_digest) "
                          "VALUES (?, ?, 'api_request', 1.0, 1.0, ?, 'Bash', '{}', '{}', '{}', 'k1', ?)",
                          ("claude_code api_key=%s" % VALUE, "s password=%s" % VALUE, json.dumps({"api_key": VALUE, "name": "m"}), capture.owner_digest("s password=%s" % VALUE)))
        self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, model, resource, attrs, masked, ekey) "
                          "VALUES ('codex', 's1', 'api_request', 2.0, 1.0, 'm', '{}', '{}', '{}', 'k2')")
        self.conn.execute("INSERT INTO counters(name, key, count, updated_at) VALUES ('telemetry_dropped', ?, 3, 1.0), ('telemetry_dropped', 'other', 1, 1.0), "
                          "('telemetry_dropped', 'hook_registered', 5, 1.0), ('telemetry_dropped', 'sse_event:response.created', 2, 1.0), ('telemetry_dropped', ?, 4, 1.0)",
                          ("sse_event:token=%s" % VALUE, "weird text"))
        self.conn.execute("INSERT INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, meta) VALUES ('s1', 'hook', 'rule', '/w/a.md', 'Project', 'h1', 3, 1.0, ?)",
                          (json.dumps({"globs": ["src/**", "api_key=%s" % VALUE], "load_reason": "glob"}),))
        self.conn.execute("INSERT INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, meta) VALUES ('s1', 'hook', 'claude_md', '/w/b.md', 'User', 'h2', 3, 1.0, '{}')")
        # the reader's own metadata for a skill listing: digests keyed by skill name, and a skill called `token-review` is a name, not a credential
        self.conn.execute("INSERT INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, meta) VALUES ('s1', 'as_given', 'skill_listing', '', 'User', 'h3', 3, 1.0, ?)",
                          (json.dumps({"count": 2, "digests": {"acme:token-review": "c5130eb4909070ca", "afk": "574b1c0cfaf95d60"}, "initial": True}),))
        self.conn.execute("INSERT INTO hook_events(session_id, event, at, received_at, cwd, source, permission_mode, payload, masked, ekey) VALUES ('s1', 'SessionStart', 1.0, 1.0, ?, ?, 'default', '{}', '{}', 'h1')",
                          ("/work token=%s" % VALUE, "startup secret=%s" % VALUE))

    def run_remask(self, dry_run=False):
        return remask.run(self.conn, self.where, tables=("telemetry_events", "counters", "instruction_items", "hook_events"), dry_run=dry_run, now=NOW)["tables"]

    def test_a_dry_run_counts_what_a_write_run_repairs_and_writes_nothing(self):
        before = self.rows("SELECT * FROM telemetry_events") + self.rows("SELECT * FROM counters") + self.rows("SELECT * FROM instruction_items") + self.rows("SELECT * FROM hook_events")
        dry = self.run_remask(dry_run=True)
        self.assertEqual({t: v["changed"] for t, v in dry.items()}, {"telemetry_events": 1, "counters": 2, "instruction_items": 1, "hook_events": 1})
        self.assertEqual(self.rows("SELECT * FROM telemetry_events") + self.rows("SELECT * FROM counters") + self.rows("SELECT * FROM instruction_items") + self.rows("SELECT * FROM hook_events"), before)

    def test_the_source_the_session_id_and_a_json_text_column_are_repaired_and_the_key_is_not_touched(self):
        self.run_remask()
        first = self.rows("SELECT * FROM telemetry_events ORDER BY event_id")[0]
        self.assertNotIn(VALUE, json.dumps(first))
        self.assertEqual((first["source"], first["session_id"]), ("claude_code api_key=%s" % GONE, "s password=%s" % GONE))
        self.assertEqual(json.loads(first["model"]), {"api_key": GONE, "name": "m"})
        self.assertEqual(first["ekey"], "k1")
        self.assertEqual(json.loads(first["masked"])["secret"], 3)

    def test_a_counter_key_that_is_not_a_known_label_moves_its_count_to_other(self):
        self.run_remask()
        self.assertEqual({r["key"]: r["count"] for r in self.conn.execute("SELECT key, count FROM counters WHERE name = 'telemetry_dropped'")},
                         {"hook_registered": 5, "other": 5, "sse_event:other": 3, "sse_event:response.created": 2})

    def test_an_instruction_items_globs_and_a_hooks_display_columns_are_masked(self):
        self.run_remask()
        meta = json.loads(self.one("SELECT meta FROM instruction_items WHERE hash = 'h1'"))
        self.assertEqual(meta, {"globs": ["src/**", "api_key=%s" % GONE], "load_reason": "glob"})
        row = self.rows("SELECT cwd, source, permission_mode, masked FROM hook_events")[0]
        self.assertEqual((row["cwd"], row["source"], row["permission_mode"]), ("/work token=%s" % GONE, "startup secret=%s" % GONE, "default"))
        self.assertEqual(json.loads(row["masked"]), {"secret": 2})

    def test_the_readers_own_metadata_of_a_skill_listing_is_not_touched_by_a_name_that_reads_like_a_secret(self):
        before = self.one("SELECT meta FROM instruction_items WHERE basis = 'as_given'")
        self.run_remask()
        self.assertEqual(self.one("SELECT meta FROM instruction_items WHERE basis = 'as_given'"), before)
        self.assertEqual(json.loads(before)["digests"]["acme:token-review"], "c5130eb4909070ca")

    def test_a_second_run_changes_nothing(self):
        self.run_remask()
        again = self.run_remask()
        self.assertEqual({t: v["changed"] for t, v in again.items()}, {"telemetry_events": 0, "counters": 0, "instruction_items": 0, "hook_events": 0})


class Forgetting(StoreCase):
    """A telemetry row's `session_id` is masked like any text. Forgetting the session by the id the log gave it finds that row, and a spool line that carries the masked form is
    skipped."""

    ID = "s-1 api_key=%s" % VALUE

    def spool_line(self, folder: Path):
        event = {"source": "claude_code", "name": "api_request", "at": 5.0, "session_id": self.ID, "sequence": 1, "attrs": {}, "resource": {}, "masked": {}}
        folder.mkdir(exist_ok=True)
        (folder / "20261201.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": [event], "dropped": {}}) + "\n")

    def test_forget_by_the_raw_id_removes_the_row_stored_under_the_masked_one(self):
        folder = self.root / "spool"
        self.spool_line(folder)
        telemetry.ingest_spool(self.conn, folder, NOW)
        self.assertEqual(self.one("SELECT session_id FROM telemetry_events"), "s-1 api_key=%s" % GONE)
        forget.forget(self.conn, self.ID, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)

    def test_a_line_of_a_forgotten_session_is_skipped_whichever_form_of_the_id_it_carries(self):
        forget.forget(self.conn, self.ID, vacuum=False)
        marks = capture.forgotten_marks(self.conn)
        self.assertEqual((marks.ids, marks.shown, marks.digests), ({self.ID}, {"s-1 api_key=%s" % GONE}, {capture.owner_digest(self.ID)}))
        folder = self.root / "spool"
        self.spool_line(folder)
        result = telemetry.ingest_spool(self.conn, folder, NOW)
        self.assertEqual((result["events"], self.one("SELECT COUNT(*) FROM telemetry_events")), (0, 0))

    def test_a_normal_id_is_its_own_display_form_and_there_is_no_other_form_to_look_for(self):
        forget.forget(self.conn, "5e5510a1-0000-4000-8000-000000000081", vacuum=False)
        marks = capture.forgotten_marks(self.conn)
        self.assertEqual((marks.ids, marks.shown), ({"5e5510a1-0000-4000-8000-000000000081"}, set()))


class HookCopies(StoreCase):
    """An instruction hook's metadata is derived from the masked event, so the two copies of the globs agree."""

    def line(self, **more) -> dict:
        entry = {"v": 1, "at": 5.0, "event": "InstructionsLoaded", "session_id": "s1", "file_path": "/work/rule.md", "memory_type": "Project", "load_reason": "glob",
                 "parent_file_path": "/work/parent.md", "sha256": "ab" * 32, "size": 7, "cwd": "/work", "permission_mode": "default",
                 "payload": {"text": "# Rule\n", "globs": ["src/**", "api_key=%s" % VALUE]}, "masked": {}}
        entry.update(more)
        return entry

    def ingest(self, *entries):
        folder = self.root / "hook-spool"
        folder.mkdir(exist_ok=True)
        (folder / "20261201.jsonl").write_text("".join(json.dumps(e) + "\n" for e in entries))
        return hooks.ingest_spool(self.conn, folder, NOW)

    def test_the_globs_are_masked_in_the_event_and_in_the_items_metadata(self):
        self.assertEqual(self.ingest(self.line())["events"], 1)
        event = json.loads(self.one("SELECT payload FROM hook_events"))
        meta = json.loads(self.one("SELECT meta FROM instruction_items"))
        self.assertEqual(event["globs"], ["src/**", "api_key=%s" % GONE])
        self.assertEqual(meta["globs"], event["globs"])
        self.assertNotIn(VALUE, json.dumps(self.rows("SELECT * FROM hook_events") + self.rows("SELECT * FROM instruction_items")))

    def test_the_load_reason_the_parent_path_and_the_display_columns_are_masked_too(self):
        self.ingest(self.line(load_reason="glob token=%s" % VALUE, parent_file_path="/work/p token=%s" % VALUE, cwd="/work secret=%s" % VALUE, permission_mode={"mode": "x", "api_key": VALUE}))
        row = self.rows("SELECT * FROM hook_events")[0]
        self.assertNotIn(VALUE, json.dumps(row))
        self.assertEqual(row["load_reason"], "glob token=%s" % GONE)
        self.assertEqual(json.loads(row["permission_mode"]), {"api_key": GONE, "mode": "x"})
        meta = json.loads(self.one("SELECT meta FROM instruction_items"))
        self.assertEqual((meta["load_reason"], meta["parent_file_path"]), ("glob token=%s" % GONE, "/work/p token=%s" % GONE))
        self.assertEqual(self.one("SELECT scope FROM instruction_items"), "Project")

    def test_the_ids_and_the_file_path_stay_as_the_log_has_them(self):
        self.ingest(self.line(session_id="5e5510a1-0000-4000-8000-000000000081", tool_use_id="toolu_01AbCdEf", prompt_id="p-1"))
        row = self.rows("SELECT session_id, tool_use_id, prompt_id, file_path FROM hook_events")[0]
        self.assertEqual(row, {"session_id": "5e5510a1-0000-4000-8000-000000000081", "tool_use_id": "toolu_01AbCdEf", "prompt_id": "p-1", "file_path": "/work/rule.md"})


if __name__ == "__main__":
    unittest.main()
