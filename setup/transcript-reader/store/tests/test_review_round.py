"""The findings of the contrarian review of the S1-close branch (S1 to S10), each as a test that fails without its fix.

S1 pacing of long turns, S2 the heated log kept hot (also in test_hot_ingest), S3 new sub-agent, Copilot and Pi logs found at once, S4 the identity read age needs a pane to be
read, S5 a run that an exception ended is a crash, S6 the LaunchAgent's start waits for the lock and backs off, S8 the shared `kill -0` cache, S9 a request is never lost to a
read that finishes at the wrong moment.
"""

from __future__ import annotations

import os
import sys
import threading
import time
import unittest
from pathlib import Path

from base import StoreCase
from lab import Lab
import synth
from rstore import cli, config, daemon, db, herdr, identity, ingest, rusage

A, B, C = synth.sid(81), synth.sid(82), synth.sid(83)


def grow(path, records) -> None:
    synth.append_jsonl(path, records)
    os.utime(path, None)


def tool_loop(count: int, size: int = 4000, base: float = synth.T0) -> list:
    """One long agent turn: a prompt, then <count> tool calls with <size>-character results and no new prompt."""
    records = [synth.c_user("run the long job", base)]
    for n in range(count):
        records += [synth.c_tool("Bash", {"command": f"echo step {n}"}, base + n, f"call-{n}"), synth.c_result(f"call-{n}", "x" * size, base + n + 0.5)]
    return records


class LongTurns(StoreCase):
    """A log with a long current turn is taken on every hot pass that finds it changed. A guard that held it back for even 0.5 s cost two loop ticks (a tick is 0.25 s of sleep and
    about 25 ms of work, so the next tick to reach 0.5 s is the second) and the store's lag p95 rose from 0.44 s to 0.55 s in a busy hour of real writes, for no CPU saved on real data."""

    TICK = 0.271   # the loop's measured mean tick on the real fleet: 0.25 s of sleep and about 21 ms of work

    def long_log(self, clock):
        ing = ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])
        self.path = synth.claude_path(self.home, A, project="-work-a")
        self.records = tool_loop(340)
        synth.write_jsonl(self.path, self.records[:660])
        ing.scan()
        self.assertGreater(self.path.stat().st_size, 1_000_000, "the current turn is over a megabyte")
        return ing

    def test_a_reply_written_just_after_a_take_is_taken_by_the_next_tick(self):
        clock = [time.time()]
        ing = self.long_log(clock)
        clock[0] += self.TICK
        ing.scan_hot()
        grow(self.path, self.records[660:664])
        clock[0] += 0.01
        written = clock[0]
        grow(self.path, [synth.c_say("Done: the job finished, here is what changed.", synth.T0 + 400)])
        clock[0] += self.TICK
        found = ing.scan_hot()
        self.assertEqual(found.sessions, {A}, "taken on the very next tick, not two ticks later")
        self.assertLessEqual(clock[0] - written, 0.3)

    def test_the_lag_the_store_records_is_the_time_the_write_waited(self):
        clock = [time.time()]
        ing = self.long_log(clock)
        clock[0] += self.TICK
        ing.scan_hot()
        clock[0] += 0.01
        grow(self.path, [synth.c_say("Done.", synth.T0 + 400)])
        os.utime(self.path, (clock[0], clock[0]))
        clock[0] += self.TICK
        found = ing.scan_hot()
        self.assertEqual(len(found.lag), 1)
        self.assertAlmostEqual(found.lag[0], self.TICK, delta=0.05)

    def test_every_hot_pass_takes_a_long_log_that_changed(self):
        clock = [time.time()]
        ing = self.long_log(clock)
        taken = []
        for upto in (664, 668, 672, 676):
            grow(self.path, self.records[upto - 4:upto])
            clock[0] += 0.25
            taken.append(bool(ing.scan_hot().sessions))
        self.assertEqual(taken, [True, True, True, True])

    def test_the_store_ends_where_one_full_scan_ends(self):
        clock = [time.time()]
        ing = self.long_log(clock)
        for upto in (664, 670, 676, 682):
            grow(self.path, self.records[upto - 6:upto])
            clock[0] += 0.3
            ing.scan_hot()
        fresh_conn, fresh = self.fresh()
        fresh.scan()
        from base import dump
        self.assertEqual(dump(self.conn), dump(fresh_conn))


