"""`forget` says whether the old text has left the file (the fourth review): the rows are removed in one transaction, and the checkpoint and the vacuum that take the text out of
the file are read, not assumed. A reader that holds an older snapshot makes the cleanup `pending`; `forget --finish` retries it, changes no row, and exits 0 when it is done."""

from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase  # noqa: E402
from rstore import config, db, forget  # noqa: E402

STORE = HERE.parent
A = synth.sid(1)


class Cleanup(StoreCase):
    def setUp(self):
        super().setUp()
        synth.write_jsonl(synth.claude_path(self.home, A), [synth.c_owner(), synth.c_user("alpha one needle", synth.T0), synth.c_say("done", synth.T0 + 1)])
        self.ing.scan()
        self.where = config.paths(self.root)

    def reader(self):
        """A second connection inside a read transaction: it holds the snapshot of the file as it is now."""
        reader = sqlite3.connect(self.where.db, isolation_level=None)
        reader.execute("BEGIN")
        reader.execute("SELECT COUNT(*) FROM sessions").fetchone()
        self.addCleanup(reader.close)
        return reader

    def test_with_no_reader_the_cleanup_is_complete_and_the_log_is_empty(self):
        report = forget.forget(self.conn, A)
        self.assertEqual((report["forgotten"], report["disk_cleanup"], report["vacuumed"]), ([A], "complete", True))
        self.assertTrue(report["checkpoint"]["complete"])
        self.assertEqual(report["checkpoint"]["wal_bytes"], 0)
        self.assertNotIn(b"needle", self.where.db.read_bytes())

    def test_without_the_vacuum_a_complete_checkpoint_is_a_complete_cleanup(self):
        report = forget.forget(self.conn, A, vacuum=False)
        self.assertEqual((report["disk_cleanup"], report["vacuumed"]), ("complete", False))

    def test_a_reader_holding_a_snapshot_makes_the_cleanup_pending_while_the_session_is_gone(self):
        reader = self.reader()
        report = forget.forget(self.conn, A, checkpoint_tries=2, checkpoint_wait_ms=50)
        self.assertEqual(report["forgotten"], [A])
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions WHERE session_id = ?", A), 0)   # committed
        self.assertEqual(report["disk_cleanup"], "pending")
        self.assertFalse(report["checkpoint"]["complete"])
        self.assertEqual((report["checkpoint"]["busy"], report["checkpoint"]["tries"]), (1, 2))
        self.assertEqual(reader.execute("SELECT COUNT(*) FROM sessions").fetchone()[0], 1)   # the reader was not disturbed

    def test_a_busy_first_checkpoint_skips_the_vacuum_and_a_retry_does_not_grow_the_log(self):
        reader = self.reader()
        report = forget.forget(self.conn, A, checkpoint_tries=1, checkpoint_wait_ms=20)
        self.assertEqual((report["disk_cleanup"], report["vacuumed"]), ("pending", False))
        grown = db.wal_bytes(self.conn)
        for _ in range(2):   # a retry while the reader is still there: another full copy of the file in the log is what a vacuum would have added
            again = forget.finish_cleanup(self.conn, tries=1, wait_ms=20)
            self.assertEqual((again["disk_cleanup"], again["vacuumed"]), ("pending", False))
        self.assertEqual(db.wal_bytes(self.conn), grown)
        self.assertEqual(reader.execute("SELECT COUNT(*) FROM sessions").fetchone()[0], 1)
        reader.execute("ROLLBACK")
        done = forget.finish_cleanup(self.conn)
        self.assertEqual((done["disk_cleanup"], done["vacuumed"]), ("complete", True))

    def test_a_reader_that_arrives_after_the_checkpoint_leaves_it_pending_not_an_error(self):
        # the vacuum is refused by the file (not by the checkpoint): still pending, never an exception
        original = self.conn.execute
        calls = []

        class Refusing:
            def __init__(self, conn):
                self.conn = conn

            def execute(self, sql, *args):
                if sql.strip().upper() == "VACUUM":
                    calls.append(sql)
                    raise sqlite3.OperationalError("database table is locked")
                return self.conn.execute(sql, *args)

            def __getattr__(self, name):
                return getattr(self.conn, name)

        done = forget.finish_cleanup(Refusing(self.conn))
        self.assertEqual((done["disk_cleanup"], done["vacuumed"], len(calls)), ("pending", False, 1))

    def test_finishing_once_the_reader_is_done_changes_no_row_and_completes_the_cleanup(self):
        reader = self.reader()
        forget.forget(self.conn, A, checkpoint_tries=1, checkpoint_wait_ms=20)
        before = self.one("SELECT COUNT(*) FROM forgotten")
        reader.execute("ROLLBACK")
        done = forget.finish_cleanup(self.conn)
        self.assertEqual((done["disk_cleanup"], done["vacuumed"], done["checkpoint"]["complete"]), ("complete", True, True))
        self.assertEqual(self.one("SELECT COUNT(*) FROM forgotten"), before)
        self.assertNotIn(b"needle", self.where.db.read_bytes())


