"""The keys of the rows the deployed writer stored (the sixth review, must-fix 1): a store written by Conn's main branch (`b90454a`) and opened by this version.

The deployed writer hashed each event's masked attributes (a hook's masked payload) into its key. This version does not, so that a change to the masking rules never makes an
event already read a new row. Without a step that gives the stored rows the new key, an export the harness sends again after the upgrade (or a spool file read again) finds no
row under the key it now makes and is stored a second time: its tokens and its cost counted twice. Level 7 (`upgrade.event_keys`) rewrites each stored key.

The writers in `tests/fixtures/deployed_b90454a/` are the deployed `telemetry.py` and `hooks.py`, byte for byte, loaded under the `rstore` package: every row below that is "written
by main" was written by that code, and every spool line by its receiver. Every value is made up and plain."""

from __future__ import annotations

import importlib.util
import json
import sqlite3
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from base import StoreCase  # noqa: E402
from rstore import capture, config, db, hooks, remask, schema, telemetry, upgrade  # noqa: E402
from test_telemetry import one_event_body, post  # noqa: E402
from test_telemetry_identity import log_export  # noqa: E402

NOW = 1796284800.0
MAIN_LEVEL = 5   # the highest additive level Conn's main branch has


def deployed(name: str):
    """The deployed module `name` (telemetry or hooks) from tests/fixtures/deployed_b90454a/, imported as a submodule of the package so its relative imports resolve."""
    module_name = f"rstore._deployed_{name}"
    if module_name in sys.modules:
        return sys.modules[module_name]
    spec = importlib.util.spec_from_file_location(module_name, HERE / "fixtures" / "deployed_b90454a" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module


class FromMain(StoreCase):
    """A store the deployed version wrote, upgraded by opening it with this one."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)
        self.main_telemetry = deployed("telemetry")
        self.main_hooks = deployed("hooks")

    def as_main_store(self) -> None:
        """Put the store back to the additive level the deployed version has, so that the next open applies every level this version added (what opening a store the
        deployed version made does). The columns this version's levels add are dropped by `undo_newer_levels`."""
        self.conn.close()
        raw = sqlite3.connect(self.where.db)
        self.undo_newer_levels(raw)
        raw.execute("UPDATE meta SET value = ? WHERE key = 'additive_level'", (str(MAIN_LEVEL),))
        raw.commit()
        raw.close()

    def undo_newer_levels(self, raw) -> None:
        """What a store made by the deployed version does not have: the columns, indexes and triggers levels 7 to 9 add (and a row's `key_version` and `legacy_key`, which are
        the marks of this version's upgrade, so that a row the deployed writer made is a row with none)."""
        for name in ("telemetry_events_replay", "hook_events_replay", "telemetry_events_forgotten", "hook_events_forgotten", "instruction_items_forgotten"):
            raw.execute(f"DROP TRIGGER IF EXISTS {name}")
        for name in ("telemetry_events_digest", "telemetry_events_nodigest", "telemetry_events_late", "telemetry_events_legacy", "hook_events_late", "hook_events_legacy"):
            raw.execute(f"DROP INDEX IF EXISTS {name}")
        for table, column in (("telemetry_events", "at_ns"), ("telemetry_events", "session_digest"), ("telemetry_events", "key_version"), ("telemetry_events", "legacy_key"),
                              ("hook_events", "key_version"), ("hook_events", "legacy_key"), ("forgotten", "digest"), ("forgotten", "display")):
            if column in [r[1] for r in raw.execute(f"PRAGMA table_info({table})")]:
                raw.execute(f"ALTER TABLE {table} DROP COLUMN {column}")

    def upgrade(self) -> None:
        self.conn = db.connect(self.where.db)
        self.addCleanup(self.conn.close)

    def main_send(self, body: dict) -> None:
        """An export through the deployed receiver into the spool folder (the file the daemon reads)."""
        spool = self.main_telemetry.Spool(self.root / "otel-spool")
        receiver = self.main_telemetry.Receiver(spool, 0, max_body=200_000).start()
        try:
            self.assertEqual(post(receiver.port, "/v1/logs", json.dumps(body).encode())[0], 200)
        finally:
            receiver.stop()

    def head_send(self, body: dict) -> None:
        """The same export through this version's receiver (the harness sent it again)."""
        spool = telemetry.Spool(self.root / "otel-spool")
        receiver = telemetry.Receiver(spool, 0, max_body=200_000).start()
        try:
            self.assertEqual(post(receiver.port, "/v1/logs", json.dumps(body).encode())[0], 200)
        finally:
            receiver.stop()

    def main_ingest(self) -> dict:
        return self.main_telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())

    def head_ingest(self) -> dict:
        return telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())

    def totals(self) -> tuple:
        row = self.conn.execute("SELECT COUNT(*), SUM(input_tokens) + SUM(output_tokens), SUM(cost_usd) FROM telemetry_events").fetchone()
        return tuple(row)

    def read_again_from_the_start(self) -> None:
        """The daemon reads the spool files again (a cursor lost, a file replaced): the lines the deployed receiver wrote come through this version's reader."""
        self.conn.execute("DELETE FROM spool_files")


