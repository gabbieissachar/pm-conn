"""Herdr is read off the ingest loop: a Herdr whose socket hangs must not stall the logs, and what the read brings back must be applied the way the loop's own
read would have applied it.

Herdr is asked by running its command line (`herdr session list --json`, `pane list`, `pane process-info`), and a command line that cannot reach its socket
waits for its whole timeout, once per call. Before this change the loop made those calls itself (`Daemon.tick`), so one hung socket held every tick, and the
logs with it, for the timeout times the number of calls.
"""

from __future__ import annotations

import json
import os
import stat
import threading
import time
import unittest

from base import StoreCase
from lab import Lab
import synth
from rstore import cli, config, daemon, db, herdr, identity

A, B, C = synth.sid(41), synth.sid(42), synth.sid(43)


def settings(**kwargs) -> config.Settings:
    values = dict(firstmate_homes=[], hot_scan_seconds=0.05, sweep_seconds=0.2, identity_poll_seconds=0.05, reconcile_seconds=0.2, capture_backfill_ms_per_tick=0.0,
                  alive_cache_seconds=0.0)
    values.update(kwargs)
    return config.Settings(**values)


class HungSocket(StoreCase):
    """A Herdr command line that never answers (what an unreachable socket looks like to the store)."""

    def setUp(self):
        super().setUp()
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        hang = self.lab.dir / "hung-herdr"
        hang.write_text("#!/bin/sh\nexec sleep 30\n", encoding="utf-8")
        hang.chmod(hang.stat().st_mode | stat.S_IXUSR)
        self.hung = herdr.HerdrClient(bin=str(hang), timeout=1.5)
        self.path = synth.claude_path(self.home, A)
        self.records = synth.claude_conversation(n_turns=5)
        synth.write_jsonl(self.path, self.records[:10])

    def build(self, off_loop: bool, **kwargs):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), settings(**kwargs), self.home, client=self.hung, proc_start=self.lab.proc_start, alive=self.lab.alive, subscribe=False,
                          off_loop=off_loop, change_parity_seconds=1e9, audit_seconds=1e9, read_deadline=20.0)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        return d

    def wait_for(self, check, seconds: float = 40.0) -> float:
        started = time.time()
        while time.time() - started < seconds:
            if check():
                return time.time() - started
            time.sleep(0.005)
        self.fail("what the test waited for did not happen")

    def test_a_hung_socket_does_not_stall_the_logs_when_herdr_is_read_off_the_loop(self):
        d = self.build(off_loop=True)
        runner = threading.Thread(target=d.run, daemon=True)
        runner.start()
        self.wait_for(lambda: self.one("SELECT COUNT(*) FROM turns") >= 2)
        self.wait_for(lambda: d.reader.busy_for() is not None)
        turns = self.one("SELECT COUNT(*) FROM turns")
        synth.append_jsonl(self.path, self.records[10:14])
        os.utime(self.path, None)
        waited = self.wait_for(lambda: self.one("SELECT COUNT(*) FROM turns") > turns)
        self.assertLess(waited, 1.0, "the new reply reached the store while Herdr was still hung")
        self.assertIsNotNone(d.reader.busy_for(), "and the read of Herdr was still going")
        heartbeat = lambda: self.rows("SELECT * FROM ingest_heartbeat")[0]
        # The age is given to a tenth of a second, so a heartbeat written just as the read began says 0.0: wait for a later one.
        self.wait_for(lambda: (cli.identity_read_of(heartbeat(), time.time())["herdr_read_busy_s"] or 0) > 0)
        beat = heartbeat()
        self.assertEqual(beat["status"], "ok")
        shown = cli.identity_read_of(beat, time.time())
        self.assertIsNone(shown["identity_read_age_s"], "no read of Herdr has got an answer in this run, and the heartbeat says so")
        d.stop()
        runner.join(10)
        self.assertFalse(runner.is_alive())

    def test_the_same_hung_socket_stalls_every_tick_when_the_loop_reads_herdr_itself(self):
        d = self.build(off_loop=False)
        d.start()
        began = time.time()
        d.tick()
        self.assertGreaterEqual(time.time() - began, 1.4, "the loop waited out the hung call: the behaviour this change removes")
        self.assertEqual(self.one("SELECT COUNT(*) FROM turns"), 2, "the logs were ingested first, then the tick stopped to wait for Herdr")
        synth.append_jsonl(self.path, self.records[10:14])
        os.utime(self.path, None)
        began = time.time()
        d.tick()
        self.assertGreaterEqual(time.time() - began, 1.4, "and the next one waited too")
        d.conn.close()

    def test_the_identity_read_age_follows_a_herdr_that_answers_and_one_that_stops_answering(self):
        self.lab.session("demo")
        self.lab.pane("demo", "w1:p1", agent="claude", agent_session=A, pid=1001)
        self.lab.pid_record(1001, A)
        d = self.build(off_loop=True)
        d.reader.client = self.lab.client()
        d.ident.client = d.reader.client
        runner = threading.Thread(target=d.run, daemon=True)
        runner.start()
        self.wait_for(lambda: d.identity_read_at is not None)
        self.wait_for(lambda: self.one("SELECT session_id FROM v1_live_bindings") == A)
        self.wait_for(lambda: json.loads(self.rows("SELECT detail FROM ingest_heartbeat")[0]["detail"] or "{}").get("identity_read_at"))
        shown = cli.identity_read_of(self.rows("SELECT * FROM ingest_heartbeat")[0], time.time())
        self.assertLess(shown["identity_read_age_s"], 5)
        swapped = time.time()
        d.reader.client = self.hung  # Herdr stops answering
        # A read that began before the swap may still finish and be applied: wait for one that began after it (so every read made with the working client was applied
        # before it started), then take the time of the last answer.
        self.wait_for(lambda: d.reader.started_at > swapped and (d.reader.busy_for() or 0) > 0.3)
        stalled_since = d.identity_read_at
        time.sleep(0.5)
        self.assertEqual(d.identity_read_at, stalled_since, "no answer, so the time of the last one does not move")
        later = cli.identity_read_of(self.rows("SELECT * FROM ingest_heartbeat")[0], time.time())
        self.assertGreaterEqual(later["identity_read_age_s"], shown["identity_read_age_s"])
        self.assertEqual(self.one("SELECT session_id FROM v1_live_bindings"), A, "a Herdr that cannot be asked unbinds nothing")
        d.stop()
        runner.join(10)


