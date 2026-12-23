"""The two kinds of ingest pass: the sweep that lists every log, and the hot pass that looks only at the logs being written (ingest.py, "Two kinds of pass").

What has to hold: a hot pass finds what is being written and nothing else, it costs no query while nothing changed, a log that goes quiet leaves the hot set and
one that is written again is found by the next sweep (or at once when a live process says its session just did something), and however the passes are mixed the
store ends where a single full scan of the same logs would leave it.
"""

from __future__ import annotations

import os
import time
import unittest

from base import StoreCase, dump
import synth
from rstore import ingest

A, B, C = synth.sid(21), synth.sid(22), synth.sid(23)


def grow(path, records) -> None:
    synth.append_jsonl(path, records)
    os.utime(path, None)  # the write's own time, even inside one clock tick


def age(path, seconds: float) -> None:
    """Make a log look as if it was last written <seconds> ago."""
    then = time.time() - seconds
    os.utime(path, (then, then))


class HotPass(StoreCase):
    def start(self, name: str, sid, turns: int = 3):
        path = synth.claude_path(self.home, sid, project=name)
        records = synth.claude_conversation(n_turns=turns + 3)
        synth.write_jsonl(path, records[:10])
        return path, records

    def test_a_hot_pass_ingests_a_growing_log_and_leaves_new_logs_to_the_sweep(self):
        path, records = self.start("-work-a", A)
        self.assertEqual(self.ing.scan().changed, 1)
        self.assertIn(str(path), self.ing.hot)
        before = self.one("SELECT COUNT(*) FROM events")
        grow(path, records[10:14])
        found = self.ing.scan_hot()
        self.assertEqual((found.kind, found.changed, found.sessions), ("hot", 1, {A}))
        self.assertGreater(self.one("SELECT COUNT(*) FROM events"), before)
        other, _ = self.start("-work-b", B)
        self.assertEqual(self.ing.scan_hot().changed, 0, "a hot pass never looks for a log it has not been told about")
        self.assertEqual(self.ing.scan().new, 1)
        self.assertIn(str(other), self.ing.hot, "a log the sweep just took was written a moment ago: it is hot")

    def test_an_idle_hot_pass_asks_the_store_nothing(self):
        path, _ = self.start("-work-a", A)
        self.ing.scan()
        self.ing.scan_hot()
        statements: list[str] = []
        self.conn.set_trace_callback(statements.append)
        try:
            for _ in range(5):
                found = self.ing.scan_hot()
        finally:
            self.conn.set_trace_callback(None)
        self.assertEqual((found.changed, found.files), (0, 1))
        self.assertEqual(statements, [], "a stat that matches what the store has needs no query")

    def test_a_quiet_log_leaves_the_hot_set_and_the_sweep_finds_its_next_write(self):
        path, records = self.start("-work-a", A)
        self.ing.scan()
        age(path, 3 * self.settings.hot_window_seconds)
        self.ing.scan()
        self.assertNotIn(str(path), self.ing.hot, "written long ago and bound to no pane: not hot")
        grow(path, records[10:14])
        self.assertEqual(self.ing.scan_hot().changed, 0, "an old log written again waits for the sweep")
        self.assertEqual(self.ing.scan().changed, 1)
        self.assertIn(str(path), self.ing.hot)

    def test_a_hot_log_that_stays_quiet_for_the_whole_window_is_dropped_by_the_pass(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        path, _ = self.start("-work-a", A)
        ing.scan()
        self.assertIn(str(path), ing.hot)
        clock[0] += self.settings.hot_window_seconds / 2
        ing.scan_hot()
        self.assertIn(str(path), ing.hot, "half the window is not enough")
        clock[0] += self.settings.hot_window_seconds
        ing.scan_hot()
        self.assertNotIn(str(path), ing.hot)

    def test_the_log_of_a_session_a_live_pane_is_bound_to_stays_hot(self):
        path, records = self.start("-work-a", A)
        self.ing.scan()
        self.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, fact_id, conflict, valid_from) "
                          "VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', 1, 0, ?)", (A, time.time()))
        age(path, 3 * self.settings.hot_window_seconds)
        self.ing.scan()
        self.assertIn(str(path), self.ing.hot)
        grow(path, records[10:14])
        self.assertEqual(self.ing.scan_hot().changed, 1, "an idle agent that answers is found on the next pass, not the next sweep")
        age(path, 3 * self.settings.hot_window_seconds)
        self.ing.scan_hot()
        self.assertIn(str(path), self.ing.hot, "while the pane is bound it is not dropped for being quiet")

    def test_a_session_that_just_did_something_has_its_log_looked_at_at_once(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        path, records = self.start("-work-a", A)
        self.assertFalse(ing.heat_session(A), "before the first sweep nothing is known: the sweep is about to look at everything")
        self.assertEqual(ing.sweep_requests, [])
        ing.scan()
        age(path, 3 * self.settings.hot_window_seconds)
        ing.scan()
        self.assertNotIn(str(path), ing.hot)
        self.assertTrue(ing.heat_session(A))
        self.assertIn(str(path), ing.hot)
        grow(path, records[10:14])
        self.assertEqual(ing.scan_hot().changed, 1)

    def test_a_session_the_store_has_not_seen_asks_for_sweeps_until_its_log_is_found(self):
        clock = [1000.0]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        self.start("-work-a", A)
        ing.scan()
        self.assertFalse(ing.heat_session(B))
        self.assertEqual(len(ing.sweep_requests), len(ingest.UNSEEN_DELAYS), "the process writes its record before its first log line, and the line can be seconds behind")
        self.assertTrue(ing.sweep_wanted(), "now")
        self.assertFalse(ing.sweep_wanted(), "taken once")
        clock[0] += 0.6
        self.assertTrue(ing.sweep_wanted(), "and after half a second")
        clock[0] += 20.0
        self.assertTrue(ing.sweep_wanted())
        ing.heat_session(C)
        ing.heat_session(synth.sid(24))
        self.assertEqual(len(ing.unseen), 3, "each session asked about once, however often its record is written")

    def test_a_log_that_appears_late_is_found_by_a_later_request_and_the_requests_stop(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        self.start("-work-a", A)
        ing.scan()
        ing.heat_session(B)
        clock[0] += 0.6
        ing.scan()            # the sweep for now and the one at 0.5 s found nothing: the line has not been written
        self.assertIn(B, ing.unseen)
        self.assertTrue(ing.sweep_requests, "the later requests stand")
        self.start("-work-b", B)   # the first line lands, three seconds after the record
        clock[0] += 2.5
        self.assertTrue(ing.sweep_wanted())
        found = ing.scan()
        self.assertEqual(found.new, 1)
        self.assertNotIn(B, ing.unseen)
        self.assertEqual(ing.sweep_requests, [], "found: no more sweeps on its account")

    def test_a_session_that_never_gets_a_log_is_given_up_after_twenty_seconds(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        self.start("-work-a", A)
        ing.scan()
        ing.heat_session(B)
        clock[0] += 21.0
        ing.scan()
        self.assertEqual((ing.unseen, ing.sweep_requests), ({}, []))

    def test_a_sweep_answers_the_requests_made_before_it_began(self):
        clock = [1000.0]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        self.start("-work-a", A)
        ing.scan()
        ing.heat_session(B)
        self.assertEqual(len(ing.sweep_requests), len(ingest.UNSEEN_DELAYS))
        clock[0] += 0.1
        ing.scan()
        self.assertEqual(ing.sweep_requests, [1000.5, 1001.5, 1003.5, 1007.5, 1015.5], "the request for now is answered; the later ones stand, B has no log yet")

    def test_a_heated_quiet_log_is_not_dropped_by_a_pass_before_its_write_lands(self):
        """The pid record is polled before the turn's first line is written (Claude writes the record when a turn starts)."""
        path, records = self.start("-work-a", A)
        self.ing.scan()
        age(path, 3 * self.settings.hot_window_seconds)
        self.ing.scan()
        self.assertNotIn(str(path), self.ing.hot)
        self.assertTrue(self.ing.heat_session(A))
        self.ing.scan_hot()          # the tick that polled the record runs its hot pass before the line is written
        self.assertIn(str(path), self.ing.hot, "heated: kept for the hot window whether or not it was written")
        grow(path, records[10:14])   # the line lands a moment later
        self.assertEqual(self.ing.scan_hot().changed, 1)

    def test_a_heated_log_goes_quiet_again_after_the_hot_window(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        path, _ = self.start("-work-a", A)
        ing.scan()
        age(path, 3 * self.settings.hot_window_seconds)
        ing.scan()
        ing.heat_session(A)
        clock[0] += self.settings.hot_window_seconds + 1
        ing.scan_hot()
        self.assertNotIn(str(path), ing.hot)

    def test_hot_passes_and_sweeps_in_any_mix_leave_the_store_as_one_full_scan_does(self):
        pa, ra = self.start("-work-a", A, turns=4)
        pb, rb = self.start("-work-b", B, turns=4)
        mixed = self.ing
        mixed.scan()
        grow(pa, ra[10:13])
        mixed.scan_hot()
        grow(pb, rb[10:12])
        mixed.scan_hot()
        pc = synth.codex_path(self.home, synth.sid(25))
        synth.write_jsonl(pc, synth.codex_conversation(synth.sid(25)))
        mixed.scan_hot()
        mixed.scan()
        grow(pa, ra[13:])
        grow(pb, rb[12:])
        mixed.scan_hot()
        age(pb, 3 * self.settings.hot_window_seconds)
        mixed.scan()
        grow(pb, [synth.c_say("one more", synth.T0 + 500)])
        mixed.scan()
        mixed.scan_hot()
        fresh_conn, fresh = self.fresh()
        fresh.scan()
        self.assertEqual(dump(self.conn), dump(fresh_conn))
        for table in ("events", "turns", "sessions", "sources"):
            self.assertEqual(self.one(f"SELECT COUNT(*) FROM {table}"), fresh_conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0], table)

    def test_a_replaced_log_is_a_new_generation_whichever_pass_finds_it(self):
        path, records = self.start("-work-a", A)
        self.ing.scan()
        synth.write_jsonl(path, [synth.c_user("a different log at the same path", synth.T0), synth.c_say("yes", synth.T0 + 1)])
        os.utime(path, None)
        found = self.ing.scan_hot()
        self.assertEqual((found.changed, found.replaced), (1, 1))
        self.assertEqual(self.one("SELECT MAX(generation) FROM sources"), 2)

    def test_a_log_that_vanishes_leaves_the_hot_set_and_the_sweep_records_it(self):
        path, _ = self.start("-work-a", A)
        self.ing.scan()
        path.rename(path.with_suffix(".moved"))
        found = self.ing.scan_hot()
        self.assertEqual(found.changed, 0)
        self.assertNotIn(str(path), self.ing.hot)
        self.assertEqual(self.ing.scan().gone, 1)

    def test_the_lag_of_a_hot_change_counts_from_the_hot_pass_before_it(self):
        path, records = self.start("-work-a", A)
        self.ing.scan()
        self.ing.scan_hot()
        time.sleep(0.05)
        grow(path, records[10:12])
        found = self.ing.scan_hot()
        self.assertEqual(len(found.lag), 1)
        self.assertLess(found.lag[0], 1.0, "a log that is looked at every pass cannot have waited long")
        age(path, 3 * self.settings.hot_window_seconds)
        self.ing.scan()
        grow(path, records[12:14])
        waited = self.ing.scan()
        self.assertEqual(len(waited.lag), 1)
        self.assertGreaterEqual(self.ing.prev_scan_started, 0)

    def test_a_forgotten_session_is_not_taken_back_by_a_hot_pass(self):
        path, records = self.start("-work-a", A)
        self.ing.scan()
        before = self.one("SELECT COUNT(*) FROM events")
        from rstore import forget
        forget.forget(self.conn, A)
        grow(path, records[10:14])
        self.ing.scan_hot()
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM sessions WHERE session_id = ?", A), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE session_id = ?", A), 0)
        self.assertGreater(before, 0)


class CodexWatch(StoreCase):
    """Codex writes no pid record, so a new rollout is noticed by its day folder moving."""

    def test_a_new_codex_rollout_asks_for_a_sweep_and_a_quiet_hot_pass_does_not(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        synth.write_jsonl(synth.codex_path(self.home, synth.sid(31)), synth.codex_conversation(synth.sid(31)))
        ing.scan()
        ing.scan_hot()
        clock[0] += 1
        ing.scan_hot()
        self.assertEqual(ing.sweep_requests, [], "nothing moved")
        synth.write_jsonl(synth.codex_path(self.home, synth.sid(32)), synth.codex_conversation(synth.sid(32)))
        clock[0] += 1
        ing.scan_hot()
        self.assertEqual(ing.sweep_wanted(), True, "a new rollout changed the day folder")
        self.assertEqual(ing.scan().new, 1)

    def test_a_new_day_is_noticed_through_its_month_folder(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        synth.write_jsonl(synth.codex_path(self.home, synth.sid(33), day="2026/11/06"), synth.codex_conversation(synth.sid(33)))
        ing.scan()
        ing.scan_hot()
        synth.write_jsonl(synth.codex_path(self.home, synth.sid(34), day="2026/11/07"), synth.codex_conversation(synth.sid(34)))
        clock[0] += 1
        ing.scan_hot()
        self.assertTrue(ing.sweep_wanted())

    def test_a_home_with_no_codex_costs_nothing_and_asks_for_nothing(self):
        clock = [time.time()]
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=1))
        ing.scan()
        for _ in range(3):
            clock[0] += 1
            ing.scan_hot()
        self.assertEqual(ing.sweep_requests, [])


class Heartbeat(StoreCase):
    def test_a_hot_pass_leaves_the_sweeps_file_count_and_scan_time_alone(self):
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=2))
        swept = self.ing.scan()
        self.ing.heartbeat(swept)
        first = self.rows("SELECT files, scan_ms FROM ingest_heartbeat")[0]
        self.assertEqual(first["files"], 1)
        self.ing.heartbeat(self.ing.scan_hot())
        again = self.rows("SELECT files, scan_ms, changed FROM ingest_heartbeat")[0]
        self.assertEqual((again["files"], again["scan_ms"]), (first["files"], first["scan_ms"]))
        self.assertEqual(again["changed"], 0)


if __name__ == "__main__":
    unittest.main()
