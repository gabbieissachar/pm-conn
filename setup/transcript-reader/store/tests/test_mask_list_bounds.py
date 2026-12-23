"""The list-and-map rule's reach (the sixth Opus review of `612a6fe`: M1, S3, S4 and the nits).

The rule masks every string in a list or a map that stands under a credential-named key in plain text. Run on a snapshot of the live store it would have masked 776 strings in 97
rows, and 4 of them looked random: 412 came from 38 lists whose closing bracket it never found (it then masked every quoted string to the end of the text), and the rest were paths,
words, prose and format strings under names that merely contain a secret word. These tests pin the repairs: a list that stays open is read only on its own line and the lines
indented deeper than its key, a bracket in a comment is not read, the secret word has to END the name, references and names of keys are not values, and the rule is counted apart
(`secret_list`) so a preview shows it. Every value is made up and plain (letters and digits in a row)."""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import config, db, mask, remask  # noqa: E402

V = "Plainvalue99x"
W = "Othervalue77y"
GONE = "[masked:secret]"
LIST = {"secret_list": 1}


class ALogicalListThatStaysOpen(unittest.TestCase):
    def test_a_bracket_in_a_comment_does_not_keep_the_list_open(self):
        text = 'API_KEYS = [  # see [docs\n    "%s",\n]\nprint("hello world")\nname = "plain words stay"\n' % V
        out, counts = mask.mask_text(text)
        self.assertEqual(out, 'API_KEYS = [  # see [docs\n    "%s",\n]\nprint("hello world")\nname = "plain words stay"\n' % GONE)
        self.assertEqual(counts, LIST)

    def test_a_double_slash_comment_and_a_hash_comment_are_read_as_comments_and_a_url_or_a_colour_is_not(self):
        for comment in ("// see [docs", "# see {braces", "// it's the old one", "# a ( paren"):
            text = 'API_KEYS = [ %s\n    "%s",\n]\nname = "visible"\n' % (comment, V)
            out, counts = mask.mask_text(text)
            self.assertEqual((counts, 'name = "visible"' in out), (LIST, True), comment)
        text = 'API_KEYS = ["https://example.org/#frag", "%s"]\nname = "visible"\n' % V   # `//` and `#` inside strings are text
        out, counts = mask.mask_text(text)
        self.assertEqual((counts, 'name = "visible"' in out), ({"secret_list": 2}, True))

    def test_a_quoted_string_in_a_comment_is_a_comment_and_stays(self):
        text = 'API_KEYS = [  # was "the old one"\n    "%s",\n]\n' % V
        self.assertEqual(mask.mask_text(text), ('API_KEYS = [  # was "the old one"\n    "%s",\n]\n' % GONE, LIST))

    def test_a_list_with_no_closer_is_read_on_its_own_line_and_the_lines_indented_deeper_and_no_further(self):
        text = 'API_KEYS = [\n    "%s",\n    "%s",\nname = "visible"\nlabel = "also visible"\nprint("hello world")\n' % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, {"secret_list": 2})
        self.assertIn('name = "visible"', out)
        self.assertIn('print("hello world")', out)

    def test_a_one_line_list_cut_before_its_closer_is_masked_on_that_line_only(self):
        text = 'api_keys = ["%s", "%s"\nname = "after"\n' % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual((out, counts), ('api_keys = ["%s", "%s"\nname = "after"\n' % (GONE, GONE), {"secret_list": 2}))

    def test_a_blank_line_or_a_line_at_the_keys_own_indent_ends_an_open_list(self):
        for text in ('config:\n  API_KEYS = [\n    "%s",\n\n    "visible one"\n' % V, 'config:\n  API_KEYS = [\n    "%s",\n  "visible two"\n' % V):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, LIST, text)
            self.assertIn('"visible', out)

    def test_markdown_prose_after_an_open_list_in_a_backtick_is_not_swallowed(self):
        text = 'Set `API_KEYS = [` in the file, then run it. The tool said "all good" and "done".\nOther text with "quotes" stays.\n'
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_an_unclosed_list_is_still_bounded(self):
        text = 'api_keys = ["%s"' % V + ', "pad%d"' % 1 * 6000 + '\nname = "after"'
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertEqual(counts["secret_list"], 6001, "the twelfth round: the whole line of a list the search did not see the end of is masked (nothing of it is left unexamined)")
        self.assertIn('name = "after"', out, "and the line after it is not the list's")

    def test_a_closed_list_is_masked_to_its_closer_as_before(self):
        text = 'API_KEYS = ["%s", ["%s"], {"k": "x%s"}]\nafter = "visible"' % (V, W, V)
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, {"secret_list": 3})
        self.assertIn('after = "visible"', out)