class NewLogsAreFoundAtOnce(StoreCase):
    def pass_at(self, ing, clock, seconds=1.1):
        clock[0] += seconds
        ing.scan_hot()

    def setup_ing(self):
        clock = [time.time()]
        return clock, ingest.Ingester(self.conn, self.settings, self.home, clock=lambda: clock[0])

    def test_a_new_subagent_log_of_a_hot_session_is_found_when_its_folder_moves(self):
        clock, ing = self.setup_ing()
        main = synth.claude_path(self.home, A)
        synth.write_jsonl(main, synth.claude_conversation(n_turns=3)[:8])
        (main.parent / A / "subagents").mkdir(parents=True)
        ing.scan()
        self.pass_at(ing, clock)
        self.assertEqual(ing.sweep_requests, [])
        synth.write_jsonl(main.parent / A / "subagents" / "agent-a1b2c3.jsonl", synth.claude_conversation(n_turns=1))
        self.pass_at(ing, clock)
        self.assertTrue(ing.sweep_wanted(), "the sub-agent folder moved: a sweep is asked for")
        self.assertEqual(ing.scan().new, 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources WHERE kind = 'subagent'"), 1)

    def test_the_first_sub_agent_of_a_session_is_found_through_its_project_folder(self):
        clock, ing = self.setup_ing()
        main = synth.claude_path(self.home, A)
        synth.write_jsonl(main, synth.claude_conversation(n_turns=3)[:8])
        ing.scan()
        self.pass_at(ing, clock)
        sub = main.parent / A / "subagents" / "agent-d4e5f6.jsonl"
        sub.parent.mkdir(parents=True)
        synth.write_jsonl(sub, synth.claude_conversation(n_turns=1))
        self.pass_at(ing, clock)
        self.assertTrue(ing.sweep_wanted())

    def test_the_first_sub_agent_of_a_session_whose_folder_already_holds_tool_results_is_found(self):
        """On this machine 368 session folders hold `tool-results/` and 43 of the 65 that hold `subagents/` made it more than a second after the session folder: the project
        folder does not move, and `subagents/` was not there to be stat'ed. A folder that appears is a move."""
        clock, ing = self.setup_ing()
        main = synth.claude_path(self.home, A)
        synth.write_jsonl(main, synth.claude_conversation(n_turns=3)[:8])
        results = main.parent / A / "tool-results"
        results.mkdir(parents=True)
        (results / "toolu_01.txt").write_text("a large tool result", encoding="utf-8")
        ing.scan()
        self.pass_at(ing, clock)
        self.assertEqual(ing.sweep_requests, [])
        sub = main.parent / A / "subagents" / "agent-0a1b2c.jsonl"
        sub.parent.mkdir()
        synth.write_jsonl(sub, synth.claude_conversation(n_turns=1))
        self.pass_at(ing, clock)
        self.assertTrue(ing.sweep_wanted(), "the `subagents` folder appeared: a sweep is asked for")
        self.assertEqual(ing.scan().new, 1)

    def test_a_watched_folder_that_is_not_there_yet_is_not_a_move_until_it_appears(self):
        clock, ing = self.setup_ing()
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=1))
        ing.scan()
        for _ in range(3):
            self.pass_at(ing, clock)
        self.assertEqual(ing.sweep_requests, [], "a `subagents` folder that stays absent asks for nothing")

    def test_a_session_whose_log_is_forgotten_or_skipped_asks_for_no_sweeps(self):
        """None is live today (0 of 68 live pid records), but each turn start of such a session would arm six sweeps after the give-up."""
        clock, ing = self.setup_ing()
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=1))
        synth.write_jsonl(synth.claude_path(self.home, B, project="-work-b"), synth.claude_conversation(n_turns=1))
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES (?, ?)", (B, 999.0))
        ing.scan()
        self.assertFalse(ing.heat_session(B))
        self.assertEqual((ing.sweep_requests, ing.unseen), ([], {}))
        self.conn.execute("UPDATE sources SET state = 'skipped' WHERE session_id = ?", (A,))
        ing.heat_session(A)
        self.assertEqual(ing.sweep_requests, [])

    def test_a_folder_move_asks_for_sweeps_even_while_an_unseen_sessions_later_sweeps_are_queued(self):
        clock, ing = self.setup_ing()
        main = synth.claude_path(self.home, A)
        synth.write_jsonl(main, synth.claude_conversation(n_turns=1))
        ing.scan()
        ing.scan_hot()
        ing.heat_session(B)   # queues sweeps up to 15.5 s ahead
        ing.sweep_requests = [clock[0] + 15.5]
        clock[0] += 1.1
        synth.write_jsonl(synth.claude_path(self.home, C), synth.claude_conversation(n_turns=1))   # a new session in the project folder of the hot log
        ing.scan_hot()
        self.assertTrue(any(at <= clock[0] + 0.01 for at in ing.sweep_requests), "the move asks for a sweep now, whatever is queued ahead of it")

    def test_a_new_copilot_session_is_found_when_the_session_folder_moves(self):
        clock, ing = self.setup_ing()
        synth.write_jsonl(synth.copilot_path(self.home, synth.sid(84)), synth.copilot_conversation(synth.sid(84)))
        ing.scan()
        self.pass_at(ing, clock)
        self.assertEqual(ing.sweep_requests, [])
        synth.write_jsonl(synth.copilot_path(self.home, synth.sid(85)), synth.copilot_conversation(synth.sid(85)))
        self.pass_at(ing, clock)
        self.assertTrue(ing.sweep_wanted())
        self.assertEqual(ing.scan().new, 1)

    def test_a_new_pi_log_is_found_when_its_project_folder_moves(self):
        clock, ing = self.setup_ing()
        synth.write_jsonl(synth.pi_path(self.home, synth.sid(86)), synth.pi_conversation(synth.sid(86)))
        ing.scan()
        self.pass_at(ing, clock)
        self.assertEqual(ing.sweep_requests, [])
        synth.write_jsonl(synth.pi_path(self.home, synth.sid(87)), synth.pi_conversation(synth.sid(87)))
        self.pass_at(ing, clock)
        self.assertTrue(ing.sweep_wanted())
        self.assertEqual(ing.scan().new, 1)

    def test_the_folders_are_looked_at_once_a_second_not_on_every_pass(self):
        clock, ing = self.setup_ing()
        synth.write_jsonl(synth.claude_path(self.home, A), synth.claude_conversation(n_turns=1))
        ing.scan()
        ing.scan_hot()
        calls = []
        real = ing.watched_folders
        ing.watched_folders = lambda: (calls.append(1), real())[1]
        for _ in range(8):
            clock[0] += 0.1
            ing.scan_hot()
        self.assertLessEqual(len(calls), 1)


