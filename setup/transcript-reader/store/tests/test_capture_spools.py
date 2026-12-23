"""The spool files the receiver and the hook write (rstore/capture.py): a file is deleted once its day is over and every line of it is in the store, a line the
store cannot take never stops its file, a forgotten session is not taken back, and one bad event does not take the others of its batch with it."""

from __future__ import annotations

import json
import os
import sqlite3
import time
import unittest
from pathlib import Path

import synth
from base import StoreCase
from rstore import capture, config, daemon, hooks, telemetry

DAY = 86400.0
NOW = 1796284800.0  # 2026-12-03 08:00:00 UTC
OLD = "20261201"
TODAY = "20261203"


def stop_line(session="s1", at=1.0) -> dict:
    return {"v": 1, "at": at, "event": "Stop", "session_id": session, "payload": {}}


class SpoolCase(StoreCase):
    def setUp(self):
        super().setUp()
        self.folder = self.root / "hook-spool"
        self.folder.mkdir(mode=0o700)

    def spool(self, day, lines, *, age=2 * DAY, tail=b""):
        path = self.folder / f"{day}.jsonl"
        with open(path, "wb") as handle:
            for line in lines:
                handle.write((json.dumps(line) + "\n").encode())
            handle.write(tail)
        os.utime(path, (NOW - age, NOW - age))
        return path

    def read(self, **kwargs):
        return hooks.ingest_spool(self.conn, self.folder, NOW, **kwargs)

    def sweep(self, kind="hooks"):
        return capture.sweep_spools(self.conn, self.folder, kind, NOW)


class QuietFileWithABacklog(SpoolCase):
    """The watcher stats the folder and reads only when a file changed. A pass cut short (the read window, the line limit) must not make the next tick skip a file that has
    stopped growing: 90 complete hook lines of 190,000 characters were read 84 at a time and the rest waited for a write that never came."""

    def lines(self, n, size):
        return [{"v": 1, "at": float(i), "event": "UserPromptSubmit", "session_id": "s1", "prompt_id": f"p{i}", "payload": {"prompt": "x" * size}, "masked": {}} for i in range(n)]

    def watcher(self):
        return capture.SpoolWatcher(self.conn, self.folder, "hooks", hooks.ingest_spool, lambda: NOW)

    def test_a_window_smaller_than_the_file_is_read_on_at_the_next_tick_without_a_new_write(self):
        self.spool(TODAY, self.lines(90, 19_000), age=10)
        original = capture.READ_WINDOW
        capture.READ_WINDOW = 1_000_000   # the window holds about 52 of the 90 lines
        self.addCleanup(lambda: setattr(capture, "READ_WINDOW", original))
        watcher = self.watcher()
        first = watcher.tick()
        self.assertTrue(first["more"])
        self.assertLess(first["lines"], 90)
        ticks = 1
        while (result := watcher.tick()) is not None:
            ticks += 1
            self.assertLess(ticks, 10)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 90)
        self.assertGreaterEqual(ticks, 2)   # the second read came without any write to the file
        self.assertIsNone(watcher.tick())   # caught up: now a quiet file costs one stat

    def test_the_line_limit_leaves_the_stamp_alone_too(self):
        self.spool(TODAY, [stop_line(at=n) for n in range(1, 8)], age=10)
        watcher = capture.SpoolWatcher(self.conn, self.folder, "hooks", lambda conn, folder, now: hooks.ingest_spool(conn, folder, now, max_lines=3), lambda: NOW)
        counts = []
        while (result := watcher.tick()) is not None:
            counts.append(result["lines"])
            self.assertLess(len(counts), 10)
        self.assertEqual(counts, [3, 3, 1])
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 7)

    def test_a_half_written_last_line_does_not_keep_the_watcher_reading(self):
        self.spool(TODAY, [stop_line(at=1.0)], age=10, tail=b'{"v":1,"event":"Stop"')
        watcher = self.watcher()
        self.assertFalse(watcher.tick()["more"])
        self.assertIsNone(watcher.tick())   # the stamp was cached: nothing changed, nothing to read

    def test_read_spool_says_more_only_when_a_complete_line_is_left(self):
        self.spool(TODAY, [stop_line(at=n) for n in range(1, 6)], age=10)
        self.assertTrue(self.read(max_lines=2)["more"])
        self.assertTrue(self.read(max_lines=2)["more"])
        self.assertFalse(self.read(max_lines=2)["more"])   # the last line