class WhatTheReviewOfTheRuleFound(unittest.TestCase):
    """The automated security review of the list-rule commit."""

    def test_a_string_with_an_escaped_quote_and_a_hash_is_one_string_and_not_a_string_and_a_comment(self):
        text = 'API_KEYS = ["' + V + '\\" # ' + W + '", "' + W + '"]\nname = "visible"\n'
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        self.assertEqual((counts, 'name = "visible"' in out), ({"secret_list": 2}, True))
        for text in ("API_KEYS = ['" + V + "' # " + W + " not a string", ):   # a comment after a string is still a comment
            out, counts = mask.mask_text(text + "\n")
            self.assertIn(W, out)

    def test_after_a_list_that_never_closes_only_what_looks_like_a_secret_is_masked_and_an_unindented_item_is_not_left_in_clear(self):
        text = 'API_KEYS = [\n"%s",\n"plain words",\nname = "visible"\nlater = "%s"\nprint("hello world")\npath = "/usr/lib/python3.11/site-packages"\n' % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, {"secret_list": 2})
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        for kept in ('name = "visible"', 'print("hello world")', 'path = "/usr/lib/python3.11/site-packages"', '"plain words"'):
            self.assertIn(kept, out, kept)

    def test_a_list_that_closes_is_not_read_beyond_its_closer_even_when_a_random_looking_string_follows(self):
        text = 'API_KEYS = ["%s"]\nlater = "%s"\n' % (V, W)
        self.assertEqual(mask.mask_text(text), ('API_KEYS = ["%s"]\nlater = "%s"\n' % (GONE, W), LIST))

    def test_an_opener_after_an_unclosed_list_is_still_read_as_its_own_list(self):
        text = 'API_KEYS = [\n  "%s",\nname = "visible"\npasswords = ["plainword"]\n' % V
        out, counts = mask.mask_text(text)
        self.assertEqual(out, 'API_KEYS = [\n  "%s",\nname = "visible"\npasswords = ["%s"]\n' % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})


class WhatTheSecondReviewOfTheRuleFound(unittest.TestCase):
    """The automated security review of the follow-up commit: a cut must not invent a word boundary, and the two readers of a quoted string must agree."""

    def test_a_cut_does_not_make_the_middle_of_a_word_the_start_of_one(self):
        name = "q" * 100 + "input" + "a" * 69 + "tokens"   # the window of 80 begins at `input`, which the name has after a letter: not a count word
        self.assertFalse(mask.COUNT_NAME.search(name))
        self.assertTrue(mask.COUNT_NAME.search("q" * 100 + "_input" + "a" * 68 + "tokens"))   # after a separator it is
        self.assertEqual(mask.mask_json({name: V})[0], {name: GONE})

    def test_a_name_cut_at_the_run_limit_is_read_as_a_credential_list(self):
        for run in ("q" * 300, ("input_" * 60), "q" * 150 + "input_tokens" + "a" * 200):
            text = "# token\n" + run + ' = ["' + V + '"]'
            out, counts = mask.mask_text(text)
            self.assertNotIn(V, out, run[:12])
            self.assertEqual(counts, LIST, run[:12])

    def test_a_single_quoted_string_with_an_escaped_quote_is_one_string_for_the_comment_scan_too(self):
        text = "API_KEYS = ['" + V + "\\' # " + W + "', 'x" + V + "']\nname = \"visible\"\n"
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertNotIn(W, out)
        self.assertIn('name = "visible"', out)
        self.assertGreaterEqual(counts["secret_list"], 1)   # the two readings pair the quotes differently: what either finds is one masked range

    def test_a_backslash_before_a_closing_single_quote_is_read_both_ways_and_a_string_either_way_finds_is_masked(self):
        """The third review of the rule: read as an escape, `['a\\', 'SECRET']` is one string and `SECRET` is bare text; read as a letter (YAML, SQL) it is two strings."""
        for text in ("API_KEYS = ['a\\', '" + V + "']", "API_KEYS = ['" + V + "\\', '" + W + "']", "API_KEYS = ['a\\\\', '" + V + "']", "API_KEYS: ['a\\', '" + V + "', 'b']"):
            out, counts = mask.mask_text(text + "\nname = \"visible\"\n")
            self.assertNotIn(V, out, text)
            self.assertNotIn(W, out, text)
            self.assertIn('name = "visible"', out, text)

    def test_a_bracket_one_reading_hides_in_a_string_is_a_closer_for_the_other(self):
        text = "API_KEYS = ['x\\', '" + V + "', ']'] \nname = \"visible\"\n"
        out, counts = mask.mask_text(text)
        self.assertNotIn(V, out)
        self.assertIn('name = "visible"', out)

    def test_a_single_quoted_string_that_ends_in_a_backslash_is_still_read_when_the_line_has_no_other_quote(self):
        out, counts = mask.mask_text("API_KEYS = ['" + V + "\\']\n")
        self.assertNotIn(V, out)
        self.assertEqual(counts, LIST)


