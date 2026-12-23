"""A JSON document is written back as it said (the sixth review, must-fix 3).

Masking reads a JSON text as values and writes it back when it found something. Through a Python float a number lost its text (`0.123456789012345671` became
`0.12345678901234568`, `1E5` became `100000.0`, `1e400` became `Infinity`, which is not JSON), and an object that named a key twice kept only its last value. The store's results
and arguments went through that on the way in, `remask` repeated it on the way back, and `remask --slim-hooks` compared two texts through it before it deleted the only copy of one.
Now a number keeps its text (`mask.Num`, `mask.Int`), an object with a repeated key keeps every value (`mask.Pairs`), and the slimming compares the texts as written and keeps a field
whose original length or cut the matching row says differently. Every value is made up and plain."""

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
from rstore import config, mask, remask  # noqa: E402

T0 = synth.T0
NOW = 1796284800.0
EMAIL = "someone@example.org"
RATE_A = "0.123456789012345671"
RATE_B = "0.123456789012345679"
DOCUMENT = '{"rate": %s, "big": 1e400, "e": 1E5, "zero": -0, "tail": 1.50, "huge": 123456789012345678901234567890, "who": "write to %s"}' % (RATE_A, EMAIL)
TOKENS = (RATE_A, "1e400", "1E5", "-0", "1.50", "123456789012345678901234567890")


def strict(text: str):
    """The text read by a strict JSON parser (NaN and Infinity refused) with every number as an exact decimal."""
    def refuse(name):
        raise ValueError(f"{name} is not JSON")
    return json.loads(text, parse_constant=refuse, parse_float=Decimal, parse_int=Decimal)


def numbers(value):
    """Every number in a document, in order of appearance, as exact decimals."""
    if isinstance(value, Decimal):
        yield value
    elif isinstance(value, dict):
        for item in value.values():
            yield from numbers(item)
    elif isinstance(value, list):
        for item in value:
            yield from numbers(item)


