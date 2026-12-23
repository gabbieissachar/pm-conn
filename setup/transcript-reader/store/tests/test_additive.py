"""The additive levels (schema.ensure_additive): the way the capture options add tables and views without a version bump, and the contract
the existing readers depend on (the Board and the store API refuse any `PRAGMA user_version` other than 1 and read the v1_* views)."""

from __future__ import annotations

import sqlite3
import unittest

from base import StoreCase
from rstore import config, db, schema


class Additive(StoreCase):
    def setUp(self):
        super().setUp()
        original = list(schema.ADDITIVE)
        self.addCleanup(lambda: (schema.ADDITIVE.clear(), schema.ADDITIVE.extend(original)))
        self.top = schema.additive_level(self.conn)

    def test_the_store_stays_at_version_one(self):
        self.assertEqual(schema.version_of(self.conn), 1)
        self.assertEqual(schema.SCHEMA_VERSION, 1)
        self.assertEqual(self.one("SELECT value FROM meta WHERE key = 'schema_version'"), "1")

    def test_the_existing_views_keep_their_columns(self):
        expected = {
            "v1_sessions": "session_id harness kind home scope cwd title parent_session_id first_at last_at turn_count event_count log_state gone_at account_uuid org_uuid",
            "v1_turns": "session_id idx uid source kind label input at absorbed reply reply_at reply_words tools verdict rule asks signal_task cwd",
            "v1_live_bindings": "herdr_session life pane_id terminal_id session_id harness source conflict valid_from label",
            "v1_ingest_status": "heartbeat_at pid lag_s status files changed sessions sessions_log_gone sources_skipped"}
        for view, columns in expected.items():
            self.assertEqual([r[1] for r in self.conn.execute(f"PRAGMA table_info({view})")], columns.split(), view)

    def test_levels_apply_in_order_one_transaction_each_and_a_failure_leaves_the_rest_alone(self):
        schema.ADDITIVE.append((self.top + 1, "t_ok", "CREATE TABLE IF NOT EXISTS t_ok (a INTEGER);"))
        schema.ADDITIVE.append((self.top + 2, "t_bad", "CREATE TABLE t_half (a INTEGER); THIS IS NOT SQL;"))
        schema.ADDITIVE.append((self.top + 3, "t_after", "CREATE TABLE IF NOT EXISTS t_after (a INTEGER);"))
        with self.assertRaises(sqlite3.Error):
            schema.ensure_additive(self.conn)
        self.assertEqual(schema.additive_level(self.conn), self.top + 1)
        self.assertFalse(self.conn.in_transaction)
        names = {r[0] for r in self.conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        self.assertIn("t_ok", names)
        self.assertNotIn("t_half", names)  # the failed level was rolled back whole
        self.assertNotIn("t_after", names)

    def test_applying_again_does_nothing_and_an_older_store_catches_up_when_opened(self):
        schema.ADDITIVE.append((self.top + 1, "t_new", "CREATE TABLE IF NOT EXISTS t_new (a INTEGER); CREATE VIEW IF NOT EXISTS v1_t_new AS SELECT a FROM t_new;"))
        self.conn.execute("INSERT INTO sessions(session_id, harness, created_at, updated_at) VALUES ('keep-me', 'claude', 1, 1)")
        self.conn.close()
        conn = db.connect(config.paths(self.root).db)
        self.addCleanup(conn.close)
        self.assertEqual(schema.additive_level(conn), self.top + 1)
        conn.execute("SELECT a FROM v1_t_new")
        self.assertEqual(conn.execute("SELECT session_id FROM sessions").fetchone()[0], "keep-me")
        self.assertEqual(schema.ensure_additive(conn), [])
        self.assertIsNotNone(conn.execute("SELECT value FROM meta WHERE key = 'additive_%d_t_new'" % (self.top + 1)).fetchone())

    def test_a_reader_that_opens_the_file_read_only_never_changes_it_and_sees_the_old_views(self):
        schema.ADDITIVE.append((self.top + 1, "t_new", "CREATE TABLE IF NOT EXISTS t_new (a INTEGER);"))
        self.conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        before = (self.root / "reader-store.sqlite").read_bytes()
        ro = db.connect(config.paths(self.root).db, readonly=True)  # what the Board and the store API do
        ro.execute("SELECT COUNT(*) FROM v1_turns").fetchone()
        self.assertEqual(ro.execute("PRAGMA user_version").fetchone()[0], 1)
        self.assertEqual(schema.additive_level(ro), self.top)  # a read-only open applies nothing
        ro.close()
        self.conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        self.assertEqual((self.root / "reader-store.sqlite").read_bytes(), before)

    def test_a_store_newer_than_the_code_is_still_refused(self):
        self.conn.execute("PRAGMA user_version = 2")
        self.conn.close()
        with self.assertRaises(RuntimeError):
            db.connect(config.paths(self.root).db)
        with self.assertRaises(RuntimeError):
            db.connect(config.paths(self.root).db, readonly=True)


if __name__ == "__main__":
    unittest.main()
