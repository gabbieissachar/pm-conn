"""A tool call's arguments are stored as the log wrote them (the seventh review, must-fix 4).

The ingest reads a log line with Python's JSON parser, and the parse changes what the text said: `0.123456789012345671` becomes `0.12345678901234568`, `1e400` becomes a float
that prints as `Infinity` (not JSON), and an object that names a key twice keeps the last value. The tool-call extractor took the arguments from that record, so a Claude call's stored
arguments were no longer the call, with `args_cut` still 0. A line that holds a tool call is now kept as text (`adapters.Line.text`) and the arguments are read again from it with the
exact reader (`toolio.extract`), through a raw Claude transcript, the backfill and the other harnesses. Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase  # noqa: E402
from rstore import adapters, mask, toolio  # noqa: E402

T0 = synth.T0
RATE = "0.123456789012345671"
OTHER = "0.123456789012345679"
PLACE = {"RATE": RATE, "BIG": "1e400", "UP": "1E5", "NEG": "-0", "HUGE": "123456789012345678901234567890"}


def exact_line(record: dict) -> str:
    """The record as a log line, with the placeholder strings replaced by the number texts that a float would change, and a key written twice."""
    text = json.dumps(record, ensure_ascii=False)
    for name, token in PLACE.items():
        text = text.replace(f'"@{name}@"', token)
    return text.replace('"state": "first"', '"state": "first", "state": "second"')


def write_raw(path: Path, lines: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def strict(text: str):
    def refuse(name):
        raise ValueError(f"{name} is not JSON")
    return json.loads(text, parse_constant=refuse, parse_float=Decimal, parse_int=Decimal)


class Fixture(StoreCase):
    def call_record(self, call_id: str, tool_input: dict, at: float) -> dict:
        return synth.c_tool("Bash", tool_input, at, call_id)

    def ingest_lines(self, lines: list[str], n: int = 1) -> str:
        write_raw(synth.claude_path(self.home, synth.sid(n)), lines)
        self.ing.scan()
        return synth.sid(n)

    def io(self, session: str) -> list[dict]:
        return [dict(r) for r in self.conn.execute("SELECT * FROM tool_io WHERE session_id = ? ORDER BY call_offset", (session,))]


class Claude(Fixture):
    def lines(self) -> list[str]:
        arguments = {"command": "run", "rate": "@RATE@", "big": "@BIG@", "up": "@UP@", "neg": "@NEG@", "huge": "@HUGE@", "state": "first"}
        return [json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), exact_line(self.call_record("call-1", arguments, T0 + 1)),
                json.dumps(synth.c_result("call-1", "ok", T0 + 2)), json.dumps(synth.c_say("done", T0 + 3))]

    def check(self, row: dict) -> None:
        for token in (RATE, "1e400", "1E5", "-0", "123456789012345678901234567890"):
            self.assertIn(token, row["args"])
        self.assertNotIn("Infinity", row["args"])
        self.assertNotIn("0.12345678901234568", row["args"].replace(RATE, ""))   # the float's rounding of the number is not there
        self.assertIn('"state":"first"', row["args"])   # both values of the repeated key
        self.assertIn('"state":"second"', row["args"])
        strict(row["args"])   # the stored arguments are JSON a strict parser reads
        self.assertEqual(row["args_cut"], 0)

    def test_a_raw_claude_transcript_keeps_the_numbers_and_the_repeated_key_of_a_call(self):
        sid = self.ingest_lines(self.lines())
        (row,) = self.io(sid)
        self.check(row)

    def test_the_backfill_reads_the_same_arguments(self):
        sid = self.ingest_lines(self.lines())
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress WHERE kind = 'tool_io'")
        toolio.backfill(self.conn, self.settings)
        (row,) = self.io(sid)
        self.check(row)

    def test_the_arguments_of_a_masked_call_still_keep_them(self):
        arguments = {"command": 'export MY_API_TOKEN="aaaabbbb1111" && run', "rate": "@RATE@", "state": "first"}
        sid = self.ingest_lines([json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), exact_line(self.call_record("call-2", arguments, T0 + 1)),
                                 json.dumps(synth.c_result("call-2", "ok", T0 + 2))])
        (row,) = self.io(sid)
        self.assertNotIn("aaaabbbb1111", row["args"])
        self.assertIn(RATE, row["args"])
        self.assertIn('"state":"second"', row["args"])

    def test_a_call_whose_arguments_have_nothing_a_float_changes_is_stored_as_before(self):
        sid = self.ingest_lines([json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), json.dumps(self.call_record("call-3", {"command": "ls", "n": 3, "x": 1.5}, T0 + 1))])
        (row,) = self.io(sid)
        self.assertEqual(row["args"], '{"command":"ls","n":3,"x":1.5}')

    def test_the_credential_path_rule_still_reads_the_call(self):
        sid = self.ingest_lines([json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)),
                                 exact_line(self.call_record("call-4", {"command": "cat ~/.aws/credentials", "rate": "@RATE@"}, T0 + 1)), json.dumps(synth.c_result("call-4", "secret text", T0 + 2))])
        (row,) = self.io(sid)
        self.assertEqual((row["hidden"], row["args"], row["result"]), (1, None, None))

    def test_a_line_without_a_tool_call_keeps_no_text(self):
        write_raw(synth.claude_path(self.home, synth.sid(2)), [json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), json.dumps(synth.c_say("done", T0 + 1)),
                                                              json.dumps(self.call_record("c", {"command": "ls"}, T0 + 2))])
        lines = list(adapters.read_lines(synth.claude_path(self.home, synth.sid(2))))
        self.assertEqual([line.text is not None for line in lines], [False, False, False, True])


class OtherHarnesses(Fixture):
    def test_pi_and_copilot_calls_keep_their_numbers_too(self):
        pi_record = {"type": "message", "timestamp": synth.iso(T0), "message": {"role": "assistant", "content": [
            {"type": "toolCall", "id": "pi-1", "name": "bash", "arguments": {"command": "ls", "rate": "@RATE@", "state": "first"}}]}}
        copilot_record = {"type": "tool.execution_start", "timestamp": synth.iso(T0), "data": {"toolCallId": "cp-1", "toolName": "bash",
                                                                                       "arguments": {"command": "ls", "rate": "@RATE@", "state": "first"}}}
        for harness, record, call_id in (("pi", pi_record, "pi-1"), ("copilot", copilot_record, "cp-1")):
            text = exact_line(record)
            items = toolio.extract(harness, json.loads(text), 0, {}, text)
            (call,) = [item for item in items if isinstance(item, toolio.Call)]
            self.assertEqual(call.tool_use_id, call_id)
            self.assertIn(RATE, call.args)
            self.assertIn('"state":"second"', call.args)
            lossy = toolio.extract(harness, json.loads(text), 0, {})
            self.assertNotIn(RATE, [item for item in lossy if isinstance(item, toolio.Call)][0].args)   # without the text it is what the parse made of it

    def test_a_codex_call_keeps_its_arguments_string_as_it_always_did(self):
        record = {"type": "response_item", "timestamp": synth.iso(T0), "payload": {"type": "function_call", "name": "shell", "call_id": "cx-1", "arguments": '{"rate": %s}' % RATE}}
        (call,) = toolio.extract("codex", record, 0, {})
        self.assertEqual(call.args, '{"rate": %s}' % RATE)


if __name__ == "__main__":
    unittest.main()
