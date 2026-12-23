"""A block map under a credential name is a map of credentials (the fourteenth Opus review, M2; main has the leak too).

`SECRET_KV` let its separator run over a line break, so in `secrets:` then `  db_password: YOUR_PASSWORD_HERE` the name of the first child was taken for the value of its parent and the value stayed in
clear; with a child named `password` nothing was masked, and a child with any other name (`openai:`, `prod:`) was never read. The value no longer crosses a line break to a deeper `name:`, a block map
under a credential-named key has every child's value masked (the keys stay), and the stored form the deployed writer left (`[masked:secret] YOUR_PASSWORD_HERE` as the first line under the parent) loses
its value when it is masked again. Every text is made up."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

CASES = {
    "a child named for a credential": ("secrets:\n  db_password: value-of-the-db-credential\nnext: value\n", ("value-of-the-db-credential",)),
    "a child named password": ("credentials:\n  password: value-of-the-password-child\nnext: value\n", ("value-of-the-password-child",)),
    "a child with another name": ("api_keys:\n  openai: value-of-the-openai-child\nnext: value\n", ("value-of-the-openai-child",)),
    "a child with a short name": ("passwords:\n  prod: value-of-the-prod-child\nnext: value\n", ("value-of-the-prod-child",)),
    "two children": ("passwords:\n  prod: value-of-the-prod-child\n  stage: value-of-the-stage-child\nnext: value\n", ("value-of-the-prod-child", "value-of-the-stage-child")),
    "a nested map": ("credentials:\n  prod:\n    user: someone\n    pass: value-of-the-nested-pass\nnext: value\n", ("value-of-the-nested-pass",)),
    "a quoted value": ("secrets:\n  db: \"quoted value of the child\"\nnext: value\n", ("quoted value of the child",)),
    "a quoted key": ("secrets:\n  \"prod\": \"value-of-the-quoted-key\"\nnext: value\n", ("value-of-the-quoted-key",)),
    "a block scalar child": ("secrets:\n  key: |\n    block-line-one-of-child\n    block-line-two-of-child\nnext: value\n", ("block-line-one-of-child", "block-line-two-of-child")),
    "the stored form the deployed writer left": ("secrets:\n  [masked:secret] value-of-the-stored-form\nnext: value\n", ("value-of-the-stored-form",)),
    "a blank line between two children": ("secrets:\n  openai: value-of-the-first-child\n\n  anthropic: value-of-the-second-child\nnext: value\n", ("value-of-the-first-child", "value-of-the-second-child")),
    "blank lines and a comment between two children": ("credentials:\n  one: value-of-child-one\n\n\n  # a note\n  two: value-of-child-two\nnext: value\n", ("value-of-child-one", "value-of-child-two")),
    "a blank line after a block scalar child": ("secrets:\n  key: |\n    block-line-of-the-child\n\n  other: value-after-the-block\nnext: value\n", ("block-line-of-the-child", "value-after-the-block")),
    "a blank line between two nested maps": ("api_keys:\n  prod:\n    key: value-of-prod-key\n\n  stage:\n    key: value-of-stage-key\nnext: value\n", ("value-of-prod-key", "value-of-stage-key")),
    "a blank line of blanks between two children": ("secrets:\n  one: value-of-the-spaced-one\n   \n  two: value-of-the-spaced-two\nnext: value\n", ("value-of-the-spaced-one", "value-of-the-spaced-two")),
    "the stored form of a child named password": ("credentials:\n  password: value-of-a-child-it-left\n  [masked:secret] value-of-the-second\nnext: value\n", ("value-of-a-child-it-left", "value-of-the-second")),
}


class Maps(unittest.TestCase):
    def test_every_child_value_of_a_block_map_under_a_credential_name_is_masked(self):
        for name, (text, secrets) in CASES.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in secrets:
                    self.assertNotIn(secret, masked)
                self.assertIn("next: value", masked, "the line after the map is not part of it")
                self.assertEqual(mask.mask_text(masked)[0], masked, "masking is idempotent")

    def test_the_keys_and_the_structure_stay(self):
        masked, _ = mask.mask_text("api_keys:\n  openai: value-of-the-openai-child\n  anthropic: value-of-the-other-child\nnext: value\n")
        self.assertIn("api_keys:\n", masked)
        self.assertIn("  openai: ", masked)
        self.assertIn("  anthropic: ", masked)

    def test_a_map_under_another_name_is_left_alone(self):
        plain = "settings:\n  mode: fast\n  retries: three\nnext: value\n"
        self.assertEqual(mask.mask_text(plain)[0], plain)
        weak = "design_tokens:\n  color: blue\n  spacing: wide\nnext: value\n"
        self.assertEqual(mask.mask_text(weak)[0], weak, "a weak name masks only what looks random")

    def test_a_placeholder_child_is_kept(self):
        masked, _ = mask.mask_text("secrets:\n  db: ${DB_FROM_ENV}\nnext: value\n")
        self.assertIn("${DB_FROM_ENV}", masked)

    def test_the_name_of_the_first_child_is_not_taken_for_the_value_of_its_parent(self):
        masked, _ = mask.mask_text("secrets:\n  db_password: value-of-the-db-credential\nnext: value\n")
        self.assertIn("  db_password: ", masked, "the child keeps its name: the parent's separator did not run over the line break to it")
        self.assertNotIn("[masked:secret] value", masked)

    def test_a_value_on_the_same_line_is_still_the_value(self):
        masked, _ = mask.mask_text("password: value-on-the-same-line\nnext: value\n")
        self.assertNotIn("value-on-the-same-line", masked)
        self.assertIn("next: value", masked)

    def test_a_blank_line_then_a_key_at_the_level_of_the_parent_ends_the_map(self):
        text = "secrets:\n  one: value-of-the-child\n\nname: keep-this-value\n"
        masked, _ = mask.mask_text(text)
        self.assertNotIn("value-of-the-child", masked)
        self.assertIn("name: keep-this-value", masked)

    def test_a_long_run_of_line_breaks_after_a_credential_name_costs_time_in_proportion_to_its_length(self):
        # the automated security review of the block-map commit: `\s*` on both sides of the line break in the separator's lookahead was quadratic (7 s for 20,000 line breaks)
        for unit in ("\n", "\r\n", "\n  ", " \n"):
            with self.subTest(unit=unit):
                count = 100_000 // len(unit)
                for text in ("password:" + unit * count + "x", "password:" + unit * count + "x:"):
                    start = time.process_time()
                    mask.mask_text(text)
                    self.assertLess(time.process_time() - start, 5.0, "linear: a few hundredths of a second, not minutes")

    def test_a_value_on_the_next_line_is_still_a_value(self):
        masked, _ = mask.mask_text("password:\n  value-on-the-next-line\nnext: value\n")
        self.assertNotIn("value-on-the-next-line", masked)


if __name__ == "__main__":
    unittest.main()
