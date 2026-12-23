"""The ingest: logs in, one transaction per file, a cursor that can only advance with its rows.

One pass (`Ingester.scan`) lists every log, compares each with what the store holds, and ingests what changed:

  new file        a source row at generation 1, ingested from byte 0
  grown file      the same source, from where it left off; only the tail turn is derived again
  deleted file    the source goes `log_gone` and its session `gone`; every row stays (W1 = archive: the store is now the only copy)
  truncated, or replaced by another file at the same path
                  a new generation of the source; the old generation's rows stay, and the session reads from the new one
  changed rules   (the builder's turn rules changed with the checkout) a log that is still there is derived again from its start
  copy            a log of a session the store already holds under another path (an account switch copies it into another config folder): the rows follow the longer file, the shorter
                  one becomes a copy row (a `skipped` source, reason `copy`) with no rows, and two files that diverge keep their own rows (copies.py). A store that holds two full copies
                  is repaired by the next sweep.

A file is ingested in ONE transaction that writes its rows, its turns and its cursor together. A process killed at any point leaves
the store as it was before that file began, so the next pass does the file again from its old cursor, and counts match a store built
from nothing (validation check 5). Records are never taken twice: an event's (source, byte offset) is unique.

Two kinds of pass (the loop in daemon.py runs both):

  sweep     `scan`: every log is listed, compared with its source row and ingested when it changed. Finds new, replaced and deleted logs.
            Costs a stat of every directory and file (about 40 to 70 ms of CPU for 3,500 logs), so it runs every `sweep_seconds` (30 s).
  hot pass  `scan_hot`: only the logs that are being written, a stat each. Runs every tick (`hot_scan_seconds`, 0.25 s), so a reply reaches
            the store in a quarter of a second or so at a cost the idle machine does not notice. A log is hot while it was written in the last
            `hot_window_seconds`, while a live pane is bound to its session, and from the moment the session's own pid record says it just
            started a turn (`heat_session`). A log that is neither (an old session resumed outside any pane) is found by the next sweep.
            A new log is found by the sweep, or sooner: a live process whose session the store has not seen (`heat_session`) and a folder a new log appears in
            moving (`watch_folders`: Codex day folders, Copilot's and Pi's session folders, a hot Claude log's project and `subagents` folders) each ask for a sweep at once.

The tail turn is derived again, not the whole log: a file's `turn_start_offset` is where its newest turn's first record is, and a pass
reads from there (builder.derive stamps each exchange with the record that began it). Everything before that point is final.
"""

from __future__ import annotations

import hashlib
import json
import os
import signal
import sqlite3
import time
from dataclasses import dataclass, field
from pathlib import Path

from . import adapters, builder, capture, copies, db, instructions, machines, parts, sources, toolio
from .config import Settings
from .fingerprint import HEAD_BYTES, head_hash, read_hash, tail_hash  # noqa: F401  (the store's fingerprints of a log; `HEAD_BYTES` is kept here under its old name)

BATCH = 500
OTHER_MACHINES_READ = "machine != '' AND cursor_offset > 0"   # the rows of `sources` that are a log of another machine that was read, as SQL (`Ingester.elsewhere`)
# After a live process names a session the store has not seen, sweeps are asked for at these delays (seconds) until its log is found or 20 s have passed.
UNSEEN_DELAYS = (0.0, 0.5, 1.5, 3.5, 7.5, 15.5)
UNSEEN_GIVE_UP = 20.0
SYNTHETIC = object()


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


class StepLookup(dict):
    """The tool steps of a pass, found in memory first and then in `tool_calls`: a result that arrives in a later pass than its call
    is bounded and hidden by the same step, so a credential path stays hidden whenever its output turns up."""

    def __init__(self, conn: sqlite3.Connection, source_id: int):
        super().__init__()
        self.conn, self.source_id = conn, source_id
        self.new: dict[str, dict] = {}

    def get(self, key, default=None):
        if key in self:
            return self[key]
        if isinstance(key, str):
            row = self.conn.execute("SELECT step FROM tool_calls WHERE source_id = ? AND tool_use_id = ?", (self.source_id, key)).fetchone()
            if row:
                value = json.loads(row["step"])
                super().__setitem__(key, value)
                return value
        return default

    def __setitem__(self, key, value):
        super().__setitem__(key, value)
        if isinstance(key, str):
            self.new[key] = value


@dataclass
class ScanResult:
    started: float
    finished: float = 0.0
    files: int = 0
    changed: int = 0
    new: int = 0
    replaced: int = 0
    gone: int = 0
    skipped: int = 0
    errors: list = field(default_factory=list)
    lag: list = field(default_factory=list)
    sessions: set = field(default_factory=set)  # the sessions whose log this pass ingested
    kind: str = "sweep"  # sweep | hot


