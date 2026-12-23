"""A list or a map under a credential-named key in plain text (the sixth round, from the independent review of 539c07b: 112 such tool results in the full history against 7 inside
one whole JSON document). `API_KEYS = ["..."]`, a JSON line after an HTTP status line, NDJSON, a YAML list under `api_keys:` and a map under `credentials` are masked the way a
parsed credential field is: every string in the value, up to the closer, within a bound; the keys of a map, numbers, booleans and placeholders stay. Every value is made up and plain
(letters and digits in a row)."""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

V = "Plainvalue99x"
W = "Othervalue77y"
GONE = "[masked:secret]"


class Shapes(unittest.TestCase):
    def masked(self, text):
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        return out, counts

    def test_json_after_an_http_status_line(self):
        out, counts = self.masked('HTTP/1.1 200 OK\n\n{"api_keys": ["%s", "%s"], "ok": true}' % (V, W))
        self.assertEqual(out, 'HTTP/1.1 200 OK\n\n{"api_keys": ["%s", "%s"], "ok": true}' % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})

    def test_ndjson_is_read_line_by_line(self):
        out, counts = self.masked('{"id": 1, "api_keys": ["%s"]}\n{"id": 2, "passwords": ["%s", "%s"]}\n' % (V, V, W))
        self.assertEqual(counts, {"secret_list": 3})
        self.assertIn('"id": 1', out)
        self.assertIn('"id": 2', out)

    def test_a_yaml_list_under_the_key(self):
        out, counts = self.masked("api_keys:\n  - %s\n  - '%s'\n  - 12\nname: kept\nother:\n  - plain\n" % (V, W))
        self.assertEqual(out, "api_keys:\n  - %s\n  - '%s'\n  - 12\nname: kept\nother:\n  - plain\n" % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})

    def test_a_yaml_list_with_comments_and_a_list_at_the_keys_own_indent(self):
        out, counts = self.masked("passwords:\n- %s  # prod\n- %s\nnext: 1\n" % (V, W))
        self.assertEqual(out, "passwords:\n- %s  # prod\n- %s\nnext: 1\n" % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})

    def test_an_assignment_of_a_list_in_code_or_a_config_file(self):
        for text in ('API_KEYS = ["%s"]' % V, 'passwords = ["%s", "%s"]' % (V, W), "api_keys = ['%s', '%s']" % (V, W), "tokens_list: ['%s']" % V):
            out, counts = self.masked(text)
            self.assertGreaterEqual(counts.get("secret_list", 0), 1, text)

    def test_a_map_under_a_credential_name_keeps_its_keys_and_masks_every_string_value(self):
        out, counts = self.masked('config: {"credentials": {"pass": "%s", "user": "%s"}, "region": "eu"}' % (V, W))
        self.assertEqual(out, 'config: {"credentials": {"pass": "%s", "user": "%s"}, "region": "eu"}' % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})

    def test_nested_lists_and_strings_with_brackets_and_escapes_are_read_as_strings(self):
        out, counts = self.masked('"secrets": [["%s"], {"k": "a]b%s"}, "x\\"y%s"]' % (V, W, V))
        self.assertEqual(counts, {"secret_list": 3})
        self.assertTrue(out.endswith("]"))

    def test_the_masking_stops_at_the_closer(self):
        out, _ = mask.mask_text('api_keys = ["%s"]\nname = "visible-text"\nlabel: "also visible"' % V)
        self.assertIn('name = "visible-text"', out)
        self.assertIn('label: "also visible"', out)

    def test_a_stray_apostrophe_in_a_comment_does_not_swallow_the_closer(self):
        text = 'SECRETS = [\n    "%s",   # it\'s the old one\n    "%s",\n]\nname = "visible"\nlabel = \'also visible\'\n' % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, {"secret_list": 2})
        self.assertIn('name = "visible"', out)
        self.assertIn("label = 'also visible'", out)

    def test_an_unclosed_list_is_masked_up_to_the_bound_and_not_beyond(self):
        text = 'api_keys = ["%s", "%s"' % (V, W) + ', "pad"' * 6000 + "\nname = \"after\""
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        self.assertGreater(counts["secret_list"], 2)
        self.assertLess(counts["secret_list"], 6003)   # the bound stops it: not every one of 6,000 pads

    def test_numbers_booleans_counts_placeholders_and_other_names_are_left_alone(self):
        for text in ('{"token_counts": [1, 2], "ok": true}', 'items = ["a", "b"]', '{"api_keys": [1, 2, null, true]}', 'api_keys = ["your-key-here", "changeme", "<token>"]',
                     '{"input_tokens": {"cached": 3}}', 'names: ["alpha", "beta"]', 'token_type: ["bearer"]'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_second_pass_changes_nothing(self):
        once, _ = mask.mask_text('HTTP/1.1 200 OK\n\n{"api_keys": ["%s"]}\napi_keys:\n  - %s\n' % (V, W))
        self.assertEqual(mask.mask_text(once), (once, {}))

    def test_a_text_with_no_secret_word_costs_nothing_and_is_returned_as_it_is(self):
        text = "data: [" + ", ".join('"item%d"' % i for i in range(500)) + "]\nmore: {\"a\": \"b\"}\n"
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_whole_json_result_is_still_read_as_values_and_agrees(self):
        text = json.dumps({"api_keys": [V, W], "passwords": {"a": V}, "name": "kept"})
        stored = mask.safe_result(text, 8000)[0]
        self.assertEqual(json.loads(stored), {"api_keys": GONE, "name": "kept", "passwords": GONE})


class FalsePositives(unittest.TestCase):
    """What the first run on the real stores found (the `remask` preview on a snapshot of the live store): tool definitions, whose schema has properties called `pageToken` or
    `password` with a description, and code that lists the names of credentials. Instruction files stay protected."""

    SCHEMA = '{"properties": {"pageToken": {"description": "the next page"}, "password": {"type": "string", "description": "The account password"}}}'
    EXAMPLE = 'passwords = ["%s"]\napi_keys:\n  - %s\n' % (V, W)

    def test_a_tool_definition_is_not_read_for_lists_or_maps_and_an_instruction_file_is(self):
        self.assertEqual(mask.mask_text(self.SCHEMA, emails=False, containers=False), (self.SCHEMA, {}))
        out, counts = mask.mask_text(self.EXAMPLE, emails=False)   # the text of a CLAUDE.md: wording, but a credential list in it is masked
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        self.assertEqual(counts, {"secret_list": 2})

    def test_blobs_read_a_tool_definition_as_a_schema_and_every_other_kind_for_credential_lists(self):
        from rstore import db, instructions
        import tempfile
        conn = db.connect(Path(tempfile.mkdtemp(prefix="rstore-blobs-")) / "s.sqlite")
        self.addCleanup(conn.close)
        blobs = instructions.Blobs(conn)
        schema = blobs.put(self.SCHEMA, "tool_definition", 1.0)
        claude = blobs.put(self.EXAMPLE, "claude_md", 1.0)
        self.assertEqual(conn.execute("SELECT text FROM blobs WHERE hash = ?", (schema,)).fetchone()[0], self.SCHEMA)
        text = conn.execute("SELECT text FROM blobs WHERE hash = ?", (claude,)).fetchone()[0]
        self.assertNotIn(V, text)
        self.assertNotIn(W, text)

    def test_remask_reads_a_blob_by_its_kind(self):
        from rstore import config, db, remask
        import tempfile
        root = Path(tempfile.mkdtemp(prefix="rstore-blobs-"))
        conn = db.connect(config.paths(root).db)
        self.addCleanup(conn.close)
        for digest, kind, text in (("h1", "tool_definition", self.SCHEMA), ("h2", "claude_md", self.EXAMPLE)):
            conn.execute("INSERT INTO blobs(hash, size, kind, text, masked, truncated, first_seen) VALUES (?, 10, ?, ?, 0, 0, 1.0)", (digest, kind, text))
        report = remask.run(conn, config.paths(root), tables=("blobs",), dry_run=False)
        self.assertEqual(report["tables"]["blobs"]["changed"], 1)
        self.assertEqual(conn.execute("SELECT text FROM blobs WHERE hash = 'h1'").fetchone()[0], self.SCHEMA)
        self.assertNotIn(V, conn.execute("SELECT text FROM blobs WHERE hash = 'h2'").fetchone()[0])

    def test_a_list_of_the_names_of_environment_variables_in_code_is_kept_and_a_value_next_to_them_is_not(self):
        code = 'secrets: ["GITHUB_TOKEN", "SLACK_BOT_TOKEN"]\nPASSWORD_VARS = ["DB_PASSWORD", "REDIS_TOKEN"]\n'
        self.assertEqual(mask.mask_text(code), (code, {}))
        out, counts = mask.mask_text('secrets: ["GITHUB_TOKEN", "%s"]' % V)
        self.assertEqual((out, counts), ('secrets: ["GITHUB_TOKEN", "%s"]' % GONE, {"secret_list": 1}))

    def test_an_upper_case_string_with_digits_and_a_secret_word_is_exempt_only_when_it_reads_as_words(self):
        for text in ('secrets: ["OAUTH2_TOKEN", "S3_SECRET_KEY"]',):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        for text in ('secrets: ["TOKEN_AB12CD34EF56"]', 'api_keys = ["API_KEY_9F8E7D6C5B4A"]', 'secrets: ["SECRET_A1B2C3D4"]', 'passwords = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ_TOKEN"]'):
            self.assertEqual(mask.mask_text(text)[1], {"secret_list": 1}, text)

    def test_a_lower_case_or_mixed_case_word_in_a_credential_list_is_masked_even_if_it_has_a_secret_word(self):
        for text in ('passwords = ["correct_horse_battery"]', 'secrets: ["input_tokens"]', 'api_keys = ["MySecretToken"]'):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, {"secret_list": 1}, text)
            self.assertIn(GONE, out)

    def test_a_list_under_a_name_that_says_it_lists_names_or_places_is_kept_and_api_keys_and_value_lists_are_not(self):
        for text in ('secret_names = ["ssh", "aws"]', 'CREDENTIAL_DIRS = {".ssh", ".aws"}', 'token_fields: ["input", "output"]', 'credential.paths: [".ssh/id", ".aws/config"]'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        for text in ('api_keys = ["%s"]' % V, 'secret_ids = ["%s"]' % V, 'password_env = ["%s"]' % V, 'token_headers: ["%s"]' % V, 'credentialRefs = ["%s"]' % V):
            self.assertEqual(mask.mask_text(text)[1], {"secret_list": 1}, text)

    def test_a_cursor_called_a_token_is_not_a_credential_name_for_a_list_or_a_map(self):
        for text in ('"nextPageToken": {"description": "Cursor for the next page of results"}', 'page_token = ["abc", "def"]', 'snapshotToken: {"type": "string"}'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)


class Cost(unittest.TestCase):
    def test_the_container_pass_over_a_long_text_with_many_openers_and_no_credential_name_is_cheap(self):
        text = "secret_note\n" + "\n".join('"row%d": {"a": [1, 2, {"b": "c"}]},' % i for i in range(20000))
        started = time.process_time()   # the pass itself, in CPU time: a busy machine does not make it slow
        out, counts = mask._mask_containers(text, {}), {}
        self.assertLess(time.process_time() - started, 2.0)
        self.assertEqual(out, text)


if __name__ == "__main__":
    unittest.main()
