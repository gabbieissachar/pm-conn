"""The region a credential list owns (the seventh review, must-fix 3): the list rule masks the strings of a list under a credential name, and nothing outside that list.

Three shapes took text that was not the list's. A YAML list that stood under a nested `api_keys:` took the dash lines of the list the key was in (two sibling steps were erased: every
item of a YAML list shares one indentation, and none stands left of its key). A markdown line that wrote the opening bracket in one code span and the closing bracket in another
took the prose between the spans (a code span ends where its closing backticks do, and a bracket in another span is not this list's closer). Every value here is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

SECRET = "abc12345secretvalue"


class YamlItems(unittest.TestCase):
    def test_a_nested_list_ends_where_the_dashes_come_back_to_the_list_the_key_is_in(self):
        text = f"steps:\n  - name: build\n    api_keys:\n      - {SECRET}\n  - publish release notes\n  - upload build logs\n"
        out, counts = mask.mask_text(text)
        self.assertEqual(out, "steps:\n  - name: build\n    api_keys:\n      - [masked:secret]\n  - publish release notes\n  - upload build logs\n")
        self.assertEqual(counts, {"secret_list": 1})

    def test_the_items_of_the_list_itself_are_all_masked_whatever_follows(self):
        text = f"api_keys:\n  - {SECRET}\n  - second-secret-456\n  - third-secret-789\nother:\n  - plain item\n"
        out, _ = mask.mask_text(text)
        self.assertEqual(out.count("[masked:secret]"), 3)
        self.assertIn("  - plain item", out)

    def test_a_list_at_the_indentation_of_its_key_is_the_keys(self):
        out, _ = mask.mask_text(f"api_keys:\n- {SECRET}\n- second-secret-456\nnext: 1\n")
        self.assertEqual(out, "api_keys:\n- [masked:secret]\n- [masked:secret]\nnext: 1\n")

    def test_a_key_that_is_itself_a_list_item_owns_the_dashes_at_its_own_column(self):
        out, _ = mask.mask_text(f"- api_keys:\n  - {SECRET}\n  - second-secret-456\n- another entry\n")
        self.assertEqual(out, "- api_keys:\n  - [masked:secret]\n  - [masked:secret]\n- another entry\n")

    def test_a_dash_left_of_the_key_is_not_its_item(self):
        text = "jobs:\n  - id: one\n    api_keys:\n  - id: two\n  - id: three\n"
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_dash_left_of_the_first_item_ends_the_list(self):
        text = f"    api_keys:\n      - {SECRET}\n    - sibling of the key\n"
        out, _ = mask.mask_text(text)
        self.assertEqual(out, "    api_keys:\n      - [masked:secret]\n    - sibling of the key\n")

    def test_a_tab_in_the_indentation_is_not_evidence_of_a_sibling_and_keeps_masking(self):
        """The seventh security review: only a dash that stands left of the list ends it. A tab among spaces (invalid YAML, but a hand-edited file holds it) measures as one
        character and must not end the list, with the same dash count or fewer characters than the first item's."""
        for text in (f"api_keys:\n  - {SECRET}\n\t- second-secret-456\n", f"api_keys:\n\t- {SECRET}\n\t- second-secret-456\n",
                     f"    api_keys:\n      - {SECRET}\n\t- second-secret-456\n"):
            with self.subTest(text=text):
                out, _ = mask.mask_text(text)
                self.assertEqual(out.count("[masked:secret]"), 2)
                self.assertNotIn("secret-456", out)
                self.assertNotIn(SECRET, out)

    def test_an_item_further_in_than_the_first_stays_masked_when_it_is_taken_for_the_first_ones_own_line(self):
        out, _ = mask.mask_text(f"api_keys:\n  - id: x\n    value: {SECRET}\n  - second-secret-456\n")
        self.assertEqual(out.count("[masked:secret]"), 2)

    def test_the_lines_of_a_map_item_are_still_the_items(self):
        text = f"api_keys:\n  - id: x\n    value: {SECRET}\n  - id: y\n    value: second-secret-456\n"
        out, _ = mask.mask_text(text)
        self.assertEqual(out.count("[masked:secret]"), 2)
        self.assertIn("id: x", out)


