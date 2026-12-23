"""The long-running ingest: one process, one writer, the loop every other piece hangs on.

The loop wakes as often as the faster of `hot_scan_seconds` (default 0.25) and `identity_poll_seconds` (default 0.5) needs, and does the cheap work when it is due:
  1. every `identity_poll_seconds`, watch ~/.claude*/sessions/ for pid records (identity.poll_pid_records), an identity event source that needs no Herdr call: a
     /clear relinks within about half a second. A record written by a live process also says its session just did something, so that
     session's log is looked at on this tick (ingest.Ingester.heat_session);
  2. ingest what changed: a stat of the logs that are being written on every tick (`scan_hot`, ingest lag p95 about a quarter of a second), and a
     sweep of every log every `sweep_seconds` (`scan`, which finds new, replaced and deleted logs); and write the heartbeat row (so a reader
     can say "as of");
  3. take the Herdr subscription's events and read the panes they name (identity.on_item / process_dirty);
  4. every `reconcile_seconds` (default 60), read the whole Herdr inventory again (a reconcile read: events are hints, never the truth)
     and infer links; every few minutes, audit the store's bindings against the send check (sendrec.audit);
  5. after changes, a rate-limited parity pass over the sessions that changed (parity.run, trigger `change`);
  6. the capture sources (README, "Capture: more per agent turn"): every `outcome_poll_seconds` (default 60) Firstmate's records read for outcome
     labels, and a few milliseconds a tick of the logs the ingest passed before a capture source existed. A capture source that fails is counted
     and never stops the loop.
  7. open asks (README, "Open asks in the store"), only while `asks_enabled` is on (it is off by default: landing this code runs none of it, and `settings --set asks_enabled=true`
     turns it on without a restart): the conversations a scan changed are derived again (asks.refresh; one conversation at most every `asks_min_interval_s`, a failed one retried),
     the marks the clients dropped in `marks-spool/` are applied, and `open-asks.json` is written when what it says changed (and at least every 10 seconds, so a reader can tell a
     live daemon from a dead one). With `glance_file` set, the asks parity job runs every `ask_parity_seconds`. None of it stops the loop when it fails. The Node API's own asks
     (the lite pages and the phone's) move to the derived rows only with `asks_serve` on as well (`meta.asks_stamp`), and each change of them is counted in `meta.asks_version`.

Restart-on-landing: the process notes a stamp of its own code and the builder's rules at start. When a landing changes either, it
finishes the tick, writes `stopped`, and exits 0; launchd's KeepAlive starts the new code. Restart-on-crash is the same KeepAlive.
A killed process is safe: a file is one transaction (ingest.py), and the next start records `crash_recovered`.

Never sends anything to a pane. Never writes outside the store's folder.
"""

from __future__ import annotations

import hashlib
import signal
import sqlite3
import threading
import time
from pathlib import Path

from . import asks, asks_parity, builder, capture, config, db, herdr, identity, hooks, ingest, instructions, marks, outcomes, parity, rusage, sendrec, telemetry, toolio, upgrade

HERE = Path(__file__).resolve().parent
BUSY_TICKS = 20  # ticks in a row that may find the store locked by another writer before the run gives up (each waits a second, after the 30 s busy timeout)


def code_stamp() -> str:
    """A fingerprint of the code this process runs: the store's modules and the builder files whose rules decide a turn."""
    digest = hashlib.sha1()
    for path in sorted([*HERE.glob("*.py"), *HERE.glob("parts/*.py"), *(builder.PROTOTYPE / name for name in ("build_prototype.py", "tool_steps.py", "typed_asks.py", "typed_lines.py", "build_questionnaire.py"))]):
        try:
            info = path.stat()
        except OSError:
            continue
        digest.update(f"{path.name}:{info.st_size}:{info.st_mtime_ns}".encode())
    return digest.hexdigest()[:16]