class ForgetDuringAPass(SpoolCase):
    """The forget markers are read inside each file's write transaction (the fifth review): a `forget` that commits after a pass has begun, and before it takes a file, still keeps
    that session's queued lines out. The `forget` runs from inside the pass, at the first stat of the file."""

    def forget_at_first_stat(self, session):
        import unittest.mock
        from rstore import forget
        real, done = os.stat, []

        def stat(path, *args, **kwargs):
            if not done and str(path).endswith(".jsonl"):
                done.append(1)
                forget.forget(self.conn, session, vacuum=False)
            return real(path, *args, **kwargs)

        return unittest.mock.patch.object(os, "stat", stat)

    def test_a_hook_line_of_a_session_forgotten_after_the_pass_began_is_not_stored(self):
        self.spool(TODAY, [stop_line(session="s-gone", at=1.0), stop_line(session="s-kept", at=2.0)], age=10)
        with self.forget_at_first_stat("s-gone"):
            result = self.read()
        self.assertEqual((result["forgotten"], self.rows("SELECT session_id FROM hook_events")), (1, [{"session_id": "s-kept"}]))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_forgotten'"), 1)

    def test_a_telemetry_event_of_a_session_forgotten_after_the_pass_began_is_not_stored(self):
        folder = self.root / "otel-spool"
        folder.mkdir()
        events = [{"source": "claude_code", "name": "api_request", "at": float(n), "session_id": sid, "sequence": n, "attrs": {}, "resource": {}, "masked": {}}
                  for n, sid in ((1, "s-gone"), (2, "s-kept"))]
        (folder / f"{TODAY}.jsonl").write_text(json.dumps({"v": 1, "received_at": 5.0, "events": events, "dropped": {}}) + "\n")
        os.utime(folder / f"{TODAY}.jsonl", (NOW - 10, NOW - 10))
        with self.forget_at_first_stat("s-gone"):
            telemetry.ingest_spool(self.conn, folder, NOW)
        self.assertEqual([r["session_id"] for r in self.rows("SELECT session_id FROM telemetry_events")], ["s-kept"])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_forgotten'"), 1)


