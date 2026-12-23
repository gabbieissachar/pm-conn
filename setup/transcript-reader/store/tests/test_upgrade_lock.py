"""Who may apply the data upgrade, and what is left when an older writer comes back (the seventh review, must-fix 1).

The deployed ingest (Conn's main branch) holds the ingest lock for its whole life and keeps one connection open. With a `remask` of this version opening the same store, the
upgrade (levels 7 and 8) re-keyed and digested the rows while that ingest was still writing: the harness sent the seven-token request again, the deployed writer found no row under
its own key any more and stored it a second time (one row became two, seven tokens fourteen, fifty cents a dollar), and the late row had no digest, so `forget` did not find it.

A writable open of a store that still needs a data level now takes the ingest lock for it (`db.apply_additive`): while another ingest holds it, nothing is changed and the open fails
with the reason. A process that already holds the lock (an ingest) applies the upgrade as it opens. A row the deployed writer stores after the upgrade anyway (an older build
started again) is repaired by `upgrade.repair_late_rows` before a forget, a remask write or an ingest start, and `forget` removes a row that has no digest by the id it holds.
Every id and number is made up."""

from __future__ import annotations

import fcntl
import json
import os
import sqlite3
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, cli, db, forget, schema, telemetry, upgrade  # noqa: E402
from test_telemetry import one_event_body  # noqa: E402
from test_upgrade_keys import FromMain, MAIN_LEVEL, api_request  # noqa: E402

LONG_ID = "session-" + "c" * 260   # longer than the 200 characters a display form keeps


