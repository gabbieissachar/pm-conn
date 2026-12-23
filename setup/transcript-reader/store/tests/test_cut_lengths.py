"""Two texts that kept the same head and tail and lost another number of characters are two texts (the thirteenth Codex review, must-fix 4).

The note of a cut stands for the run it replaced, and two cut texts that differ only inside the run were one text to it: two requests whose arguments lost 1,051 and 1,251 characters
between the same head and tail were stored as one, and $0.50 of the second was not counted. A note that gives its size whole says how long the text was, and two sizes that differ are two
texts; a text that was masked (a mark stands for a run of any length), a text cut twice (its note forgets the first cut) and a cut text against an uncut one stay compared as before.
Every text and number is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask, sameness  # noqa: E402
from test_identity_proof import Mixed, request  # noqa: E402


def cut(size: int, limit: int = 4000, fill: str = "x") -> str:
    return mask.cap_text(fill * size, limit)[0]


class TheRule(unittest.TestCase):
    def test_two_cuts_of_known_sizes_that_differ_are_two_texts(self):
        one, other = cut(5000), cut(5200)
        self.assertEqual((sameness.cut_size(one), sameness.cut_size(other)), (5000, 5200))
        self.assertFalse(sameness.same_text(one, other))
        self.assertFalse(sameness.same_text(other, one))
        self.assertTrue(sameness.same_text(one, cut(5000)))

    def test_a_text_whose_size_is_not_known_whole_stays_compared_as_before(self):
        self.assertTrue(sameness.same_text(cut(30000), cut(50000)), "cut twice: the second note forgets the first cut")
        self.assertIsNone(sameness.cut_size(cut(30000)))
        masked = cut(5000).replace("xxxx", "[masked:secret]", 1)
        self.assertIsNone(sameness.cut_size(masked), "a mark stands for a run of any length")
        self.assertTrue(sameness.same_text(masked, cut(5200)))


class Single(unittest.TestCase):
    """The fourteenth Codex review, must-fix 5: a telemetry text is masked whole and cut once whatever its length, so its note counts the whole of what was cut; the guess that a size over
    four times the cap is the second note of a double cut (hook payloads and tool results are cut twice) made two arguments that lost 15,040 and 17,040 characters one text."""

    def test_a_size_past_the_double_cut_guess_is_known_for_a_text_cut_once(self):
        one, other = cut(19000), cut(21000)
        self.assertEqual((sameness.cut_size(one), sameness.cut_size(other)), (None, None), "a text of unknown history: the size may be the second note of a double cut")
        self.assertEqual((sameness.cut_size(one, single=True), sameness.cut_size(other, single=True)), (19000, 21000))
        self.assertTrue(sameness.same_text(one, other), "unchanged for a text that may have been cut twice")
        self.assertFalse(sameness.same_text(one, other, single=True))
        self.assertTrue(sameness.same_text(one, cut(19000), single=True))
        self.assertFalse(sameness.same_attrs({"arguments": one}, {"arguments": other}, single=True))
        self.assertFalse(sameness.same_json({"arguments": [one]}, {"arguments": [other]}, single=True))

    def test_a_masked_text_still_says_no_size(self):
        masked = cut(19000).replace("xxxx", "[masked:secret]", 1)
        self.assertIsNone(sameness.cut_size(masked, single=True))
        self.assertTrue(sameness.same_text(masked, cut(21000), single=True))


class Ingest(Mixed):
    def test_two_requests_whose_arguments_lost_15040_and_17040_characters_are_two_rows_on_every_path(self):
        self.assertEqual(self.head_stores(request(arguments="x" * 19000)), 1)
        self.assertEqual(self.head_stores(request(arguments="x" * 21000)), 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))
        self.assertEqual(self.head_stores(request(arguments="x" * 19000)), 0)
        self.assertEqual(self.head_stores(request(arguments="x" * 21000)), 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_a_rollback_repair_keeps_both(self):
        self.assertEqual(self.head_stores(request(arguments="x" * 19000)), 1)
        self.assertEqual(self.main_stores(request(arguments="x" * 21000)), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_a_request_sent_after_the_migration_that_lost_another_number_of_characters_is_a_second_request(self):
        self.assertEqual(self.main_stores(request(arguments="x" * 19000)), 1)
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.head_stores(request(arguments="x" * 21000)), 1, "the migrated row is the 19,000 character request, not this one")
        self.assertEqual(self.head_stores(request(arguments="x" * 19000)), 0)
        self.assertEqual(self.head_stores(request(arguments="x" * 21000)), 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))


if __name__ == "__main__":
    unittest.main()