class IdentityReadAge(StoreCase):
    def build(self, client):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, alive_cache_seconds=0.0), self.home, client=client,
                          subscribe=False, change_parity_seconds=1e9, audit_seconds=1e9)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        return d

    def test_a_herdr_that_answers_session_list_but_no_pane_list_does_not_restart_the_age(self):
        class HalfDead:
            def sessions(self):
                return [{"name": "demo", "life": "1", "running": True}]

            def panes(self, name):
                return None

            def tabs(self, name):
                return []

            def process_info(self, name, pane_id):
                return None
        d = self.build(HalfDead())
        d.start()
        d.tick()
        self.assertIsNone(d.identity_read_at, "no pane was read: the age keeps growing")

    def test_a_herdr_with_no_session_running_has_answered_and_one_whose_panes_were_read_has_too(self):
        class Empty:
            def sessions(self):
                return []
        d = self.build(Empty())
        d.start()
        d.tick()
        self.assertIsNotNone(d.identity_read_at, "nothing is running: that is an answer")
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        lab.session("demo")
        lab.pane("demo", "w1:p1", agent="claude", agent_session=A, pid=1001)
        lab.pid_record(1001, A)
        self.addCleanup(self.conn.close)
        e = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0), self.home, client=lab.client(), proc_start=lab.proc_start,
                          alive=lab.alive, subscribe=False, change_parity_seconds=1e9, audit_seconds=1e9)
        self.addCleanup(e.conn.close)
        e.start()
        e.tick()
        self.assertIsNotNone(e.identity_read_at)


