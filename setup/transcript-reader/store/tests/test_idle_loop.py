"""What the idle loop does and does not spend: the pieces that were measured as the daemon's idle CPU (README, "Measured: the idle loop") and changed.

A cached `kill -0`, a link inference that looks at each identity event once, a pid record write that wakes the session it names, the settings that name the two
kinds of ingest pass, and the stretches the daemon was not running.
"""

from __future__ import annotations

import json
import os
import time
import unittest

from base import StoreCase
from lab import Lab
import synth
from rstore import cli, config, daemon, db, herdr, identity, ingest, rusage

A, B, C, D = synth.sid(51), synth.sid(52), synth.sid(53), synth.sid(54)


class CachedAlive(unittest.TestCase):
    def test_a_pid_is_asked_about_once_per_ttl_and_a_dead_one_is_noticed_within_it(self):
        clock = [100.0]
        asked: list[int] = []
        live = {7}
        check = lambda pid: asked.append(pid) or pid in live
        alive = identity.CachedAlive(check, ttl=2.0, clock=lambda: clock[0])
        self.assertTrue(all(alive(7) for _ in range(50)))
        self.assertEqual(asked, [7], "fifty looks, one question")
        live.clear()
        self.assertTrue(alive(7), "it ended, and the answer is still the last one")
        clock[0] += 2.1
        self.assertFalse(alive(7), "after the ttl the kernel is asked again")
        self.assertEqual(asked, [7, 7])
        self.assertFalse(alive(8))
        self.assertFalse(alive(8))
        self.assertEqual(asked, [7, 7, 8])

    def test_a_ttl_of_zero_asks_every_time_and_forgotten_pids_are_dropped(self):
        asked: list[int] = []
        alive = identity.CachedAlive(lambda pid: asked.append(pid) or True, ttl=0)
        alive(1)
        alive(1)
        self.assertEqual(asked, [1, 1])
        clock = [0.0]
        cached = identity.CachedAlive(lambda pid: True, ttl=1.0, clock=lambda: clock[0])
        for pid in range(100):
            cached(pid)
        clock[0] += 120.0
        cached(1000)
        self.assertEqual(sorted(cached.seen), [1000], "pids nobody asks about any more do not pile up")


class PidRecordTouches(StoreCase):
    def test_a_record_that_is_written_again_names_its_session_even_when_nothing_in_it_changed(self):
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        path = lab.pid_record(1001, A)
        records = identity.PidRecords(self.home, alive=lab.alive)
        records.poll()
        self.assertEqual(records.take_touched(), [A], "a record that appeared")
        records.poll()
        self.assertEqual(records.take_touched(), [], "a poll that finds it as it was says nothing")
        record = json.loads(path.read_text(encoding="utf-8"))
        record["status"] = "busy"  # the process went busy: the session is the same, the file is not
        path.write_text(json.dumps(record), encoding="utf-8")
        os.utime(path, (time.time() + 5, time.time() + 5))
        records.poll()
        self.assertEqual(records.take_touched(), [A], "the same session, a file that was written: the session just did something")
        self.assertEqual(records.take_touched(), [], "taken once")

    def test_two_pollers_do_not_take_each_others_touches(self):
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        records = identity.PidRecords(self.home, alive=lab.alive)
        lab.pid_record(1001, A)
        records.poll()  # the reconcile's poll
        lab.pid_record(1002, B)
        records.poll()
        self.assertEqual(records.take_touched(), [A, B], "whoever polled, the loop gets both")

    def test_a_process_that_is_gone_names_nothing(self):
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        lab.pid_record(1001, A)
        records = identity.PidRecords(self.home, alive=lab.alive)
        records.poll()
        lab.stop(1001)
        records.poll()
        self.assertEqual(records.take_touched(), [], "its record is not live, so it is not a session that just did something")


class Heat(StoreCase):
    def build(self, **kwargs):
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], hot_scan_seconds=0.0001, sweep_seconds=1e9, identity_poll_seconds=0.0001, reconcile_seconds=1e9,
                                   capture_backfill_ms_per_tick=0.0, alive_cache_seconds=0.0, **kwargs)
        d = daemon.Daemon(config.paths(self.root), settings, self.home, client=self.lab.client(), proc_start=self.lab.proc_start, alive=self.lab.alive, subscribe=False,
                          change_parity_seconds=1e9, audit_seconds=1e9)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        return d

    def test_a_live_process_writing_its_record_gets_its_idle_session_ingested_without_a_sweep(self):
        path = synth.claude_path(self.home, A)
        records = synth.claude_conversation(n_turns=5)
        synth.write_jsonl(path, records[:10])
        then = time.time() - 3 * 3600
        os.utime(path, (then, then))  # an old session an agent has been idle in for hours
        d = self.build()
        self.lab.pid_record(1001, A)
        d.start()
        first = d.tick()
        self.assertEqual(first["changed"], 1, "the first tick is a sweep")
        self.assertNotIn(str(path), d.ing.hot, "idle for hours and bound to no pane yet")
        synth.append_jsonl(path, records[10:14])  # a new turn starts: the process writes its record, then the log
        os.utime(path, None)
        self.lab.pid_record(1001, A)
        before = self.one("SELECT COUNT(*) FROM turns")
        stats = d.tick()
        self.assertEqual(stats["changed"], 1, "found on this tick, by a hot pass: the sweep is a billion seconds away")
        self.assertGreater(self.one("SELECT COUNT(*) FROM turns"), before)
        d.conn.close()

    def test_a_session_the_store_has_never_seen_gets_sweeps_until_its_log_appears(self):
        d = self.build()
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=2))
        d.start()
        d.tick()
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 1)
        self.lab.pid_record(1002, B)  # /clear or a new session: the record comes first, the log a moment later
        d.tick()
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 1, "no log yet")
        self.assertEqual(len(d.ing.sweep_requests), len(ingest.UNSEEN_DELAYS) - 1, "the sweep for now was made; the later ones stand")
        synth.write_jsonl(synth.claude_path(self.home, B), synth.claude_conversation(n_turns=2))
        d.ing.sweep_requests = [time.time() - 0.01]
        d.tick()
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions"), 2, "a later look found it")
        d.conn.close()


