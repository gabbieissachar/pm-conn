"""`provided this fix is merged` is a condition, and the abandonment pattern is linear on a long run of digits (the fifteenth Opus review, N3 and N2).

N3: "The test will pass provided this fix is merged into main." read `delivered, high`, because only `provided that` joined a clause as a condition. `provided`, `providing`, `assuming`, `supposing` and
`suppose` join a clause when what stands between them and the landing verb is a subject and auxiliaries only (`provided this fix is merged`); a verb of their own (`We provided this fix to the team after
it landed`) is none. N2: `[\\w.-]*\\d[\\w.-]*` sat inside a repeated group of `ABANDONED_BEFORE`, so "We dropped " and 10,000 digits cost 3.5 s; each side of the digit is bounded now. Every note is made up."""

from __future__ import annotations

import sys
import time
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


class Provided(unittest.TestCase):
    def test_a_landing_word_after_provided_and_a_subject_is_the_verb_of_a_condition(self):
        for note in ("Superseded by fix-23. The test will pass provided this fix is merged into main.",
                     "Superseded by fix-23. The retry works providing this fix landed.",
                     "Superseded by fix-23. It works assuming this fix was merged into main.",
                     "Superseded by fix-23. That holds supposing our fix has already landed.",
                     "Superseded by fix-23. The test will pass provided it is merged into main.",
                     "Superseded by fix-23. The test will pass provided we merge this into main."):
            with self.subTest(note):
                self.assertEqual(label(note), CLOSED)

    def test_provided_as_a_verb_or_as_an_opening_clause_is_still_no_condition(self):
        for note in ("We verified the fix and provided evidence that this fix landed.",
                     "We provided this fix to the team after it landed.",
                     "Provided the tests pass, this fix merged into main.",
                     "We provided a patch; this fix was merged into main.",
                     "This fix was merged into main, which provided the retry it needed."):
            with self.subTest(note):
                self.assertEqual(label(note), DELIVERED)

    def test_the_conditions_that_were_read_before_are_read_the_same(self):
        self.assertEqual(label("Superseded by fix-23. The test will pass if this fix is merged into main."), CLOSED)
        self.assertEqual(label("Superseded by fix-23. Assuming that this fix landed, the retry works."), CLOSED)
        self.assertEqual(label("Superseded by fix-23. Provided that this fix is merged into main, the test passes."), CLOSED)


class Digits(unittest.TestCase):
    def test_a_long_run_of_digits_after_an_abandonment_costs_time_in_proportion_to_its_length(self):
        for note in ("We dropped " + "1" * 10000, "We dropped " + "1" * 10000 + " before merging", "We dropped it " + "1" * 10000 + " before it merged",
                     "Abandoned " + "a1" * 5000 + " before merging", "We dropped " + "1-" * 5000, ("We dropped 12 " * 2000)):
            with self.subTest(note=note[:20] + str(len(note))):
                took = []
                for _ in range(3):   # the shortest of three: a hosted Mac can lose a second in the middle of one
                    start = time.process_time()
                    label(note)
                    took.append(time.process_time() - start)
                self.assertLess(min(took), 1.0, "linear: well under a second, not 3.5 s for 10,000 digits")

    def test_an_id_or_a_date_in_the_words_before_before_is_still_read(self):
        for note in ("Cancelled in favour of fix-23, before it merged.", "Abandoned in favour of task 2024-05-01 before merging.", "We dropped it in favour of v1.2.3 before it landed."):
            with self.subTest(note):
                self.assertEqual(label(note), CLOSED)


if __name__ == "__main__":
    unittest.main()