class TheNameHasToEndInTheSecretWord(unittest.TestCase):
    def test_a_secret_word_inside_a_longer_name_is_not_a_credential_list(self):
        for text in ('token_endpoint_auth_methods_supported: ["client_secret_basic", "private_key_jwt"]', '"output_tokens_details": {"reasoning_tokens": 0, "kind": "words here"}',
                     '"@csstools/css-tokenizer": ["sha512-AbCdEf0123456789", "x y z"]', 'credentials_required = ["the user", "the admin"]', 'refresh_token_present: ["yes", "no maybe"]',
                     'token_keys = ["access_token", "api_key", "refresh_token"]', 'is_in_new_authorization_enabled_group: ["a b c", "d e f"]'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_name_that_ends_in_a_secret_word_still_is_one(self):
        for name in ("api_keys", "refresh_token", "credentials", "fooSecret", "AWS_SECRET_ACCESS_KEY", "passwords", "secrets", "client_secret", "config.credentials", "access_tokens"):
            out, counts = mask.mask_text('%s = ["%s"]' % (name, V))
            self.assertEqual(counts, LIST, name)
            self.assertNotIn(V, out)

    def test_the_names_that_say_the_list_holds_values_are_still_credential_lists(self):
        for name in ("password_env", "token_headers", "credentialRefs", "secret_ids", "api_key_values", "secrets_list", "token_map", "password_vars"):
            self.assertEqual(mask.mask_text('%s = ["%s"]' % (name, V))[1], LIST, name)

    def test_a_cursor_and_a_count_and_a_list_of_names_are_not_credential_lists(self):
        for text in ('page_token = ["abc", "def"]', 'nextPageToken: {"description": "x"}', 'input_tokens: ["a b"]', 'secret_names = ["ssh", "aws"]', 'token_type: ["bearer"]'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)


class WhatIsNotAValue(unittest.TestCase):
    def test_a_reference_to_a_value_held_elsewhere_is_not_a_value_and_a_value_beside_it_is(self):
        text = 'api_keys = ["${{ secrets.PROD_KEY }}", "{{ .Values.apiKey }}", "${API_KEY}", "%s", "%(key)s", "' + V + '"]'
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, LIST)
        self.assertEqual(out, 'api_keys = ["${{ secrets.PROD_KEY }}", "{{ .Values.apiKey }}", "${API_KEY}", "%s", "%(key)s", "' + GONE + '"]')

    def test_the_names_of_keys_in_a_list_of_keys_are_names_and_a_value_is_a_value(self):
        out, counts = mask.mask_text('api_keys = ["access_token", "refresh-token", "%s", "api_key.name"]' % V)
        self.assertEqual((out, counts), ('api_keys = ["access_token", "refresh-token", "%s", "api_key.name"]' % GONE, LIST))
        for passphrase in ("correct-horse-battery", "plain_words_in_a_row", "correct_horse_battery"):   # a lower-case phrase with no secret word in it is not the name of a key
            self.assertEqual(mask.mask_text('api_keys = ["%s"]' % passphrase)[1], LIST, passphrase)
        self.assertEqual(mask.mask_text('private_keys: ["a_b2", "access_token9"]')[1], {"secret_list": 2})   # a digit is not a key's name
        self.assertEqual(mask.mask_text('passwords = ["correct_horse_battery"]')[1], LIST)   # only a list of KEYS has names in it

    def test_a_singular_secret_map_of_names_keeps_its_words_and_masks_what_has_a_digit(self):
        out, counts = mask.mask_text('secret: {"name": "app-secret", "key": "%s", "type": "opaque"}' % V)
        self.assertEqual(out, 'secret: {"name": "app-secret", "key": "%s", "type": "opaque"}' % GONE)
        self.assertEqual(counts, LIST)
        self.assertEqual(mask.mask_text('secrets: {"name": "app-secret"}')[1], LIST)   # the plural is a list of secrets
        for text, masked in (('secret: {"key": "plain-words-here"}', 1), ('secret: {"value": "plainwordshere"}', 1), ('secret: {"name": "app-2", "type": "v3"}', 2),
                             ('secret: {"name": "app-secret", "type": "opaque"}', 0)):   # only the value of a key that names the secret is exempt, and only with no digit
            self.assertEqual(mask.mask_text(text)[1], {"secret_list": masked} if masked else {}, text)

    def test_a_python_tuple_of_strings_is_a_list_and_a_call_is_not(self):
        out, counts = mask.mask_text('API_KEYS = ("%s", "%s",)' % (V, W))
        self.assertEqual((out, counts), ('API_KEYS = ("%s", "%s",)' % (GONE, GONE), {"secret_list": 2}))
        for text in ('api_key = get_key("x")', 'password = (os.environ["HOME"])', 'api_keys = (a, b)'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)