class WhatIsWrittenBack(unittest.TestCase):
    def assert_exact(self, stored: str, *, counts=None, found=None):
        for token in TOKENS:
            self.assertIn(token, stored)
        self.assertNotIn("Infinity", stored)
        self.assertNotIn(EMAIL, stored)
        self.assertIn("[masked:email]", stored)
        self.assertEqual(sorted(numbers(strict(stored))), sorted(numbers(strict(DOCUMENT))))   # every number keeps its exact value (the compact forms sort their keys)
        if counts is not None:
            self.assertEqual(counts, found)

    def test_a_result_keeps_its_numbers_when_an_email_beside_them_is_masked(self):
        stored, counts = mask.mask_result(DOCUMENT)
        self.assert_exact(stored, counts=counts, found={"email": 1})
        self.assertEqual(stored, DOCUMENT.replace(EMAIL, "[masked:email]"))   # and the layout is the one the tool printed

    def test_the_capture_path_for_a_result_does_the_same(self):
        stored, counts, original, cut = mask.safe_result(DOCUMENT, 8000)
        self.assert_exact(stored, counts=counts, found={"email": 1})
        self.assertEqual((original, cut), (len(DOCUMENT), False))

    def test_arguments_and_telemetry_strings_keep_their_numbers_too(self):
        for stored, counts in (mask.mask_jsonish(DOCUMENT), mask.safe_jsonish(DOCUMENT, 8000)[:2], (mask.mask_attrs({"tool_parameters": DOCUMENT})[0]["tool_parameters"], {"email": 1})):
            self.assert_exact(stored, counts=counts, found={"email": 1})

    def test_a_document_held_in_a_string_of_another_keeps_its_numbers(self):
        masked, counts = mask.mask_json({"outer": DOCUMENT})
        self.assert_exact(masked["outer"], counts=counts, found={"email": 1})

    def test_an_indented_document_keeps_its_layout_and_its_numbers(self):
        text = '{\n  "a": %s,\n  "b": [\n    1e400,\n    "%s"\n  ],\n  "c": {}\n}\n' % (RATE_A, EMAIL)
        stored, counts = mask.mask_result(text)
        self.assertEqual(stored, text.replace(EMAIL, "[masked:email]"))
        self.assertEqual(counts, {"email": 1})

    def test_a_document_nothing_was_found_in_is_returned_as_printed(self):
        text = '{"rate": %s, "big": 1e400, "e": 1E5, "tail": 1.50}' % RATE_A
        self.assertEqual(mask.mask_result(text), (text, {}))
        self.assertEqual(mask.safe_result(text, 8000)[0], text)

    def test_non_finite_numbers_a_tool_printed_are_written_as_printed_and_none_is_made_up(self):
        printed = '{"a": NaN, "b": -Infinity, "who": "%s"}' % EMAIL
        stored, _ = mask.mask_result(printed)
        self.assertEqual(stored, printed.replace(EMAIL, "[masked:email]"))
        for text in (mask.mask_jsonish('{"v": 1e999, "who": "%s"}' % EMAIL)[0], mask.mask_result('{"v": 1e999, "who": "%s"}' % EMAIL)[0]):
            self.assertNotIn("Infinity", text)
            strict(text)

    def test_a_second_pass_changes_nothing(self):
        once, _ = mask.mask_result(DOCUMENT)
        self.assertEqual(mask.mask_result(once), (once, {}))
        compact, _ = mask.mask_jsonish(DOCUMENT)
        self.assertEqual(mask.mask_jsonish(compact), (compact, {}))

    def test_a_key_named_twice_keeps_each_of_its_values_and_each_is_masked(self):
        text = '{"status": "queued", "status": "complete", "who": "%s", "who": "%s"}' % (EMAIL, EMAIL)
        stored, counts = mask.mask_result(text)
        self.assertEqual(stored, '{"status": "queued", "status": "complete", "who": "[masked:email]", "who": "[masked:email]"}')
        self.assertEqual(counts, {"email": 2})
        compact, _ = mask.mask_jsonish(text)
        self.assertEqual(compact, '{"status":"queued","status":"complete","who":"[masked:email]","who":"[masked:email]"}')

    def test_a_credential_named_twice_is_masked_each_time(self):
        value, counts = mask.mask_json(mask.parse('{"token": "aaaabbbb1111", "token": "ccccdddd2222", "n": 1}'))
        self.assertEqual(mask.dumps(value), '{"n":1,"token":"[masked:secret]","token":"[masked:secret]"}')
        self.assertEqual(counts, {"secret": 2})

    def test_a_repeated_key_in_a_nested_object_and_in_a_list_is_kept(self):
        text = '[{"a": {"k": 1, "k": 2}}, {"k": "%s", "k": "x"}]' % EMAIL
        stored, _ = mask.mask_result(text)
        self.assertEqual(stored, '[{"a": {"k": 1, "k": 2}}, {"k": "[masked:email]", "k": "x"}]')

    def test_the_parse_and_the_writer_agree_on_every_shape(self):
        for text in ('{"a":[1,2.5,"x",null,true,false,{}],"b":{"c":[]}}', '[]', '{}', '[[1e400],{"k":1}]', '{"s":"\\u00e9\\n\\"q\\""}'):
            self.assertEqual(json.loads(mask.dumps(mask.parse(text))), json.loads(text))
        self.assertEqual(mask.dumps(mask.parse('[{"k":1,"k":2},[1e400]]')), '[{"k":1,"k":2},[1e400]]')
        plain = {"b": [1, 2.5, None], "a": {"z": True, "y": "x"}}
        self.assertEqual(mask.dumps(plain), json.dumps(plain, separators=(",", ":"), sort_keys=True, ensure_ascii=False))
        for indent in (" ", "  ", "\t"):
            self.assertEqual("".join(mask._chunks(plain, indent, ",", ": ", False)), json.dumps(plain, indent=indent, ensure_ascii=False))
        self.assertEqual("".join(mask._chunks(plain, None, ", ", ": ", False)), json.dumps(plain, ensure_ascii=False))
        self.assertEqual("".join(mask._chunks({}, "  ", ",", ": ", False)) + "".join(mask._chunks([], "  ", ",", ": ", False)), "{}[]")