class Command(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.home = synth.make_home()
        self.store = Path(tempfile.mkdtemp(prefix="rstore-forget-cli-")).resolve()
        self.env = {**os.environ, "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.home)}
        synth.write_jsonl(synth.claude_path(self.home, A), [synth.c_owner(), synth.c_user("alpha one needle", synth.T0), synth.c_say("done", synth.T0 + 1)])
        self.run_cli("scan")

    def run_cli(self, *args, expect=0):
        done = subprocess.run([sys.executable, str(STORE / "reader_store.py"), *args], capture_output=True, text=True, env=self.env, timeout=120)
        self.assertEqual(done.returncode, expect, done.stdout + done.stderr)
        return done

    def test_a_pending_cleanup_exits_3_and_finish_completes_it(self):
        reader = sqlite3.connect(config.paths(self.store).db, isolation_level=None)
        self.addCleanup(reader.close)
        reader.execute("BEGIN")
        reader.execute("SELECT COUNT(*) FROM sessions").fetchone()
        pending = self.run_cli("forget", A, "--checkpoint-tries", "1", "--checkpoint-wait-ms", "50", expect=3)
        self.assertEqual(json.loads(pending.stdout)["disk_cleanup"], "pending")
        self.assertIn("PENDING", pending.stderr)
        self.assertIn("forget --finish", pending.stderr)
        reader.execute("ROLLBACK")
        done = self.run_cli("forget", "--finish")
        self.assertEqual(json.loads(done.stdout)["disk_cleanup"], "complete")

    def test_a_forget_with_no_reader_exits_0_and_says_complete(self):
        report = json.loads(self.run_cli("forget", A).stdout)
        self.assertEqual((report["forgotten"], report["disk_cleanup"]), ([A], "complete"))

    def test_forget_without_a_session_or_finish_is_refused(self):
        self.assertIn("needs a session id", self.run_cli("forget", expect=2).stderr)

    def test_a_session_and_finish_together_are_refused_and_nothing_is_forgotten(self):
        done = self.run_cli("forget", A, "--finish", expect=2)
        self.assertIn("not both", done.stderr)
        conn = sqlite3.connect(config.paths(self.store).db)
        self.addCleanup(conn.close)
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM forgotten").fetchone()[0], 0)
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM sessions WHERE session_id = ?", (A,)).fetchone()[0], 1)


class NoStore(unittest.TestCase):
    """A cleanup-only run, or a forget, in a folder with no store: refused before anything is created, the folder's mode left as it was."""

    def setUp(self):
        import tempfile
        self.store = Path(tempfile.mkdtemp(prefix="rstore-forget-none-")).resolve()
        os.chmod(self.store, 0o755)
        self.env = {**os.environ, "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.store)}

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(STORE / "reader_store.py"), *args], capture_output=True, text=True, env=self.env, timeout=120)

    def assert_untouched(self):
        self.assertEqual(sorted(os.listdir(self.store)), [])
        self.assertEqual(os.stat(self.store).st_mode & 0o777, 0o755)

    def test_finish_in_an_empty_folder_exits_2_and_creates_nothing(self):
        done = self.run_cli("forget", "--finish")
        self.assertEqual(done.returncode, 2, done.stdout + done.stderr)
        self.assertIn("no store at", done.stderr)
        self.assertEqual(done.stdout, "")
        self.assert_untouched()

    def test_forget_of_a_session_in_an_empty_folder_exits_2_and_creates_nothing(self):
        done = self.run_cli("forget", A)
        self.assertEqual(done.returncode, 2, done.stdout + done.stderr)
        self.assertIn("no store at", done.stderr)
        self.assert_untouched()

    def test_both_arguments_are_refused_before_the_store_is_looked_for(self):
        done = self.run_cli("forget", A, "--finish")
        self.assertEqual(done.returncode, 2)
        self.assertIn("not both", done.stderr)
        self.assert_untouched()


if __name__ == "__main__":
    unittest.main()