class TheDeployedIngestIsStillRunning(FromMain):
    """The store as the deployed version left it, its ingest alive: it holds the lock and a connection."""

    def start_main_ingest(self, body: dict) -> sqlite3.Connection:
        """The deployed ingest has stored `body`, holds the ingest lock and keeps its connection open."""
        self.main_send(body)
        self.main_ingest()
        self.as_main_store()
        fd = os.open(self.where.lock, os.O_RDWR | os.O_CREAT, 0o600)   # what the deployed `single_writer` does
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.ftruncate(fd, 0)
        os.write(fd, f"{os.getpid()}\n".encode())
        self.lock_fd = fd
        self.addCleanup(self.stop_main_ingest)
        main = sqlite3.connect(self.where.db, isolation_level=None)
        main.row_factory = sqlite3.Row
        self.addCleanup(main.close)
        return main

    def stop_main_ingest(self) -> None:
        if self.lock_fd is not None:
            os.close(self.lock_fd)
            self.lock_fd = None

    def main_stores(self, main: sqlite3.Connection, body: dict) -> int:
        """The deployed writer takes the events of an export into its own connection: how many rows that added."""
        return self.main_telemetry.insert_events(main, self.main_telemetry.normalize_logs(body), time.time())

    def main_totals(self, main: sqlite3.Connection) -> tuple:
        return tuple(main.execute("SELECT COUNT(*), SUM(input_tokens) + SUM(output_tokens), SUM(cost_usd) FROM telemetry_events").fetchone())

    def raw_state(self) -> tuple:
        raw = sqlite3.connect(self.where.db)
        try:
            level = raw.execute("SELECT value FROM meta WHERE key = 'additive_level'").fetchone()[0]
            columns = [r[1] for r in raw.execute("PRAGMA table_info(telemetry_events)")]
            return int(level), "session_digest" in columns
        finally:
            raw.close()

    lock_fd = None

    def test_the_open_that_would_upgrade_the_store_under_a_running_ingest_is_refused_and_changes_nothing(self):
        body = api_request()
        main = self.start_main_ingest(body)
        self.assertEqual(self.raw_state(), (MAIN_LEVEL, False))
        with self.assertRaises(db.UpgradeBlocked) as refused:
            db.connect(self.where.db, upgrade_wait=0)
        self.assertIn("Nothing was changed", str(refused.exception))
        self.assertIn(str(os.getpid()), str(refused.exception))   # who holds the lock
        self.assertEqual(self.raw_state(), (MAIN_LEVEL, False))   # not one level, not one column
        self.assertEqual(self.main_stores(main, body), 0)   # the harness sends the request again: the deployed writer knows its own key
        self.assertEqual(self.main_totals(main), (1, 7, 0.5))

    def test_once_the_ingest_has_stopped_the_upgrade_applies_and_the_request_sent_again_adds_nothing(self):
        body = api_request()
        main = self.start_main_ingest(body)
        with self.assertRaises(db.UpgradeBlocked):
            db.connect(self.where.db, upgrade_wait=0)
        main.close()
        self.stop_main_ingest()
        self.upgrade()
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.raw_state()[1], True)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))

    def test_the_remask_command_stops_at_the_lock_with_exit_code_2_and_the_store_untouched(self):
        main = self.start_main_ingest(api_request())
        with mock.patch.dict(os.environ, {"CONN_READER_STORE_DIR": str(self.root)}), mock.patch.object(db, "UPGRADE_WAIT_S", 0.0):
            with mock.patch("sys.stderr") as stderr:
                code = cli.main(["remask", "--go"])
        self.assertEqual(code, 2)
        self.assertIn("data upgrade", "".join(call.args[0] for call in stderr.write.call_args_list))
        self.assertEqual(self.raw_state(), (MAIN_LEVEL, False))
        self.assertEqual(self.main_totals(main), (1, 7, 0.5))

    def test_the_send_recorder_and_status_neither_wait_for_the_lock_nor_fail_nor_upgrade(self):
        """The opus review's live trigger: the reader runs `record-send` on every Send, and it must not upgrade the store under the old ingest, nor be held up or fail for it."""
        main = self.start_main_ingest(api_request())
        with mock.patch.dict(os.environ, {"CONN_READER_STORE_DIR": str(self.root)}), mock.patch.object(db, "UPGRADE_WAIT_S", 30.0):
            started = time.monotonic()
            with mock.patch("sys.stdout"):
                self.assertEqual(cli.main(["record-send", "--herdr-session", "h-1", "--pane", "p-1", "--session", "s-1", "--result", "no_pane"]), 0)
                self.assertEqual(cli.main(["status"]), 0)
            self.assertLess(time.monotonic() - started, 10.0, "it did not wait for the ingest")
        level, has_digest = self.raw_state()
        self.assertEqual(has_digest, False)   # no data level was applied
        self.assertLess(level, 7)
        self.assertEqual(self.main_stores(main, api_request()), 0)   # and the deployed ingest still knows its own key
        self.assertEqual(self.main_totals(main), (1, 7, 0.5))
        raw = sqlite3.connect(self.where.db)
        self.addCleanup(raw.close)
        self.assertEqual(raw.execute("SELECT COUNT(*) FROM send_checks").fetchone()[0], 1)   # the Send was recorded

    def test_a_light_command_applies_the_whole_upgrade_when_no_ingest_holds_the_lock(self):
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        conn = db.connect(self.where.db, upgrade="defer")
        self.addCleanup(conn.close)
        self.assertEqual(schema.pending_data_levels(conn), [])
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM telemetry_events").fetchone()[0], 1)

    def test_a_read_only_open_needs_no_lock_and_applies_nothing(self):
        self.start_main_ingest(api_request())
        ro = db.connect(self.where.db, readonly=True)
        self.addCleanup(ro.close)
        self.assertEqual(ro.execute("SELECT COUNT(*) FROM telemetry_events").fetchone()[0], 1)
        self.assertEqual(self.raw_state(), (MAIN_LEVEL, False))