def untimed_log_export(*messages: str, session: str = "s-1") -> dict:
    """An export with one free-form log record per message and no time on any of them."""
    export = log_export(*messages, session=session)
    for record in export["resourceLogs"][0]["scopeLogs"][0]["logRecords"]:
        del record["timeUnixNano"]
    return export


def api_request(sequence: int = 7, session: str = "s-1") -> dict:
    return one_event_body("claude_code.api_request", session, **{"event.sequence": sequence, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "model": "model-a"})


class Telemetry(FromMain):
    def test_an_export_sent_again_after_the_upgrade_leaves_the_rows_the_tokens_and_the_cost_as_they_were(self):
        body = api_request()
        self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 1)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        (row,) = self.conn.execute("SELECT * FROM telemetry_events").fetchall()
        self.assertTrue(telemetry.is_legacy_key(row), "the row is the deployed writer's, with its key")
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(body)   # the harness did not hear our 200 and sends it again, to this version's receiver
        self.assertEqual(self.head_ingest()["events"], 0)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.one("SELECT ekey FROM telemetry_events"), telemetry.normalize_logs(body)[0]["ekey"])

    def test_the_lines_the_deployed_receiver_wrote_are_the_same_rows_when_the_spool_is_read_again(self):
        body = api_request()
        notes = log_export("Upload started.", "Upload finished.")
        for export in (body, notes):
            self.main_send(export)
        self.assertEqual(self.main_ingest()["events"], 3)
        self.as_main_store()
        self.upgrade()
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals()[0], 3)
        self.assertEqual(self.totals()[1:], (7, 0.5))

    def test_and_so_when_a_remask_ran_in_between(self):
        notes = log_export("Upload started.", "Upload finished.")
        self.main_send(notes)
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=NOW)
        self.assertEqual(sorted(r["event_name"] for r in self.rows("SELECT event_name FROM telemetry_events")), ["api_request", "log", "log"])
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)
        self.head_send(notes)
        self.head_send(api_request())
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (3, 7, 0.5))

    def test_a_message_with_neither_a_time_nor_a_sequence_is_the_same_row_when_it_is_sent_again(self):
        """The seventh review, should-fix 2: only this version's receiver put the text in the attributes its key reads for such a record, so the deployed writer's row and the resend
        did not meet. The text is the identity's name; the attributes it reads are the ones the deployed writer stored."""
        notes = untimed_log_export("Queue drained.")
        timed = log_export("Queue started.")
        for body in (notes, timed):
            self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 2)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        for body in (notes, timed):   # the harness sends both again to this version
            self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        self.read_again_from_the_start()   # and the deployed receiver's own lines are read again
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_two_untimed_messages_with_other_texts_are_two_rows(self):
        self.head_send(untimed_log_export("Queue drained.", "Queue refilled."))
        self.assertEqual(self.head_ingest()["events"], 2)
        self.head_send(untimed_log_export("Queue drained.", "Queue refilled."))
        self.assertEqual(self.head_ingest()["events"], 0)

    def test_two_timestamped_messages_stay_two_rows_through_the_upgrade_and_a_replay(self):
        notes = log_export("Upload started.", "Upload finished.", at="1796261361500000000")
        self.main_send(notes)
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        self.read_again_from_the_start()
        self.head_ingest()
        self.head_send(notes)
        self.head_ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_events_the_deployed_writer_told_apart_only_by_their_attributes_both_stay_and_a_repeat_adds_nothing(self):
        first = one_event_body("claude_code.api_request", "s-1", **{"event.sequence": 7, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "request.note": "one"})
        second = one_event_body("claude_code.api_request", "s-1", **{"event.sequence": 7, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5, "request.note": "two"})
        self.main_send(first)
        self.main_send(second)
        self.assertEqual(self.main_ingest()["events"], 2)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.totals(), (2, 14, 1.0))   # nothing is merged and nothing is deleted
        keys = [r["ekey"] for r in self.rows("SELECT ekey FROM telemetry_events ORDER BY event_id")]
        self.assertEqual(keys[0], telemetry.normalize_logs(first)[0]["ekey"])   # the first takes the key this version makes
        stable = telemetry.stable_digest(self.rows("SELECT * FROM telemetry_events ORDER BY event_id LIMIT 1")[0])
        self.assertEqual(keys[1], telemetry.beyond_first_key(keys[0], stable))   # the other takes the next slot of the family: a repeat of it finds it there
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_moved_aside:telemetry_events'"), 1)
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_kept_distinct:telemetry_events'"))
        for body in (first, second):
            self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_row_this_version_wrote_is_not_touched_and_the_step_is_idempotent(self):
        self.head_send(api_request(sequence=9))
        self.head_ingest()
        before = self.rows("SELECT event_id, ekey FROM telemetry_events")
        with db.transaction(self.conn):
            report = upgrade.event_keys(self.conn)
        self.assertEqual((report["telemetry_events"]["rekeyed"], report["telemetry_events"]["unproven"]), (0, 1))
        self.assertEqual(self.rows("SELECT event_id, ekey FROM telemetry_events"), before)
        self.main_send(api_request(sequence=10))
        self.main_ingest()
        with db.transaction(self.conn):
            first = upgrade.event_keys(self.conn)
            second = upgrade.event_keys(self.conn)
        self.assertEqual((first["telemetry_events"]["rekeyed"], second["telemetry_events"]["rekeyed"]), (1, 0))

    def test_the_key_a_row_gets_is_the_key_a_fresh_export_of_the_same_event_gets(self):
        for body in (api_request(sequence=11), log_export("Upload started.")):
            self.main_send(body)
            self.main_ingest()
            (event,) = telemetry.normalize_logs(body)
            row = self.rows("SELECT * FROM telemetry_events ORDER BY event_id DESC LIMIT 1")[0]
            self.assertEqual(telemetry.key_from_row(row), event["ekey"])