class YamlShapesThatWereMissed(unittest.TestCase):
    def test_a_flow_list_of_bare_scalars_has_its_random_looking_items_masked(self):
        out, counts = mask.mask_text("api_keys: [%s, %s]\nname: kept" % (V, W))
        self.assertEqual((out, counts), ("api_keys: [%s, %s]\nname: kept" % (GONE, GONE), {"secret_list": 2}))
        for text in ("api_keys: [alpha, beta]", "api_keys = [KEY_A, KEY_B]", "api_keys: [1, 2, 3]", "api_keys: [true, null]", "api_keys = [os.environ, helper.value]"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_list_that_opens_with_a_comment_or_a_blank_line_is_still_a_list(self):
        text = "api_keys:  # prod\n  # first the old one\n\n  - %s\n  # then\n  - %s\nname: kept\n" % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual(out, "api_keys:  # prod\n  # first the old one\n\n  - %s\n  # then\n  - %s\nname: kept\n" % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})

    def test_a_list_of_maps_has_its_key_and_value_lines_masked_and_its_ids_kept(self):
        text = "api_keys:\n  - id: first\n    key: %s\n  - id: second\n    value: '%s'  # prod\nother: kept\n" % (V, W)
        out, counts = mask.mask_text(text)
        self.assertEqual(out, "api_keys:\n  - id: first\n    key: %s\n  - id: second\n    value: '%s'  # prod\nother: kept\n" % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})
        out, counts = mask.mask_text("tokens:\n  - key: %s\n  - name: plain\nnext: 1\n" % V)
        self.assertEqual((out, counts), ("tokens:\n  - key: %s\n  - name: plain\nnext: 1\n" % GONE, LIST))

    def test_a_second_pass_changes_nothing(self):
        text = ("api_keys: [%s]\nAPI_KEYS = (\"%s\",)\nkeys:\n  - id: a\n    key: %s\napi_keys = [\n  \"%s\",\n" % (V, W, V, W))
        once, _ = mask.mask_text(text)
        self.assertEqual(mask.mask_text(once), (once, {}))