class Daemon:
    def __init__(self, where: config.Paths, settings: config.Settings, home_dir: Path, *, client=None, clock=time.time, sleep=time.sleep,
                 proc_start=identity.process_start, alive=identity.pid_alive, codex_resolver=None, subscribe: bool = True,
                 change_parity_seconds: float = 600.0, audit_seconds: float = 300.0, off_loop: bool = False, read_deadline: float = 30.0):
        """<off_loop> reads Herdr on a thread of its own (`reader_store.py run` does): the loop never waits for it, so an unreachable Herdr cannot hold up the logs.
        Without it each read runs on the loop's own thread, in order, which is what a test wants."""
        self.where, self.settings, self.home_dir, self.clock, self.sleep = where, settings, Path(home_dir), clock, sleep
        self.conn = db.connect(where.db)
        with db.transaction(self.conn):   # rows an ingest of an older version stored after the upgrade (see upgrade.repair_late_rows)
            upgrade.repair_late_rows(self.conn)
        self.client = client or herdr.HerdrClient()
        self.ing = ingest.Ingester(self.conn, settings, home_dir, clock=clock)
        self.ing.peer_budget_s = 5.0   # a first pull is read over several sweeps, so the live logs are not held up
        self.ing.hash_budget_s = 2.0   # a store filled before the logs were hashed catches up over several sweeps, for the same reason
        self.ident = identity.Identity(self.conn, self.client, home_dir, clock=clock, proc_start=proc_start, folders_ttl=settings.claude_homes_cache_seconds,
                                       alive=identity.CachedAlive(alive, settings.alive_cache_seconds) if settings.alive_cache_seconds > 0 else alive)
        self.outcomes = outcomes.Outcomes(self.conn, settings, home_dir, clock=clock)
        self.feed = herdr.Feed(self.client) if subscribe else None
        self.reader = herdr.InventoryReader(self.client, proc_start=proc_start, alive=self.ident.alive, deadline=read_deadline, inline=not off_loop, clock=clock)
        self.identity_read_at: float | None = None  # when a read of Herdr last got an answer (a stall shows as this standing still while the heartbeat moves)
        self.codex_resolver = codex_resolver
        self.window = rusage.Window(self.conn, "ingest", 300.0, clock)
        self.stamp = code_stamp()
        self.last_reconcile = 0.0
        self.last_deep = 0.0      # the last read that asked about every pane
        self.last_scan = 0.0      # the last sweep
        self.last_hot = 0.0       # the last pass of either kind
        self.last_beat = 0.0
        self.last_pid_poll = 0.0
        self.last_audit = 0.0
        self.last_parity = 0.0
        self.last_outcomes = 0.0
        self.backfill_idle_until = 0.0
        self.last_purge = 0.0
        self.last_follow = 0.0
        self.ask_dirty: set[str] = set()   # sessions a scan changed whose conversations are derived again (when asks are on)
        self.ask_last: dict[str, float] = {}   # when each session's conversation was last derived: a busy one is not derived on every scan
        self.ask_retry: dict[str, tuple[float, int]] = {}   # a conversation that failed: (when to try again, how many tries)
        self.asks_sweeper = None
        self.feed_writer = None
        self.marks_watcher = None
        self.asks_on = False
        self.last_feed = 0.0
        self.last_typed_check = 0.0
        self.last_ask_parity = 0.0
        self.last_asks_upkeep = 0.0
        self.last_asks_follow = 0.0
        self.bound_sessions: set[str] = set()   # the sessions a live pane was bound to when the asks last looked: a binding is how a restart in a pane joins its conversation
        self.apply_asks_settings()
        self.file_otel = self.otel_in_file()
        self.receiver: telemetry.Receiver | None = None
        self.receiver_retry_at = 0.0
        self.otel_watcher = telemetry.SpoolWatcher(self.conn, where.otel_spool, "otel", telemetry.ingest_spool, clock)
        self.hook_watcher = capture.SpoolWatcher(self.conn, where.hook_spool, "hooks", hooks.ingest_spool, clock)
        self.change_parity_seconds, self.audit_seconds = change_parity_seconds, audit_seconds
        self.changed_sessions: set[str] = set()
        self.stop_flag = threading.Event()
        self.ticks = 0

    # ---------------------------------------------------------------------------------------------------------------- tick

    def tick(self) -> dict:
        now = self.clock()
        stats: dict = {}
        if now - self.last_pid_poll >= self.settings.identity_poll_seconds:
            self.last_pid_poll = now
            stats["pid_records"] = self.ident.poll_pid_records()
            for session_id in self.ident.pid_records.take_touched():
                self.ing.heat_session(session_id)  # a live process just wrote its record: this session's log is looked at on this tick
        result = None
        if now - self.last_scan >= self.settings.sweep_seconds or self.ing.sweep_wanted():
            result = self.ing.scan()
            self.last_scan = self.last_hot = now
        elif now - self.last_hot >= self.settings.hot_scan_seconds:
            result = self.ing.scan_hot()
            self.last_hot = now
        if result is not None:
            self.changed_sessions |= result.sessions
            if self.asks_on:
                self.ask_dirty |= result.sessions   # the sessions a scan (a sweep or a hot pass) changed: their conversations are derived again (when the asks are on)
            if result.changed or result.kind == "sweep" or now - self.last_beat >= self.settings.heartbeat_seconds:
                self.ing.heartbeat(result, detail=self.beat_detail())
                self.last_beat = now
            stats.update(files=result.files, changed=result.changed, errors=len(result.errors))
        if self.feed is not None:
            for item in self.feed.drain():
                self.ident.on_item(item, defer=True)
        self.herdr_step(now, stats)
        if now - self.last_outcomes >= self.settings.outcome_poll_seconds:
            self.last_outcomes = now
            stats["outcomes"] = self.capture("outcomes", self.outcomes.poll)
        if self.settings.capture_backfill_ms_per_tick > 0 and now >= self.backfill_idle_until:
            # Logs the ingest read before a capture source existed: a little each tick, newest first, never more than the budget. When there
            # is nothing left, look again in ten minutes (a log read from its first byte is marked done as it is ingested).
            result = self.capture("instructions_backfill", instructions.backfill, self.conn, self.settings,
                                  budget_s=self.settings.capture_backfill_ms_per_tick / 1000.0, clock=self.clock)
            stats["backfill"] = result
            if self.settings.capture_toolio_backfill and not result.get("sources"):
                result = self.capture("toolio_backfill", toolio.backfill, self.conn, self.settings,
                                      budget_s=self.settings.capture_backfill_ms_per_tick / 1000.0, clock=self.clock)
                stats["backfill_toolio"] = result
            if not result.get("sources"):
                self.backfill_idle_until = now + 600.0
        if now - self.last_follow >= self.settings.reconcile_seconds:
            self.last_follow = now
            self.follow_otel_setting()
        if self.settings.otel_port:
            if self.receiver is None and now >= self.receiver_retry_at:
                self.start_receiver(now)
            stats["telemetry"] = self.capture("telemetry", self.otel_watcher.tick)
        hook_stats = self.capture("hooks", self.hook_watcher.tick)  # a stat of the hook spool folder; nothing while the hook is not installed
        if hook_stats is not None:
            stats["hooks"] = hook_stats
        if now - self.last_purge >= 3600.0:
            self.last_purge = now
            stats["purge"] = self.capture("purge", capture.purge, self.conn, self.settings, now,
                                          spools=[("otel", self.where.otel_spool), ("hooks", self.where.hook_spool)])
        if self.changed_sessions and now - self.last_parity >= self.change_parity_seconds:
            ids = sorted(self.changed_sessions)[:25]
            self.changed_sessions -= set(ids)
            stats["parity_run"] = parity.run(self.conn, trigger="change", session_ids=ids, clock=self.clock)
            self.last_parity = now
        self.asks_tick(now, stats)
        self.window.tick()
        self.ticks += 1
        return stats

    # ------------------------------------------------------------------------------------------------------------------ Herdr

    def beat_detail(self) -> dict:
        """What the heartbeat says about Herdr besides "the loop is alive": when a read of it last got an answer, and how long the one that is running has been
        going. `reader_store.py status` turns them into ages."""
        busy = self.reader.busy_for()
        return {"identity_read_at": self.identity_read_at, "herdr_read_busy_s": round(busy, 1) if busy is not None else None}

    def known_foreground(self) -> set:
        return {(row[0], row[1]) for row in self.conn.execute("SELECT herdr_session, pane_id FROM panes WHERE closed_at IS NULL AND fg_pid IS NOT NULL")}

    def stored_panes(self) -> dict:
        """(Herdr session, pane id) -> (the fields `pane list` reports, as the store holds them; the recorded foreground pid), for the panes a light read may leave alone."""
        return {(row["herdr_session"], row["pane_id"]): (identity.stored_fingerprint(row), row["fg_pid"])
                for row in self.conn.execute("SELECT * FROM panes WHERE closed_at IS NULL AND fg_pid IS NOT NULL")}

    def next_read(self, now: float):
        """The next read of Herdr to make, as (kind, request), or None. A session whose event stream lost events comes first, then the panes events named,
        then the periodic whole read, then the audit."""
        if self.ident.lost:
            return "reconcile", {"only": self.ident.lost.pop(), "known_foreground": self.known_foreground(), "stored": self.stored_panes()}
        if self.ident.dirty:
            dirty, self.ident.dirty = self.ident.dirty, set()
            panes: dict[str, set] = {}
            for name, pane_id in dirty:
                panes.setdefault(name, set()).add(pane_id)
            return "dirty", {"panes": panes, "dirty": dirty}
        if now - self.last_reconcile >= self.settings.reconcile_seconds:
            self.last_reconcile = now
            deep = now - self.last_deep >= self.settings.deep_reconcile_seconds
            if deep:
                self.last_deep = now
            return "reconcile", {"only": None, "known_foreground": self.known_foreground(), "stored": self.stored_panes(), "deep": deep}
        if now - self.last_audit >= self.audit_seconds:
            self.last_audit = now
            return "audit", {"panes": [(row["herdr_session"], row["pane_id"]) for row in sendrec.audit_targets(self.conn)]}
        return None

    def herdr_step(self, now: float, stats: dict) -> None:
        """Apply the read that finished, and start the next one. On a thread of its own (`off_loop`) a read that is still running costs this tick nothing, and
        one read is started per tick. Inline, every read that is due is made and applied now, in order (a reconcile, then the audit that checks its bindings)."""
        for _ in range(4 if self.reader.inline else 1):
            ready = self.reader.take()
            if ready is None and not self.reader.busy:
                request = self.next_read(now)
                if request is None:
                    break
                if self.reader.start(*request):
                    ready = self.reader.take()  # only a read made inline is there already
                else:
                    self.requeue(*request)  # a read finished between the checks above and the start: its answer is waiting; this request must not be lost
                    break
            if ready is None:
                break
            self.apply_read(ready, stats)

    def requeue(self, kind: str, request: dict) -> None:
        """Put back a request `next_read` took out of its queues but the reader refused (an answer was still waiting): it is due again on the next tick."""
        if kind == "dirty":
            self.ident.dirty |= request["dirty"]
        elif kind == "reconcile" and request.get("only"):
            self.ident.lost.add(request["only"])
        elif kind == "reconcile":
            self.last_reconcile = 0.0
            if request.get("deep"):
                self.last_deep = 0.0
        else:
            self.last_audit = 0.0

    def apply_read(self, inventory: herdr.Inventory, stats: dict) -> None:
        client = herdr.InventoryClient(inventory)
        if inventory.answered and inventory.kind != "audit":
            self.identity_read_at = inventory.finished
        if inventory.kind == "reconcile":
            only = inventory.request.get("only")
            if only is None and inventory.reached and self.feed is not None:
                self.feed.sync(inventory.sessions)
            stats["reconcile"] = self.ident.reconcile(only=only, client=client, starts=inventory.starts)
            if only is None:
                self.ident.infer_links()
        elif inventory.kind == "dirty":
            stats["dirty"] = self.ident.process_dirty(client=client, dirty=inventory.request["dirty"], starts=inventory.starts)
        else:
            stats["audit"] = sendrec.audit(self.conn, client, self.ident, self.codex_resolver, self.clock)

    ASKS_SETTINGS = ("asks_enabled", "asks_feed", "asks_serve", "asks_window_days", "asks_sweep_ms_per_tick", "asks_min_interval_s", "typed_asks", "typed_prose_off", "typed_main_home",
                     "glance_file", "ask_parity_seconds")

    def apply_asks_settings(self) -> None:
        """Bring the asks work to what the settings say now: off (nothing runs, no feed file, the Node API keeps its old rule), or on (the sweep, the feed, the marks). Idempotent."""
        settings = self.settings
        asks.configure(typed=settings.typed_asks, prose_off=settings.typed_prose_off if settings.typed_prose_off else None, main_home=settings.typed_main_home)
        if not settings.asks_enabled:
            self.asks_on = False
            self.asks_sweeper = self.feed_writer = self.marks_watcher = None
            self.ask_dirty.clear()
            self.ask_retry.clear()
            for path in (self.where.open_asks, *self.where.root.glob(f".{self.where.open_asks.name}.*.partial")):
                try:
                    path.unlink()   # a feed left behind (by an earlier on period, at a start or at the switch) would hold ask lines nobody refreshes: Conn reads a file that is gone as a daemon that is not running
                except OSError:
                    pass
            self.write_asks_stamp()
            return
        if not self.asks_on:
            self.asks_on = True
            self.bound_sessions = set()
            self.asks_sweeper = asks.Sweeper(self.conn, settings.asks_window_days, self.clock) if settings.asks_sweep_ms_per_tick > 0 else None
            self.marks_watcher = marks.SpoolWatcher(self.conn, self.where.marks_spool, self.clock)
            for path in self.where.root.glob(f".{self.where.open_asks.name}.*.partial"):
                try:
                    path.unlink()   # a daemon killed between the write and the rename leaves its partial file, which holds ask lines
                except OSError:
                    pass
        self.feed_writer = asks.FeedWriter(self.where.open_asks) if settings.asks_feed else None
        self.write_asks_stamp()

    def write_asks_stamp(self) -> None:
        """The Node API (the lite pages and the phone's) answers its asks from the derived rows only while `meta.asks_stamp` names the code that runs now (a rollback to older code
        overwrites `daemon_code_stamp`): written while the asks are derived and `asks_serve` is on, removed otherwise. `asks_serve` is its own switch, so the pages move to the
        derived asks together with Conn's flag and not at the first derivation (the third check of the branch, SF1); the feed Conn reads does not wait for it."""
        with db.transaction(self.conn):
            if self.asks_on and self.settings.asks_serve:
                self.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('asks_stamp', ?)", (self.stamp,))
            else:
                self.conn.execute("DELETE FROM meta WHERE key = 'asks_stamp'")

    def follow_asks_setting(self) -> bool:
        """The asks settings follow the store's settings file within one reconcile period, with no restart (as the receiver follows `otel_port`): `settings --set asks_enabled=true`
        turns the work on, `false` turns it off. A file that cannot be read or holds a bad value changes nothing."""
        raw = config.read_settings_file(self.where)
        if raw is None:
            return False
        try:
            fresh = config.settings_from(raw)
        except (ValueError, TypeError):
            return False
        if all(getattr(fresh, name) == getattr(self.settings, name) for name in self.ASKS_SETTINGS):
            return False
        for name in self.ASKS_SETTINGS:
            setattr(self.settings, name, getattr(fresh, name))
        self.apply_asks_settings()
        return True

    def asks_tick(self, now: float, stats: dict) -> None:
        """Open asks (only with `asks_enabled`): derive what a scan changed, apply the marks clients dropped, write the feed, and (with a glance file named) check parity."""
        if now - self.last_asks_follow >= self.settings.reconcile_seconds:
            self.last_asks_follow = now
            if self.follow_asks_setting():
                stats["asks_settings"] = {"enabled": self.asks_on}
        if not self.asks_on:
            return
        wrote = False
        bound = {row[0] for row in self.conn.execute("SELECT session_id FROM v1_live_bindings WHERE session_id IS NOT NULL")}
        if bound - self.bound_sessions:   # a pane was bound to a session since the last tick (or this is the first): its conversation may be longer than it was derived with
            self.ask_dirty |= bound - self.bound_sessions
        self.bound_sessions = bound
        self.ask_dirty |= {sid for sid, (at, _tries) in self.ask_retry.items() if at <= now}   # a conversation that failed is tried again when its time comes
        gap = self.settings.asks_min_interval_s
        due = sorted(sid for sid in self.ask_dirty if now - self.ask_last.get(sid, 0.0) >= gap)   # the rest wait for their turn: a busy conversation is derived every `gap` seconds, not every scan
        if due:
            self.ask_dirty.difference_update(due)
            for sid in due:
                self.ask_last[sid] = now
            result = self.capture("asks", asks.refresh, self.conn, due, clock=self.clock, budget_s=asks.TICK_BUDGET_S)
            stats["asks"] = result
            failed = {sid for sid, _name in result["errors"]} if isinstance(result, dict) and "errors" in result else set(due)   # a call that failed as a whole (`capture` answers {"error": ...}) is tried again too
            left = set(result.get("left") or ()) if isinstance(result, dict) else set()   # the budget ran out before these: they are due again on the next tick
            self.ask_dirty |= left
            for sid in left:
                self.ask_last.pop(sid, None)
            for sid in due:
                if sid in left:
                    continue
                if sid in failed:
                    tries = self.ask_retry.get(sid, (0.0, 0))[1] + 1
                    if tries <= 5:
                        self.ask_retry[sid] = (now + 10.0 * tries, tries)
                    else:
                        self.ask_retry.pop(sid, None)   # five tries: it is counted (capture_error/asks_derive) and left until its log changes again
                else:
                    self.ask_retry.pop(sid, None)
            wrote = True
        applied = self.capture("marks", self.marks_watcher.tick)
        if applied:
            stats["marks"] = applied
            wrote = wrote or bool(applied.get("applied"))
        if self.asks_sweeper is not None and not self.asks_sweeper.done:
            stats["asks_sweep"] = self.capture("asks_sweep", self.asks_sweeper.step, self.settings.asks_sweep_ms_per_tick / 1000.0)
            wrote = True
        if now - self.last_typed_check >= asks.TYPED_RECHECK_S:   # the typed overlay reads files: a conversation that carries a record is derived again from time to time (only while it is on)
            self.last_typed_check = now
            if asks.typed_settings().render:
                typed = [row[0] for row in self.conn.execute("SELECT conv_id FROM ask_state WHERE typed = 1")]
                if typed:
                    stats["asks_typed"] = self.capture("asks_typed", asks.refresh, self.conn, typed, clock=self.clock)
                    wrote = True
        if now - self.last_asks_upkeep >= 3600.0:   # an hour: what is out of the window and not live, and the parity runs past their keep
            self.last_asks_upkeep = now
            stats["asks_upkeep"] = self.capture("asks_upkeep", asks.prune, self.conn, now, self.settings.asks_window_days)
            self.ask_last = {sid: at for sid, at in self.ask_last.items() if now - at < 3600.0}
        if self.feed_writer is not None and (wrote or now - self.last_feed >= 1.0):
            self.last_feed = now
            if self.capture("asks_feed", self.feed_writer.tick, self.conn, now) is True:
                stats["asks_feed"] = True
        glance = self.settings.glance_file
        if glance and now - self.last_ask_parity >= self.settings.ask_parity_seconds:
            self.last_ask_parity = now
            run_id = self.capture("ask_parity", asks_parity.run, self.conn, Path(glance).expanduser(), trigger="timer", clock=self.clock)
            if isinstance(run_id, int):
                stats["ask_parity_run"] = run_id

    def otel_in_file(self) -> tuple | None:
        """(otel_port, otel_host) as the store's settings file says now. None when the file is missing, cannot be read, is not a JSON object (a hand edit cut
        short) or holds a value that is not allowed: `load_settings` would give the defaults (port 0, off) for those, and the receiver would close on a typo.
        A JSON object that leaves the port out says the default, 0."""
        raw = config.read_settings_file(self.where)
        if raw is None:
            return None
        try:
            fresh = config.settings_from(raw)
        except (ValueError, TypeError):
            return None
        return fresh.otel_port, fresh.otel_host

    def follow_otel_setting(self) -> bool:
        """The receiver follows the store's own settings file: `settings --set otel_port=N` opens it, `otel_port=0` closes it and another number moves it, within
        one reconcile period and with no restart. It reacts to a change of what the file says, so the settings the daemon was started with are not undone by a
        file that never held them. A file that cannot be read or holds a bad value changes nothing."""
        seen = self.otel_in_file()
        if seen is None or seen == self.file_otel:
            return False
        self.file_otel = seen
        if self.receiver is not None:
            self.receiver.stop()
            self.receiver = None
        self.settings.otel_port, self.settings.otel_host = seen
        self.receiver_retry_at = 0.0
        return True

    def start_receiver(self, now: float) -> None:
        """Open the OTLP endpoint on a thread. A port that is taken is counted and tried again in five minutes; it never stops the daemon."""
        try:
            self.receiver = telemetry.Receiver(telemetry.Spool(self.where.otel_spool, self.clock), self.settings.otel_port, self.settings.otel_host,
                                               self.settings.otel_max_body_bytes, clock=self.clock).start()
        except OSError as error:
            self.receiver = None
            self.receiver_retry_at = now + 300.0
            try:
                with db.transaction(self.conn):
                    db.bump(self.conn, "capture_error", f"otel_receiver:{type(error).__name__}", now=now)
            except Exception:  # noqa: BLE001
                pass

    def capture(self, name: str, step, *args, **kwargs):
        """One capture source's work for this tick. A failure there is counted (`capture_error/<name>:<error>`) and never stops the loop: the
        ingest of the logs and the identity of the panes must keep running whatever a capture source finds."""
        try:
            return step(*args, **kwargs)
        except Exception as error:  # noqa: BLE001 - any failure of an optional source: count it, keep ingesting
            if self.conn.in_transaction:
                self.conn.execute("ROLLBACK")
            try:
                with db.transaction(self.conn):
                    db.bump(self.conn, "capture_error", f"{name}:{type(error).__name__}", now=self.clock())
            except Exception:  # noqa: BLE001
                pass
            return {"error": type(error).__name__}

    # ------------------------------------------------------------------------------------------------------------------ run

    def start(self) -> None:
        self.ing.recover_after_crash()
        self.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('daemon_code_stamp', ?)", (self.stamp,))
        self.capture("asks_reconcile", asks.reconcile, self.conn)   # what an older build's forget left behind in the open-asks tables (it knew none of them)
        if self.asks_on:
            self.write_asks_stamp()
        self.ing.heartbeat(None, status="starting")

    def stop(self) -> None:
        self.stop_flag.set()

    def note_busy(self) -> None:
        """Count a tick that found the store locked (`counters`, name `daemon`, key `store_busy`); never lets the count itself stop the loop."""
        try:
            with db.transaction(self.conn):
                db.bump(self.conn, "daemon", "store_busy", now=self.clock())
        except Exception:  # noqa: BLE001
            pass

    def code_changed(self) -> bool:
        return code_stamp() != self.stamp

    def run(self) -> int:
        """Tick until stopped or the code changes. Returns 0: launchd's KeepAlive starts it again either way."""
        self.start()
        for name in (signal.SIGTERM, signal.SIGINT):
            try:
                signal.signal(name, lambda *_: self.stop())
            except ValueError:
                pass  # not the main thread (a test)
        busy_ticks = 0
        failure: str | None = None
        try:
            while not self.stop_flag.is_set():
                try:
                    self.tick()
                    busy_ticks = 0
                except sqlite3.OperationalError as error:
                    # Another writer held the store's write lock for the whole 30 s busy timeout (2026-12-06T07:53Z: the daemon died of it on `BEGIN IMMEDIATE`).
                    # A tick is safe to do again (a file is one transaction), so wait and try again; only a lock that stays for BUSY_TICKS ticks ends the run.
                    if "locked" not in str(error) and "busy" not in str(error) or busy_ticks >= BUSY_TICKS:
                        raise
                    busy_ticks += 1
                    self.note_busy()
                    self.stop_flag.wait(1.0)
                    continue
                if self.ticks % 240 == 0 and self.code_changed():  # a tick is a quarter of a second: about once a minute
                    break
                self.stop_flag.wait(min(self.settings.identity_poll_seconds, self.settings.hot_scan_seconds))  # the loop wakes as often as the faster of its two jobs needs
        except BaseException as error:
            failure = type(error).__name__
            raise
        finally:
            if self.feed is not None:
                self.feed.stop()
            if self.receiver is not None:
                self.receiver.stop()
            try:
                self.window.tick(force=True)  # the partial window is a sample too: a short run still reports its CPU
                # An exception that ends the run is not a clean stop: the heartbeat says `failed` and names it, so the next start records a crash (with this heartbeat's
                # time as the moment the daemon was last up) and `gaps` calls the stretch a crash.
                self.ing.heartbeat(None, status="failed" if failure else "stopped", detail={"error": failure} if failure else None)
            except Exception:  # noqa: BLE001 - a store that is locked or gone cannot take the last words; the exception that ended the run is the one to see
                if failure is None:
                    raise
            self.conn.close()
        return 0