class Hooks(FromMain):
    def lines(self) -> list[dict]:
        base = {"v": 1, "session_id": "s-1", "cwd": "/work", "permission_mode": "default", "effort": "high", "masked": {}}
        return [{**base, "at": 1796261361.25, "event": "UserPromptSubmit", "prompt_id": "p-1", "payload": {"prompt": "hello", "prompt_len": 5}},
                {**base, "at": 1796261362.5, "event": "PostToolUse", "tool_name": "Bash", "tool_use_id": "t-1", "duration_ms": 12, "hidden": False, "payload": {}},
                {**base, "at": 1796261363.5, "event": "InstructionsLoaded", "file_path": "/work/AGENTS.md", "memory_type": "Project", "load_reason": "session_start",
                 "sha256": "0" * 64, "size": 9, "payload": {"text": "# Agents\n"}}]

    def write_spool(self, lines) -> None:
        folder = self.root / "hook-spool"
        folder.mkdir(exist_ok=True)
        with open(folder / "20261201.jsonl", "a") as handle:
            for line in lines:
                handle.write(json.dumps({**line, "received_at": 5.0}) + "\n")

    def test_a_hook_spool_read_again_after_the_upgrade_adds_no_row(self):
        self.write_spool(self.lines())
        self.assertEqual(self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 3)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)
        self.read_again_from_the_start()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)

    def test_the_key_a_hook_row_gets_is_the_key_its_line_gets(self):
        self.write_spool(self.lines())
        self.main_hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())
        for line, row in zip(self.lines(), self.rows("SELECT * FROM hook_events ORDER BY hook_id")):
            self.assertEqual(hooks.key_from_row(row), hooks.ekey_of(line))