class TheLockFileNamesItsHolderOnlyWhileThereIsOne(FromMain):
    """The eighth Opus review, S2: `single_writer` wrote its pid into `ingest.lock` and never took it out, so the live restart loop (`daemon-loop.sh`), which waits while the process named in
    the file is alive, waited for a CLI that had taken the lock for a second to apply an upgrade, for as long as the CLI ran (about 50 seconds for a `remask --go`)."""

    def test_the_file_is_empty_once_the_holder_has_let_go_of_the_lock(self):
        path = self.where.lock
        with db.single_writer(path):
            self.assertEqual(path.read_text().strip(), str(os.getpid()))
        self.assertEqual(path.read_text(), "")
        with db.single_writer(path):
            pass
        self.assertEqual(path.read_text(), "")

    def test_a_holder_that_failed_leaves_it_empty_too_and_a_refused_take_leaves_the_holders_name(self):
        path = self.where.lock
        with self.assertRaises(RuntimeError):
            with db.single_writer(path):
                raise RuntimeError("boom")
        self.assertEqual(path.read_text(), "")
        with db.single_writer(path):
            fd = os.open(path, os.O_RDWR)
            try:
                with self.assertRaises(db.LockHeld):
                    with db.single_writer(path):
                        pass
                self.assertEqual(path.read_text().strip(), str(os.getpid()))   # the refused take did not touch the file
            finally:
                os.close(fd)

    def test_the_upgrade_a_cli_applies_leaves_no_name_behind(self):
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        self.conn.close()
        conn = db.connect(self.where.db)   # takes the lock for the upgrade
        self.addCleanup(conn.close)
        self.assertEqual(schema.pending_data_levels(conn), [])
        self.assertEqual(self.where.lock.read_text(), "")


class WhoApplies(FromMain):
    def test_an_ingest_that_holds_the_lock_applies_the_upgrade_as_it_opens(self):
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        with db.single_writer(self.where.lock):
            self.assertTrue(db.holds_ingest_lock(self.where.lock))
            self.upgrade()
        self.assertFalse(db.holds_ingest_lock(self.where.lock))
        self.assertEqual(schema.pending_data_levels(self.conn), [])
        self.assertEqual(self.totals(), (1, 7, 0.5))

    def test_an_open_that_waits_gets_the_lock_once_the_holder_is_gone(self):
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        fd = os.open(self.where.lock, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        naps = []

        def nap(seconds):   # the holder finishes during the first wait
            naps.append(seconds)
            os.close(fd)

        conn = sqlite3.connect(self.where.db, isolation_level=None)
        conn.row_factory = sqlite3.Row
        self.addCleanup(conn.close)
        clock = iter(range(0, 100))
        applied = db.apply_additive(conn, self.where.db, 5.0, sleep=nap, clock=lambda: next(clock))
        self.assertEqual(len(naps), 1)
        self.assertIn(8, applied)
        self.assertEqual(schema.pending_data_levels(conn), [])

    def test_an_open_that_waited_finds_the_store_upgraded_by_the_ingest_that_held_the_lock(self):
        self.main_send(api_request())
        self.main_ingest()
        self.as_main_store()
        fd = os.open(self.where.lock, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.addCleanup(os.close, fd)
        waiting = sqlite3.connect(self.where.db, isolation_level=None)
        waiting.row_factory = sqlite3.Row
        self.addCleanup(waiting.close)

        def nap(_seconds):   # the holder is an ingest of this version: it applied the upgrade as it opened and keeps the lock
            holder = sqlite3.connect(self.where.db, isolation_level=None)
            holder.row_factory = sqlite3.Row
            schema.ensure_additive(holder)
            holder.close()

        clock = iter(range(0, 100))
        applied = db.apply_additive(waiting, self.where.db, 5.0, sleep=nap, clock=lambda: next(clock))
        self.assertEqual(applied, [])   # nothing was left for this open to do, and it did not need the lock
        self.assertEqual(schema.pending_data_levels(waiting), [])


class RowsAnOlderWriterStoredAfterTheUpgrade(FromMain):
    """An ingest of the deployed version started again after the upgrade (or the upgrade ran while it was still there, before this version took the lock)."""

    def late_row(self, body: dict) -> None:
        """The deployed writer stores an export's events into the upgraded store: its key, no digest, the id the harness gave."""
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def upgraded(self, body: dict | None = None) -> None:
        self.main_send(body or api_request())
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def test_a_row_the_deployed_writer_stores_later_is_removed_by_a_forget_of_its_session(self):
        self.upgraded()
        later = api_request(sequence=8)
        self.late_row(later)
        late = self.rows("SELECT * FROM telemetry_events WHERE sequence = 8")[0]
        self.assertIsNone(late["session_digest"])   # the deployed writer does not know the column
        self.assertEqual(self.totals()[0], 2)
        report = forget.forget(self.conn, "s-1")
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)
        self.assertEqual(report["late_rows_repaired"], 1)

    def test_and_by_the_id_it_holds_when_the_repair_has_not_run(self):
        self.upgraded()
        self.late_row(api_request(sequence=8))
        with db.transaction(self.conn):
            removed_by_id = forget.forget_telemetry(self.conn, ["s-1"])
        self.assertEqual(removed_by_id, 1)   # the row with no digest: found by the id, which is the id the harness gave
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)

    def test_an_id_longer_than_the_display_cap_is_found_by_the_whole_id_the_deployed_writer_stored(self):
        self.upgraded(one_event_body("claude_code.api_request", LONG_ID, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5}))
        self.late_row(one_event_body("claude_code.api_request", LONG_ID, **{"event.sequence": 2, "input_tokens": 1, "output_tokens": 1, "cost_usd": 0.1}))
        late = self.rows("SELECT session_id, session_digest FROM telemetry_events WHERE sequence = 2")[0]
        self.assertEqual((late["session_id"], late["session_digest"]), (LONG_ID, None))   # the writer stores the whole id
        with db.transaction(self.conn):
            self.assertEqual(forget.forget_telemetry(self.conn, [LONG_ID]), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 0)

    def test_the_repair_gives_the_row_its_digest_the_display_form_and_the_key_a_fresh_export_gets(self):
        self.upgraded()
        later = api_request(sequence=8)
        self.late_row(later)
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual((report["repaired"], report["rekeyed"]), (1, 1))
        row = self.rows("SELECT session_digest, ekey FROM telemetry_events WHERE sequence = 8")[0]
        self.assertEqual(row["session_digest"], capture.owner_digest("s-1"))
        self.assertEqual(row["ekey"], telemetry.normalize_logs(later)[0]["ekey"])
        self.head_send(later)   # the harness sends it again to this version: it is that row
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals()[0], 2)
        with db.transaction(self.conn):
            self.assertEqual(upgrade.repair_late_rows(self.conn), {"repaired": 0})   # idempotent, and cheap when there is nothing to do

    def test_a_remask_write_repairs_them_first(self):
        from rstore import remask
        self.upgraded()
        self.late_row(api_request(sequence=8))
        report = remask.run(self.conn, self.where, tables=("telemetry_events",), dry_run=False, now=1796284800.0)
        self.assertEqual(report["late_rows_repaired"], 1)
        self.assertIsNotNone(self.one("SELECT session_digest FROM telemetry_events WHERE sequence = 8"))

    def test_an_ingest_that_starts_repairs_them(self):
        from rstore import config, daemon
        self.upgraded()
        self.late_row(api_request(sequence=8))
        self.conn.close()
        started = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0), self.home, subscribe=False)
        self.addCleanup(started.conn.close)
        self.assertIsNotNone(started.conn.execute("SELECT session_digest FROM telemetry_events WHERE sequence = 8").fetchone()[0])