class SlowHerdr(StoreCase):
    def setUp(self):
        super().setUp()
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        for sid in (A, B, C):
            synth.write_jsonl(synth.claude_path(self.home, sid), synth.claude_conversation(n_turns=1))
        self.ing.scan()

    def world(self):
        self.lab.session("demo")
        for n, sid in enumerate((A, B, C)):
            self.lab.pane("demo", f"w1:p{n + 1}", agent="claude", agent_session=sid, pid=1001 + n)
            self.lab.pid_record(1001 + n, sid)
        return identity.Identity(self.conn, self.lab.client(), self.home, proc_start=self.lab.proc_start, alive=self.lab.alive)

    def bindings(self, conn=None):
        return [tuple(r) for r in (conn or self.conn).execute("SELECT herdr_session, pane_id, session_id, source FROM bindings WHERE valid_to IS NULL ORDER BY pane_id")]

    def read(self, ident, kind="reconcile", **request):
        reader = herdr.InventoryReader(self.lab.client(), proc_start=self.lab.proc_start, inline=True)
        request.setdefault("known_foreground", set())
        reader.start(kind, request)
        return reader.take()

    def test_applying_an_inventory_leaves_the_store_as_reading_inline_does(self):
        direct = self.world()
        direct.reconcile()
        expected = self.bindings()
        twin_conn, _ = self.fresh()
        twin = identity.Identity(twin_conn, self.lab.client(), self.home, proc_start=self.lab.proc_start, alive=self.lab.alive)
        inventory = self.read(twin)
        self.assertTrue(inventory.reached and inventory.complete)
        self.assertEqual(sorted(inventory.starts), [1001, 1002, 1003], "the process start times were read with it, so the loop runs no `ps`")
        stats = twin.reconcile(client=herdr.InventoryClient(inventory), starts=inventory.starts)
        self.assertEqual((stats["panes"], stats["unreadable"]), (3, 0))
        self.assertEqual(self.bindings(twin_conn), expected)
        self.assertEqual([r["fg_pid"] for r in twin_conn.execute("SELECT fg_pid FROM panes ORDER BY pane_id")], [1001, 1002, 1003])

    def test_no_ps_call_is_made_on_the_loop_while_an_inventory_is_applied(self):
        ident = self.world()
        asked: list[int] = []
        ident.proc_start = lambda pid: asked.append(pid) or self.lab.proc_start(pid)
        inventory = self.read(ident)
        ident.reconcile(client=herdr.InventoryClient(inventory), starts=inventory.starts)
        self.assertEqual(asked, [], "every start time came with the inventory")
        self.assertEqual(len(self.bindings()), 3)

    def test_an_inventory_that_ran_out_of_time_unbinds_nothing(self):
        ident = self.world()
        ident.reconcile()
        before = self.bindings()
        self.assertEqual(len(before), 3)
        clock = [1000.0]
        client = self.lab.client()
        real = client.call
        client.call = lambda *argv: (clock.__setitem__(0, clock[0] + 0.12), real(*argv))[1]  # every call takes 0.12 s of the reader's clock
        reader = herdr.InventoryReader(client, proc_start=self.lab.proc_start, deadline=0.4, inline=True, clock=lambda: clock[0])
        reader.start("reconcile", {"known_foreground": {("demo", "w1:p1"), ("demo", "w1:p2"), ("demo", "w1:p3")}})
        inventory = reader.take()
        self.assertFalse(inventory.complete)
        self.assertEqual(len(inventory.info), 1, "sessions, panes and tabs took 0.36 s, one process-info made it 0.48 s, past the 0.4 s it was given, and it stopped asking")
        stats = ident.reconcile(client=herdr.InventoryClient(inventory), starts=inventory.starts)
        self.assertEqual(self.bindings(), before, "a pane the read did not get to is unknown, not gone")
        self.assertEqual(self.one("SELECT COUNT(*) FROM identity_events WHERE kind IN ('unbind', 'pane_closed')"), 0)
        self.assertEqual((stats["panes"], stats["unreadable"]), (3, 0))

    def test_a_pane_that_became_dirty_after_the_read_was_asked_is_not_closed_by_it(self):
        ident = self.world()
        ident.reconcile()
        inventory = self.read(ident, "dirty", panes={"demo": {"w1:p1"}})
        ident.dirty.add(("demo", "w1:p2"))  # an event that arrived while the read ran
        done = ident.process_dirty(client=herdr.InventoryClient(inventory), dirty={("demo", "w1:p1")}, starts=inventory.starts)
        self.assertEqual(done, 1)
        self.assertEqual(ident.dirty, {("demo", "w1:p2")}, "it waits for the next read")
        self.assertEqual(len(self.bindings()), 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM panes WHERE closed_at IS NOT NULL"), 0)

    def test_events_that_arrive_while_herdr_cannot_be_asked_are_kept(self):
        ident = self.world()
        ident.reconcile()
        dead = herdr.Inventory(kind="dirty", request={}, started=time.time())  # sessions None: Herdr did not answer
        done = ident.process_dirty(client=herdr.InventoryClient(dead), dirty={("demo", "w1:p1"), ("demo", "w1:p2")})
        self.assertEqual(done, 0)
        self.assertEqual(ident.dirty, {("demo", "w1:p1"), ("demo", "w1:p2")})
        self.assertEqual(len(self.bindings()), 3)

    def test_a_lost_stream_is_recorded_at_once_and_read_by_the_loop_next(self):
        ident = self.world()
        ident.reconcile()
        life = self.one("SELECT life FROM herdr_lives")
        reads: list = []
        real = ident.reconcile
        ident.reconcile = lambda *a, **k: reads.append((a, k)) or real(*a, **k)
        ident.on_item(("lost", "demo", life, "disconnect"), defer=True)
        self.assertEqual(reads, [], "nothing was read on the caller's thread")
        self.assertEqual(ident.lost, {"demo"})
        self.assertEqual(self.one("SELECT COUNT(*) FROM identity_events WHERE kind = 'events_lost'"), 1)
        ident.on_item(("lost", "demo", life, "disconnect"))
        self.assertEqual(len(reads), 1, "without defer it reads as it always did")


class LightRead(StoreCase):
    """A light read asks `process-info` only about panes that changed; a deep read asks about all of them."""

    def setUp(self):
        super().setUp()
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        self.lab.session("demo")
        for n, sid in enumerate((A, B, C)):
            synth.write_jsonl(synth.claude_path(self.home, sid), synth.claude_conversation(n_turns=1))
            self.lab.pane("demo", f"w1:p{n + 1}", agent="claude", agent_session=sid, pid=1001 + n, cwd=f"/work/{n}")
            self.lab.pid_record(1001 + n, sid)
        self.ing.scan()
        self.ident = identity.Identity(self.conn, self.lab.client(), self.home, proc_start=self.lab.proc_start, alive=self.lab.alive)
        self.ident.reconcile()
        self.calls: list = []
        client = self.lab.client()
        real = client.call
        client.call = lambda *argv: (self.calls.append(argv), real(*argv))[1]
        self.client = client

    def stored(self):
        return {(r["herdr_session"], r["pane_id"]): (identity.stored_fingerprint(r), r["fg_pid"]) for r in self.conn.execute("SELECT * FROM panes WHERE closed_at IS NULL AND fg_pid IS NOT NULL")}

    def read(self, deep: bool = False):
        reader = herdr.InventoryReader(self.client, proc_start=self.lab.proc_start, alive=self.lab.alive, inline=True)
        self.calls.clear()
        known = {(s, p) for s, p in self.stored()}
        reader.start("reconcile", {"only": None, "known_foreground": known, "stored": self.stored(), "deep": deep})
        return reader.take()

    def process_info_calls(self) -> int:
        return len([c for c in self.calls if "process-info" in c])

    def test_nothing_changed_means_no_process_info_call_at_all(self):
        inventory = self.read()
        self.assertEqual((inventory.unchanged, len(inventory.info), self.process_info_calls()), (3, 0, 0))
        events = self.one("SELECT COUNT(*) FROM identity_events")
        stats = self.ident.reconcile(client=herdr.InventoryClient(inventory), starts=inventory.starts)
        self.assertEqual((stats["panes"], stats["unreadable"]), (3, 0))
        bound = [tuple(r) for r in self.conn.execute("SELECT pane_id, session_id FROM bindings WHERE valid_to IS NULL ORDER BY pane_id")]
        self.assertEqual(bound, [("w1:p1", A), ("w1:p2", B), ("w1:p3", C)], "a pane left unread keeps its binding")
        self.assertEqual(self.one("SELECT COUNT(*) FROM identity_events"), events, "and nothing happened to it that the store would record")
        self.assertEqual(self.one("SELECT COUNT(*) FROM panes WHERE fg_pid IS NOT NULL"), 3)

    def test_a_deep_read_asks_about_every_pane(self):
        inventory = self.read(deep=True)
        self.assertEqual((inventory.unchanged, len(inventory.info), self.process_info_calls()), (0, 3, 3))

    def test_a_pane_that_changed_in_a_way_pane_list_shows_is_read_and_the_others_are_not(self):
        for field, value in (("title", "a new title"), ("cwd", "/somewhere/else"), ("agent_status", "working"), ("agent_session", synth.sid(70)), ("tab_id", "w1:t9")):
            with self.subTest(field):
                pane = self.lab.find("demo", "w1:p2")
                before = pane[field]
                pane[field] = value
                self.lab.save()
                inventory = self.read()
                self.assertEqual((inventory.unchanged, sorted(k[1] for k in inventory.info)), (2, ["w1:p2"]), field)
                pane[field] = before
                self.lab.save()

    def test_a_pane_whose_recorded_process_is_gone_is_read(self):
        self.lab.stop(1002)
        inventory = self.read()
        self.assertEqual(sorted(k[1] for k in inventory.info), ["w1:p2"], "pane list says nothing changed, but the process the store recorded is not alive")

    def test_a_pane_the_store_does_not_know_is_read(self):
        self.lab.pane("demo", "w1:p4", agent="claude", agent_session=synth.sid(71), pid=1010)
        inventory = self.read()
        self.assertEqual(sorted(k[1] for k in inventory.info), ["w1:p4"])
        self.assertEqual(inventory.unchanged, 3)

    def test_a_dirty_read_is_never_light(self):
        reader = herdr.InventoryReader(self.client, proc_start=self.lab.proc_start, alive=self.lab.alive, inline=True)
        reader.start("dirty", {"panes": {"demo": {"w1:p1"}}, "dirty": {("demo", "w1:p1")}, "stored": self.stored()})
        self.assertEqual(sorted(k[1] for k in reader.take().info), ["w1:p1"], "an event named this pane: it is asked about whether or not its fields changed")

    def test_the_whole_read_is_deep_every_deep_reconcile_seconds_and_light_between(self):
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), settings(reconcile_seconds=0.0001, deep_reconcile_seconds=300.0), self.home, client=self.client,
                          proc_start=self.lab.proc_start, alive=self.lab.alive, subscribe=False, change_parity_seconds=1e9, audit_seconds=1e9)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        now = time.time()
        first = d.next_read(now)[1]
        second = d.next_read(now + 1)[1]
        self.assertEqual((first["deep"], second["deep"]), (True, False))
        self.assertTrue(d.next_read(now + 301)[1]["deep"])
        self.assertEqual(set(second["stored"]), {("demo", "w1:p1"), ("demo", "w1:p2"), ("demo", "w1:p3")})


