"""Capture option 5: the Claude Code hook script and its ingest, against recorded payloads.

tests/fixtures/hooks/ holds the stdin payloads Claude Code 2.1.335 gave a hook during one real `claude -p` run (a prompt, one tool call), recorded by passing a
settings file for that run only with `--settings`: no settings file of the owner's was edited. Session id, folder and paths were replaced with made-up ones. Every
test runs the real script as a process, as the harness does, against a temporary store folder."""

from __future__ import annotations

import json
import os
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

import synth
from base import StoreCase
from rstore import capture, capture_install, config, daemon, forget, hooks, schema

STORE = Path(__file__).resolve().parent.parent
SCRIPT = STORE / "hooks" / "capture_hook.py"
PAYLOADS = [json.loads(line) for line in (Path(__file__).resolve().parent / "fixtures" / "hooks" / "claude_code_one_prompt_one_tool.jsonl").read_text().splitlines()]
SESSION = PAYLOADS[0]["session_id"]


class HookCase(StoreCase):
    def setUp(self):
        super().setUp()
        self.store_env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root)}
        self.files = Path(tempfile.mkdtemp(prefix="rstore-hook-files-")).resolve()

    def hook(self, payload, env=None, stdin=None):
        data = stdin if stdin is not None else json.dumps(payload)
        return subprocess.run([sys.executable, str(SCRIPT)], input=data, capture_output=True, text=True, env=env or self.store_env, timeout=60)

    def instruction_file(self, name, text) -> str:
        path = self.files / name
        path.write_text(text)
        return str(path)

    def payloads(self):
        """The recorded payloads with the instruction files pointed at made-up files that exist."""
        contents = {"/work/instr/file1.md": "<!-- points at AGENTS.md -->\n@AGENTS.md\n", "/work/instr/file2.md": "# Agents\n\nThe contract. Mail: owner@example.org\n",
                    "/work/instr/file3.md": "# Global\n\n- plain dashes\n", "/work/instr/file4.md": "# Project notes\n\n- Reply briefly.\n"}
        paths = {key: self.instruction_file(Path(key).name, text) for key, text in contents.items()}
        out = []
        for payload in PAYLOADS:
            payload = dict(payload)
            for key in ("file_path", "parent_file_path"):
                if payload.get(key) in paths:
                    payload[key] = paths[payload[key]]
            out.append(payload)
        return out, paths, contents

    def ingest(self):
        return hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())

    def run_all(self):
        payloads, paths, contents = self.payloads()
        for payload in payloads:
            done = self.hook(payload)
            self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
        self.ingest()
        return payloads, paths, contents

    def events(self, event=None):
        sql = "SELECT * FROM hook_events" + (" WHERE event = ?" if event else "") + " ORDER BY hook_id"
        return [dict(r) for r in self.conn.execute(sql, (event,) if event else ())]


