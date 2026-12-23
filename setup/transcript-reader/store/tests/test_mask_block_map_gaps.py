"""A block map under a credential name is read past a comment or a blank line before its first child, and past a child whose value is on the next line (the fifteenth Opus review, S2; the
last shape of the fourteenth Codex review's must-fix 6).

Four shapes left the value in clear: a comment line or a blank line between `api_keys:` and its first child, a child with no value on its line (`openai:`) whose scalar stands on the next deeper line,
and the same under a map item of a credential list (`- name: prod` / `value:` / the secret on the next deeper line). The map now opens past comment and blank lines, and an empty value followed by a
deeper line that is no key is read as a plain scalar. The other way round: a map under another name, code, a nested map and the lines after the map are as they were. Every text is made up."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

MASKED = {
    "a comment before the first child": ("api_keys:\n  # prod\n  openai: value-of-the-openai-child\nnext: value\n", ("value-of-the-openai-child",)),
    "a blank line before the first child": ("api_keys:\n\n  openai: value-of-the-openai-child\nnext: value\n", ("value-of-the-openai-child",)),
    "blank lines and comments before the first child": ("secrets:\n\n  # prod\n\n  # more\n  db: value-of-the-db-child\n  other: value-of-the-other-child\nnext: value\n", ("value-of-the-db-child", "value-of-the-other-child")),
    "a comment after the key and a comment line": ("secrets:  # keep private\n  # prod\n  db: value-of-the-db-child\nnext: value\n", ("value-of-the-db-child",)),
    "carriage returns": ("api_keys:\r\n  # prod\r\n\r\n  openai: value-of-the-crlf-child\r\nnext: value\r\n", ("value-of-the-crlf-child",)),
    "a blank line of blanks": ("api_keys:\n   \n  openai: value-of-the-spaced-child\nnext: value\n", ("value-of-the-spaced-child",)),
    "a child with its scalar on the next line": ("api_keys:\n  openai:\n    value-of-the-next-line-child\nnext: value\n", ("value-of-the-next-line-child",)),
    "two such children": ("api_keys:\n  openai:\n    value-of-the-first-child\n  anthropic:\n    value-of-the-second-child\nnext: value\n", ("value-of-the-first-child", "value-of-the-second-child")),
    "a scalar of several lines": ("secrets:\n  db:\n    first line of the child\n    second line of the child\nnext: value\n", ("first line of the child", "second line of the child")),
    "a scalar past a blank line": ("secrets:\n  db:\n    first line of the child\n\n    second line of the child\nnext: value\n", ("first line of the child", "second line of the child")),
    "a list under an empty child": ("secrets:\n  db:\n    - value-of-the-first-item\n    - value-of-the-second-item\nnext: value\n", ("value-of-the-first-item", "value-of-the-second-item")),
    "a map item whose value is on the next line": ("credentials:\n- name: prod\n  value:\n    value-of-the-map-item\nnext: value\n", ("value-of-the-map-item",)),
    "a map item of an indented list": ("credentials:\n  - name: prod\n    value:\n      value-of-the-indented-item\nnext: value\n", ("value-of-the-indented-item",)),
    "a map item with a key line and a value line": ("api_keys:\n- name: prod\n  key:\n    value-of-the-key-item\n- name: stage\n  key:\n    value-of-the-second-item\nnext: value\n", ("value-of-the-key-item", "value-of-the-second-item")),
    "a nested map under an empty child": ("credentials:\n  prod:\n    user: someone\n    pass: value-of-the-nested-pass\nnext: value\n", ("value-of-the-nested-pass",)),
}


class Gaps(unittest.TestCase):
    def test_the_value_is_masked_in_every_shape(self):
        for name, (text, secrets) in MASKED.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in secrets:
                    self.assertNotIn(secret, masked)
                self.assertIn("next: value", masked, "the line after the map is not part of it")
                self.assertEqual(mask.mask_text(masked)[0], masked, "masking is idempotent")
                self.assertGreaterEqual(counts.get("secret_list", 0), len(secrets))

    def test_the_keys_the_comments_and_the_blank_lines_stay(self):
        masked, _ = mask.mask_text("api_keys:\n\n  # prod keys\n  openai: value-of-the-openai-child\n\n  # other\n  anthropic:\n    value-of-the-other-child\nnext: value\n")
        self.assertEqual(masked, "api_keys:\n\n  # prod keys\n  openai: [masked:secret]\n\n  # other\n  anthropic:\n    [masked:secret]\nnext: value\n")

    def test_a_quoted_key_with_a_space_opens_the_scalar_on_the_next_line_and_the_mask_is_idempotent(self):
        # the seventeenth Opus review, N2: the first mask turned the key `"prod db"` into a mark and kept the value, the second read the one-word key and masked the value, so the row changed again
        for text in ('credentials:\n  "prod db":\n    value-of-the-spaced-key-child\nnext: value\n', "credentials:\n  'prod db':\n    value-of-the-spaced-key-child\nnext: value\n",
                     'credentials:\n  - "prod db":\n      value-of-the-spaced-key-child\nnext: value\n'):
            with self.subTest(text):
                once = mask.mask_text(text)[0]
                self.assertNotIn("value-of-the-spaced-key-child", once)
                self.assertEqual(mask.mask_text(once)[0], once, "a second pass changes nothing")

    def test_a_placeholder_on_the_next_line_is_kept(self):
        masked, _ = mask.mask_text("api_keys:\n  openai:\n    ${OPENAI_FROM_ENV}\nnext: value\n")
        self.assertIn("${OPENAI_FROM_ENV}", masked)

    def test_a_key_that_ends_the_map_is_not_read_as_the_scalar_of_an_empty_child(self):
        masked, _ = mask.mask_text("api_keys:\n  openai:\nother: keep-this-value\n  stray: keep-this-too\n")
        self.assertIn("other: keep-this-value", masked)

    def test_a_map_under_another_name_is_left_alone(self):
        for text in ("settings:\n  # note\n  mode: fast\n  other:\n    plain words under it\nnext: value\n",
                     "settings:\n\n  mode: fast\n  retries:\n    three\nnext: value\n",
                     "- name: prod\n  value:\n    plain words under it\n"):
            with self.subTest(text=text):
                self.assertEqual(mask.mask_text(text)[0], text)

    def test_code_with_a_comment_or_an_empty_value_under_it_is_kept(self):
        for text in ("if not token:\n    # say so\n    log.warning(\"no token: sign in again\")\n",
                     "class Credentials:\n\n    user: str\n    note: str = \"kept in the vault\"\n",
                     "if not token:\n    result:\n        \"anonymous request\"\n"):
            with self.subTest(text=text):
                self.assertEqual(mask.mask_text(text)[0], text)

    def test_a_long_run_of_blank_and_comment_lines_after_a_credential_key_costs_time_in_proportion_to_its_length(self):
        # (the automated security review of the gap commit: every comment line that holds a colon is the start of a candidate, and each read the whole run after it)
        for unit in ("\n", "\r\n", "  \n", "# c\n", "\n  # c\n", "# a:\n", "# secrets:\n", "  # passwords: # b:\n", "secrets: # c\n"):
            with self.subTest(unit=unit):
                count = 100_000 // len(unit)
                for text in ("secrets:\n" + unit * count + "  x: y\n", "secrets:\n" + unit * count + "x", "secrets:\n" * 20_000 + unit * 2_000, unit * count, unit * count + "  x: y\n"):
                    start = time.process_time()
                    mask.mask_text(text)
                    self.assertLess(time.process_time() - start, 5.0, "linear: a few hundredths of a second, not minutes")


if __name__ == "__main__":
    unittest.main()
