"""Capture option 4: the whole tool arguments and results, kept apart from the short steps, masked and capped before they are stored.

Made-up logs in every harness's shape. The only secret-shaped thing used here is an email address (the masker's email rule goes through the same
path as every other kind; the other kinds are tested in test_mask.py)."""

from __future__ import annotations

import json
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import synth
from base import StoreCase
from rstore import capture, config, db, forget, ingest, schema, toolio

T0 = synth.T0
STORE = Path(__file__).resolve().parent.parent
LONG_COMMAND = "echo start && " + " && ".join(f"echo step-{i:03d}-of-a-long-pipeline" for i in range(120)) + " && echo end-of-command"
LONG_OUTPUT = "\n".join(f"line {i:04d}: some output the short step would have cut away" for i in range(400)) + "\nthe last line of the output"


class Fixture(StoreCase):
    def ingest(self, records, n=1):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), records)
        self.ing.scan()
        return synth.sid(n)

    def io(self, session=None):
        sql = "SELECT * FROM tool_io" + (" WHERE session_id = ?" if session else "") + " ORDER BY call_offset, result_offset"
        return [dict(r) for r in self.conn.execute(sql, (session,) if session else ())]


class Claude(Fixture):
    def test_the_whole_arguments_and_the_whole_result_are_kept_not_the_short_step(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("run it", T0),
                           synth.c_tool("Bash", {"command": LONG_COMMAND, "description": "a long one"}, T0 + 1, "call-1"),
                           synth.c_result("call-1", LONG_OUTPUT, T0 + 2), synth.c_say("done", T0 + 3)])
        (row,) = self.io(sid)
        self.assertEqual((row["tool_name"], row["is_error"], row["hidden"]), ("Bash", 0, 0))
        self.assertEqual(json.loads(row["args"])["command"], LONG_COMMAND)
        self.assertIn("echo end-of-command", row["args"])  # the old step keeps 600 characters of the command
        self.assertGreater(row["args_len"], 600)
        self.assertEqual(row["args_cut"], 0)
        self.assertEqual(row["result_len"], len(LONG_OUTPUT))
        self.assertGreater(row["result_len"], 1500)  # the old step keeps 1,500
        self.assertEqual(row["result_cut"], 1)  # 25,000 characters against a cap of 8,000: the head and the tail are kept
        self.assertTrue(row["result"].startswith("line 0000"))
        self.assertTrue(row["result"].rstrip().endswith("the last line of the output"))
        self.assertEqual((row["call_at"], row["result_at"]), (T0 + 1, T0 + 2))
        join = self.conn.execute("SELECT e.kind FROM tool_io t JOIN events e ON e.session_id = t.session_id AND e.tool_use_id = t.tool_use_id WHERE t.tool_use_id = 'call-1' "
                                 "ORDER BY e.offset").fetchall()
        self.assertEqual([r[0] for r in join], ["assistant", "user"])  # it joins the log's own rows by the call id

    def test_a_result_that_arrives_in_a_later_pass_completes_the_same_row(self):
        path = synth.claude_path(self.home, synth.sid(1))
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Read", {"file_path": "/work/a.py"}, T0 + 1, "call-9")])
        (row,) = self.io(sid)
        self.assertEqual((row["result"], row["result_len"], row["result_at"]), (None, 0, None))
        synth.append_jsonl(path, [synth.c_result("call-9", "print('hi')\n", T0 + 5), synth.c_say("ok", T0 + 6)])
        self.ing.scan()
        (row,) = self.io(sid)
        self.assertEqual((row["result"], row["result_at"], row["args"]), ("print('hi')\n", T0 + 5, '{"file_path":"/work/a.py"}'))
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 1)

    def test_every_tool_call_of_one_message_is_kept_the_events_table_keeps_only_the_first(self):
        record = {"type": "assistant", "uuid": synth.uid("t", 5), "timestamp": synth.iso(T0 + 1), "cwd": "/work/alpha",
                  "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "c-a", "name": "Bash", "input": {"command": "ls"}},
                                                                {"type": "tool_use", "id": "c-b", "name": "Grep", "input": {"pattern": "x"}}]}}
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), record, synth.c_result("c-a", "a\n", T0 + 2), synth.c_result("c-b", "b\n", T0 + 3)])
        self.assertEqual([(r["tool_name"], r["result"]) for r in self.io(sid)], [("Bash", "a\n"), ("Grep", "b\n")])

    def test_an_error_result_and_an_image_block_are_recorded_as_they_are(self):
        image = {"type": "user", "uuid": synth.uid("r", 9), "timestamp": synth.iso(T0 + 4), "cwd": "/work/alpha",
                 "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "c-img", "content": [
                     {"type": "text", "text": "a screenshot"}, {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "A" * 5000}}]}]}}
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "false"}, T0 + 1, "c-err"), synth.c_result("c-err", "exit 1\n", T0 + 2, error=True),
                           synth.c_tool("Screenshot", {}, T0 + 3, "c-img"), image])
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        self.assertEqual(rows["c-err"]["is_error"], 1)
        self.assertEqual(rows["c-img"]["result"], "a screenshot\n[image omitted, 5000 bytes]")

    def test_an_item_over_the_cap_is_cut_in_the_middle_with_its_true_length_recorded(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "cat big"}, T0 + 1, "c-big"),
                           synth.c_result("c-big", "HEAD-MARK " + "x " * 30000 + " TAIL-MARK", T0 + 2)])
        (row,) = self.io(sid)
        self.assertEqual(row["result_cut"], 1)
        self.assertEqual(row["result_len"], len("HEAD-MARK " + "x " * 30000 + " TAIL-MARK"))
        self.assertLessEqual(len(row["result"]), config.Settings().toolio_item_cap + 100)
        self.assertTrue(row["result"].startswith("HEAD-MARK") and row["result"].endswith("TAIL-MARK"))
        self.assertIn("characters cut", row["result"])

    def test_emails_are_masked_in_the_arguments_and_the_result_before_they_are_stored_and_counted(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0),
                           synth.c_tool("Bash", {"command": "git log --author=someone.example@example.test"}, T0 + 1, "c-m"),
                           synth.c_result("c-m", "commit by someone.example@example.test and other.person@example.org\n", T0 + 2)])
        (row,) = self.io(sid)
        text = json.dumps(row)
        self.assertNotIn("someone.example", text)
        self.assertNotIn("other.person", text)
        self.assertIn("[masked:email]", row["args"])
        self.assertEqual(json.loads(row["masked"]), {"email": 3})

    def test_a_quoted_secret_in_the_arguments_is_masked_and_the_stored_arguments_still_parse(self):
        value = "aaaabbbb1111"
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0),
                           synth.c_tool("Bash", {"command": 'export MY_API_TOKEN="%s" && run it' % value, "description": 'curl -H "PRIVATE-TOKEN: %s" https://example.test/x' % value}, T0 + 1, "c-q"),
                           synth.c_result("c-q", 'MY_API_TOKEN="%s"\n' % value, T0 + 2)])
        (row,) = self.io(sid)
        self.assertNotIn(value, json.dumps(row))
        args = json.loads(row["args"])  # the arguments are masked as parsed values, so the stored text is still JSON
        self.assertEqual(args["command"], 'export MY_API_TOKEN="[masked:secret]" && run it')
        self.assertTrue(args["description"].endswith('" https://example.test/x'))
        self.assertEqual(row["result"], 'MY_API_TOKEN="[masked:secret]"\n')
        self.assertEqual(json.loads(row["masked"]), {"secret": 3})

    def test_a_secret_named_argument_is_masked_whole_and_a_number_is_left_alone(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0),
                           synth.c_tool("Api", {"api_key": "aaaabbbb1111", "max_tokens": 32000, "nested": [{"password": "aaaabbbb1111"}]}, T0 + 1, "c-k")])
        (row,) = self.io(sid)
        self.assertEqual(json.loads(row["args"]), {"api_key": "[masked:secret]", "max_tokens": 32000, "nested": [{"password": "[masked:secret]"}]})

    def test_a_long_argument_is_cut_with_the_secret_masked_before_the_cut(self):
        value = "aaaabbbb1111"
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0),
                           synth.c_tool("Write", {"content": 'export MY_API_TOKEN="%s"\n' % value + "word " * 20000}, T0 + 1, "c-w")])
        (row,) = self.io(sid)
        self.assertEqual(row["args_cut"], 1)
        self.assertNotIn(value, row["args"])
        self.assertIn("MY_API_TOKEN=", row["args"])

    def test_a_call_that_touched_a_dotfile_or_a_credential_path_keeps_no_text_at_all_and_neither_does_its_result(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0),
                           synth.c_tool("Read", {"file_path": "/home/u/project/.env"}, T0 + 1, "c-env"), synth.c_result("c-env", "SOME_VALUE=1\n", T0 + 2),
                           synth.c_tool("Bash", {"command": "cat ~/.ssh/id_rsa"}, T0 + 3, "c-ssh"), synth.c_result("c-ssh", "key material\n", T0 + 4),
                           synth.c_tool("Read", {"file_path": "/home/u/project/README.md"}, T0 + 5, "c-ok"), synth.c_result("c-ok", "# readme\n", T0 + 6)])
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        for hidden in ("c-env", "c-ssh"):
            self.assertEqual((rows[hidden]["hidden"], rows[hidden]["args"], rows[hidden]["result"]), (1, None, None), hidden)
            self.assertGreater(rows[hidden]["args_len"], 0)
            self.assertGreater(rows[hidden]["result_len"], 0)
        self.assertEqual((rows["c-ok"]["hidden"], rows["c-ok"]["result"]), (0, "# readme\n"))
        self.assertNotIn("SOME_VALUE", json.dumps(list(rows.values())))

    def test_a_result_whose_call_the_store_does_not_know_keeps_no_text(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_result("never-called", "orphan output\n", T0 + 2), synth.c_say("ok", T0 + 3)])
        self.assertEqual(self.io(sid), [])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'toolio_result_without_step'"), 1)

    def test_a_failing_capture_source_never_stops_the_ingest(self):
        original = toolio.Recorder.store

        def boom(*_a, **_k):
            raise RuntimeError("broke")
        toolio.Recorder.store = boom
        self.addCleanup(lambda: setattr(toolio.Recorder, "store", original))
        sid = self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "ls"}, T0 + 1, "c-1"), synth.c_result("c-1", "a\n", T0 + 2)])
        self.assertEqual(self.one("SELECT turn_count FROM sessions WHERE session_id = ?", sid), 1)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'toolio:RuntimeError'"), 1)
        self.assertEqual(self.io(sid), [])

    def test_an_existing_events_and_steps_are_unchanged_by_all_this(self):
        sid = self.ingest([synth.c_owner(), synth.c_user("run it", T0), synth.c_tool("Bash", {"command": LONG_COMMAND}, T0 + 1, "c-1"), synth.c_result("c-1", LONG_OUTPUT, T0 + 2)])
        step = json.loads(self.one("SELECT step FROM tool_calls WHERE tool_use_id = 'c-1'"))
        self.assertLessEqual(len(step["c"]), 600)  # the reader's short step is what it was
        text = self.one("SELECT text FROM events WHERE session_id = ? AND role = 'tool_result'", sid)
        self.assertLessEqual(len(text), 1500)