class Recorded(HookCase):
    def test_every_recorded_event_becomes_a_row_with_what_a_reader_wants(self):
        self.run_all()
        self.assertEqual([e["event"] for e in self.events()], [p["hook_event_name"] for p in PAYLOADS])
        start = self.events("SessionStart")[0]
        self.assertEqual((start["session_id"], start["source"], start["cwd"]), (SESSION, "startup", "/work/run"))
        self.assertEqual(self.conn.execute("SELECT source FROM v1_session_starts").fetchone()[0], "startup")
        prompt = self.events("UserPromptSubmit")[0]
        self.assertIn("echo hook-fixture", json.loads(prompt["payload"])["prompt"])
        pre, post = self.events("PreToolUse")[0], self.events("PostToolUse")[0]
        self.assertEqual((pre["tool_name"], pre["tool_use_id"], post["tool_use_id"]), ("Bash", PAYLOADS[6]["tool_use_id"], PAYLOADS[6]["tool_use_id"]))
        self.assertEqual((pre["payload"], post["payload"]), ("{}", "{}"))  # metadata only: the call's arguments and result are in tool_io, from the log
        self.assertGreater(post["duration_ms"], 0)
        self.assertEqual((pre["permission_mode"], pre["effort"], pre["prompt_id"]), ("auto", "medium", PAYLOADS[5]["prompt_id"]))
        self.assertEqual(json.loads(self.events("Stop")[0]["payload"])["last_assistant_message"], "done")
        self.assertEqual(self.events("SessionEnd")[0]["source"], "other")

    def test_an_instruction_file_is_recorded_with_the_hash_and_the_text_the_agent_loaded(self):
        _, paths, contents = self.run_all()
        import hashlib
        rows = {r["path"]: dict(r) for r in self.conn.execute("SELECT * FROM instruction_items WHERE basis = 'hook'")}
        self.assertEqual(set(rows), set(paths.values()))
        agents = rows[paths["/work/instr/file2.md"]]
        self.assertEqual((agents["hash"], agents["size"], agents["scope"], agents["session_id"]), (hashlib.sha256(contents["/work/instr/file2.md"].encode()).hexdigest(), len(contents["/work/instr/file2.md"]), "Project", SESSION))
        self.assertEqual(json.loads(agents["meta"])["load_reason"], "include")
        self.assertEqual(json.loads(agents["meta"])["parent_file_path"], paths["/work/instr/file1.md"])
        self.assertEqual(self.one("SELECT text FROM v1_instruction_text WHERE hash = ?", agents["hash"]), contents["/work/instr/file2.md"])  # the email is wording: kept
        self.assertEqual(rows[paths["/work/instr/file3.md"]]["scope"], "User")
        loaded = self.events("InstructionsLoaded")
        self.assertEqual([e["load_reason"] for e in loaded], ["session_start", "include", "session_start", "session_start"])
        self.assertNotIn("text", json.loads(loaded[0]["payload"]))  # the text lives in blobs once, not in every event

    def test_a_tool_event_holds_no_text_of_the_call_whatever_the_call_says(self):
        value = "aaaabbbb1111"
        call = {"session_id": "s-q", "tool_name": "Bash", "tool_use_id": "t-q", "tool_input": {"command": 'export MY_API_TOKEN="%s" && run' % value}}
        for event in ("PreToolUse", "PermissionRequest"):
            self.hook({"hook_event_name": event, **call})
        self.hook({"hook_event_name": "PostToolUse", **call, "tool_response": {"stdout": 'MY_API_TOKEN="%s"' % value}, "duration_ms": 12})
        self.hook({"hook_event_name": "PostToolUseFailure", **call, "error": 'failed with MY_API_TOKEN="%s"' % value})
        (spool,) = list((self.root / "hook-spool").glob("*.jsonl"))
        self.assertNotIn(value, spool.read_text())
        self.assertNotIn("export", spool.read_text())
        self.ingest()
        rows = self.events()
        self.assertEqual(len(rows), 4)
        self.assertTrue(all(r["payload"] == "{}" and r["tool_use_id"] == "t-q" for r in rows))
        self.assertEqual([r["duration_ms"] for r in rows if r["event"] == "PostToolUse"], [12.0])

    def test_a_prompt_with_a_quoted_secret_is_masked_before_it_reaches_the_spool(self):
        value = "aaaabbbb1111"
        self.hook({"hook_event_name": "UserPromptSubmit", "session_id": "s-p", "prompt": 'run export MY_API_TOKEN="%s" for me' % value})
        (spool,) = list((self.root / "hook-spool").glob("*.jsonl"))
        self.assertNotIn(value, spool.read_text())
        self.ingest()
        self.assertEqual(json.loads(self.events("UserPromptSubmit")[0]["payload"])["prompt"], 'run export MY_API_TOKEN="[masked:secret]" for me')

    def test_the_spool_is_owner_only_and_one_line_per_event(self):
        self.run_all()
        folder = self.root / "hook-spool"
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        (spool,) = list(folder.glob("*.jsonl"))
        self.assertEqual(stat.S_IMODE(spool.stat().st_mode), 0o600)
        self.assertEqual(len(spool.read_text().splitlines()), len(PAYLOADS))

    def test_a_second_read_and_a_replayed_spool_add_nothing(self):
        self.run_all()
        before = (self.one("SELECT COUNT(*) FROM hook_events"), self.one("SELECT COUNT(*) FROM instruction_items"))
        self.assertEqual(self.ingest()["lines"], 0)
        self.conn.execute("DELETE FROM spool_files")  # the cursor is lost: every line is read again
        self.assertEqual(self.ingest()["events"], 0)
        self.assertEqual((self.one("SELECT COUNT(*) FROM hook_events"), self.one("SELECT COUNT(*) FROM instruction_items")), before)

    def test_a_tool_call_joins_the_log_and_telemetry_by_its_call_id(self):
        call_id = PAYLOADS[6]["tool_use_id"]
        synth.write_jsonl(synth.claude_path(self.home, SESSION),
                          [synth.c_owner(), synth.c_user("run it", synth.T0), synth.c_tool("Bash", {"command": "echo hook-fixture"}, synth.T0 + 1, call_id),
                           synth.c_result(call_id, "hook-fixture\n", synth.T0 + 2), synth.c_say("done", synth.T0 + 3)])
        self.ing.scan()
        self.run_all()
        row = self.conn.execute("SELECT h.event, t.tool_name, t.result FROM hook_events h JOIN tool_io t ON t.session_id = h.session_id AND t.tool_use_id = h.tool_use_id "
                                "WHERE h.event = 'PostToolUse'").fetchone()
        self.assertEqual((row["event"], row["tool_name"], row["result"]), ("PostToolUse", "Bash", "hook-fixture\n"))