class OneLineLongerThanTheWindow(SpoolCase):
    """A single line longer than the read window: a pass that read one window found no newline, took nothing, said nothing was left, and every later tick skipped the file,
    the record after it included. The line is now finished with bounded reads (one line at a time) or, past MAX_LINE, counted and skipped through its newline."""

    def window(self, window, max_line=None):
        originals = (capture.READ_WINDOW, capture.MAX_LINE)
        capture.READ_WINDOW = window
        if max_line is not None:
            capture.MAX_LINE = max_line
        self.addCleanup(lambda: (setattr(capture, "READ_WINDOW", originals[0]), setattr(capture, "MAX_LINE", originals[1])))

    def prompt(self, n, size):
        return {"v": 1, "at": float(n), "event": "UserPromptSubmit", "session_id": "s1", "prompt_id": f"p{n}", "payload": {"prompt": "x" * size}, "masked": {}}

    def drain(self, watcher):
        ticks = 0
        while watcher.tick() is not None:
            ticks += 1
            self.assertLess(ticks, 20)
        return ticks

    def test_a_complete_line_that_a_window_splits_is_read_whole_and_the_record_after_it_is_read_next(self):
        self.spool(TODAY, [self.prompt(1, 5000), self.prompt(2, 10)], age=10)
        self.window(2000)
        first = self.read()
        self.assertEqual((first["lines"], first["events"], first["more"]), (1, 1, True))   # the long line, as the pass's only line, and a record is left
        self.assertEqual(self.one("SELECT cursor FROM spool_files") > 5000, True)
        second = self.read()
        self.assertEqual((second["lines"], second["events"], second["more"]), (1, 1, False))
        self.assertEqual(self.rows("SELECT prompt_id FROM hook_events ORDER BY at"), [{"prompt_id": "p1"}, {"prompt_id": "p2"}])

    def test_the_watcher_reads_on_without_a_new_write_and_then_goes_quiet(self):
        self.spool(TODAY, [self.prompt(1, 5000), self.prompt(2, 4000), self.prompt(3, 10)], age=10)
        self.window(1500)
        watcher = capture.SpoolWatcher(self.conn, self.folder, "hooks", hooks.ingest_spool, lambda: NOW)
        self.assertGreaterEqual(self.drain(watcher), 3)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)
        self.assertIsNone(watcher.tick())

    def test_a_long_last_line_with_nothing_after_it_ends_the_reading(self):
        self.spool(TODAY, [self.prompt(1, 5000)], age=10)
        self.window(2000)
        result = self.read()
        self.assertEqual((result["events"], result["more"]), (1, False))
        self.assertIsNone(self.conn.execute("SELECT 1 FROM hook_events WHERE prompt_id = 'p9'").fetchone())

    def test_a_line_longer_than_the_limit_is_counted_and_skipped_and_the_record_after_it_is_read(self):
        self.spool(TODAY, [self.prompt(1, 50), self.prompt(2, 9000), self.prompt(3, 10)], age=10)
        self.window(1000, max_line=3000)
        watcher = capture.SpoolWatcher(self.conn, self.folder, "hooks", hooks.ingest_spool, lambda: NOW)
        self.drain(watcher)
        self.assertEqual([r["prompt_id"] for r in self.rows("SELECT prompt_id FROM hook_events ORDER BY at")], ["p1", "p3"])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_oversized_line'"), 1)
        path = self.folder / f"{TODAY}.jsonl"
        self.assertEqual(self.one("SELECT cursor FROM spool_files"), path.stat().st_size)

    def test_a_line_that_the_last_read_takes_over_the_limit_is_counted_too(self):
        # the review's case: a 3,000-byte limit and 1,000-byte reads, and a line of 3,429 bytes whose newline is in the fourth read
        line = json.dumps(self.prompt(2, 3300))
        self.assertGreater(len(line) + 1, 3000)
        self.assertLessEqual(len(line) + 1, 4000)
        self.spool(TODAY, [self.prompt(1, 50), self.prompt(2, 3300), self.prompt(3, 10)], age=10)
        self.window(1000, max_line=3000)
        watcher = capture.SpoolWatcher(self.conn, self.folder, "hooks", hooks.ingest_spool, lambda: NOW)
        self.drain(watcher)
        self.assertEqual([r["prompt_id"] for r in self.rows("SELECT prompt_id FROM hook_events ORDER BY at")], ["p1", "p3"])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_oversized_line'"), 1)

    def test_a_line_exactly_at_the_limit_is_taken(self):
        body = self.prompt(2, 100)
        line = json.dumps(body) + "\n"
        size = len(line.encode())
        self.spool(TODAY, [self.prompt(1, 50), body], age=10)
        self.window(size - 40, max_line=size + 1)   # the line is longer than a window and no longer than the limit
        watcher = capture.SpoolWatcher(self.conn, self.folder, "hooks", hooks.ingest_spool, lambda: NOW)
        self.drain(watcher)
        self.assertEqual([r["prompt_id"] for r in self.rows("SELECT prompt_id FROM hook_events ORDER BY at")], ["p1", "p2"])
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hooks_oversized_line'"))

    def test_a_half_written_long_line_waits_for_its_newline_and_is_read_when_it_is_finished(self):
        path = self.spool(TODAY, [], age=10)
        line = (json.dumps(self.prompt(1, 5000)) + "\n").encode()
        path.write_bytes(line[:3000])
        self.window(1000)
        self.assertEqual((self.read()["events"], self.one("SELECT cursor FROM spool_files")), (0, 0))
        path.write_bytes(line)
        self.assertEqual(self.read()["events"], 1)
        self.assertEqual(self.one("SELECT cursor FROM spool_files"), len(line))

    def test_a_skipped_line_does_not_stop_a_sweep_of_the_finished_file(self):
        self.spool(OLD, [self.prompt(1, 9000), self.prompt(2, 10)])
        self.window(1000, max_line=3000)
        while self.read()["more"]:
            pass
        self.assertEqual(self.sweep(), 1)