class IncrementalLinks(StoreCase):
    def world(self, with_new_log: bool = True):
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        self.lab.session("demo")
        self.lab.pane("demo", "w1:p1", agent="claude", agent_session=A, pid=1001)
        self.lab.pid_record(1001, A)
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=1))
        if with_new_log:
            synth.write_jsonl(synth.claude_path(self.home, B), synth.claude_conversation(n_turns=1))
        self.ing.scan()
        ident = identity.Identity(self.conn, self.lab.client(), self.home, proc_start=self.lab.proc_start, alive=self.lab.alive)
        ident.reconcile()
        self.lab.pid_record(1001, B)  # /clear
        ident.poll_pid_records()
        return ident

    def test_each_identity_event_is_examined_once(self):
        ident = self.world()
        self.assertEqual(ident.infer_links(), 1)
        self.assertGreater(ident.links_examined, 0)
        statements: list[str] = []
        self.conn.set_trace_callback(statements.append)
        try:
            self.assertEqual(ident.infer_links(), 0)
        finally:
            self.conn.set_trace_callback(None)
        self.assertEqual([s for s in statements if "FROM events" in s or "INSERT" in s], [], "nothing new: no link is looked for, none is written")
        self.assertEqual(self.one("SELECT COUNT(*) FROM links WHERE kind IN ('clear', 'pane_successor')"), 1)

    def test_a_link_whose_new_session_is_ingested_later_is_still_made(self):
        ident = self.world(with_new_log=False)
        self.assertEqual(ident.infer_links(), 0, "the store has not taken the new session's log yet")
        self.assertEqual(len(ident.links_retry), 1)
        synth.write_jsonl(synth.claude_path(self.home, B), synth.claude_conversation(n_turns=1))
        self.ing.scan()
        self.assertEqual(ident.infer_links(), 1, "asked about again, and the session is there now")
        self.assertEqual(ident.links_retry, set())

    def test_a_new_identity_instance_examines_every_event_again_so_a_missed_link_is_found_after_a_restart(self):
        ident = self.world()
        ident.infer_links()
        self.conn.execute("DELETE FROM links")
        fresh = identity.Identity(self.conn, self.lab.client(), self.home, proc_start=self.lab.proc_start, alive=self.lab.alive)
        self.assertEqual(fresh.infer_links(), 1)


class Settings(StoreCase):
    def test_the_scan_cadence_is_two_settings_and_the_old_one_is_retired(self):
        s = config.Settings()
        self.assertEqual((s.hot_scan_seconds, s.sweep_seconds, s.hot_window_seconds, s.heartbeat_seconds), (0.25, 30.0, 600.0, 3.0))
        self.assertNotIn("scan_seconds", config.Settings.__dataclass_fields__)
        read = config.settings_from({"scan_seconds": 3.0, "reconcile_seconds": 60.0, "hot_scan_seconds": 0.25})
        self.assertEqual(read.hot_scan_seconds, 0.25)
        self.assertEqual(read.reconcile_seconds, 60.0)
        self.assertNotIn("scan_seconds", read.extra, "a file written before still names it: it is read and dropped, not kept as an unknown key")

    def test_a_saved_file_stops_naming_a_retired_setting(self):
        where = config.paths(self.root)
        where.settings.write_text(json.dumps({"scan_seconds": 3.0, "scope_policy": "everything"}), encoding="utf-8")
        loaded = config.load_settings(where)
        config.save_settings(where, loaded)
        saved = json.loads(where.settings.read_text(encoding="utf-8"))
        self.assertNotIn("scan_seconds", saved)
        self.assertIn("sweep_seconds", saved)

    def test_setting_a_retired_key_says_what_replaced_it_and_changes_nothing(self):
        import subprocess
        import sys
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        done = subprocess.run([sys.executable, str(cli.STORE / "reader_store.py"), "settings", "--set", "scan_seconds=1"], capture_output=True, text=True, env=env)
        self.assertEqual(done.returncode, 2)
        self.assertIn("hot_scan_seconds and sweep_seconds", done.stderr)
        self.assertFalse(config.paths(self.root).settings.exists(), "nothing was written")

    def test_the_cadences_must_be_numbers_above_zero(self):
        for name in ("hot_scan_seconds", "sweep_seconds", "hot_window_seconds", "heartbeat_seconds", "identity_poll_seconds"):
            with self.assertRaises(ValueError, msg=name):
                config.settings_from({name: 0})
            with self.assertRaises(ValueError, msg=name):
                config.settings_from({name: "soon"})
        with self.assertRaises(ValueError):
            config.settings_from({"alive_cache_seconds": -1})
        self.assertEqual(config.settings_from({"alive_cache_seconds": 0}).alive_cache_seconds, 0)


