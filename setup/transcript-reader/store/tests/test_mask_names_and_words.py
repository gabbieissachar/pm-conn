"""Names written as words and the word `pass` (the eighth Opus review, N1 and N2).

Under a name that only holds a secret word (`tokens`, `design_tokens`) a string is masked when it is long and looks random. A design token's name (`acme-color-brand-500`) and a font
(`Inter-Regular`, `SFProDisplay-Semibold`) are 12 characters or more with a digit or mixed case and were masked: a name written as words (parts joined by `-`, `_` or `.` that are words or
short numbers, or camel-case words) is not random. Under the key `pass` a printf verb (`%v`, `%-5s`) and a status word (`yes`, `PASS`) are not passwords. Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

GONE = "[masked:secret]"
NAMES = ("acme-color-brand-500", "acme-space-4", "Inter-Regular", "SFProDisplay-Semibold", "font_size_heading_4", "InterRegular", "color.brand.primary.500", "Helvetica-BoldOblique")
RANDOM = ("aaaabbbb1111", "AbCd3fGh1jKl", "AbCd-3fGh-1jKl-9mNo", "x9Kq-L2mV8pR4tWy", "ghp1234abcd5678efgh", "q1w2e3r4t5y6", "AbCdEf-GhIjKl-4", "ab-cd-ef-gh-12345")


class WordsAreNotRandom(unittest.TestCase):
    def test_a_name_written_as_words_is_not_a_random_string(self):
        for name in NAMES:
            self.assertFalse(mask._long_random_string(name), name)

    def test_a_string_that_mixes_letters_and_digits_inside_its_parts_still_is(self):
        for value in RANDOM:
            self.assertTrue(mask._long_random_string(value), value)

    def test_a_name_needs_two_words_of_three_letters_and_camel_words_of_three_letters(self):
        """The security review: parts that are not words (two-letter pieces, alternating case) are not a name, whatever the separators."""
        for value in ("AbCdEfGhIjKl-4", "ab-cd-ef-gh-12345", "xK-pL-qR-9T-mN-3", "AbCdEf-GhIjKl-4"):
            self.assertFalse(mask._made_of_words(value), value)
        for value in ("brand-color-500", "InterRegular", "SF-Pro-Display-Bold", "font.size.heading.4"):
            self.assertTrue(mask._made_of_words(value), value)

    def test_a_design_token_result_stays_whole_as_text_and_as_json(self):
        document = {"tokens": {name: {"value": "x"} for name in NAMES}, "fonts": {"body": "Inter-Regular", "display": "SFProDisplay-Semibold"}}
        text = "tokens = " + json.dumps(document["tokens"])
        self.assertEqual(mask.mask_text(text), (text, {}))
        self.assertEqual(mask.mask_json({"tokens": {"body": "Inter-Regular", "display": "SFProDisplay-Semibold", "space": "acme-space-4", "brand": "acme-color-brand-500"}})[1], {})

    def test_a_random_value_beside_them_is_still_found(self):
        out, counts = mask.mask_json({"tokens": {"brand": "acme-color-brand-500", "prod": "aaaabbbb1111", "licence": "AbCd-3fGh-1jKl-9mNo"}})
        self.assertEqual(out, {"tokens": {"brand": "acme-color-brand-500", "prod": GONE, "licence": GONE}})
        self.assertEqual(counts, {"secret": 2})
        out, counts = mask.mask_text('tokens = {"brand": "acme-color-brand-500", "prod": "aaaabbbb1111"}')
        self.assertEqual((out, counts), ('tokens = {"brand": "acme-color-brand-500", "prod": "%s"}' % GONE, {"secret_list": 1}))


class ThePassKey(unittest.TestCase):
    def test_a_printf_verb_or_a_status_word_under_pass_is_kept_as_text_and_as_a_parsed_key(self):
        for value in ("%v", "%s", "%-5s", "%08.3f", "%(name)s", "yes", "no", "PASS", "Pass", "FAIL", "ok", "true", "skipped", "n/a"):
            text = json.dumps({"pass": value})
            self.assertEqual(mask.mask_text(text), (text, {}), value)
            self.assertEqual(mask.mask_json({"pass": value}), ({"pass": value}, {}), value)

    def test_any_other_value_under_pass_is_a_password_as_before(self):
        for value in ("hunter2hunter2", "correct horse", "Zx9K!", "passwordpassword"):
            text = json.dumps({"pass": value})
            self.assertEqual(mask.mask_text(text), (json.dumps({"pass": GONE}), {"secret": 1}), value)
            self.assertEqual(mask.mask_json({"pass": value}), ({"pass": GONE}, {"secret": 1}), value)

    def test_the_status_words_are_the_exception_of_pass_alone(self):
        self.assertEqual(mask.mask_json({"password": "yes"}), ({"password": GONE}, {"secret": 1}))
        self.assertEqual(mask.mask_json({"api_key": "PASS"}), ({"api_key": GONE}, {"secret": 1}))

    def test_a_printf_verb_is_a_template_in_a_credential_list_too(self):
        for verb in ("%v", "%x", "%-10s", "%(token)s", "%5.2f"):
            self.assertTrue(mask.TEMPLATE.fullmatch(verb), verb)
        self.assertFalse(mask.TEMPLATE.fullmatch("100%"))
        self.assertFalse(mask.TEMPLATE.fullmatch("a%b"))

    def test_a_verb_is_one_verb_and_an_expression_holds_no_second_one(self):
        """The security review: `%[...]letter` was any letter after any run of digits and dots, and `{{ ... }}` took any text between its first `{{` and its last `}}`."""
        for value in ("%s%s", "%s hunter2hunter2", "%12345s", "%%s", "% s%", "%z", "{{a}}hunter2hunter2{{b}}", "${{ a }}x${{ b }}", "{{a}} {{b}}"):
            self.assertFalse(mask.TEMPLATE.fullmatch(value), value)
        for value in ("{{ secrets.X }}", "${{ secrets.X }}", "{{ .Values.key }}", "${X}", "%(name)s", "%08.3f"):
            self.assertTrue(mask.TEMPLATE.fullmatch(value), value)

    def test_a_credential_value_that_holds_expressions_around_a_secret_is_masked_as_a_parsed_key_and_as_text(self):
        for value in ("{{a}}hunter2hunter2{{b}}", "%s%s", "%s hunter2hunter2"):
            self.assertEqual(mask.mask_json({"password": value}), ({"password": GONE}, {"secret": 1}), value)


if __name__ == "__main__":
    unittest.main()
