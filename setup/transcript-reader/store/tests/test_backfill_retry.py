"""The two backfills (rstore/toolio.py, rstore/instructions.py) mark a log done only after they have read it, and read it again later when they could not (found by the
independent review of the capture work: an unavailable log was marked done, and a read that failed half way kept its first batches and the mark)."""

from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase  # noqa: E402
from rstore import adapters, capture, instructions, toolio  # noqa: E402
from test_instructions import full_log  # noqa: E402

T0 = synth.T0


def many_calls(n: int) -> list[dict]:
    records = [synth.c_owner(), synth.c_user("go", T0)]
    for i in range(n):
        records += [synth.c_tool("Bash", {"command": f"echo {i}"}, T0 + 1 + i, f"call-{i}"), synth.c_result(f"call-{i}", f"{i}\n", T0 + 1 + i)]
    return records + [synth.c_say("done", T0 + n + 5)]


class Case(StoreCase):
    def ingest(self, records, n=1):
        path = synth.claude_path(self.home, synth.sid(n))
        synth.write_jsonl(path, records)
        self.ing.scan()
        return path

    def progress(self, kind):
        return self.one("SELECT COUNT(*) FROM capture_progress WHERE kind = ?", kind)


class StaleFailedMark(Case):
    """The sixth Opus review (nit): a source read from its first byte by the normal ingest (a re-derivation after a rules change reads it from byte 0) was marked read without
    clearing the mark of an earlier failed backfill, so the table said it both failed and was done. The backfills already cleared it."""

    def test_a_pass_that_reads_a_source_from_its_first_byte_leaves_no_failed_mark_beside_the_read_mark(self):
        path = synth.claude_path(self.home, synth.sid(1))
        synth.write_jsonl(path, many_calls(2))
        self.ing.scan()
        source = self.one("SELECT source_id FROM sources")
        self.conn.execute("DELETE FROM capture_progress")
        # a backfill failed on this source (its log was unreadable then); the source was later skipped by the scope rule and is taken again, from its start, on the same row
        self.conn.execute("INSERT INTO capture_progress(kind, source_id, done_at) VALUES ('tool_io_failed', ?, 1.0), ('instructions_failed', ?, 1.0)", (source, source))
        self.conn.execute("UPDATE sources SET state = 'skipped', skip_reason = 'scope', cursor_offset = 0, turn_start_offset = 0, turn_start_idx = 0, mtime_ns = 0")
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources"), 1)
        kinds = sorted((r[0], r[1]) for r in self.conn.execute("SELECT kind, source_id FROM capture_progress"))
        self.assertEqual(kinds, [("instructions", source), ("tool_io", source)])

    def test_mark_read_is_the_one_place_that_says_a_source_is_read(self):
        self.conn.execute("INSERT INTO capture_progress(kind, source_id, done_at) VALUES ('tool_io_failed', 7, 1.0), ('instructions_failed', 7, 1.0)")
        capture.mark_read(self.conn, "tool_io", 7, 5.0)
        self.assertEqual(sorted((r[0], r[1]) for r in self.conn.execute("SELECT kind, done_at FROM capture_progress")), [("instructions_failed", 1.0), ("tool_io", 5.0)])
        instructions.mark_done(self.conn, "instructions", 7, 6.0)
        self.assertEqual(sorted(r[0] for r in self.conn.execute("SELECT kind FROM capture_progress")), ["instructions", "tool_io"])


