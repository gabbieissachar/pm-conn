"""One log line cannot stop a pass: a line that is too long or nested too deeply is counted and skipped, and the rest of its log is read.

Before the limits a line nested some hundred thousand deep raised RecursionError out of `Ingester.scan`, so no log was ingested at all until that file went. Every log here is made-up
text under a made-up home folder.
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase  # noqa: E402
from rstore import adapters, instructions  # noqa: E402

SID = synth.sid(1)
OTHER = synth.sid(2)


def nested(depth: int) -> str:
    return '{"type":"user","message":' + "[" * depth + "]" * depth + "}\n"


class LineLimits(StoreCase):
    def texts(self, sid: str = SID) -> list[str]:
        return [row["input"] for row in self.rows("SELECT input FROM turns WHERE session_id = ? ORDER BY idx", sid)]

    def corrupt(self) -> int:
        return self.one("SELECT COALESCE(SUM(count), 0) FROM counters WHERE name = 'file_event' AND key = 'corrupt_line'")

    def write(self, sid: str, middle: str, at: float) -> None:
        synth.write_jsonl(synth.claude_path(self.home, sid), [synth.c_user("Before the line?", at), middle, synth.c_user("After the line?", at + 10), synth.c_say("Yes.", at + 11)])

    def test_a_line_nested_past_the_parser_is_skipped_and_every_log_is_still_read(self):
        self.write(SID, nested(200_000), synth.T0)
        self.write(OTHER, synth.lines([synth.c_say("Fine.", synth.T0 + 101)])[0], synth.T0 + 100)
        result = self.ing.scan()
        self.assertEqual(result.errors, [])
        self.assertEqual(self.texts(), ["Before the line?", "After the line?"])
        self.assertEqual(self.texts(OTHER), ["Before the line?", "After the line?"])
        self.assertEqual(self.corrupt(), 1)

    def test_a_line_the_parser_takes_but_the_store_could_not_walk_is_skipped(self):
        self.write(SID, nested(adapters.MAX_DEPTH + 5), synth.T0)
        self.ing.scan()
        self.assertEqual(self.texts(), ["Before the line?", "After the line?"])
        self.assertEqual(self.corrupt(), 1)

    def test_many_brackets_that_are_not_nested_are_kept(self):
        self.write(SID, synth.lines([synth.c_user("[1] {2} " * adapters.MAX_DEPTH, synth.T0 + 5)])[0], synth.T0)
        self.ing.scan()
        self.assertEqual(len(self.texts()), 3)
        self.assertEqual(self.corrupt(), 0)

    def test_an_over_long_line_is_skipped_and_what_follows_it_is_read(self):
        long = synth.lines([synth.c_user("x" * 5000, synth.T0 + 5)])[0]
        with mock.patch.object(adapters, "MAX_LINE_BYTES", 2000), mock.patch.object(adapters, "SKIP_CHUNK", 700):
            self.write(SID, long, synth.T0)
            self.ing.scan()
            path = synth.claude_path(self.home, SID)
            self.assertEqual(self.texts(), ["Before the line?", "After the line?"])
            self.assertEqual(self.one("SELECT cursor_offset FROM sources WHERE path = ?", str(path)), path.stat().st_size)
        self.assertEqual(self.corrupt(), 1)

    def test_an_over_long_line_with_no_end_yet_waits_for_it(self):
        path = synth.claude_path(self.home, SID)
        synth.write_jsonl(path, [synth.c_user("Before the line?", synth.T0), "x" * 5000])
        with mock.patch.object(adapters, "MAX_LINE_BYTES", 2000):
            lines, consumed = adapters.consume(path)
            self.assertEqual(len(lines), 1)
            self.assertEqual(consumed, lines[0].end)

    def test_the_backfill_of_instructions_reads_past_both(self):
        path = synth.claude_path(self.home, SID)
        deep = '{"type":"attachment","attachment":{"type":"instructions","x":' + "[" * 200_000 + "]" * 200_000 + "}}\n"
        good = {"type": "attachment", "uuid": synth.uid("i", 1), "timestamp": synth.iso(synth.T0), "attachment": {"type": "instructions", "memoryFiles": []}}
        synth.write_jsonl(path, [deep, good])
        found = list(instructions.interesting_lines(path, "claude"))
        self.assertEqual([record["uuid"] for _, record in found], [good["uuid"]])


if __name__ == "__main__":
    unittest.main()