class Sweeping(SpoolCase):
    def test_a_file_of_a_past_day_that_is_fully_read_is_deleted_with_its_cursor(self):
        path = self.spool(OLD, [stop_line(at=1.0), stop_line(at=2.0)])
        self.read()
        self.assertEqual(self.sweep(), 1)
        self.assertFalse(path.exists())
        self.assertIsNone(self.conn.execute("SELECT 1 FROM spool_files").fetchone())
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'spool_deleted:hooks'"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)  # what was read stays

    def test_todays_file_and_a_file_written_within_the_hour_stay(self):
        today = self.spool(TODAY, [stop_line()], age=10)
        recent = self.spool(OLD, [stop_line(at=5.0)], age=600)
        self.read()
        self.assertEqual(self.sweep(), 0)
        self.assertTrue(today.exists() and recent.exists())

    def test_a_file_nobody_has_read_is_not_deleted(self):
        path = self.spool(OLD, [stop_line()])
        self.assertEqual(self.sweep(), 0)
        self.assertTrue(path.exists())

    def test_complete_lines_past_the_cursor_keep_the_file_until_they_are_read(self):
        path = self.spool(OLD, [stop_line(at=n) for n in range(1, 6)])
        self.read(max_lines=2)
        self.assertEqual(self.sweep(), 0)
        self.assertTrue(path.exists())
        while self.read()["lines"]:
            pass
        self.assertEqual(self.sweep(), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 5)

    def test_a_half_written_last_line_of_a_past_day_does_not_keep_the_file_for_ever(self):
        path = self.spool(OLD, [stop_line()], tail=b'{"v":1,"event":"Stop"')
        self.read()
        self.assertEqual(self.sweep(), 1)
        self.assertFalse(path.exists())

    def test_only_files_named_for_a_day_are_touched(self):
        other = self.folder / "notes.jsonl"
        other.write_text("keep me\n")
        os.utime(other, (NOW - 5 * DAY, NOW - 5 * DAY))
        self.assertEqual(self.sweep(), 0)
        self.assertTrue(other.exists())

    def test_a_file_that_was_replaced_under_the_same_name_is_read_before_it_is_swept(self):
        path = self.spool(OLD, [stop_line()])
        self.read()
        inode = path.stat().st_ino
        os.link(path, self.root / "old-file")   # hold the first file's inode: Linux gives a freed one straight to the next file
        path.unlink()
        self.spool(OLD, [stop_line(at=9.0), stop_line(at=10.0)])
        self.assertNotEqual(path.stat().st_ino, inode)
        self.assertEqual(self.sweep(), 0)
        self.assertEqual(self.read()["events"], 2)
        self.assertEqual(self.sweep(), 1)

    def test_the_hourly_purge_does_it_for_both_spools(self):
        hook_file = self.spool(OLD, [stop_line()])
        self.read()
        otel = self.root / "otel-spool"
        otel.mkdir(mode=0o700)
        otel_file = otel / f"{OLD}.jsonl"
        otel_file.write_text(json.dumps({"v": 1, "received_at": 1.0, "events": [], "dropped": {}}) + "\n")
        os.utime(otel_file, (NOW - 2 * DAY, NOW - 2 * DAY))
        telemetry.ingest_spool(self.conn, otel, NOW)
        removed = capture.purge(self.conn, config.Settings(), NOW, spools=[("otel", otel), ("hooks", self.folder)])
        self.assertEqual((removed["spool:otel"], removed["spool:hooks"]), (1, 1))
        self.assertFalse(hook_file.exists() or otel_file.exists())

    def test_the_daemon_runs_it_with_its_purge(self):
        path = self.spool(OLD, [stop_line()])
        self.conn.close()
        d = daemon.Daemon(config.paths(self.root), config.Settings(firstmate_homes=[], hot_scan_seconds=1e9, sweep_seconds=1e9, capture_backfill_ms_per_tick=0.0), self.home, subscribe=False,
                          clock=lambda: NOW)
        self.addCleanup(d.conn.close)
        stats = d.tick()
        self.assertEqual(stats["hooks"]["events"], 1)
        self.assertEqual(stats["purge"].get("spool:hooks"), 1)
        self.assertFalse(path.exists())