class Ingester:
    def __init__(self, conn: sqlite3.Connection, settings: Settings, home_dir: Path, *, clock=time.time, env: dict | None = None):
        self.conn = conn
        self.settings = settings
        self.home_dir = Path(home_dir)
        self.clock = clock
        self.env = env
        self.peers = machines.peer_dir(conn)          # the pulled logs of other machines, beside this store (`machines.py`)
        self.failed: dict[str, tuple] = {}            # pulled logs that could not be read, by the stat they had: not tried again until it changes
        self.peer_budget_s: float | None = None       # how long one sweep reads them before it leaves the rest to the next one (None: no limit)
        self.hash_budget_s: float | None = None       # how long one sweep hashes logs that were read without it (`fill_read_hashes`; None: no limit)
        self.kill_after_rows = int(os.environ.get("RSTORE_TEST_KILL_AFTER_ROWS", "0") or 0)  # lab only: a crash in the middle of a file
        self._rows_this_run = 0
        self.prev_scan_started: float | None = None  # lag is measured only against a scan that could have seen the change
        self.prev_hot_started: float | None = None   # ... a hot log is looked at every hot pass, any other log only by a sweep
        self.hot: dict[str, sources.SourceDesc] = {}  # the logs being written (see the module docstring), by path
        self.live_paths: set[str] = set()             # logs of sessions a live pane is bound to: hot whether or not they were written lately
        self.descs: dict[str, sources.SourceDesc] = {}  # every log the last sweep found, by path
        self.stamps: dict[str, tuple[int, int, int]] = {}  # (mtime_ns, size, inode) of a hot log as the store has it: a stat that matches needs no query
        self.sweep_requests: list[float] = []         # times a sweep was asked for (a live process started a session the store has not seen)
        self.watch_stamps: dict[str, int] = {}        # mtime_ns of the folders a new log would appear in, as the last look saw them (`watch_folders`)
        self.watch_at = 0.0
        self.last_sweep_request = 0.0
        self.heated_until: dict[str, float] = {}      # a log a live process named stays hot until then, written or not
        self.unseen: dict[str, list[float]] = {}      # sessions a live process named that the store has no log for yet -> the sweeps asked for on their account
        self.dirs = sources.DirCache()  # folder listings, kept until a folder's own time changes
        self.copies_seen: dict[tuple[str, str], tuple] = {}  # the sessions several sources hold rows for, as the last look at them found them (`reconcile_copies`)
        self.sessions_checked = False                 # whether this process has looked at where each session is read from (`reconcile_copies`, once)
        self.recorder = instructions.Recorder(conn, settings.instruction_blob_cap)  # capture option 2: what the log says the model was given
        self.tool_recorder = toolio.Recorder(conn, settings.toolio_item_cap, settings.toolio_retention_days)  # capture option 4: the whole tool arguments and results
        self.disk = instructions.DiskScan(conn, settings, clock)  # capture option 2: the instruction files on disk when a session is first seen

    # ----------------------------------------------------------------------------------------------------------- scanning

    def scan(self) -> ScanResult:
        """A sweep: every log is listed and compared with the store, and what changed is ingested. It also rebuilds the hot set."""
        now = self.clock()
        result = ScanResult(started=now)
        descs = sources.discover(self.home_dir, self.env, self.dirs, self.peers)
        result.files = len(descs)
        known = {row["path"]: row for row in self.conn.execute(
            "SELECT s.* FROM sources s JOIN (SELECT path, MAX(generation) g FROM sources GROUP BY path) m ON m.path = s.path AND m.g = s.generation")}
        forgotten = {row[0] for row in self.conn.execute("SELECT session_id FROM forgotten")}
        policy_stamp = self.policy_stamp()
        policy_changed = self.meta("scope_policy_stamp") != policy_stamp
        seen: set[str] = set()
        mtimes: dict[str, float] = {}
        todo: list[tuple[float, sources.SourceDesc, sqlite3.Row | None, os.stat_result]] = []
        for desc in descs:
            path = desc.path
            seen.add(path)
            try:
                stat = os.lstat(desc.path) if desc.machine else os.stat(desc.path)
            except OSError:
                continue
            mtimes[path] = stat.st_mtime
            try:
                self.consider(desc, stat, known.get(path), forgotten, policy_changed, now, result, todo)
            except Exception as error:  # noqa: BLE001 - a file whose skip cannot even be recorded never stops the pass
                result.errors.append((path, type(error).__name__))
        deferred = self.run(todo, result)
        self.fill_read_hashes()
        self.reconcile_copies(result)
        for path, row in known.items():
            if path not in seen and row["state"] == "active":
                # the row as it is now, not as the sweep began: a log that moved to another folder in this sweep was followed there by its source (copies.adopt), and the source that
                # reads the new path is not the log that went
                current = copies.latest_row(self.conn, path)
                if current is not None and current["source_id"] == row["source_id"] and current["state"] == "active":
                    self.mark_gone(current)
                    result.gone += 1
        if policy_changed:
            with db.transaction(self.conn):
                self.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('scope_policy_stamp', ?)", (policy_stamp,))
        result.finished = self.clock()
        self.prev_scan_started = now
        self.sweep_requests = [at for at in self.sweep_requests if at > now]  # this sweep answers every request made before it began
        if deferred:
            self.sweep_requests.append(now)  # the pulled logs this sweep left: the next one reads on
        self.build_hot({desc.path: desc for desc in descs}, mtimes, known, now)
        self.settle_unseen(now)
        return result

    def consider(self, desc: sources.SourceDesc, stat: os.stat_result, row: sqlite3.Row | None, forgotten: set, policy_changed: bool, now: float,
                 result: ScanResult, todo: list) -> None:
        """Whether one log needs ingesting (it is added to <todo>, newest first when run), and the skip it earns when its session was forgotten."""
        if desc.machine and self.failed.get(desc.path) == (stat.st_mtime_ns, stat.st_size, stat.st_ino):
            return
        if desc.session_id in forgotten or (desc.parent_session_id in forgotten if desc.parent_session_id else False):
            if row is None:
                with db.transaction(self.conn):
                    self.note_skip(desc, stat, "forgotten", now)
                result.skipped += 1
            return
        if desc.machine:
            refused = desc.reject or ("too_large" if stat.st_size > machines.MAX_BYTES else None)
            if refused:
                if row is None:
                    with db.transaction(self.conn):
                        self.note_skip(desc, stat, refused, now)
                    result.skipped += 1
                return
        if row is None:
            todo.append((stat.st_mtime, desc, None, stat))
        elif copies.is_copy(row):
            if (row["mtime_ns"], row["size"], row["inode"]) != (stat.st_mtime_ns, stat.st_size, stat.st_ino):
                todo.append((stat.st_mtime, desc, row, stat))   # a copy that changed is placed again: it may hold more than the log it copies now
        elif row["state"] == "skipped":
            if (row["mtime_ns"], row["size"]) != (stat.st_mtime_ns, stat.st_size) or (policy_changed and row["skip_reason"] != "forgotten"):
                todo.append((stat.st_mtime, desc, row, stat))
        elif (row["mtime_ns"], row["size"], row["inode"], row["state"]) != (stat.st_mtime_ns, stat.st_size, stat.st_ino, "active") \
                or row["rules"] != builder.RULES:
            todo.append((stat.st_mtime, desc, row, stat))

    def run(self, todo: list, result: ScanResult) -> int:
        """Ingest what `consider` collected: newest first, so a live session is current before an old archive is read. This machine's logs go first, so another machine's log is
        always judged against them (`ingest`), and then the other machines' sessions before their sub-agents. Returns how many pulled logs were left for the next sweep."""
        started, deferred = self.clock(), 0
        for _, desc, row, stat in sorted(todo, key=lambda item: (bool(item[1].machine), bool(item[1].machine) and item[1].kind == "subagent", -item[0])):
            if desc.machine and self.peer_budget_s is not None and self.clock() - started > self.peer_budget_s:
                if row is not None and row["state"] == "skipped" and not copies.is_copy(row):
                    with db.transaction(self.conn):
                        self.conn.execute("UPDATE sources SET mtime_ns = NULL WHERE source_id = ?", (row["source_id"],))
                deferred += 1
                continue
            # when this log was last looked at by a pass that could have seen the change: a hot log by a hot pass or a sweep, any other log by a sweep only
            looked = [at for at in ((self.prev_hot_started if desc.path in self.hot else None), self.prev_scan_started) if at is not None]
            reference = max(looked) if looked else None
            try:
                outcome = self.ingest(desc, row, stat)
            except Exception as error:  # noqa: BLE001 - one unreadable file never stops the pass, whatever is wrong in it
                result.errors.append((desc.path, type(error).__name__))
                if desc.machine and not isinstance(error, sqlite3.OperationalError):   # (a busy store is tried again)
                    self.failed[desc.path] = (stat.st_mtime_ns, stat.st_size, stat.st_ino)
                with db.transaction(self.conn):
                    db.bump(self.conn, "file_event", "unreadable", now=self.clock())
                continue
            result.changed += 1
            result.new += outcome == "new"
            result.replaced += outcome == "replaced"
            result.skipped += outcome == "skipped"
            result.sessions.add(desc.session_id)
            self.stamps[desc.path] = (stat.st_mtime_ns, stat.st_size, stat.st_ino)
            self.descs.setdefault(desc.path, desc)
            if outcome != "skipped" and not desc.machine:
                self.hot[desc.path] = desc  # a log that just changed is being written
            if reference is not None and not desc.machine:
                # The time since the file last changed or since we last looked, whichever is later: how long a change waited for us.
                # The first scan of a run is the backlog (files untouched for days), which is not lag.
                result.lag.append(max(0.0, self.clock() - max(stat.st_mtime, reference)))
        return deferred

    def fill_read_hashes(self) -> None:
        """Hash what was read of this machine's Claude logs that have no hash of all of it (read before the store kept one), newest first, while their files still hold it.
        Without the hash, a longer pulled copy of a log that is deleted later could not be proved to be its continuation (`copies.proven`)."""
        started = self.clock()
        for row in self.conn.execute("SELECT * FROM sources WHERE machine = '' AND harness = 'claude' AND state = 'active' AND cursor_offset > 0 "
                                     "AND CAST(COALESCE(read_hash, '') AS INTEGER) != cursor_offset ORDER BY last_change DESC").fetchall():
            if self.hash_budget_s is not None and self.clock() - started > self.hash_budget_s:
                return
            value = read_hash(row["path"], row["cursor_offset"]) if copies.holds(row) else None
            if value:
                with db.transaction(self.conn):
                    self.conn.execute("UPDATE sources SET read_hash = ? WHERE source_id = ?", (value, row["source_id"]))

    # ---------------------------------------------------------------------------------------------------------- the hot set

    def build_hot(self, descs: dict[str, sources.SourceDesc], mtimes: dict[str, float], known: dict, now: float) -> None:
        """After a sweep: the logs written within `hot_window_seconds`, and the logs of the sessions a live pane is bound to."""
        window = self.settings.hot_window_seconds
        self.descs = descs
        hot = {path: descs[path] for path, mtime in mtimes.items() if now - mtime <= window and not descs[path].machine}  # a pulled log is written by a copy: a sweep is enough
        self.heated_until = {path: until for path, until in self.heated_until.items() if until > now}
        hot.update({path: descs[path] for path in self.heated_until if path in descs})  # named by a live process lately: hot whether or not it was written
        live: set[str] = set()
        for row in self.conn.execute("SELECT DISTINCT s.path FROM sources s JOIN bindings b ON b.session_id = s.session_id "
                                     f"WHERE b.valid_to IS NULL AND s.machine = '' AND (s.state = 'active' OR (s.{copies.COPY}))"):
            if row[0] in descs:
                live.add(row[0])
                hot[row[0]] = descs[row[0]]
        self.live_paths = live
        self.hot = hot
        self.stamps = {path: stamp for path, stamp in self.stamps.items() if path in hot}  # what ingests of this sweep just recorded stays
        for path in hot:
            row = known.get(path)
            if path not in self.stamps and row is not None and row["mtime_ns"] is not None and (
                    (row["state"] == "active" and row["rules"] == builder.RULES) or copies.is_copy(row)):
                self.stamps[path] = (row["mtime_ns"], row["size"], row["inode"])

    def watched_folders(self) -> list[str]:
        """The folders a new log appears in: the newest Codex day folder and its parents (a new rollout moves its day folder, a new day its month folder); Copilot's session
        folder and Pi's session folders (a new session is a new entry there); and, for each hot Claude log, its project folder (a new session in the project) and its
        `subagents` folder (a new sub-agent log)."""
        home = str(self.home_dir)
        folder, found = os.path.join(home, ".codex", "sessions"), []
        for _ in range(4):
            found.append(folder)
            names = sorted(self.dirs.listing(folder)[1])
            if not names:
                break
            folder = os.path.join(folder, names[-1])
        found.append(os.path.join(home, ".copilot", "session-state"))
        pi = os.path.join(home, ".pi", "agent", "sessions")
        found.append(pi)
        found.extend(os.path.join(pi, name) for name in self.dirs.listing(pi)[1])
        for path, desc in self.hot.items():
            if desc.harness == "claude" and desc.kind == "session":
                project = os.path.dirname(path)
                found.append(project)
                found.append(os.path.join(project, desc.session_id, "subagents"))
        return list(dict.fromkeys(found))

    def watch_folders(self, now: float) -> None:
        """On a hot pass, once a second: a stat of `watched_folders`, and a sweep asked for (now, and a second later: a folder moves when its entry is made, the log's first
        line may come after) when one moved. Codex writes no pid record and a sub-agent's log is its own source, so without this a new one waits for the next sweep."""
        if self.watch_stamps and now - self.watch_at < 1.0:
            return
        self.watch_at = now
        stamps: dict[str, int | None] = {}
        for path in self.watched_folders():
            try:
                stamps[path] = os.stat(path).st_mtime_ns
            except OSError:
                stamps[path] = None  # a folder that is not there yet: when it appears that is a move (the first sub-agent's `subagents/` folder)
        moved = any(path in self.watch_stamps and self.watch_stamps[path] != stamp for path, stamp in stamps.items())
        self.watch_stamps = stamps
        if moved:
            self.request_sweeps(now, (0.0, 1.0))

    def request_sweeps(self, now: float, delays) -> None:
        if now - self.last_sweep_request >= 0.25:  # (not "the last queued request is old": an unseen session's later sweeps are queued seconds ahead)
            self.last_sweep_request = now
            self.sweep_requests += [now + delay for delay in delays]

    def scan_hot(self) -> ScanResult:
        """A hot pass: a stat of each log that is being written, and the ingest of the ones that changed. Finds nothing else (no new log, no deleted one):
        that is the sweep's job. Costs a stat per hot log when nothing changed, no query."""
        now = self.clock()
        result = ScanResult(started=now, kind="hot")
        todo: list = []
        forgotten: set | None = None
        policy_changed: bool | None = None
        window = self.settings.hot_window_seconds
        self.watch_folders(now)
        for path, desc in list(self.hot.items()):
            try:
                stat = os.stat(path)
            except OSError:
                self.hot.pop(path, None)  # gone: the next sweep records it
                continue
            result.files += 1
            if now - stat.st_mtime > window and path not in self.live_paths and now > self.heated_until.get(path, 0.0):
                self.hot.pop(path, None)  # quiet for the whole window, bound to no pane and named by no live process lately: a sweep watches it from now on
            if self.stamps.get(path) == (stat.st_mtime_ns, stat.st_size, stat.st_ino):
                continue
            if forgotten is None:
                forgotten = {row[0] for row in self.conn.execute("SELECT session_id FROM forgotten")}
                policy_changed = self.meta("scope_policy_stamp") != self.policy_stamp()
            row = self.conn.execute("SELECT * FROM sources WHERE path = ? ORDER BY generation DESC LIMIT 1", (path,)).fetchone()
            queued = len(todo)
            self.consider(desc, stat, row, forgotten, bool(policy_changed), now, result, todo)
            if len(todo) == queued:
                self.stamps[path] = (stat.st_mtime_ns, stat.st_size, stat.st_ino)  # the store already has this exact file: no query until it changes again
        self.run(todo, result)
        result.finished = self.clock()
        self.prev_hot_started = now
        return result

    def heat_session(self, session_id: str) -> bool:
        """A live process says this session is active now (its pid record was just written): its log joins the hot set, stays there for `hot_window_seconds` whether or
        not the turn's first line has been written yet, and is looked at on the next hot pass. True when the store knows the log. False when it does not (a new session,
        or the one a /clear just started): sweeps are asked for now and again after 0.5, 1.5, 3.5, 7.5 and 15.5 s, until the session's log is found (the process writes its
        pid record before its first log line, and the line can be seconds behind it)."""
        if not self.descs:
            return False  # no sweep has run yet: the first one is about to look at every log
        found = False
        now = self.clock()
        for row in self.conn.execute(f"SELECT path FROM sources WHERE session_id = ? AND machine = '' AND (state = 'active' OR ({copies.COPY}))", (session_id,)):
            desc = self.descs.get(row[0])
            if desc is not None:
                self.hot[row[0]] = desc
                self.heated_until[row[0]] = now + self.settings.hot_window_seconds
                self.stamps.pop(row[0], None)  # look at it for certain on the next pass
                found = True
        if not found and session_id not in self.unseen and not self.known_session(session_id):
            times = [now + delay for delay in UNSEEN_DELAYS]
            self.unseen[session_id] = [now, *times]  # the first entry is when it was first asked about
            self.sweep_requests += times
        return found

    def known_session(self, session_id: str) -> bool:
        """The store has a source row for the session in any state (a log that is skipped, forgotten or gone is not an unseen session: a sweep would find nothing new), or it was forgotten."""
        return self.conn.execute("SELECT 1 FROM sources WHERE session_id = ? AND machine = '' UNION SELECT 1 FROM forgotten WHERE session_id = ?", (session_id, session_id)).fetchone() is not None

    def settle_unseen(self, now: float) -> None:
        """After a sweep: a session that has a log now, or that has been asked about for UNSEEN_GIVE_UP seconds, needs no more sweeps on its account."""
        for session_id, asked in list(self.unseen.items()):
            seen = self.conn.execute(f"SELECT 1 FROM sources WHERE session_id = ? AND machine = '' AND (state = 'active' OR ({copies.COPY}))", (session_id,)).fetchone()
            if seen or now - asked[0] > UNSEEN_GIVE_UP:
                del self.unseen[session_id]
                gone = set(asked[1:])
                self.sweep_requests = [at for at in self.sweep_requests if at not in gone or at <= now]

    def sweep_wanted(self) -> bool:
        """Whether a sweep that `heat_session` or `watch_folders` asked for is due. Taking the answer clears the requests that are due."""
        now = self.clock()
        due = [at for at in self.sweep_requests if at <= now]
        if due:
            self.sweep_requests = [at for at in self.sweep_requests if at > now]
        return bool(due)

    def meta(self, key: str) -> str | None:
        row = self.conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return row[0] if row else None

    def policy_stamp(self) -> str:
        s, part = self.settings, parts.deciding(self.settings)
        return hashlib.sha1(jdump([s.scope_policy, part.stamp(s) if part else [], sorted(s.personal_cwd_prefixes)]).encode()).hexdigest()[:12]

    # --------------------------------------------------------------------------------------------------------------- files

    def note_skip(self, desc: sources.SourceDesc, stat: os.stat_result, reason: str, now: float, row: sqlite3.Row | None = None, *, generation: int = 1) -> None:
        if row is None:
            self.conn.execute(
                "INSERT INTO sources(harness, home, path, generation, session_id, parent_session_id, kind, state, skip_reason, dev, inode, size, mtime_ns, first_seen, machine) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, 'skipped', ?, ?, ?, ?, ?, ?, ?)",
                (desc.harness, desc.home, desc.path, generation, desc.session_id, desc.parent_session_id, desc.kind, reason, stat.st_dev, stat.st_ino,
                 stat.st_size, stat.st_mtime_ns, now, desc.machine))
            db.bump(self.conn, "skipped_source", f"{desc.harness}:{reason}", now=now)
        else:
            self.conn.execute("UPDATE sources SET state = 'skipped', skip_reason = ?, size = ?, mtime_ns = ?, inode = ?, dev = ? WHERE source_id = ?",
                              (reason, stat.st_size, stat.st_mtime_ns, stat.st_ino, stat.st_dev, row["source_id"]))
            if row["skip_reason"] != reason:
                db.bump(self.conn, "skipped_source", f"{desc.harness}:{reason}", now=now)

    def head_facts(self, desc: sources.SourceDesc) -> adapters.Facts:
        """The owner and folder of a session, from the start of its log: what a scope rule needs before anything is ingested."""
        facts = adapters.Facts()
        steps: dict = {}
        rowfn = adapters.ROW_FUNCTIONS[desc.harness]
        try:
            for count, line in enumerate(adapters.read_lines(desc.path, 0)):
                if line.record is not None:
                    rowfn(line.record, line.offset, facts, steps)
                if count >= 400 or (facts.cwd and (facts.org_uuid or desc.harness != "claude") and count >= 3):
                    break
        except OSError:
            pass
        return facts

    def resume_from(self, row: sqlite3.Row, desc: sources.SourceDesc, stat: os.stat_result, now: float, note_replaced: bool = True) -> tuple:
        """How the file at <desc>'s path is read, given the source row that holds its rows (the row of its own path, or the one that follows a copy to it):
        (outcome, generation, start_offset, start_idx, cursor, carry). <note_replaced>: a file that is not the one the row read is recorded as a replaced or truncated log (an adopt
        that looks again at a file only to see whether it still is that log writes nothing: the row is not the file's)."""
        outcome, generation = "grown", row["generation"]
        start_offset = start_idx = cursor = 0
        carry: dict = {}
        fresh_head = head_hash(desc.path, row["cursor_offset"])
        grew = stat.st_size >= row["cursor_offset"]
        same_content = bool(row["head_hash"]) and row["head_hash"] == fresh_head and grew and \
            (row["tail_hash"] or "") == tail_hash(desc.path, row["cursor_offset"])
        if not same_content:
            outcome = "replaced"
            generation = row["generation"] + 1
            kind = "truncated" if not grew else "replaced"
            if note_replaced:
                db.file_event(self.conn, kind, row["source_id"], {"was": row["size"], "now": stat.st_size}, now=now)
        else:
            if row["state"] == "log_gone":
                outcome = "back"
            if row["rules"] != builder.RULES:
                outcome = "rederived"
                start_offset, start_idx = 0, 0
                cursor = row["cursor_offset"]
                db.file_event(self.conn, "rules_changed", row["source_id"], {"from": row["rules"], "to": builder.RULES}, now=now)
            else:
                start_offset, start_idx, cursor = row["turn_start_offset"], row["turn_start_idx"], row["cursor_offset"]
                carry = json.loads(row["carry"] or "{}")
        return outcome, generation, start_offset, start_idx, cursor, carry

    def ingest(self, desc: sources.SourceDesc, row: sqlite3.Row | None, stat: os.stat_result) -> str:
        """Bring one file up to date. Returns new | grown | replaced | skipped | back | rederived | copy (the file holds nothing the session's rows do not: copies.py)."""
        now = self.clock()
        row = copies.latest_row(self.conn, desc.path)   # not the row the caller read: an earlier file of this pass may have moved it (a log that follows a copy to its path)
        here = row                                      # what this path has now: None, or a row in any state
        # A row that holds no rows of the store's to grow: a copy, or a pulled log that was set aside (`set_aside`: its rows are kept as they are, so what is read now gets a row of its own).
        apart = copies.is_copy(here) or (here is not None and here["state"] == "skipped" and here["skip_reason"] == "session_id_taken" and bool(here["cursor_offset"]))
        if apart:
            row = None                                  # a copy that changed is placed again below; if it holds a log of its own now it is read from its start, on a new row
        outcome = "new" if row is None else "grown"
        generation = here["generation"] + 1 if apart else 1
        if copies.is_copy(here) and not desc.machine and self.still_covered(here, desc, stat):
            with db.transaction(self.conn):
                self.conn.execute("UPDATE sources SET size = ?, mtime_ns = ?, inode = ?, dev = ? WHERE source_id = ?", (stat.st_size, stat.st_mtime_ns, stat.st_ino, stat.st_dev, here["source_id"]))
            return "copy"
        old_id: int | None = None
        start_offset = 0
        start_idx = 0
        cursor = 0
        carry: dict = {}
        if row is not None:
            old_id = row["source_id"]
            if row["state"] == "skipped":
                generation = row["generation"]
                outcome = "new"  # a skipped file is taken now (the scope rule changed, or the file did): from its start, on its own row
            else:
                outcome, generation, start_offset, start_idx, cursor, carry = self.resume_from(row, desc, stat, now)
        # A Codex sub-thread names its parent only inside the log: a forgotten parent's child is never taken either.
        if desc.harness == "codex" and (row is None or row["state"] == "skipped"):
            parent = self.head_facts(desc).parent_thread
            if parent and self.conn.execute("SELECT 1 FROM forgotten WHERE session_id = ?", (parent,)).fetchone():
                with db.transaction(self.conn):
                    self.note_skip(desc, stat, "forgotten", now, row if row is not None else None)
                return "skipped"
        # Scope: only a stricter-than-everything policy needs the head read before a file is taken.
        facts_head = None
        if self.settings.scope_policy != "everything":
            facts_head = self.head_facts(desc)
            _, reason = sources.scope_of(self.settings, self.home_dir, desc.home_label, facts_head.cwd, facts_head.org_uuid,
                                         other_machine=bool(desc.machine))
            if reason:
                with db.transaction(self.conn):
                    if copies.is_copy(here):   # a refused file is no copy the store goes by any more
                        self.conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))
                    # (with no row to update, the skip gets one of its own: a set-aside source keeps the rows it holds, and its generation)
                    self.note_skip(desc, stat, reason, now, row if row is not None and row["state"] == "skipped" else None,
                                   generation=generation if row is None else 1)
                return "skipped"
        # A log of a session the store already holds under another path (copies.py): the rows follow the longer file, or this file is only a copy of what they hold.
        moving: sqlite3.Row | None = None
        placed: str | None = None
        if outcome in ("new", "replaced") and (row is None or row["state"] != "skipped" or desc.machine     # a pulled log refused before is judged again
                                               or copies.held_elsewhere(self.conn, desc.session_id, "")):
            placed, owner = copies.place(self.conn, desc.harness, desc.session_id, desc.path, stat, desc.machine)
            if placed == "own" and desc.machine and self.taken(desc, stat):
                with db.transaction(self.conn):
                    self.refuse(desc, stat, "session_id_taken", here, now)
                return "skipped"
            if placed == "covered":
                with db.transaction(self.conn):
                    copies.note_covered(self.conn, desc, stat, here, owner, now)
                    if desc.machine:
                        self.follow_current(desc.session_id, now)   # another machine holds a log of it now: its label can depend on that
                return "copy"
            if placed == "adopt":
                # `place` looked at the file; the read looks again, and a file that was rewritten in between (it is another log now) is not what the owner read: the owner keeps its
                # rows and the file is read from its start as a log of its own
                resumed = self.resume_from(owner, desc, stat, now, note_replaced=False)
                if resumed[0] != "replaced":
                    moving = owner
                    outcome, generation, start_offset, start_idx, cursor, carry = resumed
                    old_id = owner["source_id"]
        with db.transaction(self.conn):
            if moving is None and cursor == 0 and not desc.machine and stat.st_size > 0:
                self.set_aside(desc, now)   # this file is read from its start and continues nothing held: another machine's log of the id is not it, byte for byte
            if moving is not None:
                copies.adopt(self.conn, moving, desc, stat, here, now)
                source_id = old_id
                if moving["machine"] and not desc.machine:
                    self.set_pulled_aside(desc, None, now)
                    self.record_given_again(desc, source_id, cursor, now)
                if outcome == "back":
                    self.conn.execute("UPDATE sources SET state = 'active', gone_at = NULL WHERE source_id = ?", (source_id,))
                    db.file_event(self.conn, "back", source_id, {}, now=now)
            else:
                if copies.is_copy(here):
                    self.conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))   # it holds a log of its own now: a new row reads it from its start
                if outcome == "replaced" and old_id is not None:
                    self.conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (old_id,))
                if row is not None and row["state"] == "skipped":
                    source_id = row["source_id"]
                    self.conn.execute("UPDATE sources SET state = 'active', skip_reason = NULL WHERE source_id = ?", (source_id,))
                elif outcome == "new" or outcome == "replaced":
                    source_id = self.conn.execute(
                        "INSERT INTO sources(harness, home, path, generation, session_id, parent_session_id, kind, state, dev, inode, size, mtime_ns, first_seen, machine) "
                        "VALUES (?, ?, ?, ?, ?, ?, ?, 'active', ?, ?, ?, ?, ?, ?)",
                        (desc.harness, desc.home, desc.path, generation, desc.session_id, desc.parent_session_id, desc.kind, stat.st_dev,
                         stat.st_ino, stat.st_size, stat.st_mtime_ns, now, desc.machine)).lastrowid
                else:
                    source_id = old_id
                    if outcome == "back":
                        self.conn.execute("UPDATE sources SET state = 'active', gone_at = NULL WHERE source_id = ?", (source_id,))
                        db.file_event(self.conn, "back", source_id, {}, now=now)
            self.pass_over(desc, source_id, stat, start_offset, start_idx, cursor, carry, outcome, now)
        return outcome

    def refuse(self, desc: sources.SourceDesc, stat: os.stat_result, reason: str, here: sqlite3.Row | None, now: float) -> None:
        """Record that the file now at <desc>'s path is not read. <here> is the row the path had: what was read from an earlier file there stays, as for any replaced log. When the
        session was read from that earlier file, the files of this machine noted as copies of it are read again, so the session is read from one of them."""
        if here is not None and here["state"] == "skipped" and not copies.is_copy(here):
            self.note_skip(desc, stat, reason, now, here)
            return
        if here is not None:
            self.conn.execute("UPDATE sources SET state = 'replaced' WHERE source_id = ?", (here["source_id"],))
        self.note_skip(desc, stat, reason, now, generation=copies.next_generation(self.conn, desc.path))
        if here is not None and here["state"] in ("active", "log_gone"):
            self.read_copies_again(desc.session_id, desc.session_id, desc.path, now)

    def set_aside(self, desc: sources.SourceDesc, now: float) -> None:
        """This machine's file at <desc>'s path is its own log of the session id (inside the caller's transaction). The other machines' logs of the session and of its sub-agents
        are set aside: nothing they put in is removed, no session is read from them, the `v1_` views leave their rows out, and their files are refused until they change. What they
        said of the session itself gives way to what this file says."""
        sid = desc.session_id
        self.set_pulled_aside(desc, sid, now)
        self.conn.execute("UPDATE sessions SET title = NULL, cwd = NULL, org_uuid = NULL, account_uuid = NULL, first_at = NULL, last_at = NULL, parent_session_id = ? "
                          "WHERE session_id = ? AND machine != ''", (desc.parent_session_id, sid))

    def set_pulled_aside(self, desc: sources.SourceDesc, parent: str | None, now: float) -> None:
        """The other machines' sources that hold rows of <desc>'s session id, and of the sub-agents of <parent>, are set aside and counted, and this machine's copies of those logs
        are read again (inside the caller's transaction)."""
        sid = desc.session_id
        aside = self.conn.execute("UPDATE sources SET state = 'skipped', skip_reason = 'session_id_taken' WHERE (session_id = ? OR parent_session_id = ?) AND machine != '' "
                                  "AND state IN ('active', 'log_gone')", (sid, parent)).rowcount
        if aside:
            db.bump(self.conn, "skipped_source", f"{desc.harness}:session_id_taken", aside, now)
            self.read_copies_again(sid, parent, desc.path, now)

    def record_given_again(self, desc: sources.SourceDesc, source_id: int, upto: int, now: float) -> None:
        """This machine's log has taken its session back (inside the caller's transaction). What its first <upto> bytes say the session was given may be filed under another
        copy that read it first, one no view shows from here: it is recorded as this log's. The bytes after them are read by this pass as usual."""
        try:
            with db.savepoint(self.conn, "capture_instructions_again"):
                self.recorder.store_again(desc.session_id, source_id, desc.harness, desc.path, upto, now)
        except Exception as error:  # noqa: BLE001 - a capture source never stops a log
            db.bump(self.conn, "capture_error", f"instructions_again:{type(error).__name__}", now=now)

    def read_copies_again(self, session_id: str, parent: str | None, path: str, now: float) -> None:
        """The next sweep reads this machine's copies of the session's logs, and of the sub-agents of <parent>, as if they had changed (<path> is the file being read now)."""
        self.conn.execute(f"UPDATE sources SET size = -1 WHERE (session_id = ? OR parent_session_id = ?) AND machine = '' AND path != ? AND {copies.COPY}", (session_id, parent, path))
        self.sweep_requests.append(now)

    def still_covered(self, here: sqlite3.Row, desc: sources.SourceDesc, stat: os.stat_result) -> bool:
        """Whether a copy of this machine that only had its time touched stays a copy: the pulled log it is a part of is gone, so it cannot be compared again."""
        size = here["cursor_offset"]
        if stat.st_size != size or here["size"] != size or head_hash(desc.path, size) != here["head_hash"] or tail_hash(desc.path, size) != here["tail_hash"]:
            return False
        return self.conn.execute("SELECT 1 FROM sources WHERE session_id = ? AND machine != '' AND state = 'log_gone'", (desc.session_id,)).fetchone() is not None

    def taken(self, desc: sources.SourceDesc, stat: os.stat_result) -> bool:
        """Whether a pulled log that continues no log holding rows may not be read: its session id is another machine's already or was this machine's (and it is not a longer
        copy of what this machine holds only as copy rows), or it is a sub-agent of a session whose log from that machine was refused."""
        if ((copies.held_elsewhere(self.conn, desc.session_id, desc.machine) or copies.left_here(self.conn, desc.session_id))
                and not copies.continues_local_copies(self.conn, desc.session_id, desc.path, stat.st_size)):
            return True
        parent = desc.parent_session_id
        return bool(parent) and copies.held_elsewhere(self.conn, parent, desc.machine) and not copies.held_by(self.conn, parent, desc.machine)

    def pass_over(self, desc, source_id: int, stat: os.stat_result, start_offset: int, start_idx: int, cursor: int, carry: dict,
                  outcome: str, now: float) -> None:
        """One file's rows, turns and cursor. Runs inside the caller's transaction."""
        harness = desc.harness
        # A source that moved to another machine waits for the first record with a time past what this machine's file held: that is when the other machine began to go on.
        left = self.conn.execute("SELECT left_offset FROM sources WHERE source_id = ?", (source_id,)).fetchone()[0]
        added = "FROM events WHERE source_id = ? AND offset >= ? AND at IS NOT NULL"
        waiting = left is not None and self.conn.execute(f"SELECT 1 {added} LIMIT 1", (source_id, left)).fetchone() is None
        rowfn = adapters.ROW_FUNCTIONS[harness]
        facts = adapters.Facts()
        steps = StepLookup(self.conn, source_id)
        offsets: list[int | None] = []
        rows: list[dict] = []
        end_holder = {"end": start_offset}
        carry_cwd = carry.get("cwd")
        corrupt = 0
        captured: list = []  # instruction items found in the records of this pass (capture option 2)
        tool_items: list = []  # tool calls and results found in them (capture option 4)

        def flush() -> None:
            if not rows:
                return
            self.conn.executemany(
                "INSERT OR IGNORE INTO events(source_id, session_id, offset, kind, uuid, parent_uuid, origin, is_meta, is_sidechain, tool_use_id, "
                "tool_name, absorbed, starts_turn, at, role, text, text_len, meta) "
                "VALUES (:source_id, :session_id, :offset, :kind, :uuid, :parent_uuid, :origin, :is_meta, :is_sidechain, :tool_use_id, "
                ":tool_name, :absorbed, :starts_turn, :at, :role, :text, :text_len, :meta)", rows)
            self._rows_this_run += len(rows)
            rows.clear()
            if self.kill_after_rows and self._rows_this_run >= self.kill_after_rows:
                os.kill(os.getpid(), signal.SIGKILL)  # the lab's crash: the transaction is open, nothing is committed

        def records():
            nonlocal corrupt, carry_cwd
            if harness == "copilot" and start_offset > 0 and carry_cwd:
                offsets.append(None)
                yield {"type": "session.resume", "data": {"context": {"cwd": carry_cwd}}}
            gen = adapters.read_lines(desc.path, start_offset)
            while True:
                try:
                    line = next(gen)
                except StopIteration as done:
                    end_holder["end"] = done.value if done.value is not None else end_holder["end"]
                    break
                end_holder["end"] = line.end
                if line.record is None:
                    if line.offset >= cursor and line.raw_len > 1:
                        corrupt += 1
                    continue
                record = line.record
                if harness == "copilot" and record.get("type") in ("session.start", "session.resume"):
                    context = (record.get("data") or {}).get("context")
                    if isinstance(context, dict) and isinstance(context.get("cwd"), str) and context["cwd"]:
                        carry_cwd = context["cwd"]
                offsets.append(line.offset)
                if line.offset >= cursor:
                    row = rowfn(record, line.offset, facts, steps)
                    try:
                        found = instructions.extract(harness, record, line.offset)
                    except Exception:  # noqa: BLE001 - a record the capture source cannot read is counted, never allowed to stop the log
                        found = []
                        facts.count("unknown", f"capture:instructions_extract:{harness}")
                    if found:
                        captured.extend(found)
                    try:
                        tool_items.extend(toolio.extract(harness, record, line.offset, steps, line.text))
                    except Exception:  # noqa: BLE001
                        facts.count("unknown", f"capture:toolio_extract:{harness}")
                    if row is not None:
                        row["source_id"] = source_id
                        row["session_id"] = desc.session_id
                        rows.append(row)
                        if len(rows) >= BATCH:
                            flush()
                yield record

        exchanges = builder.derive(harness, records())
        flush()
        end = end_holder["end"]
        if outcome == "rederived":
            self.conn.execute("UPDATE events SET starts_turn = 0, absorbed = 0 WHERE source_id = ?", (source_id,))
        # Turns: replace from the window's first index on.
        old = [r[0] for r in self.conn.execute("SELECT turn_id FROM turns WHERE source_id = ? AND idx >= ?", (source_id, start_idx))]
        if old:
            marks = ",".join("?" * len(old))
            self.conn.execute(f"DELETE FROM search WHERE rowid IN ({marks})", old)
            self.conn.execute(f"DELETE FROM turns WHERE turn_id IN ({marks})", old)
        self.conn.execute("DELETE FROM turn_lines WHERE source_id = ? AND idx >= ?", (source_id, start_idx))
        last_real = None
        for position, exchange in enumerate(exchanges):
            rec = exchange.get("_rec")
            offset = offsets[rec] if rec is not None and 0 <= rec < len(offsets) else None
            turn_id = self.conn.execute(
                "INSERT INTO turns(session_id, source_id, idx, uid, start_offset, source, kind, label, input, at, absorbed, reply, reply_at, "
                "reply_words, narration_words, narration, tools, verdict, rule, asks, ask_lines, reminder_lines, signal_task, cwd, notices, rules) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (desc.session_id, source_id, start_idx + position, exchange.get("uid"), offset, exchange["source"], exchange["kind"],
                 exchange.get("label"), exchange.get("input") or "", exchange.get("at"), int(bool(exchange.get("absorbed"))), exchange.get("reply") or "",
                 exchange.get("reply_at"), exchange.get("reply_words") or 0, exchange.get("narration_words") or 0, jdump(exchange.get("narration") or []),
                 exchange.get("tools") or 0, exchange.get("verdict"), exchange.get("rule"), jdump(exchange.get("asks") or []),
                 jdump(exchange.get("ask_lines") or []), jdump(exchange.get("reminder_lines") or []), exchange.get("signal_task"),
                 exchange.get("cwd"), jdump(exchange.get("notices") or []), builder.RULES)).lastrowid
            if exchange.get("typed_lines"):   # what the typed-ask code read of the turn (its tool output is not kept): the open-asks derivation reads it back (asks.py)
                self.conn.execute("INSERT OR REPLACE INTO turn_lines(source_id, idx, session_id, lines) VALUES (?, ?, ?, ?)",
                                  (source_id, start_idx + position, desc.session_id, jdump(exchange["typed_lines"])))
            text = "\n".join(part for part in [exchange.get("input") or "", *(exchange.get("narration") or []), exchange.get("reply") or ""] if part)
            if text:
                self.conn.execute("INSERT INTO search(rowid, text, session_id, source_id) VALUES (?, ?, ?, ?)", (turn_id, text, desc.session_id, source_id))
            if offset is not None:
                self.conn.execute("UPDATE events SET starts_turn = 1, absorbed = ? WHERE source_id = ? AND offset = ?",
                                  (int(bool(exchange.get("absorbed"))), source_id, offset))
            if not builder.divider(exchange) and not exchange.get("absorbed"):
                last_real = (position, offset)  # the window starts at a turn that stands alone: an absorbed one needs the turn before it
        # The next pass starts at the newest real turn's first record. With no such turn (none yet, or only lines, a turn that continues after one, and absorbed turns) the window is read
        # again from its own start and its rows are replaced from its first index: read from where this pass ended, a line would be added once more, or
        # lose the time it takes from the compaction boundary before it.
        if last_real is not None and last_real[1] is not None:
            next_idx, next_offset = start_idx + last_real[0], last_real[1]
        else:
            next_idx, next_offset = start_idx, start_offset
        hashed = None
        if harness == "claude":   # (only Claude logs are pulled, so only theirs are ever proved by it)
            earlier = self.conn.execute("SELECT read_hash FROM sources WHERE source_id = ?", (source_id,)).fetchone()[0] if cursor else None
            hashed = read_hash(desc.path, end, earlier)
        self.conn.execute(
            "UPDATE sources SET cursor_offset = ?, turn_start_offset = ?, turn_start_idx = ?, carry = ?, rules = ?, size = ?, mtime_ns = ?, inode = ?, "
            "dev = ?, head_hash = ?, tail_hash = ?, read_hash = ?, last_ingested = ?, last_change = ? WHERE source_id = ?",
            (end, next_offset, next_idx, jdump({"cwd": carry_cwd} if carry_cwd else {}), builder.RULES, stat.st_size, stat.st_mtime_ns, stat.st_ino,
             stat.st_dev, head_hash(desc.path, end), tail_hash(desc.path, end), hashed, now, stat.st_mtime, source_id))
        if waiting:
            began = self.conn.execute(f"SELECT MIN(at) {added}", (source_id, left)).fetchone()[0]
            if began is not None:   # (never taken as later than this machine's clock: the other machine's is not trusted)
                self.conn.execute("UPDATE sources SET left_at = MAX(left_at, ?) WHERE source_id = ?", (min(began, now), source_id))
        if steps.new:
            self.conn.executemany("INSERT OR REPLACE INTO tool_calls(source_id, tool_use_id, step) VALUES (?, ?, ?)",
                                  [(source_id, key, jdump(value)) for key, value in steps.new.items()])
        for key, count in facts.ignored.items():
            db.bump(self.conn, "ignored_record", key, count, now)
        for key, count in facts.unknown.items():
            db.bump(self.conn, "unknown_record", key, count, now)
        if corrupt:
            db.bump(self.conn, "file_event", "corrupt_line", corrupt, now)
        if captured or cursor == 0:
            try:
                with db.savepoint(self.conn, "capture_instructions"):
                    if captured:
                        self.recorder.store(desc.session_id, source_id, captured, now)
                    if cursor == 0:
                        instructions.mark_done(self.conn, "instructions", source_id, now)  # read from the first byte: nothing earlier is left to backfill
            except Exception as error:  # noqa: BLE001
                db.bump(self.conn, "capture_error", f"instructions:{type(error).__name__}", now=now)
        if tool_items or cursor == 0:
            try:
                with db.savepoint(self.conn, "capture_toolio"):
                    if tool_items:
                        stats = self.tool_recorder.store(desc.session_id, source_id, tool_items, now)
                        if stats["no_step"]:
                            db.bump(self.conn, "capture", "toolio_result_without_step", stats["no_step"], now)
                    if cursor == 0:
                        capture.mark_read(self.conn, "tool_io", source_id, now)   # read from the first byte: nothing earlier is left to backfill, and no failed try is left standing
            except Exception as error:  # noqa: BLE001
                db.bump(self.conn, "capture_error", f"toolio:{type(error).__name__}", now=now)
        self.upsert_session(desc, source_id, facts, now)

    def upsert_session(self, desc: sources.SourceDesc, source_id: int, facts: adapters.Facts, now: float) -> None:
        sid = desc.session_id
        turn_count = self.conn.execute("SELECT COUNT(*) FROM turns WHERE source_id = ?", (source_id,)).fetchone()[0]
        event_count = self.conn.execute("SELECT COUNT(*) FROM events WHERE source_id = ?", (source_id,)).fetchone()[0]
        existing = self.conn.execute("SELECT * FROM sessions WHERE session_id = ?", (sid,)).fetchone()
        if existing is not None and desc.machine:
            current = copies.current_source(self.conn, sid)
            if current is not None and current["source_id"] != source_id and current["machine"] != desc.machine:
                facts = adapters.Facts()   # another machine's log that the session is not read from says nothing about it
        # (this machine's own log of a session first seen in another machine's: what this one says goes before what that one said)
        own_first = existing is not None and bool(existing["machine"]) and not desc.machine

        def settled(column: str, fact):
            have = existing[column] if existing is not None else None
            return (fact or have) if own_first else (have or fact)

        # "What this one says" of the folder and the owner is what its log starts with, as for any log of this machine: the lines read now may be ones another machine wrote.
        mine = self.head_facts(desc) if own_first else facts
        cwd = settled("cwd", mine.cwd or facts.cwd)
        org = settled("org_uuid", mine.org_uuid or facts.org_uuid)
        account = settled("account_uuid", mine.account_uuid or facts.account_uuid)
        title = facts.title or (existing["title"] if existing else None)
        first = min([t for t in (facts.first_at, existing["first_at"] if existing else None) if t is not None], default=None)
        last = max([t for t in (facts.last_at, existing["last_at"] if existing else None) if t is not None], default=None)
        if existing is None:
            scope, _ = sources.scope_of(self.settings, self.home_dir, desc.home_label, cwd, org, other_machine=self.elsewhere(sid))
            self.conn.execute(
                "INSERT INTO sessions(session_id, harness, kind, home, account_uuid, org_uuid, scope, cwd, title, parent_session_id, current_source_id, "
                "first_at, last_at, turn_count, event_count, log_state, created_at, updated_at, machine) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'present', ?, ?, ?)",
                (sid, desc.harness, desc.kind, desc.home, account, org, scope, cwd, title, desc.parent_session_id, source_id, first, last,
                 turn_count, event_count, now, now, desc.machine))
        else:
            # What describes the session itself is kept up to date from any copy of its log; what says which copy it is (the source it is read from, its folder, the scope that
            # follows from it, its counts and whether the log is there) follows the copy written most recently, not the one this pass happened to read (copies.current_source).
            self.conn.execute("UPDATE sessions SET account_uuid = ?, org_uuid = ?, cwd = ?, title = ?, first_at = ?, last_at = ?, updated_at = ? WHERE session_id = ?",
                              (account, org, cwd, title, first, last, now, sid))
            self.follow_current(sid, now, force=True)
        # (another machine's working folder names nothing here: of a session first seen there, only the folder this file names is looked at)
        if (existing is None or (own_first and facts.cwd)) and desc.kind == "session" and not desc.machine:
            try:
                with db.savepoint(self.conn, "capture_disk"):
                    self.disk.record(sid, desc.harness, desc.home, cwd, first, now)
            except Exception as error:  # noqa: BLE001
                db.bump(self.conn, "capture_error", f"instructions_disk:{type(error).__name__}", now=now)
        if desc.parent_session_id:
            self.conn.execute("INSERT OR IGNORE INTO links(from_session, to_session, kind, basis, evidence, at) VALUES (?, ?, 'subagent', 'path', '{}', ?)",
                              (desc.parent_session_id, sid, now))
        if desc.harness == "codex" and facts.parent_thread and facts.parent_thread != sid:
            self.conn.execute("INSERT OR IGNORE INTO links(from_session, to_session, kind, basis, evidence, at) VALUES (?, ?, 'subagent', 'path', '{\"codex\":1}', ?)",
                              (facts.parent_thread, sid, now))

    def elsewhere(self, session_id: str) -> bool:
        """Whether a log of another machine was read for the session (or compared, as a copy), whatever became of it since: set aside, refused after that, or gone. The
        session's folder may then be one under that machine's home, which the personal folders listed under this home count in too (`sources.scope_of`). A log refused
        before anything was read (a reused id) does not count."""
        return self.conn.execute(f"SELECT 1 FROM sources WHERE session_id = ? AND {OTHER_MACHINES_READ}", (session_id,)).fetchone() is not None

    def follow_current(self, session_id: str, now: float, force: bool = False) -> bool:
        """Make the session's row say what its current source says (`copies.current_source`): which source it is read from, the folder that source is in (the log's own
        folder: the config folder it was found in), the scope that follows from it, its turn and event counts, and whether its log is there. Writes only when something differs, unless <force>. True when it wrote."""
        current = copies.current_source(self.conn, session_id)
        session = self.conn.execute("SELECT * FROM sessions WHERE session_id = ?", (session_id,)).fetchone()
        if current is None or session is None:
            return False
        # A `personal-work` once given stays while the folder is one by the rule for another machine: the pulled log that showed it may be gone, or have moved here (copies.adopt).
        far = session["scope"] == "personal-work" or self.elsewhere(session_id)
        scope, _ = sources.scope_of(self.settings, self.home_dir, sources.label_of(current["harness"], current["home"], self.home_dir), session["cwd"], session["org_uuid"],
                                    other_machine=far)
        turns = self.conn.execute("SELECT COUNT(*) FROM turns WHERE source_id = ?", (current["source_id"],)).fetchone()[0]
        events = self.conn.execute("SELECT COUNT(*) FROM events WHERE source_id = ?", (current["source_id"],)).fetchone()[0]
        present = current["state"] == "active"
        wanted = (current["source_id"], current["home"], scope, turns, events, "present" if present else "gone", None if present else current["gone_at"], current["machine"])
        have = (session["current_source_id"], session["home"], session["scope"], session["turn_count"], session["event_count"], session["log_state"], session["gone_at"], session["machine"])
        if wanted == have and not force:
            return False
        self.conn.execute("UPDATE sessions SET current_source_id = ?, home = ?, scope = ?, turn_count = ?, event_count = ?, log_state = ?, gone_at = ?, machine = ?, updated_at = ? WHERE session_id = ?",
                          (*wanted, now, session_id))
        return True

    def repoint_sessions(self) -> int:
        """Sessions whose current source holds no rows (a copy row, a replaced generation, a source that is not there) are read from the source that does (copies.current_source): a
        session row that another writer left pointing at a file that is no longer a log of its own. Returns the number of sessions it wrote."""
        now = self.clock()
        dangling = [r[0] for r in self.conn.execute(
            "SELECT s.session_id FROM sessions s LEFT JOIN sources c ON c.source_id = s.current_source_id WHERE c.source_id IS NULL OR c.state NOT IN ('active', 'log_gone')")]
        written = 0
        for session_id in dangling:
            with db.transaction(self.conn):
                written += self.follow_current(session_id, now)
        return written

    def relabel_elsewhere(self) -> None:
        """Make the sessions another machine's log was read for say what follows from their sources now: one stored before a rule of `follow_current` changed (the label of a
        personal folder there) is not looked at again until its log grows."""
        now = self.clock()
        held = [r[0] for r in self.conn.execute(f"SELECT DISTINCT session_id FROM sources WHERE {OTHER_MACHINES_READ}")]
        for session_id in held:
            with db.transaction(self.conn):
                self.follow_current(session_id, now)

    def reconcile_copies(self, result: ScanResult | None = None) -> int:
        """After a sweep: the sessions that more than one source holds rows for are looked at once (again when one of their files or sources changes). A source whose ingested
        prefix is provably another's is folded into it (copies.fold: the store this code found held both copies of a log in full), and a session that lost a source this way is
        read from its current source (copies.current_source). A session whose logs are not copies of each other (nothing proves them one log) is left as it is: it is read from
        the log written most recently when one of them is next ingested. The first time a process comes here it also points a session that is read from a source with no rows at
        the one that has them (`repoint_sessions`). Returns the number of sources folded."""
        if not self.sessions_checked:
            self.repoint_sessions()
            self.relabel_elsewhere()
            self.sessions_checked = True
        folded = 0
        for harness, session_id in copies.groups(self.conn):
            key = (harness, session_id)
            signature = copies.signature(self.conn, harness, session_id)
            if self.copies_seen.get(key) == signature:
                continue
            now = self.clock()
            pairs = copies.fold_pairs(self.conn, harness, session_id)
            if pairs:
                with db.transaction(self.conn):
                    for prefix, owner in pairs:
                        copies.fold(self.conn, prefix, owner, now)
                    self.follow_current(session_id, now)
                folded += len(pairs)
                if result is not None:
                    result.sessions.add(session_id)   # its rows changed: the conversations it is in are derived again
            self.copies_seen[key] = copies.signature(self.conn, harness, session_id)
        return folded

    def mark_gone(self, row: sqlite3.Row) -> None:
        now = self.clock()
        with db.transaction(self.conn):
            self.conn.execute("UPDATE sources SET state = 'log_gone', gone_at = ? WHERE source_id = ?", (now, row["source_id"]))
            self.conn.execute("UPDATE sessions SET log_state = 'gone', gone_at = ? WHERE session_id = ? AND current_source_id = ?",
                              (now, row["session_id"], row["source_id"]))
            db.file_event(self.conn, "gone", row["source_id"], {"cursor": row["cursor_offset"]}, now=now)

    # ----------------------------------------------------------------------------------------------------------- heartbeat

    def heartbeat(self, result: ScanResult | None, status: str = "ok", detail: dict | None = None) -> None:
        now = self.clock()
        lag = max(result.lag) if result and result.lag else 0.0
        sweep = bool(result) and result.kind == "sweep"
        with db.transaction(self.conn):
            self.conn.execute(
                "INSERT INTO ingest_heartbeat(id, at, pid, scan_ms, files, changed, lag_s, status, detail) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(id) DO UPDATE SET at = excluded.at, pid = excluded.pid, scan_ms = COALESCE(excluded.scan_ms, scan_ms), "
                "files = COALESCE(excluded.files, files), changed = excluded.changed, lag_s = excluded.lag_s, status = excluded.status, detail = excluded.detail",
                (now, os.getpid(), (result.finished - result.started) * 1000 if sweep else None, result.files if sweep else None,
                 result.changed if result else None, lag, status, jdump(detail or {})))
            if result and result.lag:
                self.conn.executemany("INSERT INTO ingest_lag(at, lag_s) VALUES (?, ?)", [(now, value) for value in result.lag])
                self.conn.execute("DELETE FROM ingest_lag WHERE at < ?", (now - 14 * 86400,))

    def recover_after_crash(self) -> bool:
        """At start: a heartbeat that never said `stopped`, from a process that is gone, was a crash. The store is already whole (a file
        is one transaction); this records that the pass is being redone."""
        row = self.conn.execute("SELECT * FROM ingest_heartbeat WHERE id = 1").fetchone()
        if not row or row["status"] == "stopped":
            return False  # (`failed`, a run that an exception ended, is a crash: the last heartbeat is when it was last up)
        pid = row["pid"]
        alive = False
        if pid and pid != os.getpid():
            try:
                os.kill(pid, 0)
                alive = True
            except OSError:
                alive = False
        if alive or not pid:
            return False
        with db.transaction(self.conn):
            db.file_event(self.conn, "crash_recovered", None, {"pid": pid, "last_heartbeat": row["at"]}, now=self.clock())
        return True