class RunThatFailed(StoreCase):
    def test_a_run_that_an_exception_ended_says_failed_and_the_next_start_records_a_crash(self):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0), self.home, subscribe=False)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)

        def tick():
            raise RuntimeError("a bug")
        d.tick = tick
        with self.assertRaises(RuntimeError):
            d.run()
        beat = self.rows("SELECT status, detail FROM ingest_heartbeat")[0]
        self.assertEqual(beat["status"], "failed")
        self.assertIn("RuntimeError", beat["detail"])
        e = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0), self.home, subscribe=False)
        self.addCleanup(e.conn.close)
        e.ing.recover_after_crash()
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'file_event' AND key = 'crash_recovered'"), 1, "an exception exit is a crash, not a clean stop")

    def test_gaps_names_the_stretch_after_a_failed_run_a_crash(self):
        base = 1_790_000_000.0
        self.conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, note) VALUES (?, 'ingest', 1, 1, 300, 'window')", (base,))
        self.conn.execute("INSERT INTO file_events(at, source_id, kind, detail) VALUES (?, NULL, 'crash_recovered', '{\"pid\": 9, \"last_heartbeat\": %s}')" % (base + 330), (base + 700,))
        self.conn.execute("INSERT INTO rusage_samples(at, component, user_s, sys_s, wall_s, note) VALUES (?, 'ingest', 1, 1, 300, 'window')", (base + 700,))
        gap = rusage.gaps(self.conn, base - 10, 5.0, base + 2000)["gaps"][0]
        self.assertEqual((gap["cause"], gap["seconds"]), ("crash", 370.0))


class SupervisedStart(StoreCase):
    def test_the_backoff_doubles_after_each_quick_failure_caps_and_clears_after_a_long_run(self):
        clock = [10_000.0]
        backoff = cli.StartBackoff(self.root / "logs" / "run-backoff.json", lambda: clock[0])
        self.assertEqual(backoff.delay(), 0.0)
        seen = []
        for _ in range(9):
            backoff.ended(1.0, True)
            seen.append(backoff.delay())
        self.assertEqual(seen, [5.0, 10.0, 20.0, 40.0, 80.0, 160.0, 300.0, 300.0, 300.0])
        clock[0] += 100.0
        self.assertEqual(backoff.delay(), 200.0, "what is left of the 300 s")
        clock[0] += 4000.0
        self.assertEqual(backoff.delay(), 0.0, "an hour later nothing is remembered")
        backoff.ended(1.0, True)
        backoff.ended(45.0, False)
        self.assertEqual(backoff.delay(), 0.0, "a run of 30 s or more clears it")
        backoff.ended(2.0, False)
        self.assertEqual(backoff.delay(), 0.0, "a quick clean exit (a landing at the start) is not a failure")

    def test_a_start_that_fails_at_once_waits_before_it_tries_again(self):
        where = config.paths(self.root)
        clock, naps = [1000.0], []
        calls = []

        def make():
            calls.append(1)
            raise RuntimeError("does not import")
        for expected in (0.0, 5.0, 10.0):
            naps.clear()
            with self.assertRaises(RuntimeError):
                cli.run_supervised(where, make, sleep=naps.append, clock=lambda: clock[0], say_line=lambda line: None)
            self.assertEqual(sum(naps), expected, "the wait is what the failures before it ask for")
        self.assertEqual(len(calls), 3)

    def test_an_ingest_that_holds_the_lock_is_waited_for_not_exited_from(self):
        where = config.paths(self.root)
        released, said, naps = threading.Event(), [], []

        class Stub:
            def run(self):
                return 0

        def holder():
            with db.single_writer(where.lock):
                released.wait(10)
        thread = threading.Thread(target=holder, daemon=True)
        thread.start()
        deadline = time.time() + 5
        while time.time() < deadline and not db.holder_of(where.lock).endswith(str(os.getpid())):
            time.sleep(0.01)

        def sleep(seconds):
            naps.append(seconds)
            if len(naps) == 3:
                released.set()
                thread.join(5)
        code = cli.run_supervised(where, Stub, sleep=sleep, say_line=said.append)
        self.assertEqual(code, 0, "it took over as soon as the lock was free")
        self.assertGreaterEqual(len(naps), 3)
        self.assertEqual(len([line for line in said if "holds" in line]), 1, "one line in the log, not one per wait")