class StoredAndRepaired(StoreCase):
    def ingest(self, records):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), records)
        self.ing.scan()

    def test_the_capture_stores_a_result_with_its_numbers_and_an_email_masked(self):
        self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "cat rates.json"}, T0 + 1, "call-1"), synth.c_result("call-1", DOCUMENT, T0 + 2)])
        row = self.rows("SELECT result, result_cut, masked FROM tool_io")[0]
        self.assertEqual(row["result_cut"], 0)
        self.assertEqual(row["result"], DOCUMENT.replace(EMAIL, "[masked:email]"))
        self.assertEqual(json.loads(row["masked"]), {"email": 1})
        strict(row["result"])

    def test_remask_repairs_a_stored_result_without_touching_its_numbers(self):
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', '{}', 2, ?, ?, '{}', 1.0)",
                          (DOCUMENT, len(DOCUMENT)))
        where = config.paths(self.root)
        self.assertEqual(remask.run(self.conn, where, tables=("tool_io",), dry_run=True)["tables"]["tool_io"]["changed"], 1)
        self.assertEqual(self.one("SELECT result FROM tool_io"), DOCUMENT)   # a preview writes nothing
        remask.run(self.conn, where, tables=("tool_io",), dry_run=False, now=NOW)
        stored = self.one("SELECT result FROM tool_io")
        self.assertEqual(stored, DOCUMENT.replace(EMAIL, "[masked:email]"))
        strict(stored)
        self.assertEqual(remask.run(self.conn, where, tables=("tool_io",), dry_run=False, now=NOW)["tables"]["tool_io"]["changed"], 0)


