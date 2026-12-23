"""A credential list whose closer follows a backtick on a long line takes the items on the lines under it (the thirteenth Opus review, S3).

On a long line a backtick may open a span the closer hides in, so a closer found after one is not trusted and the list is read as one that never closed: its own line and the lines indented
under it. Items written one to a line with no indentation were left in clear (3 of 3, at 56f04e5 too). The lines that read as more of the list (a line that starts with a quote or a closing
bracket) are the list's too, as for a search the budget cut short. Every value is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

ITEMS = ("correct-horse-battery-staple", "second passphrase of words", "third-one-here")
FILLER = "see the notes about " + "very " * 130   # a line long enough that a backtick on it is a guess


class Unsure(unittest.TestCase):
    def text(self, *, items=ITEMS, tail="the end\n") -> str:
        return "API_KEYS = [ " + FILLER + "and `code` here\n" + "".join(f'"{item}",\n' for item in items) + "]\n" + tail

    def test_unindented_items_after_a_backtick_on_a_long_line_are_masked(self):
        out, counts = mask.mask_text(self.text())
        for item in ITEMS:
            self.assertNotIn(item, out)
        self.assertEqual(counts, {"secret_list": 3})

    def test_the_prose_after_the_closer_is_left_alone(self):
        out, _ = mask.mask_text(self.text(tail='the end, and "a quoted phrase in prose" stays\n'))
        self.assertIn('the end, and "a quoted phrase in prose" stays', out)

    def test_a_short_opener_line_is_unchanged(self):
        text = 'API_KEYS = [ "a `b` c",\n"correct-horse-battery-staple",\n"second passphrase of words",\n]\nthe end\n'
        out, _ = mask.mask_text(text)
        self.assertNotIn("correct-horse-battery-staple", out)
        self.assertIn("the end", out)


    def test_a_long_backtick_line_first_under_the_opener_does_not_end_the_list(self):
        """The fourteenth Opus review, S2: the continuation reader stopped at a line that starts with a backtick, and the unindented items after it stayed in clear (3 of 3)."""
        long_line = "`" + "prose words about the masking work " * 25 + "`"
        text = "API_KEYS = [\n" + long_line + '\n"first-item-value-one",\n"second-item-value-two",\n"third-item-value-three",\n]\nafter\n'
        out, _ = mask.mask_text(text)
        for value in ("first-item-value-one", "second-item-value-two", "third-item-value-three"):
            self.assertNotIn(value, out)
        self.assertIn("\nafter\n", out)


if __name__ == "__main__":
    unittest.main()