class ImportFailure(unittest.TestCase):
    """A landing that does not import: the backoff must work before `rstore.cli` is imported (launchd would otherwise start it again every 10 s for ever)."""

    tree: Path
    stores: list

    @classmethod
    def setUpClass(cls):
        import shutil
        import tempfile
        cls.tree = Path(tempfile.mkdtemp(prefix="rstore-broken-"))   # one small copy of the code (Python files only) for the class; the temporary folder is the system's to clear
        only_python = shutil.ignore_patterns("tests", "__pycache__", "*.sqlite*", "*.md", "*.js", "*.html", "*.json", "*.sql", "*.patch", "*.css", "*.txt", "*.pyc")
        shutil.copytree(cli.STORE, cls.tree / "store", ignore=only_python)
        shutil.copytree(cli.STORE.parent / "prototype", cls.tree / "prototype", ignore=only_python)  # the builder the package imports
        with open(cls.tree / "store" / "rstore" / "ingest.py", "a", encoding="utf-8") as handle:
            handle.write("\nthis is not python (\n")

    def store(self) -> Path:
        import tempfile
        return Path(tempfile.mkdtemp(prefix="rstore-store-"))

    def start(self, store, *args):
        import subprocess
        env = {**os.environ, "CONN_READER_STORE_DIR": str(store), "RSTORE_BACKOFF_CAP_S": "0.3", "HOME": str(store)}
        return subprocess.run([sys.executable, str(self.tree / "store" / "reader_store.py"), *args], capture_output=True, text=True, env=env, timeout=60)

    def test_run_wait_counts_the_failure_waits_and_exits_with_the_error(self):
        import json
        store = self.store()
        for expected in (1, 2, 3):
            done = self.start(store, "run", "--wait")
            self.assertEqual(done.returncode, 1)
            self.assertIn("SyntaxError", done.stderr)
            self.assertIn("waiting", done.stderr)
            self.assertEqual(json.loads((store / "logs" / "run-backoff.json").read_text())["quick"], expected, "the failure was recorded though nothing in the package imported")

    def test_another_command_is_not_slowed_or_recorded(self):
        store = self.store()
        done = self.start(store, "status")
        self.assertEqual(done.returncode, 1)
        self.assertFalse((store / "logs" / "run-backoff.json").exists(), "a person at a terminal gets the traceback and nothing is kept")

    def test_the_delay_is_what_the_failures_in_a_row_ask_for(self):
        import contextlib
        import io
        from rstore import backoff
        naps, clock = [], [5000.0]
        env = {"CONN_READER_STORE_DIR": str(self.store())}
        with contextlib.redirect_stderr(io.StringIO()):
            for expected in (5.0, 10.0, 20.0):
                backoff.failed_import(["run", "--wait"], RuntimeError("x"), sleep=naps.append, clock=lambda: clock[0], env=env)
                self.assertEqual(naps[-1], expected)
            naps.clear()
            backoff.failed_import(["run"], RuntimeError("x"), sleep=naps.append, clock=lambda: clock[0], env=env)
        self.assertEqual(naps, [], "without --wait it is left alone")


