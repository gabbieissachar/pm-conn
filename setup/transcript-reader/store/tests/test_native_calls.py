"""A tool call is found by what its record says, and its arguments are read from the line wherever the call stands in it (the eighth review, must-fix 4).

The ingest read a line again from its text only when the bytes of the line held the plain word `"tool_use"`, and only when the line was under 4,000,000 characters. A discriminator
the JSON writer spelled with an escape (`"tool\\u005fuse"`) decodes to the same word and was not found, and a line with a long unrelated block beside the call was too long: both
stored the arguments the plain parse made of the call (a number through a float, `1e400` as `Infinity`, the first of a repeated key lost) with `args_cut` still 0. The decoded record
now says whether the line holds a call (`adapters.holds_call`), and the call's own arguments are located in the text by their path (`toolio.value_text`) and read with the exact reader, so
the size of the rest of the line changes nothing. Every value is made up.
"""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from rstore import adapters, mask, toolio  # noqa: E402
from test_native_arguments import PLACE, RATE, T0, Fixture, exact_line, strict, write_raw  # noqa: E402


def escaped(line: str) -> str:
    """The same line as a writer that escapes the underscore of the discriminator writes it."""
    assert '"type": "tool_use"' in line
    return line.replace('"type": "tool_use"', '"type": "tool\\u005fuse"')


ARGUMENTS = {"command": "run", "rate": "@RATE@", "big": "@BIG@", "up": "@UP@", "neg": "@NEG@", "huge": "@HUGE@", "state": "first"}


class Where(Fixture):
    def lines(self, call_line: str) -> list[str]:
        return [json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), call_line, json.dumps(synth.c_result("call-1", "ok", T0 + 2)), json.dumps(synth.c_say("done", T0 + 3))]

    def check(self, row: dict) -> None:
        for token in (RATE, "1e400", "1E5", "-0", "123456789012345678901234567890"):
            self.assertIn(token, row["args"])
        self.assertNotIn("Infinity", row["args"])
        self.assertIn('"state":"first"', row["args"])   # both values of the repeated key
        self.assertIn('"state":"second"', row["args"])
        strict(row["args"])
        self.assertEqual(row["args_cut"], 0)

    def test_a_discriminator_written_with_an_escape_is_still_a_tool_call_and_keeps_its_numbers(self):
        line = escaped(exact_line(self.call_record("call-1", ARGUMENTS, T0 + 1)))
        self.assertNotIn(b'"tool_use"', line.encode())   # the plain word is not in the line
        self.assertLess(len(line), 600)
        sid = self.ingest_lines(self.lines(line))
        (row,) = self.io(sid)
        self.check(row)

    def test_so_does_the_backfill(self):
        sid = self.ingest_lines(self.lines(escaped(exact_line(self.call_record("call-1", ARGUMENTS, T0 + 1)))))
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress WHERE kind = 'tool_io'")
        toolio.backfill(self.conn, self.settings)
        (row,) = self.io(sid)
        self.check(row)

    def test_a_line_longer_than_the_parse_limit_with_a_long_block_beside_the_call_keeps_the_numbers_too(self):
        record = self.call_record("call-1", ARGUMENTS, T0 + 1)
        record["message"]["content"].insert(0, {"type": "text", "text": "padding " * 500_000})   # about four million characters before the call
        record["message"]["content"].append({"type": "text", "text": "after " * 1000})
        line = exact_line(record)
        self.assertGreater(len(line), mask.JSON_PARSE_LIMIT)
        sid = self.ingest_lines(self.lines(line))
        (row,) = self.io(sid)
        self.check(row)
        self.assertLess(len(row["args"]), 400)   # the padding is not part of the arguments

    def test_the_call_after_another_call_and_after_the_padding_is_its_own(self):
        record = self.call_record("call-1", {"command": "first", "rate": "@RATE@"}, T0 + 1)
        second = self.call_record("call-2", {"command": "second", "rate": "@BIG@", "state": "first"}, T0 + 1)["message"]["content"][0]
        record["message"]["content"] = [{"type": "text", "text": "x" * 100_000}, record["message"]["content"][0], {"type": "text", "text": "y" * 100_000}, second]
        sid = self.ingest_lines([json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), exact_line(record),
                                 json.dumps(synth.c_result("call-1", "ok", T0 + 2)), json.dumps(synth.c_result("call-2", "ok", T0 + 3))])
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        self.assertIn(RATE, rows["call-1"]["args"])
        self.assertIn('"command":"first"', rows["call-1"]["args"])
        self.assertIn("1e400", rows["call-2"]["args"])
        self.assertIn('"state":"second"', rows["call-2"]["args"])
        self.assertNotIn("Infinity", rows["call-2"]["args"] + rows["call-1"]["args"])

    def test_a_line_that_holds_no_call_keeps_no_text_and_one_that_does_keeps_it_whatever_its_spelling(self):
        plain = json.dumps(self.call_record("c", {"command": "ls"}, T0 + 2))
        write_raw(synth.claude_path(self.home, synth.sid(2)), [json.dumps(synth.c_owner()), json.dumps(synth.c_say("done", T0 + 1)), plain, escaped(plain)])
        lines = list(adapters.read_lines(synth.claude_path(self.home, synth.sid(2))))
        self.assertEqual([line.text is not None for line in lines], [False, False, True, True])

    def test_a_line_that_only_mentions_the_word_is_not_a_call(self):
        mention = json.dumps(synth.c_say('the field "tool_use" and "toolCall" are in the log', T0 + 1))
        write_raw(synth.claude_path(self.home, synth.sid(2)), [json.dumps(synth.c_owner()), mention])
        lines = list(adapters.read_lines(synth.claude_path(self.home, synth.sid(2))))
        self.assertEqual([line.text is not None for line in lines], [False, False])   # the bytes hold the word; the record holds no call


