"""A landing word counts as a landing by its grammar (the thirteenth Codex review, nit, and the thirteenth Opus review, nits).

"This fix had to be merged first. We abandoned it before merging." was `delivered, high` (`had to be merged` reads as past on its own, and the sentence after it says the work was given up), "We verified the fix and provided
evidence that this fix landed." was `closed, low` (`provided` is a verb there, not the conjunction of a condition), and "the if-statement bug was merged" was `closed` (the `if` of a name is no
condition). A note that says the work was given up before it merged, or that the merge it names never happened, is `closed` whatever else it says of merging. Every note is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import outcomes  # noqa: E402


def label(note: str) -> tuple:
    result = outcomes.label_for([], [], {"state": "done", "kind": "ship", "body": note}, {})
    return result[0], result[3]


DELIVERED = ("delivered", "high")
CLOSED = ("closed", "low")


class Grammar(unittest.TestCase):
    def test_a_note_that_says_it_landed_is_delivered(self):
        for note in ("We verified the fix and provided evidence that this fix landed.",
                     "the if-statement bug was merged",
                     "We had to land it twice; it merged on Friday.",
                     "Provided the tests pass, this fix merged into main.",
                     "Superseded in part, but the guard change merged first."):
            self.assertEqual(label(note), DELIVERED, note)

    def test_a_note_that_says_what_the_work_needed_or_what_would_follow_is_not_a_landing(self):
        for note in ("Superseded by fix-23. The test will pass if this fix is merged into main.",
                     "Superseded by fix-23. Assuming that this fix landed, the retry works."):
            self.assertEqual(label(note), CLOSED, note)

    def test_giving_the_work_up_before_it_merged_takes_precedence(self):
        for note in ("Superseded by fix-23. This fix had to be merged first. We abandoned it before merging.", "Dropped. It had to be merged by Friday, which never happened.",
                     "Dropped. The change had to be merged by Friday, which did not happen.", "This fix had to be merged first; it was dropped instead."):
            self.assertEqual(label(note), CLOSED, note)
        self.assertEqual(label("The change was merged into main in an earlier attempt. We abandoned this fix before it merged."), CLOSED)
        self.assertEqual(label("Abandoned the old approach; the new one merged into main."), DELIVERED)

    def test_giving_up_something_else_is_not_giving_up_the_work(self):
        """The fourteenth Codex review, nit, and the fourteenth Opus review, N2: the thing that was dropped has to be the work."""
        for note in ("We dropped the debug logging before merging; this fix was merged.", "This fix was merged; the workaround was dropped.",
                     "The retry was scrapped before it was needed; this fix merged into main."):
            self.assertEqual(label(note), DELIVERED, note)
        for note in ("Dropped it before merging.", "We scrapped the fix before merging.", "Abandoned before it was merged.", "Cancelled in favour of fix-23, before it merged.",
                     "The change was merged in an earlier attempt; this fix was dropped.", "Shelved this work, then dropped it before it landed."):
            self.assertEqual(label(note), CLOSED, note)


if __name__ == "__main__":
    unittest.main()
