"""`reader_store.py remask` (rstore/remask.py): what a store already holds, written under the old masking rules, is masked again with the current ones; a dry run
writes nothing; a second run changes nothing; a telemetry string that only reads differently is not a change; the spool files are not touched. Made-up values (the one
secret shape used is a quoted value after `export MY_API_TOKEN=`); the rows are written the way the old code wrote them: a quoted secret left in a JSON string."""

from __future__ import annotations

import contextlib
import json
import os
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from base import StoreCase
from rstore import capture, config, db, hooks, instructions, remask, telemetry

STORE = Path(__file__).resolve().parent.parent
VALUE = "aaaabbbb1111"
EXPORT = 'export MY_API_TOKEN="%s"' % VALUE
MASKED = 'export MY_API_TOKEN="[masked:secret]"'
NOW = 1796284800.0   # 2026-12-03 08:00:00 UTC
OLD_DAY = "20261201"
TODAY = "20261203"
DAY = 86400.0


def jtext(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


class Rows(StoreCase):
    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        c = self.conn
        c.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', ?, 10, ?, 10, '{}', 1.0)",
                  (jtext({"command": EXPORT + " && run"}), EXPORT + "\n"))
        cut = '{"content":"x ' + EXPORT.replace('"', '\\"') + ' y\\n[... 80000 characters cut ...]\\n tail'   # a cut argument is no longer JSON
        c.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, args_cut, result, result_len, masked, at) VALUES (1, 's1', 't2', 'Write', ?, 90000, 1, NULL, 0, '{\"email\":1}', 2.0)",
                  (cut,))
        c.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, hidden, masked, at) VALUES (1, 's1', 't3', 'Read', NULL, 20, NULL, 5, 1, '{}', 3.0)")
        c.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't4', 'Bash', ?, 10, 'fine', 4, '{}', 4.0)",
                  (jtext({"command": "ls"}),))
        # written the way the old hook reader wrote them (it stores the payload as the spool line had it; the reader masks with the current rules now)
        for at, event, tool_use_id, payload in ((1.0, "UserPromptSubmit", None, {"prompt": "please " + EXPORT + " now", "prompt_len": 30}),
                                                (2.0, "PreToolUse", "t1", {"tool_input": jtext({"command": EXPORT + " && run"})}), (3.0, "PostToolUse", "t1", {"tool_response": EXPORT + "\n"})):
            c.execute("INSERT INTO hook_events(session_id, event, at, received_at, tool_name, tool_use_id, prompt_id, payload, masked, ekey) VALUES ('s1', ?, ?, ?, ?, ?, ?, ?, '{}', ?)",
                      (event, at, NOW, "Bash" if tool_use_id else None, tool_use_id, "p1" if not tool_use_id else None, jtext(payload), f"hk{at}"))
        # written the way the old receiver wrote it (the reader masks with the current rules now, so a row of the old kind is put in directly)
        c.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, sequence, attrs, resource, masked, ekey) VALUES ('claude_code', 's1', 'api_request', 1.0, ?, 1, ?, '{}', ?, 'k0')",
                  (NOW, jtext({"input_tokens": "[masked:secret]", "tool_parameters": jtext({"command": EXPORT}), "model": "m"}), jtext({"secret": 1})))
        c.execute("INSERT INTO outcome_events(home, task_id, session_id, source, kind, at, key, text, detail, ekey, seen_at) VALUES ('h', 't', '', 'status', 'status:working', 1.0, '', ?, '{}', 'k1', 1.0)",
                  ("ran " + EXPORT,))
        c.execute("INSERT INTO outcome_tasks(home, task_id, status_state, status_text, first_seen, last_seen) VALUES ('h', 't', 'working', ?, 1.0, 1.0)", ("ran " + EXPORT,))
        c.execute("INSERT INTO blobs(hash, size, kind, text, masked, truncated, first_seen) VALUES ('h1', 10, 'claude_md', ?, 0, 0, 1.0)", ("# Notes\n" + EXPORT + "\nmail owner@example.org\n",))

    def table(self, name, columns="*"):
        return [dict(r) for r in self.conn.execute(f"SELECT {columns} FROM {name} ORDER BY 1")]

    def snapshot(self):
        return {t: self.table(t) for t in ("tool_io", "hook_events", "telemetry_events", "outcome_events", "outcome_tasks", "blobs")}

    def test_each_table_is_masked_with_the_current_rules_and_counted(self):
        report = remask.run(self.conn, self.where, dry_run=False, now=NOW)
        self.assertEqual({t: v["changed"] for t, v in report["tables"].items()}, {"tool_io": 2, "hook_events": 3, "telemetry_events": 1, "outcome_events": 1, "outcome_tasks": 1, "blobs": 1, "instruction_items": 0, "counters": 0})
        rows = {r["tool_use_id"]: r for r in self.table("tool_io")}
        self.assertEqual(json.loads(rows["t1"]["args"])["command"], MASKED + " && run")
        self.assertEqual(rows["t1"]["result"], MASKED + "\n")
        self.assertEqual(json.loads(rows["t1"]["masked"]), {"secret": 2})
        self.assertNotIn(VALUE, rows["t2"]["args"])          # a cut text is no longer JSON: the text rules read it
        self.assertIn("[... 80000 characters cut ...]", rows["t2"]["args"])
        self.assertEqual(json.loads(rows["t2"]["masked"]), {"email": 1, "secret": 1})
        self.assertEqual((rows["t3"]["args"], rows["t3"]["result"], rows["t3"]["hidden"]), (None, None, 1))
        self.assertEqual(rows["t4"]["args"], jtext({"command": "ls"}))
        prompt = self.conn.execute("SELECT payload, masked FROM hook_events WHERE event = 'UserPromptSubmit'").fetchone()
        self.assertEqual(json.loads(prompt["payload"]), {"prompt": "please " + MASKED + " now", "prompt_len": 30})
        self.assertEqual(json.loads(prompt["masked"]), {"secret": 1})
        attrs = json.loads(self.conn.execute("SELECT attrs FROM telemetry_events").fetchone()[0])
        self.assertEqual(attrs["input_tokens"], "[masked:secret]")  # the number is gone for good: nothing can bring it back
        self.assertEqual(json.loads(attrs["tool_parameters"])["command"], MASKED)
        self.assertEqual(json.loads(self.conn.execute("SELECT masked FROM telemetry_events").fetchone()[0]), {"secret": 2})
        self.assertEqual(self.one("SELECT text FROM outcome_events"), "ran " + MASKED)
        self.assertEqual(self.one("SELECT status_text FROM outcome_tasks"), "ran " + MASKED)   # the second copy of the latest status line
        blob = self.conn.execute("SELECT text, masked FROM blobs").fetchone()
        self.assertEqual((blob["text"], blob["masked"]), ("# Notes\n" + MASKED + "\nmail owner@example.org\n", 1))  # the address is wording: kept
        self.assertNotIn(VALUE, json.dumps(self.snapshot()))

    def test_a_second_run_changes_nothing(self):
        remask.run(self.conn, self.where, dry_run=False, now=NOW)
        after = self.snapshot()
        report = remask.run(self.conn, self.where, dry_run=False, now=NOW)
        self.assertEqual({t: v["changed"] for t, v in report["tables"].items()}, {t: 0 for t in remask.TABLES})
        self.assertEqual(self.snapshot(), after)

    def test_a_dry_run_says_what_would_change_and_writes_nothing(self):
        before = self.snapshot()
        report = remask.run(self.conn, self.where, dry_run=True, now=NOW)
        self.assertTrue(report["dry_run"])
        self.assertEqual(report["tables"]["tool_io"]["changed"], 2)
        self.assertEqual(report["tables"]["tool_io"]["masked"], {"secret": 3})
        self.assertEqual(self.snapshot(), before)
        self.assertFalse(self.conn.in_transaction)

    def test_slim_hooks_empties_the_payload_of_tool_events_and_only_those(self):
        remask.run(self.conn, self.where, slim_hooks=True, dry_run=False, now=NOW)
        payloads = {r["event"]: r["payload"] for r in self.table("hook_events", "event, payload")}
        self.assertEqual((payloads["PreToolUse"], payloads["PostToolUse"]), ("{}", "{}"))
        self.assertIn("prompt", json.loads(payloads["UserPromptSubmit"]))

    def test_without_slim_hooks_a_tool_events_text_is_masked_not_dropped(self):
        remask.run(self.conn, self.where, dry_run=False, now=NOW)
        pre = json.loads(self.conn.execute("SELECT payload FROM hook_events WHERE event = 'PreToolUse'").fetchone()[0])
        self.assertNotIn(VALUE, pre["tool_input"])
        self.assertIn("MY_API_TOKEN", pre["tool_input"])

    def test_one_table_can_be_asked_for_and_an_unknown_one_is_refused(self):
        report = remask.run(self.conn, self.where, tables=("outcome_events",), dry_run=False, now=NOW)
        self.assertEqual(list(report["tables"]), ["outcome_events"])
        self.assertIn(VALUE, self.one("SELECT args FROM tool_io WHERE tool_use_id = 't1'"))  # not asked for: untouched
        with self.assertRaises(ValueError):
            remask.run(self.conn, self.where, tables=("sessions",), dry_run=True, now=NOW)

    def test_a_write_run_counts_itself_and_leaves_the_wal_checkpointed(self):
        remask.run(self.conn, self.where, dry_run=False, now=NOW)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'remask_rows'"), 9)
        wal = Path(str(self.where.db) + "-wal")
        self.assertTrue(not wal.exists() or wal.stat().st_size == 0)