class ThePreviewOfAStoreThatIsNotUpgradedYet(FromMain):
    """The seventh review, should-fix 4: on an untouched deployed store the preview counted a session id that masking rewrites, and the write run reported none changed, because the
    first writable open (level 8) had already rewritten it. The preview now reports what that open will do apart from the rows, and the two runs reconcile."""

    SECRET_ID = "s password=aaaabbbb1111"

    def prepare(self) -> None:
        for body in (one_event_body("claude_code.api_request", self.SECRET_ID, **{"event.sequence": 1, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5}),
                     one_event_body("claude_code.api_request", "s-2", **{"event.sequence": 2, "input_tokens": 1, "output_tokens": 1, "cost_usd": 0.1})):
            self.main_send(body)
        self.assertEqual(self.main_ingest()["events"], 2)
        self.conn.execute("UPDATE telemetry_events SET model = ? WHERE sequence = 2", ("m password=ccccdddd2222",))   # a row the rules of this version change in another column too
        self.as_main_store()

    def run_cli(self, *argv) -> dict:
        import contextlib
        import io
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"CONN_READER_STORE_DIR": str(self.root)}), contextlib.redirect_stdout(out), mock.patch("sys.stderr"):
            self.assertEqual(cli.main(list(argv)), 0)
        return json.loads(out.getvalue())

    def test_the_preview_counts_the_migration_apart_and_the_write_run_reports_the_same_rows(self):
        self.prepare()
        dry = self.run_cli("remask", "--tables", "telemetry_events")
        migration = dry["migration"]
        self.assertEqual((migration["pending"], migration["levels"]), (True, [7, 8, 11]))
        self.assertEqual((migration["rows_digested"], migration["session_ids_rewritten"]), (2, 1))
        self.assertEqual(migration["telemetry_events"]["rekeyed"], 2)
        telemetry_table = dry["tables"]["telemetry_events"]
        self.assertEqual((telemetry_table["changed"], telemetry_table["migration_rewrites"]), (1, 1))   # the row with the model; the session id is the migration's
        self.assertEqual(self.raw_level(), MAIN_LEVEL)   # a preview opens read only and changes nothing
        wrote = self.run_cli("remask", "--tables", "telemetry_events", "--go")
        self.assertEqual(wrote["rows_changed"], telemetry_table["changed"])   # the two runs reconcile
        self.assertEqual(wrote["migration"], {"applied": True, **{k: v for k, v in migration.items() if k != "pending"}})
        again = self.run_cli("remask", "--tables", "telemetry_events")
        self.assertNotIn("migration", again)
        self.assertEqual(again["tables"]["telemetry_events"]["changed"], 0)

    def test_a_row_stored_between_the_count_and_the_open_is_in_the_figures_the_write_run_reports(self):
        """The eighth review, should-fix 2: the run reports what the transactions that applied the upgrade did, not what was counted before the open. A row the deployed writer stored
        in between was re-keyed by the open and was not in the count: the report said one row and the committed counter said two."""
        self.prepare()
        real_preview = upgrade.preview
        extra = api_request(sequence=9)

        def preview_then_a_row_is_stored(conn):
            counted = real_preview(conn)
            raw = sqlite3.connect(self.where.db, isolation_level=None)
            raw.row_factory = sqlite3.Row
            try:
                self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(extra), time.time())
            finally:
                raw.close()
            return counted

        with mock.patch.object(upgrade, "preview", preview_then_a_row_is_stored):
            wrote = self.run_cli("remask", "--tables", "telemetry_events", "--go")
        self.assertEqual(wrote["migration"]["telemetry_events"]["rekeyed"], 3)   # the two rows that were counted and the one stored after the count
        self.assertEqual(wrote["migration"]["rows_digested"], 3)
        raw = sqlite3.connect(self.where.db)
        try:
            self.assertEqual(raw.execute("SELECT count FROM counters WHERE name = 'capture' AND key = 'keys_rekeyed:telemetry_events'").fetchone()[0], 3)   # the committed counter says the same
            self.assertEqual(raw.execute("SELECT COUNT(*) FROM telemetry_events").fetchone()[0], 3)
        finally:
            raw.close()
        self.assertEqual(wrote["migration"]["levels"], [7, 8, 11])

    def test_the_figures_a_write_run_reports_are_the_count_when_nothing_changed_in_between(self):
        self.prepare()
        dry = self.run_cli("remask", "--tables", "telemetry_events")
        wrote = self.run_cli("remask", "--tables", "telemetry_events", "--go")
        self.assertEqual(wrote["migration"], {"applied": True, **{k: v for k, v in dry["migration"].items() if k != "pending"}})

    def raw_level(self) -> int:
        raw = sqlite3.connect(self.where.db)
        try:
            return int(raw.execute("SELECT value FROM meta WHERE key = 'additive_level'").fetchone()[0])
        finally:
            raw.close()

    def test_a_store_with_nothing_pending_has_no_migration_section(self):
        self.main_send(api_request())
        self.main_ingest()
        self.assertEqual(upgrade.preview(self.conn), {})
        self.assertNotIn("migration", self.run_cli("remask", "--tables", "telemetry_events"))


if __name__ == "__main__":
    unittest.main()