class ToolIoBackfill(Case):
    def reset(self):
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress")

    def test_a_log_that_is_gone_is_counted_not_marked_and_read_when_it_comes_back(self):
        path = self.ingest(many_calls(3))
        before = [tuple(r) for r in self.conn.execute("SELECT tool_use_id, args, result FROM tool_io ORDER BY tool_use_id")]
        self.reset()
        moved = path.with_name("moved.jsonl.away")
        os.rename(path, moved)
        result = toolio.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["failed"], result["remaining"]), (0, 1, 1))
        self.assertEqual((self.progress("tool_io"), self.one("SELECT COUNT(*) FROM tool_io")), (0, 0))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'toolio_backfill:OSError'"), 1)
        os.rename(moved, path)
        again = toolio.backfill(self.conn, self.settings)
        self.assertEqual((again["sources"], again["failed"], again["remaining"]), (1, 0, 0))
        self.assertEqual([tuple(r) for r in self.conn.execute("SELECT tool_use_id, args, result FROM tool_io ORDER BY tool_use_id")], before)
        self.assertEqual(self.progress("tool_io"), 1)

    def test_a_read_that_fails_half_way_leaves_none_of_its_first_batches_and_no_mark(self):
        self.ingest(many_calls(400))   # 800 tool records: the first 300 are stored as a batch before the failure below
        total = self.one("SELECT COUNT(*) FROM tool_io")
        self.reset()
        original = adapters.read_lines

        def broken(path, start=0):
            for n, line in enumerate(original(path, start)):
                if n == 650:
                    raise OSError("the log became unreadable")
                yield line

        adapters.read_lines = broken
        self.addCleanup(lambda: setattr(adapters, "read_lines", original))
        result = toolio.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["failed"], result["calls"]), (0, 1, 0))
        self.assertEqual((self.one("SELECT COUNT(*) FROM tool_io"), self.progress("tool_io")), (0, 0))   # nothing of the 600 records already stored survives
        self.assertFalse(self.conn.in_transaction)
        adapters.read_lines = original
        again = toolio.backfill(self.conn, self.settings)
        self.assertEqual((again["sources"], again["failed"]), (1, 0))
        self.assertEqual((self.one("SELECT COUNT(*) FROM tool_io"), self.progress("tool_io")), (total, 1))
        self.assertEqual(self.one("SELECT COUNT(*) FROM (SELECT source_id, tool_use_id FROM tool_io GROUP BY 1, 2 HAVING COUNT(*) > 1)"), 0)

    def test_a_failed_source_does_not_stop_the_others_of_the_same_pass(self):
        first = self.ingest(many_calls(2), n=1)
        self.ingest(many_calls(2), n=2)
        self.reset()
        os.rename(first, first.with_name("away"))
        result = toolio.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["failed"], result["remaining"]), (1, 1, 1))
        self.assertGreater(self.one("SELECT COUNT(*) FROM tool_io"), 0)

    def newest_missing(self):
        """Two logs: the older one readable, the newest one gone."""
        older = self.ingest(many_calls(2), n=1)
        newest = self.ingest(many_calls(2), n=2)
        self.conn.execute("UPDATE sources SET last_ingested = CASE session_id WHEN ? THEN 100.0 ELSE 200.0 END", (synth.sid(1),))
        self.reset()
        away = newest.with_name("away")
        os.rename(newest, away)
        return older, newest, away

    def test_a_failed_log_gives_the_readable_one_its_turn_when_a_pass_reads_only_one(self):
        older, newest, away = self.newest_missing()
        first = toolio.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((first["sources"], first["failed"], first["remaining"]), (0, 1, 2))
        second = toolio.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((second["sources"], second["failed"], second["remaining"]), (1, 0, 1))   # the older log was read, not the missing one again
        self.assertGreater(self.one("SELECT COUNT(*) FROM tool_io WHERE session_id = ?", synth.sid(1)), 0)
        self.assertEqual(self.progress("tool_io"), 1)

    def test_the_failed_log_is_still_eligible_and_is_read_when_it_comes_back(self):
        older, newest, away = self.newest_missing()
        for _ in range(3):
            toolio.backfill(self.conn, self.settings, limit=1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM capture_progress WHERE kind = 'tool_io_failed'"), 1)
        os.rename(away, newest)
        result = toolio.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((result["sources"], result["failed"], result["remaining"]), (1, 0, 0))
        self.assertEqual(self.one("SELECT COUNT(*) FROM capture_progress WHERE kind = 'tool_io_failed'"), 0)   # the mark goes with the success

    def test_failed_logs_are_tried_oldest_failure_first(self):
        self.ingest(many_calls(2), n=1)
        self.ingest(many_calls(2), n=2)
        self.reset()
        self.conn.execute("INSERT INTO capture_progress(kind, source_id, done_at) SELECT 'tool_io_failed', source_id, CASE session_id WHEN ? THEN 50.0 ELSE 10.0 END FROM sources", (synth.sid(1),))
        order = [r[0] for r in self.conn.execute(capture.pending_sources_sql("tool_io", "'claude'"), (10,))]
        self.assertEqual(order, [r[0] for r in self.conn.execute("SELECT source_id FROM sources WHERE session_id = ? UNION ALL SELECT source_id FROM sources WHERE session_id = ?",
                                                                 (synth.sid(2), synth.sid(1)))])


class InstructionsBackfill(Case):
    def reset(self):
        self.conn.execute("DELETE FROM instruction_items")
        self.conn.execute("DELETE FROM request_configs")
        self.conn.execute("DELETE FROM capture_progress")

    def test_a_log_that_is_gone_is_counted_not_marked_and_read_when_it_comes_back(self):
        path = self.ingest(full_log())
        items = self.one("SELECT COUNT(*) FROM instruction_items")
        self.reset()
        moved = path.with_name("moved.jsonl.away")
        os.rename(path, moved)
        result = instructions.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["failed"], result["remaining"], result["items"]), (0, 1, 1, 0))
        self.assertEqual((self.progress("instructions"), self.one("SELECT COUNT(*) FROM instruction_items")), (0, 0))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'instructions_backfill:OSError'"), 1)
        os.rename(moved, path)
        again = instructions.backfill(self.conn, self.settings)
        self.assertEqual((again["sources"], again["failed"], again["remaining"]), (1, 0, 0))
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), items)
        self.assertEqual(self.progress("instructions"), 1)

    def test_a_read_that_fails_half_way_leaves_nothing_and_no_mark(self):
        self.ingest(full_log())
        items = self.one("SELECT COUNT(*) FROM instruction_items")
        self.reset()
        original = instructions.interesting_lines

        def broken(path, harness, start=0):
            for n, pair in enumerate(original(path, harness, start)):
                if n == 2:
                    raise OSError("the log became unreadable")
                yield pair

        instructions.interesting_lines = broken
        self.addCleanup(lambda: setattr(instructions, "interesting_lines", original))
        result = instructions.backfill(self.conn, self.settings)
        self.assertEqual((result["sources"], result["failed"]), (0, 1))
        self.assertEqual((self.one("SELECT COUNT(*) FROM instruction_items"), self.progress("instructions")), (0, 0))
        instructions.interesting_lines = original
        self.assertEqual(instructions.backfill(self.conn, self.settings)["sources"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items"), items)

    def test_a_failed_log_gives_the_readable_one_its_turn_when_a_pass_reads_only_one(self):
        older = self.ingest(full_log(), n=1)
        newest = self.ingest(full_log(), n=2)
        self.conn.execute("UPDATE sources SET last_ingested = CASE session_id WHEN ? THEN 100.0 ELSE 200.0 END", (synth.sid(1),))
        self.reset()
        away = newest.with_name("away")
        os.rename(newest, away)
        first = instructions.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((first["sources"], first["failed"], first["remaining"]), (0, 1, 2))
        second = instructions.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((second["sources"], second["failed"], second["remaining"]), (1, 0, 1))
        self.assertGreater(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = ?", synth.sid(1)), 0)
        os.rename(away, newest)
        last = instructions.backfill(self.conn, self.settings, limit=1)
        self.assertEqual((last["sources"], last["failed"], last["remaining"]), (1, 0, 0))
        self.assertEqual(self.one("SELECT COUNT(*) FROM capture_progress WHERE kind = 'instructions_failed'"), 0)


if __name__ == "__main__":
    unittest.main()
