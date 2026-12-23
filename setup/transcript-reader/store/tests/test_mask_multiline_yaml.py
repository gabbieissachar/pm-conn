"""A YAML scalar of a credential list is masked whole, on every line it takes (the fourteenth Codex review, must-fix 6).

The items of a list under a credential name were masked one by one, and the lines under an item were read as the lines of a map: a line that is not `key: value` was returned as written.
A block scalar (`- |`), a quoted scalar that goes on to a second line, a plain scalar a deeper line continues, and the text under `password: |` of a map item kept every line past the first in
clear. The lines of the scalar are now masked as the scalar's own text; a map's own lines, the lines after the list and placeholders are not. Every text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

CASES = {
    "a block scalar": ("passwords:\n  - |\n    first-line-of-the-block\n    second-line-of-the-block\n  - >-\n    folded-text-here\n    and-more-of-it\nnext: value\n",
                       ("first-line-of-the-block", "second-line-of-the-block", "folded-text-here", "and-more-of-it")),
    "a block scalar with a blank line in it": ("passwords:\n  - |\n    line-before-the-blank\n\n    line-after-the-blank\nnext: value\n", ("line-before-the-blank", "line-after-the-blank")),
    "a quoted scalar that goes on": ("api_keys:\n  - \"start-of-the-quoted-text\n    end-of-the-quoted-text\"\nnext: value\n", ("start-of-the-quoted-text", "end-of-the-quoted-text")),
    "a single-quoted scalar that goes on": ("api_keys:\n  - 'start of the single quoted text\n    end of the single quoted text'\nnext: value\n", ("start of the single", "end of the single")),
    "a plain scalar a deeper line continues": ("credentials:\n  - plain-text-first-line\n    plain-text-second-line\nnext: value\n", ("plain-text-first-line", "plain-text-second-line")),
    "the block of a key of a map item": ("credentials:\n  - id: some-id\n    password: |\n      block-text-one\n      block-text-two\n    other: kept\nnext: value\n", ("block-text-one", "block-text-two")),
    "the quoted text of a key of a map item": ("credentials:\n  - id: some-id\n    password: \"quoted-start-text\n      quoted-end-text\"\n    other: kept\nnext: value\n", ("quoted-start-text", "quoted-end-text")),
    "the block of the key `value`": ("credentials:\n  - key: |\n      key-block-one\n      key-block-two\nnext: value\n", ("key-block-one", "key-block-two")),
    "the quoted text of the first key of a map item": ("credentials:\n  - password: \"first-key-quoted-start\n      first-key-quoted-end\"\nnext: value\n", ("first-key-quoted-start", "first-key-quoted-end")),
    "a plain scalar that goes on past a blank line": ("credentials:\n  - plain-before-the-blank\n\n    plain-after-the-blank\nnext: value\n", ("plain-before-the-blank", "plain-after-the-blank")),
    "a quoted scalar with an escaped quote": ("api_keys:\n  - \"start-of-it \\\" middle-of-it\n    end-of-it\"\nnext: value\n", ("start-of-it", "middle-of-it", "end-of-it")),
    "a quoted scalar a reading would close early": ("api_keys:\n  - \"start-of-it\n    middle-of-it \\\"\n    end-of-it\"\nnext: value\n", ("start-of-it", "middle-of-it", "end-of-it")),
    "the continuation of the key `value`": ("credentials:\n  - value: value-text-first\n      value-text-second\nnext: value\n", ("value-text-first", "value-text-second")),
}


RESIDUALS = {
    "a quote that is not closed": ("passwords:\n  - \"unclosed-quote-value: and its tail\nnext: value\n", ("unclosed-quote-value",)),
    "a quoted text with more after it": ("passwords:\n  - \"quoted-text-value\" and more: after it\nnext: value\n", ("quoted-text-value",)),
    "a flow item that holds a colon": ("passwords:\n  - [\"flow-item-value: inside\"]\nnext: value\n", ("flow-item-value",)),
    "a flow map": ("api_keys:\n  - {one: flow-map-value}\nnext: value\n", ("flow-map-value",)),
}


class Residuals(unittest.TestCase):
    """The fourteenth Opus review, N1: what the single-line quoted-scalar reader still left in clear."""

    def test_these_are_masked(self):
        for name, (text, secrets) in RESIDUALS.items():
            with self.subTest(name):
                masked, _ = mask.mask_text(text)
                for secret in secrets:
                    self.assertNotIn(secret, masked)
                self.assertIn("next: value", masked)

    def test_a_quoted_scalar_with_a_colon_in_it_is_still_one_item(self):
        masked, _ = mask.mask_text("passwords:\n  - \"a: b value\"\nnext: value\n")
        self.assertNotIn("b value", masked)


class Scalars(unittest.TestCase):
    def test_no_line_of_a_multi_line_scalar_stays(self):
        for name, (text, secrets) in CASES.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in secrets:
                    self.assertNotIn(secret, masked, name)
                self.assertIn("next: value", masked, f"{name}: the line after the list is not part of it")
                self.assertGreater(counts.get("secret_list", 0), 0, name)
                self.assertEqual(mask.mask_text(masked)[0], masked, f"{name}: masking is idempotent")

    def test_a_value_after_a_colon_and_a_tab_is_masked_as_it_was(self):
        """The automated security review of the follow-up commit: `- name:<tab>value` is no map entry to `_mask_yaml_item`, which read it as a scalar and masked it whole."""
        masked, _ = mask.mask_text("api_keys:\n  - name:\ttab-separated-value\nnext: value\n")
        self.assertNotIn("tab-separated-value", masked)

    def test_a_map_line_with_a_tab_after_its_colon_opens_its_scalar_too(self):
        """The second automated review: the narrower key shape lost `secret:<tab>|` and `token:<tab>"open` on a line after the first."""
        masked, _ = mask.mask_text("credentials:\n  - id: some-id\n    secret:\t|\n      tab-block-text\n    other: kept\nnext: value\n")
        self.assertNotIn("tab-block-text", masked)
        masked, _ = mask.mask_text("credentials:\n  - id: some-id\n    token:\t\"tab-quote-start\n      tab-quote-end\"\nnext: value\n")
        self.assertNotIn("tab-quote-start", masked)
        self.assertNotIn("tab-quote-end", masked)

    def test_the_structure_around_the_scalar_is_kept(self):
        masked, _ = mask.mask_text(CASES["the block of a key of a map item"][0])
        self.assertIn("password: |", masked)
        self.assertIn("    other: kept", masked)
        self.assertIn("  - id: some-id", masked)

    def test_a_heading_that_names_a_credential_makes_the_list_under_it_one(self):
        text = "Keep these API keys safe:\n  - |\n    heading-block-one\n    heading-block-two\nnext line\n"
        masked, _ = mask.mask_text(text)
        self.assertNotIn("heading-block-one", masked)
        self.assertNotIn("heading-block-two", masked)

    def test_a_placeholder_and_a_list_under_no_credential_name_are_left_alone(self):
        masked, _ = mask.mask_text("passwords:\n  - |\n    ${SECRET_FROM_ENV}\n")
        self.assertIn("${SECRET_FROM_ENV}", masked)
        plain = "steps:\n  - |\n    run the first thing\n    run the second thing\n"
        self.assertEqual(mask.mask_text(plain)[0], plain)

    def test_a_list_after_the_scalar_is_still_read(self):
        masked, _ = mask.mask_text("passwords:\n  - |\n    block-text-here\n  - second-item-here\ntail: z\n")
        self.assertNotIn("block-text-here", masked)
        self.assertNotIn("second-item-here", masked)
        self.assertIn("tail: z", masked)


if __name__ == "__main__":
    unittest.main()