class SlimOnlyWhatToolIoHolds(StoreCase):
    """`--slim-hooks` drops a hook tool event's field only when `tool_io` holds the same CONTENT under the same session and call. A failure's error text, a call that has no
    row, a row without the result, a row whose text is a different one, and a call id that belongs to another session keep their text (masked), and the preview counts them."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)

    def tool_io(self, session, call, *, args="{}", result="out", hidden=0, args_len=None, result_len=None, args_cut=0, result_cut=0):
        """A `tool_io` row; the original lengths are those of the texts unless given (a hook field that states a length is compared with them)."""
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, args_cut, result, result_len, result_cut, hidden, masked, at) "
                          "VALUES (1, ?, ?, 'Bash', ?, ?, ?, ?, ?, ?, ?, '{}', 1.0)",
                          (session, call, args, len(args or "") if args_len is None else args_len, args_cut, result, len(result or "") if result_len is None else result_len,
                           result_cut, hidden))

    def hook(self, event, session, call, payload):
        self.conn.execute("INSERT INTO hook_events(session_id, event, at, received_at, tool_name, tool_use_id, payload, masked, ekey) VALUES (?, ?, 1.0, ?, 'Bash', ?, ?, '{}', ?)",
                          (session, event, NOW, call, jtext(payload), f"{event}{session}{call}"))

    def payload(self, event, session, call):
        return json.loads(self.one("SELECT payload FROM hook_events WHERE event = ? AND session_id = ? AND tool_use_id = ?", event, session, call))

    def slim(self, dry_run=False):
        return remask.run(self.conn, self.where, tables=("hook_events",), slim_hooks=True, dry_run=dry_run, now=NOW)["tables"]["hook_events"]

    def test_a_failures_only_copy_of_its_error_is_kept_and_masked_when_no_tool_io_row_exists(self):
        self.hook("PostToolUseFailure", "s1", "t1", {"tool_response": "failed: " + EXPORT, "tool_response_len": 40})
        report = self.slim()
        self.assertEqual(report["slim"]["kept_no_call"], 1)
        self.assertEqual(self.payload("PostToolUseFailure", "s1", "t1"), {"tool_response": "failed: " + MASKED, "tool_response_len": 40})

    def test_a_call_whose_result_is_missing_keeps_the_response_and_a_call_whose_arguments_are_missing_keeps_the_input(self):
        self.tool_io("s1", "t1", args=jtext({"command": "ls"}), result=None)
        self.tool_io("s1", "t2", args=None)
        length = len(jtext({"command": "ls"}))
        self.hook("PostToolUse", "s1", "t1", {"tool_input": jtext({"command": "ls"}), "tool_response": "listing", "tool_input_len": length, "tool_response_len": 7})
        self.hook("PreToolUse", "s1", "t2", {"tool_input": jtext({"command": "ls"}), "tool_input_len": length})
        report = self.slim()
        self.assertEqual({k: report["slim"][k] for k in ("kept_no_call", "kept_no_args", "kept_no_result", "fields_dropped")},
                         {"kept_no_call": 0, "kept_no_args": 1, "kept_no_result": 1, "fields_dropped": 1})
        self.assertEqual(self.payload("PostToolUse", "s1", "t1"), {"tool_response": "listing", "tool_response_len": 7})   # the input went with its length, the response stayed
        self.assertEqual(self.payload("PreToolUse", "s1", "t2"), {"tool_input": jtext({"command": "ls"}), "tool_input_len": length})

    def test_the_same_call_id_in_another_session_is_not_a_copy(self):
        self.tool_io("other-session", "t1")
        self.hook("PostToolUse", "s1", "t1", {"tool_input": "{}", "tool_response": "x"})
        self.assertEqual(self.slim()["slim"]["kept_no_call"], 2)
        self.assertEqual(self.payload("PostToolUse", "s1", "t1"), {"tool_input": "{}", "tool_response": "x"})

    def test_a_call_with_both_texts_is_emptied_and_a_hidden_call_counts_as_held(self):
        self.tool_io("s1", "t1")
        self.tool_io("s1", "t3", args=None, result=None, hidden=1)
        self.hook("PostToolUse", "s1", "t1", {"tool_input": "{}", "tool_response": "out"})
        self.hook("PostToolUse", "s1", "t3", {"tool_input": "{}", "tool_response": "x"})
        report = self.slim()
        self.assertEqual((report["slim"]["rows_emptied"], report["slim"]["rows_kept"], report["slim"]["fields_dropped"]), (2, 0, 4))
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["dropped_hidden"]), (2, 2))
        self.assertEqual((self.payload("PostToolUse", "s1", "t1"), self.payload("PostToolUse", "s1", "t3")), ({}, {}))

    def test_a_row_with_no_call_id_is_kept(self):
        self.hook("PostToolUse", "s1", None, {"tool_response": "x"})
        self.assertEqual(self.slim()["slim"]["kept_no_call"], 1)

    def test_the_preview_counts_the_same_and_writes_nothing_and_a_second_run_changes_nothing(self):
        self.tool_io("s1", "t1", result=None)
        self.hook("PostToolUse", "s1", "t1", {"tool_input": "{}", "tool_response": "x"})
        self.hook("PostToolUseFailure", "s1", "t9", {"tool_response": "boom"})
        before = self.rows("SELECT payload FROM hook_events ORDER BY hook_id")
        dry = self.slim(dry_run=True)
        self.assertEqual(self.rows("SELECT payload FROM hook_events ORDER BY hook_id"), before)
        self.assertEqual((dry["changed"], dry["slim"]["kept_no_call"], dry["slim"]["kept_no_result"], dry["slim"]["fields_dropped"]), (1, 1, 1, 1))
        done = self.slim()
        self.assertEqual((done["changed"], done["slim"]["kept_no_call"], done["slim"]["kept_no_result"]), (1, 1, 1))
        self.assertEqual(self.slim()["changed"], 0)

    def test_without_slim_hooks_nothing_is_dropped_and_no_slim_report_is_made(self):
        self.tool_io("s1", "t1")
        self.hook("PostToolUse", "s1", "t1", {"tool_input": "{}", "tool_response": "out"})
        report = remask.run(self.conn, self.where, tables=("hook_events",), dry_run=False, now=NOW)["tables"]["hook_events"]
        self.assertNotIn("slim", report)
        self.assertEqual(self.payload("PostToolUse", "s1", "t1"), {"tool_input": "{}", "tool_response": "out"})


    # ------------------------------------------------------------------------------------------------ the content is compared (the fourth review's first must-fix)

    def test_a_failure_hook_whose_error_text_is_not_the_stored_result_keeps_its_error(self):
        # a synthetic result says "Step exited."; the failure hook says why: the hook's text is the only copy of the reason and must not be erased
        self.tool_io("s1", "t1", args=jtext({"command": "ls"}), result="Step exited.")
        self.hook("PostToolUseFailure", "s1", "t1", {"tool_input": jtext({"command": "ls"}), "tool_response": "The index was locked."})
        report = self.slim()
        self.assertEqual({k: report["slim"][k] for k in ("fields_dropped", "dropped_same", "kept_differs", "kept_differs_args", "kept_differs_result")},
                         {"fields_dropped": 1, "dropped_same": 1, "kept_differs": 1, "kept_differs_args": 0, "kept_differs_result": 1})
        self.assertEqual(self.payload("PostToolUseFailure", "s1", "t1"), {"tool_response": "The index was locked."})

    def test_a_failure_hook_whose_text_is_the_stored_result_is_dropped(self):
        self.tool_io("s1", "t1", args=jtext({"command": "ls"}), result="The index was locked.")
        self.hook("PostToolUseFailure", "s1", "t1", {"tool_input": jtext({"command": "ls"}), "tool_response": "The index was locked."})
        report = self.slim()
        self.assertEqual((report["slim"]["fields_dropped"], report["slim"]["kept_differs"], report["slim"]["rows_emptied"]), (2, 0, 1))
        self.assertEqual(self.payload("PostToolUseFailure", "s1", "t1"), {})

    def test_json_that_only_reads_differently_is_the_same_content_and_a_different_value_is_not(self):
        self.tool_io("s1", "t1", args=jtext({"a": 1, "b": [True, None], "c": "x"}), result=None)
        self.tool_io("s1", "t2", args=jtext({"a": 1, "b": [True, None], "c": "x"}), result=None)
        self.tool_io("s1", "t3", args=jtext({"a": 1, "b": [True, None], "c": "x"}), result=None)
        self.hook("PreToolUse", "s1", "t1", {"tool_input": '{ "c": "x", "b": [true, null], "a": 1 }'})   # other order and spacing: the same document
        self.hook("PreToolUse", "s1", "t2", {"tool_input": '{"a":true,"b":[true,null],"c":"x"}'})   # a boolean is not the number 1
        self.hook("PreToolUse", "s1", "t3", {"tool_input": '{"a":1,"b":[true,null]}'})   # a property is missing from every stored object
        report = self.slim()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs_args"]), (1, 2))
        self.assertEqual(self.payload("PreToolUse", "s1", "t1"), {})
        self.assertEqual(self.payload("PreToolUse", "s1", "t2"), {"tool_input": '{"a":true,"b":[true,null],"c":"x"}'})
        self.assertEqual(self.payload("PreToolUse", "s1", "t3"), {"tool_input": '{"a":1,"b":[true,null]}'})

    def test_a_structured_response_is_kept_when_tool_io_holds_only_its_text(self):
        # the hook's tool_response is often the tool's whole answer (stdout, stderr, flags): tool_io holds the text of it, which is not the same content
        self.tool_io("s1", "t1", args=jtext({"command": "ls"}), result="listing")
        self.hook("PostToolUse", "s1", "t1", {"tool_input": jtext({"command": "ls"}), "tool_response": jtext({"stdout": "listing", "stderr": "", "interrupted": False})})
        report = self.slim()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs_result"]), (1, 1))
        self.assertEqual(json.loads(self.payload("PostToolUse", "s1", "t1")["tool_response"]), {"interrupted": False, "stderr": "", "stdout": "listing"})

    def test_any_one_matching_row_with_the_same_content_is_enough(self):
        self.tool_io("s1", "t1", args=jtext({"command": "other"}), result="first")
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (2, 's1', 't1', 'Bash', ?, 2, 'out', 3, '{}', 2.0)",
                          (jtext({"command": "ls"}),))
        self.hook("PostToolUse", "s1", "t1", {"tool_input": jtext({"command": "ls"}), "tool_response": "out"})
        report = self.slim()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs"], report["slim"]["rows_emptied"]), (2, 0, 1))

    def test_the_comparison_is_made_after_masking_both_sides_so_a_preview_matches_the_run(self):
        # tool_io still holds the old unmasked text (the run has not reached it yet in a dry run); the hook's copy is the masked one: after masking both, they are the same
        self.tool_io("s1", "t1", args=jtext({"command": EXPORT}), result=EXPORT)
        self.hook("PostToolUse", "s1", "t1", {"tool_input": jtext({"command": MASKED}), "tool_response": MASKED})
        dry = self.slim(dry_run=True)
        done = self.slim()
        self.assertEqual((dry["slim"]["dropped_same"], dry["slim"]["kept_differs"]), (2, 0))
        self.assertEqual({k: dry["slim"][k] for k in dry["slim"]}, {k: done["slim"][k] for k in done["slim"]})
        self.assertEqual(self.payload("PostToolUse", "s1", "t1"), {})

    def test_a_cut_text_is_the_same_content_only_when_both_sides_hold_the_same_cut(self):
        cut = "head\n[... 900 characters cut ...]\ntail"
        self.tool_io("s1", "t1", args=jtext({"command": "ls"}), result=cut, result_len=1000, result_cut=1)
        self.tool_io("s1", "t2", args=jtext({"command": "ls"}), result="head\n[... 700 characters cut ...]\ntail", result_len=1000, result_cut=1)
        self.hook("PostToolUse", "s1", "t1", {"tool_response": cut, "tool_response_len": 1000, "tool_response_cut": 1})
        self.hook("PostToolUse", "s1", "t2", {"tool_response": cut, "tool_response_len": 1000, "tool_response_cut": 1})
        report = self.slim()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs_result"]), (1, 1))
        self.assertEqual(self.payload("PostToolUse", "s1", "t1"), {})
        self.assertEqual(self.payload("PostToolUse", "s1", "t2")["tool_response"], cut)

    def test_a_hidden_call_drops_the_hook_copy_and_says_so_apart_from_the_same_content(self):
        self.tool_io("s1", "t3", args=None, result=None, hidden=1)
        self.hook("PostToolUse", "s1", "t3", {"tool_input": "{}", "tool_response": "x"})
        report = self.slim()
        self.assertEqual((report["slim"]["dropped_hidden"], report["slim"]["dropped_same"], report["slim"]["fields_dropped"]), (2, 0, 2))


class Checkpoint(unittest.TestCase):
    """The final WAL checkpoint is read, not assumed. A reader that holds an older snapshot of the store makes it busy: the rows are committed, the write-ahead log keeps the
    old text, and the report and the command say so (exit 3) until the reader is done and the command is run again."""

    def setUp(self):
        self.store = Path(tempfile.mkdtemp(prefix="rstore-remask-wal-")).resolve()
        self.where = config.paths(self.store)
        self.conn = db.connect(self.where.db)
        self.addCleanup(self.conn.close)
        for n in range(1, 41):
            self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', ?, 'Bash', ?, 10, ?, 1000, '{}', ?)",
                              (f"t{n}", jtext({"command": EXPORT}), "x" * 1000, float(n)))
        self.conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    def reader(self):
        """A second connection inside a read transaction: it holds the snapshot of the file as it is now."""
        reader = sqlite3.connect(self.where.db, isolation_level=None)
        reader.execute("BEGIN")
        reader.execute("SELECT COUNT(*) FROM tool_io").fetchone()
        self.addCleanup(reader.close)
        return reader

    def wal(self):
        return Path(str(self.where.db) + "-wal")

    def test_with_no_reader_the_cleanup_is_complete_and_the_log_is_empty(self):
        report = remask.run(self.conn, self.where, tables=("tool_io",), dry_run=False, now=NOW)
        self.assertEqual((report["rows_changed"], report["disk_cleanup"], report["checkpoint"]["complete"]), (40, "complete", True))
        self.assertEqual(report["checkpoint"]["wal_bytes"], 0)
        self.assertTrue(not self.wal().exists() or self.wal().stat().st_size == 0)

    def test_a_reader_holding_a_snapshot_makes_the_cleanup_pending_while_the_rows_are_committed(self):
        reader = self.reader()
        report = remask.run(self.conn, self.where, tables=("tool_io",), dry_run=False, now=NOW, checkpoint_tries=2, checkpoint_wait_ms=50)
        self.assertEqual(report["rows_changed"], 40)   # committed
        self.assertEqual(report["disk_cleanup"], "pending")
        self.assertFalse(report["checkpoint"]["complete"])
        self.assertEqual((report["checkpoint"]["busy"], report["checkpoint"]["tries"]), (1, 2))
        self.assertGreater(report["checkpoint"]["wal_bytes"], 0)   # the old text is still in the log
        self.assertGreater(self.wal().stat().st_size, 0)
        with contextlib.closing(sqlite3.connect(self.where.db)) as raw:
            self.assertNotIn(VALUE, raw.execute("SELECT group_concat(args) FROM tool_io").fetchone()[0])   # the rows themselves are masked
        self.assertEqual(reader.execute("SELECT COUNT(*) FROM tool_io").fetchone()[0], 40)   # and the reader was not disturbed

    def test_running_again_once_the_reader_is_done_changes_no_rows_and_completes_the_cleanup(self):
        reader = self.reader()
        remask.run(self.conn, self.where, tables=("tool_io",), dry_run=False, now=NOW, checkpoint_tries=1, checkpoint_wait_ms=50)
        reader.execute("ROLLBACK")
        again = remask.run(self.conn, self.where, tables=("tool_io",), dry_run=False, now=NOW)
        self.assertEqual((again["rows_changed"], again["disk_cleanup"]), (0, "complete"))
        self.assertTrue(not self.wal().exists() or self.wal().stat().st_size == 0)

    def test_a_dry_run_makes_no_checkpoint_and_reports_none(self):
        with contextlib.closing(db.connect(self.where.db, readonly=True)) as reader:
            report = remask.run(reader, self.where, tables=("tool_io",), dry_run=True, now=NOW)
        self.assertNotIn("checkpoint", report)
        self.assertNotIn("disk_cleanup", report)

    def test_the_helper_never_raises_for_a_busy_file_and_restores_the_busy_timeout(self):
        self.reader()
        self.conn.execute("INSERT INTO meta(key, value) VALUES ('x', '1')")
        before = self.conn.execute("PRAGMA busy_timeout").fetchone()[0]
        result = db.checkpoint(self.conn, tries=2, wait_ms=20, pause=0.0)
        self.assertEqual((result["complete"], result["tries"]), (False, 2))
        self.assertEqual(self.conn.execute("PRAGMA busy_timeout").fetchone()[0], before)


class CheckpointCommand(unittest.TestCase):
    def setUp(self):
        self.store = Path(tempfile.mkdtemp(prefix="rstore-remask-cli-")).resolve()
        self.env = {**os.environ, "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.store)}
        self.where = config.paths(self.store)
        conn = db.connect(self.where.db)
        for n in range(1, 41):
            conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', ?, 'Bash', ?, 10, ?, 1000, '{}', ?)",
                         (f"t{n}", jtext({"command": EXPORT}), "x" * 1000, float(n)))
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        conn.close()

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(STORE / "reader_store.py"), "remask", "--tables", "tool_io", *args], capture_output=True, text=True, env=self.env, timeout=120)

    def test_a_pending_cleanup_exits_3_and_says_the_rows_are_committed_and_a_second_run_completes_it(self):
        reader = sqlite3.connect(self.where.db, isolation_level=None)
        self.addCleanup(reader.close)
        reader.execute("BEGIN")
        reader.execute("SELECT COUNT(*) FROM tool_io").fetchone()
        done = self.run_cli("--go", "--checkpoint-tries", "1", "--checkpoint-wait-ms", "50")
        self.assertEqual(done.returncode, 3, done.stderr)
        self.assertIn("rows changed and committed: 40", done.stderr)
        self.assertIn("PENDING", done.stderr)
        report = json.loads(done.stdout)
        self.assertEqual((report["rows_changed"], report["disk_cleanup"]), (40, "pending"))
        reader.execute("ROLLBACK")
        again = self.run_cli("--go")
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("disk cleanup complete", again.stderr)
        self.assertEqual(json.loads(again.stdout)["rows_changed"], 0)


class DryRunLeavesTheFileAlone(unittest.TestCase):
    """A dry run opens the store read-only and changes nothing about it, the file's permissions included (the independent review: a 0400 scratch copy became 0600)."""

    def setUp(self):
        self.store = Path(tempfile.mkdtemp(prefix="rstore-remask-mode-")).resolve()
        self.where = config.paths(self.store)
        conn = db.connect(self.where.db)
        conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', ?, 10, 'x', 1, '{}', 1.0)",
                     (jtext({"command": EXPORT}),))
        conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        conn.close()
        os.chmod(self.where.db, 0o400)
        self.addCleanup(os.chmod, self.where.db, 0o600)

    def mode(self):
        return stat.S_IMODE(self.where.db.stat().st_mode)

    def test_a_read_only_open_keeps_the_mode(self):
        conn = db.connect(self.where.db, readonly=True)
        conn.execute("SELECT COUNT(*) FROM tool_io").fetchone()
        conn.close()
        self.assertEqual(self.mode(), 0o400)

    def test_a_dry_run_on_the_command_line_keeps_the_mode_and_a_write_open_still_makes_it_owner_only(self):
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.store)}
        done = subprocess.run([sys.executable, str(STORE / "reader_store.py"), "remask", "--tables", "tool_io"], capture_output=True, text=True, env=env, timeout=120)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout)["tables"]["tool_io"]["changed"], 1)
        self.assertEqual(self.mode(), 0o400)
        os.chmod(self.where.db, 0o640)
        db.connect(self.where.db).close()
        self.assertEqual(self.mode(), 0o600)