class MarkdownSpans(unittest.TestCase):
    def test_brackets_written_in_two_code_spans_do_not_make_the_prose_between_them_a_list(self):
        for text in ('Write `api_keys: [` to open the list, say "build passed", then `]` to close it.',
                     'Open with `api_keys = [` ... "build passed" ... close with `]`.',
                     'The key `API_KEYS = [`\n"build passed"\nand the `]` end'):
            with self.subTest(text=text):
                self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_list_written_whole_inside_a_code_span_is_still_masked_and_the_prose_after_it_is_not(self):
        out, counts = mask.mask_text(f'Set `API_KEYS = ["{SECRET}"]` and "build passed"')
        self.assertEqual(out, 'Set `API_KEYS = ["[masked:secret]"]` and "build passed"')
        self.assertEqual(counts, {"secret_list": 1})

    def test_a_list_outside_any_span_is_masked_to_its_closer_and_a_bracket_in_a_span_after_it_is_not_read(self):
        out, _ = mask.mask_text(f'API_KEYS = ["{SECRET}", "second-secret-456"]  # see `[x]` and `]`')
        self.assertEqual(out, 'API_KEYS = ["[masked:secret]", "[masked:secret]"]  # see `[x]` and `]`')

    def test_a_backtick_inside_a_credential_value_opens_and_closes_no_span(self):
        """The seventh security review: a stray backtick before the list and a backtick in a value must not pair into a span that cuts the list inside the value."""
        for text in (f'it`s API_KEYS = ["pa`ss", "{SECRET}"] done', f'it`s API_KEYS = ["{SECRET}", "pa`ss"] done', f'API_KEYS = ["pa`ss", "{SECRET}"]',
                     f"API_KEYS = ['pa`ss', '{SECRET}'] and `x`"):
            with self.subTest(text=text):
                out, counts = mask.mask_text(text)
                self.assertNotIn(SECRET, out)
                self.assertNotIn("pa`ss", out)
                self.assertEqual(counts, {"secret_list": 2})

    def test_a_quote_before_the_opener_does_not_pair_with_one_after_it_when_the_spans_are_found(self):
        """The seventh security review (parser differential): the code span and the list must read the same strings. A double quote earlier on the line must not pair with the
        first quote of the list and move a backtick of a value outside its string."""
        for text in (f'say "hi API_KEYS = ["pa`ss", "{SECRET}"] and `x` done', f'it\'s "q API_KEYS = ["pa`ss", "{SECRET}"] and `x` done'):
            with self.subTest(text=text):
                out, counts = mask.mask_text(text)
                self.assertNotIn(SECRET, out)
                self.assertNotIn("pa`ss", out)

    def test_a_long_line_is_not_paired_for_code_spans_but_an_opener_in_one_is_found_locally(self):
        """A hook kept source code as one long escaped line: its backticks paired by luck, the first pass left a list to a span, masking took a backtick out of the line, and the
        second pass masked the list the first had left (`remask` found a row to change after it had written one). On a long line the backticks are not paired. The eighth Opus review
        (S1) added the one reading that needs no pairing: an opener with a backtick before it within 200 characters and one after it within 3 is the last thing in a code span, on a line
        of any length (`mask._inline_span_end`), and the prose after it is kept; the eighth round's repro of the seventh review is that case."""
        short = 'See `API_KEYS = [` and "build passed" and `]` here.'
        long_line = ("x " * 400) + short
        self.assertEqual(mask.mask_text(short), (short, {}))
        self.assertEqual(mask.mask_text(long_line), (long_line, {}))   # the opener is in a span: the list ends at its closing backtick, whatever the line's length
        elsewhere = ("x " * 400) + 'See API_KEYS = [ and "build passed" and `]` here.'   # no backtick after the opener: the list is read to its closer as plain text
        out, counts = mask.mask_text(elsewhere)
        self.assertNotIn("build passed", out)
        self.assertEqual(counts, {"secret_list": 1})
        self.assertEqual(mask.mask_text(out), (out, {}))   # and masking it again changes nothing

    def test_a_bracket_in_a_template_string_on_a_long_line_does_not_end_the_list_early(self):
        """The seventh security review: on a long line a backtick is no span, but a bracket after it may be inside one: the closer is not trusted, and the secret after it is masked."""
        long_line = ("x " * 400) + 'API_KEYS = [ `a]b`, "%s" ]; const other = 1;' % SECRET
        out, counts = mask.mask_text(long_line)
        self.assertNotIn(SECRET, out)
        self.assertEqual(counts, {"secret_list": 1})
        short = 'API_KEYS = [ `a]b`, "%s" ]; const other = 1;' % SECRET
        self.assertNotIn(SECRET, mask.mask_text(short)[0])   # on a short line the template string is skipped whole and the list closes at its own bracket

    def test_a_text_of_one_huge_line_and_thousands_of_backticks_is_not_quadratic(self):
        import time
        text = "API_KEYS = [ " + "`a` " * 60000 + "]"
        started = time.process_time()
        mask.mask_text(text)
        self.assertLess(time.process_time() - started, 3.0)

    def test_the_bounds_of_a_short_line(self):
        text = "one\n" + "x" * 50 + "\nthree"
        self.assertEqual(mask._short_line_bounds(text, 10), (4, 54))
        self.assertIsNone(mask._short_line_bounds("y" * 2000, 1000))
        self.assertEqual(mask._short_line_bounds("short", 2), (0, 5))

    def test_a_line_whose_backticks_do_not_pair_is_not_read_for_spans(self):
        text = 'Open `api_keys: [` and say "build passed" and a stray ` backtick here'
        self.assertIsNone(mask._code_span(text, text.index("[")))
        self.assertIsNone(mask._code_span("x " * 400 + "`api_keys: [` and `]`", 800 + 12))

    def test_an_unmatched_backtick_is_an_ordinary_character(self):
        out, _ = mask.mask_text(f'it`s API_KEYS = ["{SECRET}"] done')
        self.assertEqual(out, 'it`s API_KEYS = ["[masked:secret]"] done')

    def test_a_template_string_holds_its_bracket(self):
        out, _ = mask.mask_text(f"const API_KEYS = [`a]b`, \"{SECRET}\"];\nconst other = \"plain words\";")
        self.assertIn("[masked:secret]", out)
        self.assertIn('"plain words"', out)

    def test_a_double_backtick_span_closes_on_a_double_run_only(self):
        text = 'Write ``api_keys: [ `x` `` and "build passed" then `]` to close it.'
        self.assertEqual(mask.mask_text(text), (text, {}))


if __name__ == "__main__":
    unittest.main()