class Orchestration(StoreCase):
    def setUp(self):
        super().setUp()
        self.lab = Lab(self.home)
        self.addCleanup(self.lab.close)
        self.lab.session("demo")
        for n, sid in enumerate((A, B)):
            synth.write_jsonl(synth.claude_path(self.home, sid), synth.claude_conversation(n_turns=1))
            self.lab.pane("demo", f"w1:p{n + 1}", agent="claude", agent_session=sid, pid=1001 + n)
            self.lab.pid_record(1001 + n, sid)
        self.conn.close()

    def build(self, off_loop: bool = False, **kwargs):
        d = daemon.Daemon(config.paths(self.root), settings(**kwargs), self.home, client=self.lab.client(), proc_start=self.lab.proc_start, alive=self.lab.alive,
                          subscribe=False, change_parity_seconds=1e9, audit_seconds=1e9, off_loop=off_loop)
        self.addCleanup(d.conn.close)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        return d

    def test_the_next_read_is_a_lost_stream_first_then_dirty_panes_then_the_periodic_read_then_the_audit(self):
        d = self.build(reconcile_seconds=1e9)
        d.last_reconcile = d.last_audit = 0.0
        d.audit_seconds = 0.0
        d.ident.lost.add("demo")
        d.ident.dirty.add(("demo", "w1:p1"))
        kinds = []
        for _ in range(4):
            request = d.next_read(time.time())
            if request is None:
                break
            kinds.append((request[0], request[1].get("only"), sorted(request[1].get("panes", {}))))
        self.assertEqual(kinds, [("reconcile", "demo", []), ("dirty", None, ["demo"]), ("reconcile", None, []), ("audit", None, [])])
        self.assertEqual(d.ident.dirty, set(), "a pane named in a read is no longer waiting")

    def test_an_inline_tick_does_the_reconcile_and_the_audit_that_checks_it(self):
        d = self.build()
        d.audit_seconds = 0.0
        d.start()
        stats = d.tick()
        self.assertEqual(stats["reconcile"]["panes"], 2)
        self.assertEqual(stats["audit"]["agree"], 2, "the audit ran in the same tick, on the bindings the reconcile had just made")
        self.assertIsNotNone(d.identity_read_at)
        d.conn.close()

    def test_one_read_at_a_time_when_herdr_is_read_off_the_loop(self):
        d = self.build()
        started = []
        d.reader.inline = False
        real = d.reader.start
        d.reader.start = lambda kind, request: (started.append(kind), real(kind, request))[1]
        d.start()
        d.tick()
        d.tick()
        deadline = time.time() + 40
        while time.time() < deadline and d.reader.busy:
            time.sleep(0.01)
        self.assertEqual(started[0], "reconcile")
        self.assertEqual(len([k for k in started if k == "reconcile"]), 1, "a second read was not started on top of the first")
        d.tick()
        self.assertIsNotNone(d.identity_read_at)
        d.conn.close()


if __name__ == "__main__":
    unittest.main()