class QueuedRecords(StoreCase):
    """A hook line or a telemetry line that the spool took before the masking rules changed and the daemon had not read yet when `remask` finished: it is stored as the
    current rules would have written it, under the key of the line as it was written (so a read of it before or after is the same row)."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        for folder in (self.where.hook_spool, self.where.otel_spool):
            folder.mkdir(mode=0o700)

    def hook_line(self, **extra):
        entry = {"v": 1, "at": 4.0, "event": "PostToolUse", "session_id": "s1", "tool_name": "Bash", "tool_use_id": "t9",
                 "payload": {"tool_input": jtext({"command": EXPORT}), "tool_response": EXPORT + "\n", "prompt": "please " + EXPORT}, "masked": {"secret": 1}, **extra}
        return entry, (json.dumps(entry, separators=(",", ":"), ensure_ascii=False) + "\n").encode()

    def test_an_old_hook_line_read_after_remask_is_stored_masked_and_counted(self):
        entry, raw = self.hook_line()
        (self.where.hook_spool / "20261203.jsonl").write_bytes(raw)
        remask.run(self.conn, self.where, dry_run=False, now=NOW)   # nothing stored yet: the line is still only in the spool
        self.assertEqual(hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)["events"], 1)
        row = self.rows("SELECT payload, masked, ekey FROM hook_events")[0]
        self.assertNotIn(VALUE, row["payload"])
        self.assertEqual(json.loads(row["payload"])["prompt"], "please " + MASKED)
        self.assertEqual(json.loads(row["masked"])["secret"], 4)   # the one the hook counted, and the three the current rules found
        self.assertEqual(row["ekey"], hooks.ekey_of(entry))

    def test_the_same_line_read_again_after_a_cursor_reset_is_still_one_row(self):
        entry, raw = self.hook_line()
        (self.where.hook_spool / "20261203.jsonl").write_bytes(raw)
        hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)
        self.conn.execute("DELETE FROM spool_files")
        self.assertEqual(hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 1)

    def test_a_current_line_adds_nothing_to_its_own_counts(self):
        entry, _ = self.hook_line()
        entry["payload"] = {"prompt": "please " + MASKED}
        entry["masked"] = {"secret": 1}
        hooks.insert(self.conn, entry, NOW, instructions.Blobs(self.conn))
        self.assertEqual(json.loads(self.one("SELECT masked FROM hook_events")), {"secret": 1})

    def test_an_old_telemetry_line_read_after_remask_is_stored_masked(self):
        old = {"source": "claude_code", "name": "api_request", "at": 5.0, "session_id": "s1", "sequence": 1, "model": "m",
               "attrs": {"tool_parameters": jtext({"command": EXPORT})}, "resource": {"service.name": "claude-code"}, "masked": {}}
        (self.where.otel_spool / "20261203.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": [old], "dropped": {}}) + "\n")
        remask.run(self.conn, self.where, dry_run=False, now=NOW)
        self.assertEqual(telemetry.ingest_spool(self.conn, self.where.otel_spool, NOW)["events"], 1)
        self.assertNotIn(VALUE, self.one("SELECT attrs FROM telemetry_events"))


class Redumped(StoreCase):
    """A `tool_parameters` string that only reads differently once it is parsed and written back sorted and compact is not a change: nothing was masked in it."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        for n, params in enumerate(('{"b": 1, "a": "two"}', '{"command": "ls -la"}', '{"command": "%s"}' % EXPORT.replace('"', '\\"')), start=1):
            self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, attrs, resource, masked, ekey) VALUES ('claude_code', 's1', 'tool_result', ?, 1.0, ?, '{}', '{}', ?)",
                              (float(n), json.dumps({"tool_parameters": params, "model": "m"}), f"k{n}"))

    def test_a_clean_string_that_reads_differently_is_not_counted_and_not_written(self):
        before = [r[0] for r in self.conn.execute("SELECT attrs FROM telemetry_events ORDER BY event_id")]
        report = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        self.assertEqual((report["tables"]["telemetry_events"]["rows"], report["tables"]["telemetry_events"]["changed"]), (3, 1))
        self.assertEqual(report["tables"]["telemetry_events"]["masked"], {"secret": 1})
        remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        after = [r[0] for r in self.conn.execute("SELECT attrs FROM telemetry_events ORDER BY event_id")]
        self.assertEqual(after[:2], before[:2])   # the two clean rows stay byte for byte
        self.assertNotIn(VALUE, after[2])
        again = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=True, now=NOW)
        self.assertEqual(again["tables"]["telemetry_events"]["changed"], 0)


