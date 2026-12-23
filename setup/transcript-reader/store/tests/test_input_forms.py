"""Two forms of tool input that still stored what the parse made of them (the ninth review, should-fix 2).

A Codex call whose `input` or `arguments` is an object (not the text it usually is) was written back with `json.dumps` of the decoded record: a number through a float, `1e400` as
`Infinity` (not JSON), a repeated key's first value lost, and `args_cut` 0. A Claude call whose `input` is longer than `mask.JSON_PARSE_LIMIT` (an object padded with blanks to that
size) was not read again either, and its arguments were stored the same lossy way. A Codex object is now found by the record (`adapters.holds_call`, `toolio.call_inputs`) and read from
the line like Claude's; an input too long for the exact reader keeps the source text, masked and cut to the item cap, with its true length and the cut recorded. Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from rstore import adapters, mask, toolio  # noqa: E402
from test_native_arguments import RATE, T0, Fixture, exact_line, strict, write_raw  # noqa: E402

ARGUMENTS = {"command": "run", "rate": "@RATE@", "big": "@BIG@", "up": "@UP@", "neg": "@NEG@", "huge": "@HUGE@", "state": "first"}


def codex_call(kind: str, call_id: str = "cx-1") -> dict:
    """A Codex call whose input or arguments is an object."""
    key = "input" if kind == "custom_tool_call" else "arguments"
    return {"type": "response_item", "timestamp": synth.iso(T0 + 3), "payload": {"type": kind, "name": "shell", "call_id": call_id, key: dict(ARGUMENTS)}}


class CodexObjects(Fixture):
    def check(self, args: str) -> None:
        for token in (RATE, "1e400", "1E5", "-0", "123456789012345678901234567890"):
            self.assertIn(token, args)
        self.assertNotIn("Infinity", args)
        self.assertIn('"state":"first"', args)
        self.assertIn('"state":"second"', args)
        strict(args)

    def test_the_record_says_a_codex_object_is_a_call_the_line_must_be_kept_for(self):
        for kind in ("custom_tool_call", "function_call"):
            self.assertTrue(adapters.holds_call(codex_call(kind)), kind)
        text_form = {"type": "response_item", "payload": {"type": "function_call", "call_id": "x", "arguments": '{"a": 1}'}}
        self.assertFalse(adapters.holds_call(text_form))
        self.assertFalse(adapters.holds_call({"type": "response_item", "payload": {"type": "message", "role": "user", "content": []}}))
        self.assertEqual(toolio.call_inputs("codex", codex_call("custom_tool_call")), [("cx-1", ("payload", "input"))])
        self.assertEqual(toolio.call_inputs("codex", codex_call("function_call", "cx-2")), [("cx-2", ("payload", "arguments"))])
        self.assertEqual(toolio.call_inputs("codex", text_form), [])

    def test_an_object_input_and_an_object_arguments_keep_their_numbers_and_both_values_of_a_repeated_key(self):
        for kind in ("custom_tool_call", "function_call"):
            text = exact_line(codex_call(kind))
            (call,) = [item for item in toolio.extract("codex", json.loads(text), 0, {}, text) if isinstance(item, toolio.Call)]
            self.check(call.args)

    def test_through_a_raw_codex_log_and_the_backfill(self):
        sid = synth.sid(7)
        lines = [exact_line(record) for record in synth.codex_conversation(sid, n=1)]
        lines.insert(2, exact_line(codex_call("custom_tool_call", "o1")))
        lines.insert(3, exact_line(codex_call("function_call", "o2")))
        write_raw(synth.codex_path(self.home, sid), lines)
        self.ing.scan()
        rows = {r["tool_use_id"]: r for r in self.io(sid)}
        for call_id in ("o1", "o2"):
            self.check(rows[call_id]["args"])
            self.assertEqual(rows[call_id]["args_cut"], 0)
        self.conn.execute("DELETE FROM tool_io")
        self.conn.execute("DELETE FROM capture_progress WHERE kind = 'tool_io'")
        toolio.backfill(self.conn, self.settings)
        for call_id, row in {r["tool_use_id"]: r for r in self.io(sid)}.items():
            if call_id in ("o1", "o2"):
                self.check(row["args"])

    def test_a_codex_call_that_holds_its_arguments_as_text_is_stored_as_it_always_was(self):
        record = {"type": "response_item", "timestamp": synth.iso(T0), "payload": {"type": "function_call", "name": "shell", "call_id": "cx-3", "arguments": '{"rate": %s}' % RATE}}
        (call,) = toolio.extract("codex", record, 0, {})
        self.assertEqual(call.args, '{"rate": %s}' % RATE)


class Oversized(Fixture):
    def padded_line(self, blanks: int) -> str:
        line = exact_line(self.call_record("call-1", ARGUMENTS, T0 + 1))
        marker = '"input": {'
        self.assertEqual(line.count(marker), 1)
        return line.replace(marker, marker + " " * blanks)

    def ingest(self, line: str, n: int = 1) -> dict:
        sid = self.ingest_lines([json.dumps(synth.c_owner()), json.dumps(synth.c_user("go", T0)), line, json.dumps(synth.c_result("call-1", "ok", T0 + 2)), json.dumps(synth.c_say("done", T0 + 3))], n)
        (row,) = self.io(sid)
        return row

    def test_an_input_padded_past_the_parse_limit_keeps_bounded_source_text_and_reports_the_cut(self):
        line = self.padded_line(mask.JSON_PARSE_LIMIT + 100_000)
        row = self.ingest(line)
        self.assertGreater(row["args_len"], mask.JSON_PARSE_LIMIT, "the true length of what the call wrote")
        self.assertEqual(row["args_cut"], 1, "what is stored is not the whole input, and the row says so")
        self.assertLessEqual(len(row["args"]), 9000)
        self.assertNotIn("Infinity", row["args"])   # the parse's float is not stored as if it were the call
        self.assertIn(RATE, row["args"])   # the source's own digits

    def test_an_input_under_the_limit_is_read_exactly_as_before(self):
        row = self.ingest(self.padded_line(1000))
        self.assertEqual(row["args_cut"], 0)
        self.assertIn('"state":"second"', row["args"])
        strict(row["args"])

    def test_an_oversized_input_is_masked_like_any_text(self):
        arguments = dict(ARGUMENTS, command='export MY_API_TOKEN="aaaabbbb1111" && run')
        line = exact_line(self.call_record("call-1", arguments, T0 + 1))
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("aaaabbbb1111", row["args"])
        self.assertIn("[masked:", row["args"])
        self.assertEqual(row["args_cut"], 1)

    def test_a_secret_the_line_spelled_with_escapes_is_masked_too(self):
        """The security review of the commit before: the source text of an oversized input was masked as it was written, and a document held in a string of the call (its quotes are
        escaped in the line: backslash, quote) is a spelling the text rules do not read: `hunter2` and `zzzz-plain-words` stood in the stored text, under names that mask them once the
        strings are decoded as the parsed value holds them."""
        padding = '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)
        cases = (("quotes escaped around a password", 'echo {\\"password\\": \\"hunter2\\"}'),
                 ("quotes escaped around an api key", 'x = {\\"api_key\\": \\"zzzz-plain-words\\"}'),
                 ("a unicode escape in the name", 'x = {\\"api\\u005fkey\\": \\"zzzz-plain-words\\"}'))
        for number, (name, command) in enumerate(cases, start=1):
            line = exact_line(self.call_record("call-1", dict(ARGUMENTS, command="PLACEHOLDER"), T0 + 1)).replace("PLACEHOLDER", command).replace('"input": {', padding)
            self.assertIn('\\"', line, name)   # the line spells it with an escape
            row = self.ingest(line, number)
            self.assertNotIn("hunter2", row["args"], name)
            self.assertNotIn("zzzz-plain-words", row["args"], name)
            self.assertIn("[masked:", row["args"], name)
            self.assertEqual(row["args_cut"], 1, name)

    def test_what_is_carried_on_of_an_oversized_input_is_bounded_to_what_masking_reads_of_any_long_text(self):
        """The third security review: the first masking read up to 400,000 characters, ten times what `mask.safe_text` reads of any other text at the default cap."""
        self.assertEqual(toolio.SOURCE_BOUND, 4 * toolio.DEFAULT_CAP)
        text = exact_line(self.call_record("call-1", ARGUMENTS, T0 + 1)).replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 100_000))
        (call,) = [item for item in toolio.extract("claude", json.loads(text), 0, {}, text) if isinstance(item, toolio.Call)]
        self.assertLessEqual(len(call.args), toolio.SOURCE_BOUND + 100)
        self.assertGreater(call.source_len, mask.JSON_PARSE_LIMIT)

    def test_a_secret_either_reading_finds_is_gone(self):
        """The second security review: decoding is a parser of its own. The text is masked as the line wrote it first, then decoded and masked again, so what the plain reading finds is
        gone before the decoded reading sees it, and what only the decoded reading finds is gone too."""
        token = "ghp_" + "aB3dE5gH7jK9mN1pQ3sT5vW7yZ9bC1dE3fG5"
        both, first = toolio.masked_both_ways('{"a": "plain ' + token + ' here", "b": "line\\n' + token + '", "c": "\\u0067hp_' + token[4:] + '", "d": "\\"password\\": \\"hunter2\\""}')
        self.assertEqual(first, {"token": 1}, "what the first reading replaced (the plain one) is counted, to be kept with the row")
        self.assertIn("plain [masked:token] here", both, "what the reading of the text as written finds is gone before the strings are decoded")
        stored = mask.safe_text(both, 8000)[0]   # what `Recorder.store` does next: the decoded reading
        self.assertNotIn("hunter2", stored)
        self.assertNotIn(token[4:], stored)
        self.assertEqual(stored.count("[masked:"), 4)

    def test_a_private_key_block_whose_begin_line_is_in_the_part_that_is_cut_away_is_masked_whole(self):
        """The Opus review, should-fix 1 (a regression of the oversized path): the source was cut to its bound before any masking, so a block whose BEGIN line fell in the dropped middle and
        whose END line in the kept tail stored its tail in clear. The block is masked in the whole text first, as `mask.safe_text` does, and counted."""
        block = "-----BEGIN PRIVATE KEY-----\n" + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n" * 190 + "-----END PRIVATE KEY-----"
        arguments = dict(ARGUMENTS, command="cat > notes.txt <<EOF\n" + block + "\nEOF")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1))
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("AAAAAAAAAAAAAAAA", row["args"])
        self.assertNotIn("END PRIVATE KEY", row["args"])
        self.assertIn("[masked:private_key]", row["args"])
        self.assertEqual(json.loads(row["masked"]).get("private_key"), 1)
        self.assertEqual(row["args_cut"], 1)

    def test_a_block_whose_header_is_spelled_with_an_escape_is_masked_whole_too(self):
        """The automated security review: the gate looked for the words in the line as written, and a header spelled `\\u0050RIVATE KEY` is one the plain reading does not see."""
        block = "-----BEGIN PRIVATE KEY-----\n" + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n" * 190 + "-----END PRIVATE KEY-----"
        arguments = dict(ARGUMENTS, command="cat > notes.txt <<EOF\n" + block + "\nEOF")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1)).replace("-----BEGIN PRIVATE KEY-----", "-----BEGIN \\u0050RIVATE KEY-----")
        self.assertIn("\\u0050RIVATE", line)
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("AAAAAAAAAAAAAAAA", row["args"])
        self.assertNotIn("END PRIVATE KEY", row["args"])

    def test_a_header_with_two_levels_of_escaping_is_masked_and_so_is_a_footer_with_no_header_in_the_kept_part(self):
        """The second automated security review: one decoding is not enough for a document held in a document held in a string, and a header no reading finds leaves the end of the block in the
        part that is kept: the tail up to a footer with no header in front of it is a key's body."""
        block = "-----BEGIN PRIVATE KEY-----\n" + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n" * 190 + "-----END PRIVATE KEY-----"
        for number, (name, header) in enumerate((("two levels", "-----BEGIN \\\\u0050RIVATE KEY-----"), ("a header no reading finds", "-----BEGIN PRIVATE  KEY-----")), start=1):
            arguments = dict(ARGUMENTS, command="cat > notes.txt <<EOF\n" + block + "\nEOF")
            line = exact_line(self.call_record("call-1", arguments, T0 + number)).replace("-----BEGIN PRIVATE KEY-----", header)
            row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)), number)
            self.assertNotIn("AAAAAAAAAAAAAAAA", row["args"], name)
            self.assertNotIn("END PRIVATE KEY", row["args"], name)

    def test_a_footer_that_is_left_after_every_block_that_was_found_is_masked_is_the_end_of_one_nothing_found_the_beginning_of(self):
        self.assertEqual(toolio.mask_orphan_footer("head\nAAAA\nAAAA\n-----END PRIVATE KEY-----\nafter"), ("[masked:private_key]", 1))
        self.assertEqual(toolio.mask_orphan_footer("head and a long middle then the tail -----END RSA PRIVATE KEY----- more"), ("[masked:private_key]", 1))
        for text in ("no footer here, only the words PRIVATE KEY", "-----END CERTIFICATE-----"):
            self.assertEqual(toolio.mask_orphan_footer(text), (text, 0))
        text, blocks = toolio.mask_key_blocks("a -----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY----- b")
        self.assertEqual((text, blocks), ("a [masked:private_key] b", 1))
        self.assertEqual(toolio.mask_orphan_footer(text), (text, 0), "a block that was masked whole leaves no footer")

    def test_a_header_at_the_deepest_level_of_escaping_is_masked_too(self):
        """The third automated security review: the last decoding was not followed by a look for a block."""
        header = "-----BEGIN " + "\\" * toolio.ESCAPE_LEVELS + "u0050RIVATE KEY-----"   # decodes, one level at a time, to `PRIVATE` only at the last
        text, blocks = toolio.mask_key_blocks(header + "\nAAAA\n-----END PRIVATE KEY-----")
        self.assertNotIn("END PRIVATE KEY", text)
        self.assertEqual(blocks, 1)

    def test_what_the_first_reading_of_an_oversized_input_found_is_counted_in_the_row(self):
        """The tenth review, nit: an oversized input held an email mask and `args_cut` 1 with `tool_io.masked` empty: the second reading found nothing of what the first had replaced."""
        arguments = dict(ARGUMENTS, command="mail carol.example@mailbox.test the report")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1))
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("carol.example@mailbox.test", row["args"])
        self.assertIn("[masked:email]", row["args"])
        self.assertEqual(json.loads(row["masked"]).get("email"), 1)
        self.assertEqual(row["args_cut"], 1)

    def test_a_secret_spelled_with_two_levels_of_escaping_is_masked_and_the_text_is_not_decoded_for_it_unless_one_is_found(self):
        """The automated security review of the commit before: the text was left as written when no key block was found, and a secret in a document held in a string held in a string was read
        at one decoding only. The deepest decoding is looked at, and the text is stored decoded only when the rules find something in it."""
        padding = '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)
        command = 'x = {"api\\u005fkey": "zzzz-plain-words"}'   # the name holds a unicode escape that is itself written with an escaped backslash in the line: readable at the second decoding only
        line = exact_line(self.call_record("call-1", dict(ARGUMENTS, command="PLACEHOLDER"), T0 + 1)).replace("PLACEHOLDER", json.dumps(command)[1:-1]).replace('"input": {', padding)
        self.assertIn("api\\\\u005fkey", line)
        row = self.ingest(line)
        self.assertNotIn("zzzz-plain-words", row["args"])
        self.assertIn("[masked:", row["args"])
        self.assertEqual(row["args_cut"], 1)

    def test_every_level_of_decoding_is_read_for_a_secret_and_the_counts_of_the_levels_add_up(self):
        """The second automated security review of the round: one view of the deepest decoding was no reading of the levels between."""
        benign = 'cd C:\\\\new\\\\table && ls "\\\\n"'
        self.assertFalse(toolio.reads_a_secret_decoded(benign))
        secret = 'x = {\\"api\\\\u005fkey\\": \\"zzzz-plain-words\\"} and MY_API_TOKEN=\\"aaaabbbb1111\\"'
        self.assertTrue(toolio.reads_a_secret_decoded(secret))
        text, counts = toolio.masked_through_levels(secret)
        self.assertNotIn("zzzz-plain-words", text)
        self.assertNotIn("aaaabbbb1111", text)
        self.assertGreaterEqual(sum(counts.values()), 2)

    def test_an_input_with_no_key_block_in_it_is_not_decoded_more_than_once(self):
        """The Opus round-11 review, nit 2: `mask_key_blocks` returned the text decoded until no escape was left even when it found no key, and `masked_both_ways` decoded it again: a path the
        call wrote as `C:\\new\\table` (two backslashes in the line) was stored with a newline and a tab in it."""
        text = '{"command": "C:\\\\new\\\\table", "say": "\\"hi\\"\\n"}'
        self.assertEqual(toolio.mask_key_blocks(text), (text, 0))
        arguments = dict(ARGUMENTS, command="cd C:\\new\\table")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1))
        self.assertIn("C:\\\\new\\\\table", line)
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertIn("cd C:\\new\\table", row["args"], "decoded once, as the strings say it")
        self.assertNotIn("C:\n", row["args"])
        self.assertNotIn("\t", row["args"].replace("\\t", ""))

    def test_the_escapes_of_a_json_string_are_decoded_one_by_one(self):
        decode = toolio.unescape_json_text
        self.assertEqual(decode('a\\u0041b'), "aAb")
        self.assertEqual(decode('say \\"hi\\" \\/ \\\\ \\n\\t'), 'say "hi" / \\ \n\t')
        self.assertEqual(decode('\\ud83d\\ude00'), "\U0001f600", "a surrogate pair is the one character it spells")
        self.assertEqual(decode('\\ud83d alone'), "\ufffd alone", "a lone surrogate is no character")
        self.assertEqual(decode('\\\\n'), "\\n", "an escaped backslash and a letter n are not a newline")
        self.assertEqual(decode("no escapes here"), "no escapes here")
        self.assertEqual(decode('half \\u00'), 'half \\u00', "a cut escape stays as it is")

    def stored(self, **extra) -> dict:
        arguments = dict(ARGUMENTS, command="cd C:\\new\\table", **extra)
        line = exact_line(self.call_record("call-1", arguments, T0 + 1))
        self.assertIn("C:\\\\new\\\\table", line)
        return self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))

    def test_a_secret_in_a_sibling_field_does_not_decode_a_path_in_another(self):
        """The twelfth Codex review, should-fix 5: the control kept `C:\\new\\table`, and adding an address in a sibling field turned its backslashes into a newline and a tab."""
        row = self.stored(note="mail carol.example@mailbox.test the report")
        self.assertNotIn("carol.example@mailbox.test", row["args"])
        self.assertIn("cd C:\\new\\table", row["args"], "the path is stored as the strings say it, decoded once, whatever the other fields hold")
        self.assertNotIn("C:\n", row["args"])

    def test_the_control_keeps_the_path_as_the_strings_say_it(self):
        self.assertIn("cd C:\\new\\table", self.stored()["args"])

    def test_a_secret_the_escapes_hide_is_masked_where_it_stands_and_the_other_fields_are_left_as_written(self):
        row = self.stored(note='x = {"api_key": "zzzz-plain-words"}')   # (the line spells the quotes with escapes)
        self.assertNotIn("zzzz-plain-words", row["args"])
        self.assertIn("[masked:", row["args"])
        self.assertIn("cd C:\\new\\table", row["args"])

    def test_and_so_is_one_whose_name_is_spelled_with_an_escape_that_is_escaped_again(self):
        row = self.stored(note='x = {"api\\u005fkey": "zzzz-plain-words"}')
        self.assertNotIn("zzzz-plain-words", row["args"])
        self.assertIn("cd C:\\new\\table", row["args"])

    def test_a_name_and_a_value_in_two_strings_are_still_masked(self):
        """A secret spelled across two strings is in neither alone: the text is decoded and masked whole, as before."""
        arguments = dict(ARGUMENTS, command="run", state="zzzz-plain-words")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1)).replace('"state"', '"api\\u005fkey"')
        self.assertIn("api\\u005fkey", line)
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("zzzz-plain-words", row["args"])


    def test_a_name_and_a_value_in_two_strings_leave_a_path_in_another_field_as_the_strings_say_it(self):
        """The thirteenth Codex review, should-fix 3: masking the member whose name hides the secret decoded the whole text, and the path in the other field was stored with a newline and a tab."""
        arguments = dict(ARGUMENTS, command="cd C:\\new\\table", state="zzzz-plain-words")
        line = exact_line(self.call_record("call-1", arguments, T0 + 1)).replace('"state"', '"api\\u005fkey"')
        self.assertIn("C:\\\\new\\\\table", line)
        row = self.ingest(line.replace('"input": {', '"input": {' + " " * (mask.JSON_PARSE_LIMIT + 10)))
        self.assertNotIn("zzzz-plain-words", row["args"])
        self.assertIn("[masked:", row["args"])
        self.assertIn("cd C:\\new\\table", row["args"], "decoded once, as the strings say it")
        self.assertNotIn("C:\n", row["args"])
        self.assertNotIn("\t", row["args"].replace("\\t", ""))


if __name__ == "__main__":
    unittest.main()