class TheLevel(StoreCase):
    def test_a_level_that_is_a_function_runs_once_in_its_own_transaction_and_a_failure_leaves_the_level_alone(self):
        original = list(schema.ADDITIVE)
        self.addCleanup(lambda: (schema.ADDITIVE.clear(), schema.ADDITIVE.extend(original)))
        top = schema.additive_level(self.conn)
        calls = []

        def good(conn):
            calls.append("good")
            conn.execute("CREATE TABLE t_fn (a INTEGER)")

        def bad(conn):
            conn.execute("CREATE TABLE t_half (a INTEGER)")
            raise RuntimeError("stop")

        schema.ADDITIVE.append((top + 1, "t_fn", good))
        schema.ADDITIVE.append((top + 2, "t_bad", bad))
        with self.assertRaises(RuntimeError):
            schema.ensure_additive(self.conn)
        self.assertEqual((schema.additive_level(self.conn), calls, self.conn.in_transaction), (top + 1, ["good"], False))
        names = {r[0] for r in self.conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        self.assertIn("t_fn", names)
        self.assertNotIn("t_half", names)
        schema.ADDITIVE.pop()
        self.assertEqual(schema.ensure_additive(self.conn), [])
        self.assertEqual(calls, ["good"])   # not again

    def test_a_sql_level_is_read_again_under_the_lock_and_the_recorded_level_never_goes_down(self):
        """The seventh review, should-fix 1: a process paused before it took the write lock for an SQL level wrote its own level over the higher one another had recorded, and
        every function level after it ran again on rows that were already brought up to date."""
        original = list(schema.ADDITIVE)
        self.addCleanup(lambda: (schema.ADDITIVE.clear(), schema.ADDITIVE.extend(original)))
        schema.ADDITIVE.clear()
        calls = []
        schema.ADDITIVE.extend([(1, "t_sql", "CREATE TABLE IF NOT EXISTS t_a (a INTEGER);"), (2, "t_fn", lambda conn: calls.append("fn"))])
        self.conn.execute("DELETE FROM meta WHERE key = 'additive_level'")
        other = db.connect(config.paths(self.root).db)   # (this applies the two levels above to the store, once)
        self.addCleanup(other.close)
        self.assertEqual((schema.additive_level(other), calls), (2, ["fn"]))
        # the paused process wakes up believing level 1 is still to do
        self.assertFalse(schema.apply_sql_level(self.conn, 1, "t_sql", schema.ADDITIVE[0][2]))
        self.assertEqual(schema.additive_level(other), 2)
        self.assertEqual(schema.ensure_additive(self.conn), [])
        self.assertEqual(calls, ["fn"])   # the function level did not run again

    def test_the_statements_of_a_block_of_sql_are_found_by_where_each_one_is_whole(self):
        sql = """-- a comment; with a semicolon
CREATE TABLE IF NOT EXISTS t_x (a TEXT DEFAULT 'a;b'); CREATE INDEX IF NOT EXISTS t_x_a ON t_x (a);
CREATE TRIGGER IF NOT EXISTS t_x_t AFTER INSERT ON t_x BEGIN UPDATE t_x SET a = 'x'; DELETE FROM t_x WHERE a = 'y'; END;
-- trailing comment
"""
        statements = schema.sql_statements(sql)
        self.assertEqual(len(statements), 3)
        self.assertTrue(statements[0].startswith("-- a comment; with a semicolon\nCREATE TABLE"))
        self.assertTrue(statements[1].startswith("CREATE INDEX"))
        self.assertTrue(statements[2].startswith("CREATE TRIGGER") and statements[2].endswith("END;"))
        raw = sqlite3.connect(":memory:")
        self.addCleanup(raw.close)
        for statement in statements:
            raw.execute(statement)
        self.assertEqual(sorted(r[0] for r in raw.execute("SELECT name FROM sqlite_master")), ["t_x", "t_x_a", "t_x_t"])

    def test_a_process_that_waited_for_the_lock_finds_the_level_applied(self):
        other = db.connect(config.paths(self.root).db)
        self.addCleanup(other.close)
        top = schema.additive_level(self.conn)
        other.execute("UPDATE meta SET value = ? WHERE key = 'additive_level'", (str(top - 1),))
        calls = []
        self.assertTrue(schema.apply_function_level(other, top, "again", lambda conn: calls.append(1)))
        self.assertFalse(schema.apply_function_level(self.conn, top, "again", lambda conn: calls.append(2)))
        self.assertEqual(calls, [1])


if __name__ == "__main__":
    unittest.main()