class SpoolsAreLeftAlone(StoreCase):
    """The first version rewrote a closed day's spool file and moved the reader's cursor in a second step. A daemon tick between the two read the file from byte 0 and
    stored every line again (30 hook rows became 60). The daemon's sweep deletes those files once read, so remask does not touch them at all."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        for folder in (self.where.hook_spool, self.where.otel_spool):
            folder.mkdir(mode=0o700)

    def write(self, folder, day, lines, *, age=2 * DAY):
        path = folder / f"{day}.jsonl"
        path.write_bytes(b"".join(line + b"\n" for line in lines))
        os.chmod(path, 0o600)
        os.utime(path, (NOW - age, NOW - age))
        return path

    def hook_lines(self, n):
        return [json.dumps({"v": 1, "at": float(i), "event": "UserPromptSubmit", "session_id": "s1", "prompt_id": f"p{i}",
                            "payload": {"prompt": "please " + EXPORT + " now"}, "masked": {}}, separators=(",", ":"), ensure_ascii=False).encode() for i in range(n)]

    def test_a_closed_days_file_its_inode_and_the_readers_cursor_are_not_changed(self):
        path = self.write(self.where.hook_spool, OLD_DAY, self.hook_lines(5))
        self.assertEqual(hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)["events"], 5)
        before = (path.read_bytes(), path.stat().st_ino, path.stat().st_mtime, tuple(self.conn.execute("SELECT inode, cursor, size FROM spool_files").fetchone()))
        for dry_run in (True, False):
            report = remask.run(self.conn, self.where, dry_run=dry_run, now=NOW)
            self.assertNotIn("spools", report)
        after = (path.read_bytes(), path.stat().st_ino, path.stat().st_mtime, tuple(self.conn.execute("SELECT inode, cursor, size FROM spool_files").fetchone()))
        self.assertEqual(after, before)
        self.assertIn(VALUE.encode(), path.read_bytes())   # the daemon's sweep deletes it; remask does not pretend to clean it

    def test_a_reader_tick_after_remask_stores_nothing_twice(self):
        self.write(self.where.hook_spool, OLD_DAY, self.hook_lines(30))
        hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)
        remask.run(self.conn, self.where, dry_run=False, now=NOW)
        self.assertEqual(hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)["lines"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 30)

    def test_the_sweep_is_what_removes_the_text_from_disk(self):
        path = self.write(self.where.hook_spool, OLD_DAY, self.hook_lines(3))
        hooks.ingest_spool(self.conn, self.where.hook_spool, NOW)
        self.assertEqual(capture.sweep_spools(self.conn, self.where.hook_spool, "hooks", NOW), 1)
        self.assertFalse(path.exists())


class Command(unittest.TestCase):
    def setUp(self):
        self.store = Path(tempfile.mkdtemp(prefix="rstore-remask-")).resolve()
        self.env = {**os.environ, "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.store)}
        conn = db.connect(config.paths(self.store).db)
        conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', ?, 10, 'x', 1, '{}', 1.0)",
                     (jtext({"command": EXPORT}),))
        conn.close()

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(STORE / "reader_store.py"), "remask", *args], capture_output=True, text=True, env=self.env, timeout=120)

    def args(self):
        with contextlib.closing(sqlite3.connect(config.paths(self.store).db)) as raw:
            return raw.execute("SELECT args FROM tool_io").fetchone()[0]

    def test_without_go_it_is_a_dry_run_and_with_go_it_writes(self):
        dry = self.run_cli("--tables", "tool_io")
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertEqual(json.loads(dry.stdout)["tables"]["tool_io"]["changed"], 1)
        self.assertIn("dry run", dry.stderr)
        self.assertIn(VALUE, self.args())
        done = self.run_cli("--tables", "tool_io", "--go")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertNotIn(VALUE, self.args())
        self.assertEqual(json.loads(self.run_cli("--tables", "tool_io", "--go").stdout)["tables"]["tool_io"]["changed"], 0)

    def test_an_unknown_table_is_an_error_not_a_traceback(self):
        done = self.run_cli("--tables", "sessions")
        self.assertEqual(done.returncode, 2)
        self.assertIn("unknown table", done.stderr)


class MissingStore(unittest.TestCase):
    """A dry run (and a write run) against a folder with no store is an error that creates nothing and changes nothing: the first version exited 0, left a zero-byte database
    behind and changed the folder's mode from 0755 to 0700 (the fifth round's review)."""

    def setUp(self):
        self.folder = Path(tempfile.mkdtemp(prefix="rstore-remask-missing-")).resolve()
        os.chmod(self.folder, 0o755)
        self.env = {**os.environ, "CONN_READER_STORE_DIR": str(self.folder), "HOME": str(self.folder)}

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(STORE / "reader_store.py"), "remask", *args], capture_output=True, text=True, env=self.env, timeout=120)

    def test_a_dry_run_on_a_folder_with_no_store_says_so_and_creates_and_changes_nothing(self):
        done = self.run_cli()
        self.assertEqual(done.returncode, 2, done.stdout + done.stderr)
        self.assertIn("no store at", done.stderr)
        self.assertEqual(sorted(p.name for p in self.folder.iterdir()), [])
        self.assertEqual(stat.S_IMODE(os.stat(self.folder).st_mode), 0o755)

    def test_a_write_run_on_a_folder_with_no_store_is_the_same_error(self):
        done = self.run_cli("--go")
        self.assertEqual(done.returncode, 2, done.stdout + done.stderr)
        self.assertEqual(sorted(p.name for p in self.folder.iterdir()), [])
        self.assertEqual(stat.S_IMODE(os.stat(self.folder).st_mode), 0o755)

    def test_a_read_only_open_of_a_missing_store_raises_before_it_touches_anything(self):
        target = self.folder / "inner" / "store.sqlite"
        with self.assertRaises(FileNotFoundError):
            db.connect(target, readonly=True)
        self.assertFalse((self.folder / "inner").exists())
        self.assertEqual(stat.S_IMODE(os.stat(self.folder).st_mode), 0o755)

    def test_a_store_that_is_there_is_still_opened_and_a_dry_run_still_works(self):
        db.connect(config.paths(self.folder).db).close()
        done = self.run_cli()
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)


if __name__ == "__main__":
    unittest.main()