class SharedAliveCache(unittest.TestCase):
    def test_two_threads_sharing_one_cache_cannot_break_its_prune(self):
        ticks = [0.0]

        def clock():
            ticks[0] += 61.0
            return ticks[0]
        alive = identity.CachedAlive(check=lambda pid: True, ttl=1e12, clock=clock)
        errors: list = []
        old = sys.getswitchinterval()
        sys.setswitchinterval(1e-6)
        self.addCleanup(sys.setswitchinterval, old)

        def hammer(base):
            try:
                for n in range(20000):
                    alive(base + n)
            except RuntimeError as error:
                errors.append(str(error))
        threads = [threading.Thread(target=hammer, args=(k * 1_000_000,)) for k in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(errors, [], f"{len(errors)} RuntimeError(s): {errors[:1]}")


class RequestsAreNotLost(StoreCase):
    def test_a_read_that_finishes_between_take_and_busy_does_not_drop_the_next_request(self):
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        lab.session("demo")
        lab.pane("demo", "w1:p1", agent="claude", agent_session=A, pid=1001)
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], reconcile_seconds=1e9, capture_backfill_ms_per_tick=0.0, alive_cache_seconds=0.0), self.home,
                          client=lab.client(), proc_start=lab.proc_start, alive=lab.alive, subscribe=False, change_parity_seconds=1e9, audit_seconds=1e9, off_loop=True)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        d.last_reconcile = d.last_audit = time.time()
        finished = herdr.Inventory(kind="audit", request={"panes": []}, started=time.time(), finished=time.time(), sessions=[])
        real_take, state = d.reader.take, {"n": 0}

        def take():
            state["n"] += 1
            if state["n"] == 1:
                with d.reader.lock:   # the read thread ends right after this call returned None
                    d.reader.done, d.reader.thread = finished, None
                return None
            return real_take()
        d.reader.take = take
        d.ident.dirty.add(("demo", "w1:p1"))
        d.herdr_step(time.time(), {})
        self.assertEqual(d.ident.dirty, {("demo", "w1:p1")}, "the request was put back, not lost")
        d.reader.take = real_take
        for _ in range(3):
            d.herdr_step(time.time(), {})
        deadline = time.time() + 30
        while time.time() < deadline and not self.one("SELECT COUNT(*) FROM panes WHERE pane_id = 'w1:p1'"):
            d.herdr_step(time.time(), {})
            time.sleep(0.02)
        self.assertEqual(d.ident.dirty, set())
        self.assertEqual(self.one("SELECT COUNT(*) FROM panes WHERE pane_id = 'w1:p1'"), 1, "the next steps read the pane the request named")

    def test_every_kind_of_request_can_be_put_back(self):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0), self.home, subscribe=False)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        d.requeue("dirty", {"dirty": {("demo", "w1:p1")}})
        self.assertEqual(d.ident.dirty, {("demo", "w1:p1")})
        d.requeue("reconcile", {"only": "demo"})
        self.assertEqual(d.ident.lost, {"demo"})
        d.last_reconcile = d.last_deep = d.last_audit = 99.0
        d.requeue("reconcile", {"only": None, "deep": True})
        self.assertEqual((d.last_reconcile, d.last_deep), (0.0, 0.0))
        d.requeue("audit", {"panes": []})
        self.assertEqual(d.last_audit, 0.0)


if __name__ == "__main__":
    unittest.main()