class OtherHarnesses(Fixture):
    def test_codex_calls_and_outputs(self):
        sid = synth.sid(5)
        records = synth.codex_conversation(sid, n=1)
        records.insert(2, {"type": "response_item", "timestamp": synth.iso(T0 + 3), "payload": {"type": "function_call", "name": "shell", "call_id": "fc1",
                                                                                              "arguments": json.dumps({"command": ["bash", "-lc", "ls -la"]})}})
        records.insert(3, {"type": "response_item", "timestamp": synth.iso(T0 + 4), "payload": {"type": "function_call_output", "call_id": "fc1", "output": "total 0\n", "status": "failed"}})
        synth.write_jsonl(synth.codex_path(self.home, sid), records)
        self.ing.scan()
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        self.assertEqual(rows["c0"]["tool_name"], "Bash")  # `exec` is the Bash tool, as the adapter has always named it
        self.assertEqual(json.loads(rows["c0"]["args"]), {"command": "ls 0"})
        self.assertEqual(rows["c0"]["result"], "file0\n")
        self.assertEqual((rows["fc1"]["tool_name"], rows["fc1"]["is_error"], rows["fc1"]["result"]), ("shell", 1, "total 0\n"))
        self.assertEqual(json.loads(rows["fc1"]["args"])["command"], ["bash", "-lc", "ls -la"])

    def test_codex_arguments_given_as_a_json_string_are_parsed_and_masked_as_values(self):
        value = "aaaabbbb1111"
        sid = synth.sid(6)
        records = synth.codex_conversation(sid, n=1)
        records.insert(2, {"type": "response_item", "timestamp": synth.iso(T0 + 3), "payload": {"type": "function_call", "name": "shell", "call_id": "fq",
                                                                                              "arguments": json.dumps({"command": ["bash", "-lc", 'export MY_API_TOKEN="%s"' % value]})}})
        records.insert(3, {"type": "response_item", "timestamp": synth.iso(T0 + 4), "payload": {"type": "custom_tool_call", "name": "apply_patch", "call_id": "fp",
                                                                                              "input": '*** Update File: a.txt\nMY_API_TOKEN="%s"\n' % value}})
        synth.write_jsonl(synth.codex_path(self.home, sid), records)
        self.ing.scan()
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        self.assertNotIn(value, json.dumps(list(rows.values())))
        self.assertEqual(json.loads(rows["fq"]["args"])["command"], ["bash", "-lc", 'export MY_API_TOKEN="[masked:secret]"'])
        self.assertIn('MY_API_TOKEN="[masked:secret]"', rows["fp"]["args"])  # a custom tool's input is plain text: the text rules read it

    def test_copilot_start_and_complete(self):
        sid = synth.sid(6)
        records = synth.copilot_conversation(sid, n=1)
        records.insert(2, {"type": "tool.execution_start", "id": "ts", "timestamp": synth.iso(T0 + 3), "data": {"toolCallId": "tc1", "toolName": "bash", "arguments": {"command": "pwd"}}})
        records.insert(3, {"type": "tool.execution_complete", "id": "te", "timestamp": synth.iso(T0 + 4), "data": {"toolCallId": "tc1", "success": True, "result": {"content": "/work/copilot\n"}}})
        synth.write_jsonl(synth.copilot_path(self.home, sid), records)
        self.ing.scan()
        (row,) = self.io(sid)
        self.assertEqual((row["tool_name"], json.loads(row["args"]), row["result"], row["is_error"]), ("bash", {"command": "pwd"}, "/work/copilot\n", 0))

    def test_pi_keeps_the_call_and_never_a_result_that_names_no_call(self):
        sid = synth.sid(7)
        records = synth.pi_conversation(sid, n=1)
        records[3]["message"]["content"][1]["arguments"] = {"command": "ls /work/pi"}
        synth.write_jsonl(synth.pi_path(self.home, sid), records)
        self.ing.scan()
        (row,) = self.io(sid)
        self.assertEqual((row["tool_name"], json.loads(row["args"]), row["result"]), ("bash", {"command": "ls /work/pi"}, None))