def jtext(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


class SlimmingIsLossless(StoreCase):
    """`remask --slim-hooks` removes a hook field only when `tool_io` holds everything the field says. The reviewer's three cases, each through the preview and the write."""

    def setUp(self):
        super().setUp()
        self.where = config.paths(self.root)

    def tool_io(self, call, *, args=None, result=None, args_len=None, result_len=None, result_cut=0):
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, result_cut, masked, at) VALUES (1, 's1', ?, 'Bash', ?, ?, ?, ?, ?, '{}', 1.0)",
                          (call, args, len(args or "") if args_len is None else args_len, result, len(result or "") if result_len is None else result_len, result_cut))

    def hook(self, call, payload, event="PostToolUse"):
        self.conn.execute("INSERT INTO hook_events(session_id, event, at, received_at, tool_name, tool_use_id, payload, masked, ekey) VALUES ('s1', ?, 1.0, ?, 'Bash', ?, ?, '{}', ?)",
                          (event, NOW, call, jtext(payload), f"{event}{call}"))

    def payload(self, call, event="PostToolUse"):
        return json.loads(self.one("SELECT payload FROM hook_events WHERE event = ? AND tool_use_id = ?", event, call))

    def run_slim(self, dry_run):
        return remask.run(self.conn, self.where, tables=("hook_events",), slim_hooks=True, dry_run=dry_run, now=NOW)["tables"]["hook_events"]

    def both(self):
        """The preview, then the write: the same counts."""
        before = self.rows("SELECT hook_id, payload FROM hook_events ORDER BY hook_id")
        dry = self.run_slim(True)
        self.assertEqual(self.rows("SELECT hook_id, payload FROM hook_events ORDER BY hook_id"), before)
        done = self.run_slim(False)
        self.assertEqual((dry["changed"], dry["slim"]), (done["changed"], done["slim"]))
        return done

    def test_two_numbers_that_differ_only_past_the_digits_a_float_keeps_are_two_numbers(self):
        self.tool_io("t1", result='{"rate":%s}' % RATE_A)
        self.hook("t1", {"tool_response": '{"rate":%s}' % RATE_B, "tool_response_len": len('{"rate":%s}' % RATE_B)})
        report = self.both()
        self.assertEqual((report["slim"]["fields_dropped"], report["slim"]["kept_differs_result"]), (0, 1))
        self.assertEqual(self.payload("t1")["tool_response"], '{"rate":%s}' % RATE_B)   # the only copy of ...679 stays, token and all

    def test_the_same_number_is_the_same_content_and_one_written_another_way_is_not(self):
        self.tool_io("t1", result='{"rate":%s,"n":1E5}' % RATE_A)
        self.tool_io("t2", result='{"n":1E5}')
        self.hook("t1", {"tool_response": '{ "n": 1E5, "rate": %s }' % RATE_A})   # other order and spacing, the same numbers
        self.hook("t2", {"tool_response": '{"n":100000.0}'})   # the same value, written another way: not the same text, kept
        report = self.both()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs_result"]), (1, 1))
        self.assertEqual(self.payload("t1"), {})
        self.assertEqual(self.payload("t2"), {"tool_response": '{"n":100000.0}'})

    def test_a_key_named_twice_in_the_hook_copy_is_not_the_stored_copy_that_has_one_value(self):
        self.tool_io("t1", result='{"status":"complete"}')
        queued_and_complete = '{"status":"queued","status":"complete"}'
        self.hook("t1", {"tool_response": queued_and_complete, "tool_response_len": len(queued_and_complete)})
        report = self.both()
        self.assertEqual((report["slim"]["fields_dropped"], report["slim"]["kept_differs_result"]), (0, 1))
        self.assertEqual(self.payload("t1")["tool_response"], queued_and_complete)   # `queued` is still there

    def test_the_masking_of_a_kept_hook_copy_keeps_the_repeated_key_too(self):
        self.tool_io("t1", result='{"status":"complete","who":"[masked:email]"}')
        text = '{"status":"queued","status":"complete","who":"%s"}' % EMAIL
        self.hook("t1", {"tool_response": text})
        self.both()
        self.assertEqual(self.payload("t1")["tool_response"], '{"status":"queued","status":"complete","who":"[masked:email]"}')

    def test_the_same_text_with_another_original_length_is_ambiguous_and_stays_with_its_length(self):
        text = '{"status":"complete"}'
        self.tool_io("t1", result=text, result_len=len(text))
        self.hook("t1", {"tool_response": text, "tool_response_len": len(text) + 31})   # the hook says the response was longer than the row says the result was
        report = self.both()
        self.assertEqual((report["slim"]["fields_dropped"], report["slim"]["kept_differs_length"], report["slim"]["kept_differs_length_result"]), (0, 1, 1))
        self.assertEqual(self.payload("t1"), {"tool_response": text, "tool_response_len": len(text) + 31})

    def test_a_cut_flag_the_row_does_not_share_keeps_the_field(self):
        text = "head\n[... 900 characters cut ...]\ntail"
        self.tool_io("t1", result=text, result_len=1000, result_cut=0)
        self.hook("t1", {"tool_response": text, "tool_response_len": 1000, "tool_response_cut": 1})
        report = self.both()
        self.assertEqual((report["slim"]["fields_dropped"], report["slim"]["kept_differs_length"]), (0, 1))
        self.assertEqual(self.payload("t1")["tool_response_cut"], 1)

    def test_a_field_whose_text_and_length_and_cut_all_agree_is_removed_with_them(self):
        text = "head\n[... 900 characters cut ...]\ntail"
        self.tool_io("t1", result=text, result_len=1000, result_cut=1)
        self.hook("t1", {"tool_response": text, "tool_response_len": 1000, "tool_response_cut": 1})
        report = self.both()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["rows_emptied"]), (1, 1))
        self.assertEqual(self.payload("t1"), {})

    def test_a_field_that_states_no_length_has_nothing_to_disagree_with(self):
        self.tool_io("t1", args=jtext({"command": "ls"}), result="out", result_len=999)
        self.hook("t1", {"tool_input": jtext({"command": "ls"}), "tool_response": "out"})
        report = self.both()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["rows_emptied"]), (2, 1))

    def test_a_length_left_without_its_text_is_kept_unless_the_row_says_the_same(self):
        self.tool_io("t1", result="out", result_len=3)
        self.tool_io("t2", result="out", result_len=3)
        self.hook("t1", {"tool_response_len": 3})
        self.hook("t2", {"tool_response_len": 50})
        report = self.both()
        self.assertEqual((report["slim"]["dropped_same"], report["slim"]["kept_differs_length"]), (1, 1))
        self.assertEqual((self.payload("t1"), self.payload("t2")), ({}, {"tool_response_len": 50}))


if __name__ == "__main__":
    unittest.main()