class BadInput(SpoolCase):
    def test_a_forgotten_session_is_skipped_for_hooks_and_telemetry(self):
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES ('gone', 1)")
        self.spool(TODAY, [stop_line("gone"), stop_line("kept", 2.0)], age=10)
        self.assertEqual(self.read()["events"], 1)
        otel = self.root / "otel-spool"
        otel.mkdir(mode=0o700)
        event = {"source": "claude_code", "name": "user_prompt", "at": 1.0, "session_id": "gone", "attrs": {}, "resource": {}, "masked": {}}
        (otel / f"{TODAY}.jsonl").write_text(json.dumps({"v": 1, "received_at": 1.0, "events": [event, {**event, "session_id": "kept", "at": 2.0}], "dropped": {}}) + "\n")
        telemetry.ingest_spool(self.conn, otel, NOW)
        self.assertEqual([r[0] for r in self.conn.execute("SELECT session_id FROM telemetry_events")], ["kept"])  # one export holds both sessions' events
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_forgotten'"), 1)

    def test_one_event_a_row_cannot_take_does_not_take_the_others_of_its_batch(self):
        base = {"source": "claude_code", "name": "api_request", "session_id": "s1", "attrs": {}, "resource": {}, "masked": {}}
        events = [{**base, "at": 1.0, "sequence": 1}, {**base, "at": 2.0, "sequence": 2, "model": "\ud800"}, {**base, "at": 3.0, "sequence": 3, "tool_name": ["a", "b"], "decision": {"k": 1}}]  # a lone surrogate: JSON can say it, SQLite cannot store it
        self.assertEqual(telemetry.insert_events(self.conn, events, NOW), 2)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_bad_event'"), 1)
        row = self.conn.execute("SELECT tool_name, decision FROM telemetry_events WHERE sequence = 3").fetchone()
        self.assertEqual((row["tool_name"], row["decision"]), ('["a","b"]', '{"k":1}'))

    def test_an_event_read_again_after_the_masking_changed_is_the_same_row(self):
        event = {"source": "claude_code", "name": "tool_result", "at": 5.0, "sequence": 4, "session_id": "s1", "tool_use_id": "t1", "attrs": {"output": "a hunter2value"}, "resource": {}, "masked": {}}
        self.assertEqual(telemetry.insert_events(self.conn, [event], NOW), 1)
        self.assertEqual(telemetry.insert_events(self.conn, [{**event, "attrs": {"output": "a [masked:secret]"}}], NOW), 0, "a mark stands for the text it replaced")

    def test_a_locked_database_is_not_a_bad_line(self):
        self.assertNotIn(sqlite3.OperationalError, capture.BAD_LINE_ERRORS)
        for error in (sqlite3.ProgrammingError, OverflowError, ValueError, KeyError, TypeError):
            self.assertIn(error, capture.BAD_LINE_ERRORS)

    def test_scalar_turns_what_a_column_cannot_hold_into_text(self):
        self.assertEqual([capture.scalar(v) for v in (None, "a", 3, 2.5, True, False)], [None, "a", 3, 2.5, 1, 0])
        self.assertEqual(capture.scalar({"b": 1, "a": [1]}), '{"a":[1],"b":1}')
        self.assertEqual(capture.scalar(10 ** 30), str(10 ** 30))


class Purging(SpoolCase):
    def test_a_row_with_no_time_of_its_own_is_aged_by_when_it_arrived_and_each_statement_has_an_index(self):
        base = {"source": "claude_code", "name": "x", "session_id": "s1", "attrs": {}, "resource": {}, "masked": {}}
        telemetry.insert_events(self.conn, [{**base, "at": None, "sequence": 1}, {**base, "at": NOW - 400 * DAY, "sequence": 2}, {**base, "at": NOW, "sequence": 3}], NOW - 400 * DAY)
        removed = capture.purge(self.conn, config.Settings(telemetry_retention_days=365, toolio_retention_days=0, hook_retention_days=0), NOW)
        self.assertEqual(removed, {"telemetry_events": 2})
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)
        for table, column in (("telemetry_events", "at"), ("hook_events", "at")):
            plan = " ".join(str(r[3]) for r in self.conn.execute(f"EXPLAIN QUERY PLAN DELETE FROM {table} WHERE {column} < 1.0"))
            self.assertIn("USING INDEX", plan.upper(), table)


if __name__ == "__main__":
    unittest.main()
