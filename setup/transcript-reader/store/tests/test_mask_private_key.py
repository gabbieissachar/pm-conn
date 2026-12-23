"""A private key block is masked before a very long text is cut for masking (rstore/mask.py, `safe_text`). The block here is made up: a header, lines of the
letter `A`, a footer."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

BLOCK = "-----BEGIN PRIVATE KEY-----\n" + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n" * 40 + "-----END PRIVATE KEY-----"


class PrivateKeyBeforeTheCut(unittest.TestCase):
    def test_a_block_that_starts_inside_the_kept_part_and_ends_beyond_it_is_masked_whole(self):
        text = "head " * 20 + BLOCK + "\nafter " * 20000
        stored, counts, original, cut = mask.safe_text(text, 500)
        self.assertTrue(cut)
        self.assertEqual(original, len(text))
        self.assertNotIn("AAAAAAAAAAAAAAAA", stored)
        self.assertEqual(counts.get("private_key"), 1)

    def test_a_short_text_with_a_block_is_masked_as_before(self):
        stored, counts, _, cut = mask.safe_text("before\n" + BLOCK + "\nafter", 8000)
        self.assertFalse(cut)
        self.assertEqual(stored, "before\n[masked:private_key]\nafter")


class PrivateKeyInsideJsonArguments(unittest.TestCase):
    """`safe_jsonish` (tool arguments) cut a long string in the middle before the key rule saw it: the second review stored 14 lines of a made-up key from a 60,000
    character `Write` whose BEGIN line was in the kept part, with no count."""

    def args(self, content: str) -> str:
        return json.dumps({"file_path": "/tmp/notes.txt", "content": content}, sort_keys=True)

    def test_a_block_whose_begin_line_falls_in_the_part_that_is_cut_away_is_still_masked(self):
        """The reproduction: the block is longer than the kept tail, so the tail holds its body and END line and the BEGIN line is gone; the key rule needs the BEGIN line."""
        long_block = "-----BEGIN PRIVATE KEY-----\n" + "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n" * 130 + "-----END PRIVATE KEY-----"
        text = self.args("word " * 8000 + long_block + "\n" + "tail " * 100)
        self.assertGreater(len(text), 48_000)
        stored, counts, original, cut = mask.safe_jsonish(text, 8000)
        self.assertEqual(original, len(text))
        self.assertTrue(cut)
        self.assertNotIn("AAAAAAAAAAAAAAAA", stored)
        self.assertEqual(counts.get("private_key"), 1)

    def test_a_block_in_a_long_string_is_masked_before_the_string_is_cut(self):
        text = self.args("head " * 20 + BLOCK + "\nafter " * 8000)
        stored, counts, _, cut = mask.safe_jsonish(text, 500)
        self.assertTrue(cut)
        self.assertNotIn("AAAAAAAAAAAAAAAA", stored)
        self.assertEqual(counts.get("private_key"), 1)

    def test_a_string_the_keys_removal_makes_short_enough_is_not_reported_as_cut(self):
        stored, counts, _, cut = mask.safe_jsonish(self.args("before " + BLOCK + " after"), 8000, pre_cap=1000)
        self.assertFalse(cut)
        self.assertEqual(json.loads(stored)["content"], "before [masked:private_key] after")
        self.assertEqual(counts, {"private_key": 1})

    def test_two_blocks_in_two_long_strings_are_both_counted(self):
        text = json.dumps({"a": "x " * 100 + BLOCK + " tail" * 100, "b": [BLOCK + " more " * 800]}, sort_keys=True)
        stored, counts, _, _ = mask.safe_jsonish(text, 8000, pre_cap=1000)
        self.assertNotIn("AAAAAAAAAAAAAAAA", stored)
        self.assertEqual(counts.get("private_key"), 2)

    def test_a_long_string_without_a_key_is_cut_as_before(self):
        stored, counts, original, cut = mask.safe_jsonish(self.args("word " * 5000), 300)
        self.assertTrue(cut)
        self.assertEqual(counts, {})
        self.assertLessEqual(len(stored), 340)


class PrivateKeyInsideAJsonResult(unittest.TestCase):
    """`safe_result` (a tool result that is one JSON document) cuts the masked text before the text rules read it again; a block in a key must be masked first, or the
    cut can leave its BEGIN line in the dropped middle and its body in the kept tail."""

    def test_a_block_in_a_key_is_masked_in_the_whole_text_before_the_cut(self):
        text = json.dumps({"secret_key": "aaaabbbb1111", "rows": ["line %03d" % i for i in range(250)], "zz" + BLOCK: 1})
        stored, counts, original, cut = mask.safe_result(text, 100, pre_cap=2000)
        self.assertTrue(cut)
        self.assertNotIn("AAAAAAAAAAAAAAAA", stored)
        self.assertEqual(counts.get("private_key"), 1)


if __name__ == "__main__":
    unittest.main()