class Behaviour(HookCase):
    def test_the_hook_prints_nothing_and_exits_zero_whatever_it_is_given(self):
        for stdin in ("", "not json", "[1, 2]", "null", '{"hook_event_name": 5}', json.dumps({"hook_event_name": "PreToolUse", "tool_name": None, "tool_input": "oops"}), "\xff\xfe"):
            done = self.hook(None, stdin=stdin)
            self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""), repr(stdin))

    def test_a_store_folder_it_cannot_write_never_reaches_the_session(self):
        read_only = Path(tempfile.mkdtemp(prefix="rstore-ro-")).resolve()
        os.chmod(read_only, 0o500)
        self.addCleanup(lambda: os.chmod(read_only, 0o700))
        done = self.hook(PAYLOADS[0], env={**os.environ, "CONN_READER_STORE_DIR": str(read_only / "store")})
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))

    def test_a_call_that_touched_a_credential_path_keeps_no_text(self):
        for name, tool_input in (("Read", {"file_path": "/home/u/app/.env"}), ("Bash", {"command": "cat ~/.ssh/id_rsa"}), ("Write", {"file_path": "/home/u/.aws/credentials", "content": "x"})):
            self.hook({"hook_event_name": "PreToolUse", "session_id": "s-h", "tool_name": name, "tool_use_id": f"t-{name}", "tool_input": tool_input})
            self.hook({"hook_event_name": "PostToolUse", "session_id": "s-h", "tool_name": name, "tool_use_id": f"t-{name}", "tool_input": tool_input, "tool_response": {"stdout": "key material"}})
        self.hook({"hook_event_name": "PreToolUse", "session_id": "s-h", "tool_name": "Read", "tool_use_id": "t-ok", "tool_input": {"file_path": "/home/u/app/README.md"}})
        self.ingest()
        rows = {(r["tool_use_id"], r["event"]): r for r in self.events()}
        for name in ("Read", "Bash", "Write"):
            for event in ("PreToolUse", "PostToolUse"):
                row = rows[(f"t-{name}", event)]
                self.assertEqual((row["hidden"], row["payload"]), (1, "{}"), (name, event))
        self.assertNotIn("key material", json.dumps(list(rows.values())))
        self.assertEqual(rows[("t-ok", "PreToolUse")]["hidden"], 0)

    def test_an_instruction_file_at_a_credential_path_is_listed_but_its_text_is_not_kept(self):
        secret = self.files / ".env"
        secret.write_text("SOME_SETTING=1\n")
        self.hook({"hook_event_name": "InstructionsLoaded", "session_id": "s-i", "file_path": str(secret), "memory_type": "Project", "load_reason": "session_start"})
        self.ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE event = 'InstructionsLoaded'"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE basis = 'hook'"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM blobs"), 0)

    def test_emails_are_masked_and_a_long_text_is_cut_with_its_true_length(self):
        env = {**self.store_env, "CONN_HOOK_ITEM_CAP": "200"}
        self.hook({"hook_event_name": "UserPromptSubmit", "session_id": "s-p", "prompt": "mail jordan.example@example.test " + "word " * 500 + "THE-END"}, env=env)
        self.ingest()
        body = json.loads(self.events("UserPromptSubmit")[0]["payload"])
        self.assertNotIn("jordan.example", body["prompt"])
        self.assertIn("[masked:email]", body["prompt"])
        self.assertEqual((body["prompt_cut"], body["prompt_len"] > 2500), (1, True))
        self.assertTrue(body["prompt"].endswith("THE-END"))
        self.assertEqual(json.loads(self.events("UserPromptSubmit")[0]["masked"]), {"email": 1})

    def test_many_hooks_at_once_never_interleave_their_lines(self):
        results = []

        def fire(n):
            results.append(self.hook({"hook_event_name": "UserPromptSubmit", "session_id": f"s-{n}", "prompt": f"prompt {n} " + "x" * 6000}).returncode)
        threads = [threading.Thread(target=fire, args=(n,)) for n in range(24)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(results, [0] * 24)
        result = self.ingest()
        self.assertEqual((result["bad"], result["events"]), (0, 24))

    def test_a_partial_last_line_waits_for_its_newline_and_a_bad_line_is_counted(self):
        self.hook(PAYLOADS[0])
        self.ingest()
        (spool,) = list((self.root / "hook-spool").glob("*.jsonl"))
        with open(spool, "ab") as handle:
            handle.write(b'not json\n{"v":1,"event":"Stop","session_id":"half"')
        result = self.ingest()
        self.assertEqual((result["lines"], result["bad"]), (1, 1))
        with open(spool, "ab") as handle:
            handle.write(b',"at":5}\n')
        self.assertEqual(self.ingest()["events"], 1)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_bad_line'"), 1)

    def write_spool(self, lines, day="20261203"):
        folder = self.root / "hook-spool"
        folder.mkdir(mode=0o700, exist_ok=True)
        path = folder / f"{day}.jsonl"
        with open(path, "ab") as handle:
            for line in lines:
                handle.write((json.dumps(line) + "\n").encode())
        return path

    def test_a_list_or_a_map_where_a_column_wants_text_becomes_text_and_every_line_is_kept(self):
        self.write_spool([{"v": 1, "at": 1.0, "event": "PreToolUse", "session_id": "s1", "tool_name": "Bash", "payload": {}},
                          {"v": 1, "at": 2.0, "event": "PreToolUse", "session_id": "s1", "tool_name": {"server": "x"}, "payload": {}},
                          {"v": 1, "at": 3.0, "event": "Stop", "session_id": "s1", "payload": {}}])
        result = self.ingest()
        self.assertEqual((result["lines"], result["events"], result["bad"]), (3, 3, 0))
        self.assertEqual([r["tool_name"] for r in self.events()], ["Bash", '{"server":"x"}', None])

    def test_a_line_the_store_cannot_take_is_counted_and_skipped_and_the_lines_around_it_are_kept(self):
        self.write_spool([{"v": 1, "at": 1.0, "event": "Stop", "session_id": "s1", "payload": {}},
                          {"v": 1, "at": 10 ** 30, "event": "Stop", "session_id": "s1", "payload": {}},
                          {"v": 1, "at": 3.0, "event": "Stop", "session_id": "s1", "payload": {}}])
        result = self.ingest()
        self.assertEqual((result["lines"], result["events"], result["bad"]), (3, 2, 1))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_bad_line'"), 1)
        self.assertEqual(self.ingest()["lines"], 0)  # the cursor moved past it: it is not tried again every tick

    def test_a_locked_database_stops_the_file_and_is_tried_again_it_does_not_skip_lines(self):
        path = self.write_spool([{"v": 1, "at": 1.0, "event": "Stop", "session_id": "s1", "payload": {}}])

        def locked(entry):
            raise sqlite3.OperationalError("database is locked")
        with self.assertRaises(sqlite3.OperationalError):
            capture.read_spool(self.conn, path.parent, time.time(), "hooks", locked)
        self.assertIsNone(self.conn.execute("SELECT 1 FROM spool_files").fetchone())
        self.assertEqual(self.ingest()["events"], 1)

    def test_a_forgotten_session_is_not_taken_back_from_the_spool(self):
        self.write_spool([{"v": 1, "at": 1.0, "event": "Stop", "session_id": "gone", "payload": {"last_assistant_message": "text"}},
                          {"v": 1, "at": 2.0, "event": "Stop", "session_id": "kept", "payload": {}}])
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES ('gone', 1)")
        result = self.ingest()
        self.assertEqual((result["events"], result["forgotten"]), (1, 1))
        self.assertEqual([r["session_id"] for r in self.events()], ["kept"])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_forgotten'"), 1)

    def test_a_replayed_spool_after_the_masking_changed_adds_no_rows(self):
        self.hook({"hook_event_name": "UserPromptSubmit", "session_id": "s-p", "prompt": "hello there", "prompt_id": "p1"})
        self.ingest()
        (spool,) = list((self.root / "hook-spool").glob("*.jsonl"))
        line = json.loads(spool.read_text())
        line["payload"]["prompt"] = "hello [masked:secret]"  # the same event, written by a later masker
        self.conn.execute("DELETE FROM spool_files")
        spool.write_text(json.dumps(line) + "\n")
        self.assertEqual(self.ingest()["events"], 0)

    def test_it_is_fast_enough_to_run_on_every_tool_call(self):
        start = time.perf_counter()
        for _ in range(5):
            self.hook(PAYLOADS[6])
        self.assertLess((time.perf_counter() - start) / 5, 1.0)


class Installed(HookCase):
    def test_the_exact_command_the_install_writes_runs_the_script_through_a_shell(self):
        command = capture_install.hook_command(SCRIPT)
        done = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(PAYLOADS[5]), capture_output=True, text=True, env=self.store_env, timeout=60)
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
        self.ingest()
        self.assertEqual(self.events()[0]["event"], "UserPromptSubmit")

    def test_the_daemon_takes_the_spool_each_tick_and_is_quiet_when_nothing_changed(self):
        self.hook(PAYLOADS[0])
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0), self.home, subscribe=False)
        self.addCleanup(d.conn.close)
        self.assertEqual(d.tick()["hooks"]["events"], 1)
        self.assertNotIn("hooks", d.tick())
        self.hook(PAYLOADS[5])
        self.assertEqual(d.tick()["hooks"]["events"], 1)
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM hook_events").fetchone()[0], 2)

    def test_views_retention_and_forget(self):
        self.assertGreaterEqual(schema.additive_level(self.conn), 5)
        for view in ("v1_hook_events", "v1_session_starts"):
            self.conn.execute(f"SELECT * FROM {view} LIMIT 1")
        self.run_all()
        now = time.time() + 400 * 86400
        quiet = dict(telemetry_retention_days=0, toolio_retention_days=0)
        self.assertEqual(capture.purge(self.conn, config.Settings(hook_retention_days=0, **quiet), now), {})
        removed = capture.purge(self.conn, config.Settings(hook_retention_days=180, **quiet), now)["hook_events"]
        self.assertEqual(removed, len(PAYLOADS))
        self.conn.execute("DELETE FROM spool_files")  # the spool is read once: put the rows back by rewinding the cursor
        self.ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE session_id = ?", SESSION), len(PAYLOADS))
        synth.write_jsonl(synth.claude_path(self.home, SESSION), [synth.c_owner(), synth.c_user("x", synth.T0), synth.c_say("y", synth.T0 + 1)])
        self.ing.scan()
        forget.forget(self.conn, SESSION, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events WHERE session_id = ?", SESSION), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE basis = 'hook'"), 0)


if __name__ == "__main__":
    unittest.main()
