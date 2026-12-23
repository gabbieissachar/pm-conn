"""The cost of the list rule on a text of many openers that never close (the seventh Opus review, should-fix 2).

Each opener looks up to 20,000 characters ahead for its closer, in two readings, and an opener that never closes left the next one to read the same stretch again: 4,000 lines of
grep output, `src/pkgN/settings.py:N:API_KEYS = [`, took about 12 CPU-seconds (the rule before it: 0.05). The closer searches of one text now share a budget, a small multiple of the
text and a floor that lets a few lists look all the way (`mask.SCAN_BUDGET_FACTOR`, `SCAN_BUDGET_FLOOR`); an opener that finds it spent is read as a list that never closed (its own
line and the lines indented under it). The twelfth Codex review, must-fix 3: where the closer is, if there is one, was not seen, so everything up to the bound is read as the list (the
text a search did not read is no weaker case than the text it did). Every value is made up."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

SECRET = "abc12345secretvalue"


def grep_lines(count: int) -> str:
    return "\n".join(f"src/pkg{n}/settings.py:{n}:API_KEYS = [" for n in range(count))


class Budget(unittest.TestCase):
    def test_thousands_of_unclosed_openers_cost_a_fraction_of_a_second_not_a_quarter_of_a_minute(self):
        text = grep_lines(4000)
        started = time.process_time()
        out, counts = mask.mask_text(text)
        spent = time.process_time() - started
        self.assertEqual((out, counts), (text, {}))
        self.assertLess(spent, 2.0, f"{spent:.2f} CPU-s for {len(text)} characters")

    def test_the_cost_grows_with_the_text_and_not_with_its_square(self):
        small, large = grep_lines(1000), grep_lines(4000)
        one = four = float("inf")
        for _ in range(3):   # the shortest of three: a hosted Mac can lose a second in the middle of one
            started = time.process_time()
            mask.mask_text(small)
            one = min(one, time.process_time() - started)
            started = time.process_time()
            mask.mask_text(large)
            four = min(four, time.process_time() - started)
        self.assertLess(four, one * 12 + 0.2, f"1,000 lines {one:.2f} s, 4,000 lines {four:.2f} s")

    def test_a_list_that_closes_far_ahead_is_still_found_and_masked_when_the_budget_allows(self):
        filler = ",\n".join(f'    "plain word {n}"' for n in range(700))   # about 15,000 characters inside one list
        text = f'API_KEYS = [\n{filler},\n    "{SECRET}"\n]\nname = "visible"\n'
        out, counts = mask.mask_text(text)
        self.assertNotIn(SECRET, out)
        self.assertIn('name = "visible"', out)
        self.assertGreater(counts["secret_list"], 700)

    def test_a_search_that_finds_the_budget_spent_answers_with_everything_up_to_its_bound(self):
        text = 'API_KEYS = [\n    "' + SECRET + '",\nmore text here\n]\n'
        start = text.index("[")
        self.assertEqual(mask._container_end(text, start, budget=[0]), (len(text), False))
        budget = [10_000]
        end, closed = mask._container_end(text, start, budget=budget)
        self.assertTrue(closed)
        self.assertLess(budget[0], 10_000)   # what it read was taken off

    def test_a_credential_list_after_the_budget_is_spent_is_still_masked_whole_and_so_is_what_follows_it(self):
        """The seventh security review: the budget must fail closed. A list written one item to a line with no indentation, after thousands of unclosed openers, is masked to its
        closing bracket. What follows is not known to be outside it, so it is masked too (display loss, no leak)."""
        text = grep_lines(6000) + '\nAPI_KEYS = [\n"' + SECRET + '",\n"second-secret-456",\n]\nname = "visible"\n'
        out, counts = mask.mask_text(text)
        self.assertNotIn(SECRET, out)
        self.assertNotIn("second-secret-456", out)
        self.assertNotIn("visible", out)
        self.assertEqual(counts, {"secret_list": 3})

    def test_a_passphrase_the_lines_that_read_as_more_of_the_list_do_not_reach_is_masked_after_the_budget_is_spent(self):
        """The twelfth Codex review, must-fix 3: a blank line ended the stretch the continuation rule reads, and the passphrases after it fell to the rule for the text after a list that
        never closed, which masks only what looks random."""
        text = grep_lines(6000) + '\nAPI_KEYS = [\n\n"correct horse battery staple",\n"another plain passphrase here"\n]\n'
        out, _counts = mask.mask_text(text)
        self.assertNotIn("correct horse battery staple", out)
        self.assertNotIn("another plain passphrase here", out)

    def test_an_unindented_list_of_a_thousand_plain_strings_after_300_unclosed_openers_is_masked_to_its_last_item(self):
        """The Opus round-12 review, S2: when earlier openers had spent the budget a list ended after its own line and 200 continuation lines, and 286 of 1,000 plain strings stayed in clear."""
        words = [f"plain phrase number {n} of the list" for n in range(1000)]
        text = grep_lines(300) + "\nAPI_KEYS = [\n" + ",\n".join('"%s"' % w for w in words) + "\n]\n"
        out, _counts = mask.mask_text(text)
        self.assertEqual(sum(word in out for word in words), 0)

    def test_a_list_that_never_closed_with_the_whole_bound_searched_keeps_the_weaker_rule_for_what_follows_it(self):
        """What the search read to its end and found no closer is not the budget's case: the text after it is masked for what looks like a secret only (a list that stays open must not make
        every quoted word to the end of a tool result a secret)."""
        text = 'API_KEYS = [\n\n"correct horse battery staple",\nname = "visible"\n'
        out, _counts = mask.mask_text(text)
        self.assertIn("correct horse battery staple", out)
        self.assertIn('name = "visible"', out)

    def test_the_continuation_stops_at_a_line_that_does_not_read_as_the_list(self):
        text = 'KEYS = [\n"a",\n"b",\nprose that is not a list item\n"quoted but after prose"\n'
        start = text.index("[")
        end = mask._continuation_end(text, mask._open_list_end(text, start, len(text)), len(text))
        self.assertEqual(text[start:end], '[\n"a",\n"b",')   # (the first line is the opener's own and the next two start with a quote)

    def test_the_lines_the_open_list_owns_are_masked_when_no_search_is_left(self):
        text = "API_KEYS = [\n    \"" + SECRET + "\",\n    \"second-secret-456\",\nname = \"visible\"\n"
        out, _ = mask.mask_text(text)
        self.assertNotIn(SECRET, out)
        self.assertIn('name = "visible"', out)


if __name__ == "__main__":
    unittest.main()