class OtherHarnesses(Fixture):
    def test_pi_and_copilot_calls_in_a_long_line_with_an_escaped_discriminator_keep_their_numbers(self):
        pad = {"type": "text", "text": "z" * 4_100_000}
        pi_record = {"type": "message", "timestamp": synth.iso(T0), "message": {"role": "assistant", "content": [
            pad, {"type": "toolCall", "id": "pi-1", "name": "bash", "arguments": {"command": "ls", "rate": "@RATE@", "state": "first"}}]}}
        copilot_record = {"type": "assistant.message", "timestamp": synth.iso(T0), "data": {"content": "z" * 4_100_000, "toolRequests": [
            {"toolCallId": "cp-1", "name": "bash", "arguments": {"command": "ls", "rate": "@RATE@", "state": "first"}}]}}
        for harness, record, call_id, spelled in (("pi", pi_record, "pi-1", '"type": "toolCall"'), ("copilot", copilot_record, "cp-1", '"toolCallId"')):
            text = exact_line(record).replace(spelled, spelled.replace("Call", "\\u0043all").replace("toolCallId", "tool\\u0043allId"))
            self.assertGreater(len(text), mask.JSON_PARSE_LIMIT)
            decoded = json.loads(text)
            self.assertTrue(adapters.holds_call(decoded), harness)
            (call,) = [item for item in toolio.extract(harness, decoded, 0, {}, text) if isinstance(item, toolio.Call)]
            self.assertEqual(call.tool_use_id, call_id)
            self.assertIn(RATE, call.args)
            self.assertIn('"state":"second"', call.args)


class TheLocator(unittest.TestCase):
    def test_a_value_is_found_by_its_path_whatever_the_layout(self):
        text = ' {"a": [1, {"b": "x", "input" :\n  {"n": 1.50, "k": [1,2]}}], "z": 2}\n'
        self.assertEqual(toolio.value_text(text, ("a", 1, "input")), '{"n": 1.50, "k": [1,2]}')
        self.assertEqual(toolio.value_text(text, ("a", 0)), "1")
        self.assertEqual(toolio.value_text(text, ("z",)), "2")
        self.assertEqual(toolio.value_text(text, ()), text.strip() if False else text[text.index("{"):text.rindex("}") + 1])

    def test_a_repeated_key_is_the_last_one_as_the_parse_that_made_the_record_reads_it(self):
        text = '{"input": {"v": 1}, "other": 0, "input": {"v": 2}}'
        self.assertEqual(toolio.value_text(text, ("input",)), '{"v": 2}')
        self.assertEqual(json.loads(text)["input"], {"v": 2})

    def test_a_path_that_is_not_there_or_a_text_that_is_not_that_shape_is_none(self):
        text = '{"a": [1, 2], "b": {"c": 3}}'
        for path in (("x",), ("a", 5), ("a", "b"), ("b", 0), ("b", "c", "d"), ("a", 0, 0)):
            self.assertIsNone(toolio.value_text(text, path), path)
        for broken in ('{"a": ', '{"a" 1}', '[1, 2', '{"a": [1,}', "", "5"):
            self.assertIsNone(toolio.value_text(broken, ("a",)), broken)

    def test_a_string_with_braces_quotes_and_escapes_does_not_confuse_it(self):
        text = '{"s": "}],\\"{[", "input": {"q": "\\\\\\"}"}, "t": "end"}'
        self.assertEqual(json.loads(text)["input"], {"q": '\\"}'})
        self.assertEqual(toolio.value_text(text, ("input",)), '{"q": "\\\\\\"}"}')

    def test_what_it_reads_is_what_a_parse_of_the_whole_line_reads(self):
        record = {"message": {"content": [{"type": "text", "text": "a" * 5000}, {"type": "tool_use", "id": "t", "input": {"command": "ls", "n": 1, "list": [1, {"x": None}]}}]}}
        text = json.dumps(record)
        raw = toolio.value_text(text, ("message", "content", 1, "input"))
        self.assertEqual(json.loads(raw), record["message"]["content"][1]["input"])

    def test_the_cost_is_that_of_the_scanner_and_not_of_the_hooks(self):
        padding = "p" * 40_000_000
        text = json.dumps({"message": {"content": [{"type": "text", "text": padding}, {"type": "tool_use", "id": "t", "input": {"command": "ls"}}]}})
        started = time.process_time()
        raw = toolio.value_text(text, ("message", "content", 1, "input"))
        spent = time.process_time() - started
        self.assertEqual(raw, '{"command": "ls"}')
        self.assertLess(spent, 2.0, "forty million characters of padding are scanned at the speed of the C scanner")


if __name__ == "__main__":
    unittest.main()