class PassIsANameOnlyAsTheWholeName(unittest.TestCase):
    def test_a_pass_key_holding_text_is_masked_and_a_pass_count_a_boolean_or_a_longer_name_is_not(self):
        self.assertEqual(mask.mask_json({"pass": V})[0], {"pass": GONE})
        self.assertEqual(mask.mask_json({"pass": [V]})[0], {"pass": GONE})
        for value in ({"pass": True}, {"pass": 12}, {"bypass": "x y", "passed": "yes", "compass": "north"}, {"status": "pass"}):
            self.assertEqual(mask.mask_json(value), (value, {}))
        out, counts = mask.mask_text('config: {"credentials": {"pass": "%s", "user": "%s"}}' % (V, W))
        self.assertEqual(counts, {"secret_list": 2})


class CountedApart(unittest.TestCase):
    def test_the_rule_has_its_own_count_and_the_parsed_credential_field_keeps_secret(self):
        self.assertEqual(mask.mask_text('API_KEYS = ["%s"]' % V)[1], {"secret_list": 1})
        self.assertEqual(mask.mask_json({"api_key": V})[1], {"secret": 1})
        self.assertEqual(mask.mask_text('api_key = "%s"' % V)[1], {"secret": 1})

    def test_a_remask_preview_shows_the_rule_apart_from_the_names_rules(self):
        root = Path(tempfile.mkdtemp(prefix="rstore-listcount-"))
        conn = db.connect(config.paths(root).db)
        self.addCleanup(conn.close)
        text = json.dumps({"stdout": 'API_KEYS = ["%s"]\napi_key = "%s"\n' % (V, W)})
        for n, result in enumerate(('API_KEYS = ["%s"]\n' % V, 'api_key = "%s"\n' % W), 1):
            conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', ?, 'Bash', '{}', 2, ?, ?, '{}', ?)",
                         (f"t{n}", result, len(result), float(n)))
        report = remask.run(conn, config.paths(root), tables=("tool_io",), dry_run=True)["tables"]["tool_io"]
        self.assertEqual((report["changed"], report["masked"]), (2, {"secret": 1, "secret_list": 1}))


class NoBacktracking(unittest.TestCase):
    """The automated security review of the plural-tokens commit: `cache[a-z_-]*` followed by `[a-z_-]*tokens` repeated one quantifier with another, which is quadratic on a long run of
    name characters, and a tool result can hold such a run. The name rules read only a name's tail, the tuple pattern has one way to read a run of spaces, and the name before a
    separator is read for at most NAME_RUN characters. Each case below takes a fraction of a second; a quadratic one takes minutes."""

    def timed(self, work) -> float:
        import time
        took = []
        for _ in range(3):   # the shortest of three: a hosted Mac can lose a second in the middle of one
            started = time.process_time()
            work()
            took.append(time.process_time() - started)
        return min(took)

    def test_a_long_run_of_name_characters_is_cheap_for_the_count_rule_and_the_name_rules(self):
        for name in ("cache" + "a" * 200_000, "input_" * 40_000, "_" * 200_000, "cache_" + "x" * 100_000 + "tokens_not", "a-" * 100_000):
            self.assertLess(self.timed(lambda: (mask.COUNT_NAME.search(name), mask._plain_name(name), mask._credential_name(name))), 1.0, name[:20])

    def test_a_long_run_before_a_bracket_is_cheap_for_the_container_rule(self):
        for run in ("cache_" * 30_000, "_" * 150_000, "a" * 150_000):
            text = run + " = [\"" + V + "\"]"
            self.assertLess(self.timed(lambda: mask.mask_text(text)), 2.0, run[:12])

    def test_a_tuple_with_a_long_run_of_spaces_is_cheap(self):
        for text in ('api_keys = ("a"' + " " * 19_000 + "x", 'api_keys = ("a",' + " " * 19_000 + "x", 'api_keys = ("a" ,' + " ," * 9_000):
            self.assertLess(self.timed(lambda: mask.mask_text(text)), 2.0, text[:20])

    def test_the_count_rule_still_reads_the_names_it_was_written_for_through_the_tail_window(self):
        self.assertTrue(mask.COUNT_NAME.search("usage.cache_read_input_tokens"))
        self.assertTrue(mask.COUNT_NAME.search("x" * 500 + "_input_tokens"))   # the tail is what is read
        self.assertFalse(mask.COUNT_NAME.search("refresh_tokens"))
        self.assertFalse(mask.COUNT_NAME.search("x" * 500 + "input_tokens_extra"))


if __name__ == "__main__":
    unittest.main()