class Lifecycle(Fixture):
    def log(self):
        return [synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "ls"}, T0 + 1, "c-1"), synth.c_result("c-1", "a\nb\n", T0 + 2),
                synth.c_tool("Read", {"file_path": "/work/x.py"}, T0 + 3, "c-2"), synth.c_result("c-2", "x = 1\n", T0 + 4), synth.c_say("done", T0 + 5)]

    def test_the_tool_io_of_a_log_read_in_pieces_equals_the_same_log_read_whole(self):
        records = self.log()
        path = synth.claude_path(self.home, synth.sid(1))
        for end in (3, 4, 5, 7):
            synth.write_jsonl(path, records[:end])
            self.ing.scan()
        fresh, ing = self.fresh()
        ing.scan()
        columns = "tool_use_id, tool_name, args, args_len, result, result_len, is_error, hidden, call_at, result_at, masked"
        self.assertEqual([tuple(r) for r in self.conn.execute(f"SELECT {columns} FROM tool_io ORDER BY tool_use_id")],
                         [tuple(r) for r in fresh.execute(f"SELECT {columns} FROM tool_io ORDER BY tool_use_id")])
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 2)

    def test_a_killed_ingest_leaves_no_partial_tool_io(self):
        for n in (1, 2, 3):
            synth.write_jsonl(synth.claude_path(self.home, synth.sid(n)), self.log())
        self.conn.close()
        code = (f"import sys; sys.path.insert(0, {str(STORE)!r})\nfrom pathlib import Path\nfrom rstore import config, db, ingest\n"
                f"conn = db.connect(Path({str(config.paths(self.root).db)!r}))\ning = ingest.Ingester(conn, config.Settings(), Path({str(self.home)!r}))\ning.scan()\n")
        killed = subprocess.run([sys.executable, "-c", code], env={**os.environ, "RSTORE_TEST_KILL_AFTER_ROWS": "9"}, capture_output=True, text=True, timeout=120)
        self.assertEqual(killed.returncode, -signal.SIGKILL, killed.stderr)
        self.conn = db.connect(config.paths(self.root).db)
        for row in self.rows("SELECT source_id, session_id FROM sources"):  # a source in the store is whole: its tool rows are all there
            self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io WHERE source_id = ?", row["source_id"]), 2)
        self.conn.close()
        done = subprocess.run([sys.executable, "-c", code], env={k: v for k, v in os.environ.items() if k != "RSTORE_TEST_KILL_AFTER_ROWS"}, capture_output=True, text=True, timeout=120)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 6)
        self.assertEqual(self.one("SELECT COUNT(*) FROM (SELECT source_id, tool_use_id FROM tool_io GROUP BY 1, 2 HAVING COUNT(*) > 1)"), 0)

    def test_a_backfill_restores_what_the_ingest_would_have_and_does_not_do_a_log_twice(self):
        sid = self.ingest(self.log())
        before = [tuple(r) for r in self.conn.execute("SELECT tool_use_id, args, result, hidden FROM tool_io ORDER BY tool_use_id")]
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress WHERE kind = 'tool_io'")
        result = toolio.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["calls"], result["results"], result["remaining"]), (1, 2, 2, 0))
        self.assertEqual([tuple(r) for r in self.conn.execute("SELECT tool_use_id, args, result, hidden FROM tool_io ORDER BY tool_use_id")], before)
        self.assertEqual(toolio.backfill(self.conn, self.settings)["sources"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io WHERE session_id = ?", sid), 2)

    def test_a_backfill_applies_the_credential_path_rule_to_a_result_that_follows_its_call(self):
        self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Read", {"file_path": "/h/.env"}, T0 + 1, "c-env"), synth.c_result("c-env", "VALUE=1\n", T0 + 2)])
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress")
        toolio.backfill(self.conn, self.settings)
        (row,) = self.rows("SELECT hidden, args, result FROM tool_io")
        self.assertEqual((row["hidden"], row["args"], row["result"]), (1, None, None))

    def test_a_call_older_than_the_retention_window_is_not_stored_in_the_first_place(self):
        log = self.log()  # made at T0, about 100 days before the test's clock
        self.ingest(log)
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 2)
        for n, days in ((2, 30), (3, 0)):
            conn, ing = None, None
            root = Path(tempfile.mkdtemp(prefix="rstore-db-"))
            conn = db.connect(root / "s.sqlite")
            self.addCleanup(conn.close)
            ing = ingest.Ingester(conn, config.Settings(toolio_retention_days=days), self.home)
            ing.scan()
            self.assertEqual(conn.execute("SELECT COUNT(*) FROM tool_io").fetchone()[0], 0 if days else 2, days)

    def test_the_hourly_purge_removes_old_rows_and_forget_removes_a_sessions(self):
        sid = self.ingest(self.log())
        now = T0 + 400 * 86400
        self.assertEqual(capture.purge(self.conn, config.Settings(toolio_retention_days=0, telemetry_retention_days=0), now), {})
        self.assertEqual(capture.purge(self.conn, config.Settings(toolio_retention_days=180, telemetry_retention_days=0), now), {"tool_io": 2})
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 0)
        self.ing.conn.execute("DELETE FROM capture_progress")
        toolio.backfill(self.conn, self.settings)
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io WHERE session_id = ?", sid), 2)
        forget.forget(self.conn, sid, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM tool_io"), 0)

    def test_view_level_and_defaults(self):
        self.assertGreaterEqual(schema.additive_level(self.conn), 4)
        self.conn.execute("SELECT * FROM v1_tool_io LIMIT 1")
        s = config.Settings()
        self.assertEqual((s.toolio_item_cap, s.toolio_retention_days, s.capture_toolio_backfill), (8000, 180, False))


class Retention(Fixture):
    def test_what_each_harness_keeps_is_read_from_its_settings_and_the_oldest_log_on_disk(self):
        from rstore import retention
        now = T0 + 100 * 86400
        a = synth.claude_path(self.home, synth.sid(1))
        b = synth.claude_path(self.home, synth.sid(2), folder=".claude-extra")
        synth.write_jsonl(a, [synth.c_user("x", T0)])
        synth.write_jsonl(b, [synth.c_user("y", T0)])
        (self.home / ".claude" / "settings.json").write_text(json.dumps({"cleanupPeriodDays": 45}))
        for path, age_days in ((a, 40), (b, 10)):
            os.utime(path, (now - age_days * 86400, now - age_days * 86400))
        codex = synth.codex_path(self.home, synth.sid(3))
        synth.write_jsonl(codex, synth.codex_conversation(synth.sid(3)))
        os.utime(codex, (now - 300 * 86400, now - 300 * 86400))
        (self.home / ".codex" / "config.toml").write_text('[history]\nmax_bytes = 1000\npersistence = "save-all"\n')
        report = retention.report(self.home, now)
        by = {Path(c["home"]).name: c for c in report["claude"]}
        self.assertEqual((by[".claude"]["retention_days"], by[".claude"]["from"], by[".claude"]["oldest_age_days"]), (45, "settings.json cleanupPeriodDays", 40.0))
        self.assertEqual((by[".claude-extra"]["retention_days"], by[".claude-extra"]["from"]), (30, "default (the setting is absent)"))
        self.assertEqual((report["codex"]["retention_days"], report["codex"]["history_max_bytes"], report["codex"]["history_persistence"], report["codex"]["oldest_age_days"]),
                         (None, 1000, "save-all", 300.0))
        self.assertEqual((report["pi"]["retention_days"], report["pi"]["files"], report["copilot"]["from"]), (None, 0, "not documented"))

    def test_the_report_writes_nothing(self):
        from fm_fixture import tree_fingerprint
        from rstore import retention
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), [synth.c_user("x", T0)])
        before = tree_fingerprint(self.home)
        retention.report(self.home)
        self.assertEqual(tree_fingerprint(self.home), before)


class Cli(Fixture):
    def test_show_and_backfill_on_the_command_line(self):
        sid = self.ingest(Lifecycle.log(self))
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        run = lambda *a: subprocess.run([sys.executable, str(STORE / "reader_store.py"), *a], capture_output=True, text=True, env=env, timeout=60)  # noqa: E731
        shown = run("toolio", "show", sid)
        self.assertEqual(shown.returncode, 0, shown.stderr)
        lines = [json.loads(line) for line in shown.stdout.splitlines()]
        self.assertEqual([line["tool_name"] for line in lines], ["Bash", "Read"])
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress")
        self.conn.close()
        done = run("toolio", "backfill")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(done.stdout)["calls"], 2)


if __name__ == "__main__":
    unittest.main()