class Gaps(StoreCase):
    def window(self, at: float, wall: float = 300.0) -> None:
        self.conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, note) VALUES (?, 'ingest', 1, 1, ?, 'window')", (at, wall))

    def test_the_time_between_one_windows_end_and_the_next_ones_start_is_a_gap(self):
        base = 1_790_000_000.0
        self.window(base)
        self.window(base + 300)
        self.window(base + 600 + 3600)  # an hour with no daemon
        self.window(base + 4200 + 300 + 20)  # a restart after 20 s
        report = rusage.gaps(self.conn, base - 10, 300.0, base + 9000)
        self.assertEqual(report["gap_count"], 1)
        self.assertEqual((report["gaps"][0]["seconds"], report["gaps"][0]["cause"]), (3600.0, "stop"))
        every = rusage.gaps(self.conn, base - 10, 0.0, base + 9000)
        self.assertEqual([g["seconds"] for g in every["gaps"]], [3600.0, 20.0], "windows that follow one another are not gaps")
        self.assertLess(report["up_share"], 1.0)
        self.assertEqual(report["windows"], 4)

    def test_a_crash_starts_the_gap_at_the_killed_daemons_last_heartbeat(self):
        base = 1_790_000_000.0
        self.window(base)
        # the daemon was killed 100 s into its second window; that window was never written. Its last heartbeat was at base + 400.
        self.conn.execute("INSERT INTO file_events(at, source_id, kind, detail) VALUES (?, NULL, 'crash_recovered', ?)", (base + 1200, json.dumps({"pid": 5, "last_heartbeat": base + 400})))
        self.window(base + 1200)
        report = rusage.gaps(self.conn, base - 10, 60.0, base + 2000)
        gap = report["gaps"][0]
        self.assertEqual((gap["cause"], gap["from"], gap["to"]), ("crash", base + 400, base + 1200))
        self.assertEqual(gap["seconds"], 800.0, "800 s down, not the 900 s the missing window would suggest")

    def test_the_command_prints_the_gaps_and_the_share_of_time_up(self):
        import subprocess
        import sys
        now = time.time()
        self.window(now - 7200)
        self.window(now - 1800)
        self.conn.close()
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        done = subprocess.run([sys.executable, str(cli.STORE / "reader_store.py"), "gaps", "--since", str(now - 86400)], capture_output=True, text=True, env=env)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("1 gaps of over 300 s", done.stdout)
        self.assertIn("stop", done.stdout)
        self.conn = db.connect(config.paths(self.root).db)


class StoreBusy(StoreCase):
    def build(self):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], identity_poll_seconds=0.01, capture_backfill_ms_per_tick=0.0), self.home, subscribe=False,
                          client=herdr.HerdrClient(bin="/usr/bin/false"))
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        d.stop_flag.wait = lambda seconds=None: d.stop_flag.is_set()  # no real waiting in this test
        return d

    def test_a_store_that_is_locked_for_a_few_ticks_does_not_end_the_run(self):
        import sqlite3
        d = self.build()
        real, calls = d.tick, {"n": 0}

        def tick():
            calls["n"] += 1
            if calls["n"] <= 3:
                raise sqlite3.OperationalError("database is locked")
            if calls["n"] >= 6:
                d.stop()
            return real()
        d.tick = tick
        self.assertEqual(d.run(), 0)
        self.assertGreaterEqual(calls["n"], 6, "the loop went on after the locked ticks")
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'daemon' AND key = 'store_busy'"), 3)
        self.assertEqual(self.rows("SELECT status FROM ingest_heartbeat")[0]["status"], "stopped")

    def test_a_store_that_stays_locked_ends_the_run_with_the_error(self):
        import sqlite3
        d = self.build()

        def tick():
            raise sqlite3.OperationalError("database is locked")
        d.tick = tick
        with self.assertRaises(sqlite3.OperationalError):
            d.run()
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'daemon' AND key = 'store_busy'"), daemon.BUSY_TICKS)

    def test_another_database_error_is_not_swallowed(self):
        import sqlite3
        d = self.build()

        def tick():
            raise sqlite3.OperationalError("no such table: nothing")
        d.tick = tick
        with self.assertRaises(sqlite3.OperationalError):
            d.run()
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'daemon' AND key = 'store_busy'"))


if __name__ == "__main__":
    unittest.main()
