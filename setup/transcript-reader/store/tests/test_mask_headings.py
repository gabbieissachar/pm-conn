"""An item of a YAML list under a credential name is a value under every heading, and a long list is masked to its end (the eleventh Codex review, must-fix 6, the eleventh Opus review, S4 and N1, and the twelfth Codex review, must-fix 3).

Round 11 kept the items of a YAML list under a heading that "gives instructions" (a heading with a word like `never`, `note`, `rules` anywhere in it) when they were plain words, so
`Never share these passwords:` followed by `- correct horse battery staple` kept the passphrase. Round 12 kept an item that read as a sentence (function words) under such a heading, and the
twelfth review showed a passphrase can be a sentence: no test of the words tells `the quick brown fox jumps over the lazy dog` from a rule. Anything ambiguous is masked, so prose under a
heading that names a credential is masked too (display loss, no leak). And a list the scan did not reach to its end left the strings past that
point in clear: a YAML list kept its first 200 items masked one by one and nothing of the rest, and a list longer than 20,000 characters was read to that point only. Every secret is made up."""

from __future__ import annotations

import json
import random
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

PASSPHRASE = "correct horse battery staple"


class Headings(unittest.TestCase):
    def masked(self, heading: str, *items: str) -> list:
        out, _counts = mask.mask_text(heading + "\n" + "".join(f"- {item}\n" for item in items))
        return [line[2:] for line in out.splitlines()[1:]]

    def test_a_passphrase_of_plain_words_is_a_value_under_a_heading_with_an_instruction_word_in_it(self):
        for heading in ("Never share these passwords:", "Do not share these passwords:", "Always use these passwords:", "Note the new passwords:", "Make sure to use these passwords:",
                        "Staging server password:", "The staging passwords:", "Old admin passwords:", "Rules for the passwords:", "Notes on the password:"):
            self.assertEqual(self.masked(heading, PASSPHRASE), ["[masked:secret]"], heading)

    def test_a_sentence_is_a_value_under_every_heading(self):
        """An ambiguous item is masked, and a sentence is ambiguous under any heading: display loss and no leak (the twelfth Codex review, must-fix 3, which closed the exemption the Opus review N1
        and the eleventh round had narrowed)."""
        prose = ["we rotate them every quarter", "keep it long and never reuse it", "ask the owner for the new one", "the quick brown fox jumps over the lazy dog", "this is my very long secret phrase"]
        for heading in ("Rules for the password:", "What to do with the pass:", "Notes on the token:", "How we handle the passwords:", "Questions about the password:", "Ideas for the token:",
                        "The staging passwords:", "Never share these passwords:", "Make sure to use these passwords:"):
            self.assertEqual(self.masked(heading, *prose), ["[masked:secret]"] * len(prose), heading)

    def test_a_single_token_and_a_phrase_with_a_digit_are_masked_under_any_heading(self):
        for heading in ("Rules for the password:", "How we handle the passwords:"):
            self.assertEqual(self.masked(heading, "hunter2xyz", "correct horse 42 staple"), ["[masked:secret]", "[masked:secret]"], heading)

    def test_a_passphrase_among_sentences_is_masked_with_them(self):
        self.assertEqual(self.masked("Rules for the password:", "keep it long and never reuse it", PASSPHRASE), ["[masked:secret]", "[masked:secret]"])

    def test_a_passphrase_with_one_function_word_among_five_is_still_a_value(self):
        self.assertEqual(self.masked("Rules for the password:", "the correct horse battery staple"), ["[masked:secret]"])


    def test_a_passphrase_made_of_function_words_is_masked_under_a_heading_that_only_names_the_thing(self):
        """The automated review of the round: the item test alone read `to be or not to be` as a sentence."""
        for heading in ("The staging passwords:", "Old admin passwords:", "How we handle the passwords:"):
            self.assertEqual(self.masked(heading, "to be or not to be", "if it was the one"), ["[masked:secret]"] * 2, heading)


class OpusProbes(unittest.TestCase):
    """The Opus round-12 review, S1: a function-word ratio kept 35 of 35 passphrases under five instruction headings and masked a real rule ("the unit tests run green"). Nothing is kept now."""

    masked = Headings.masked

    def test_the_35_probes_are_masked(self):
        for heading in ("Never share these passwords:", "Rules for the password:", "Always use these passwords:", "Note the new passwords:", "Do not share these passwords:"):
            for item in ("the correct horse battery", "orange of candle window", "to be or not to be", "all along the watchtower", "into the wild blue yonder", "horse with no name", "we will rock you"):
                self.assertEqual(self.masked(heading, item), ["[masked:secret]"], (heading, item))

    def test_a_rule_is_masked_too(self):
        self.assertEqual(self.masked("Rules for the password:", "the unit tests run green"), ["[masked:secret]"])


class LongLists(unittest.TestCase):
    def words(self, n: int) -> list:
        random.seed(n)
        return [f"zq{random.randrange(10 ** 9):09d}x" for _ in range(n)]

    def left(self, words: list, text: str) -> int:
        out, _counts = mask.mask_text(text)
        return sum(word in out for word in words)

    def test_every_item_of_a_long_yaml_list_is_masked_not_only_the_first_200(self):
        words = self.words(700)
        self.assertEqual(self.left(words, "credentials:\n" + "\n".join(f"  - {w}" for w in words) + "\n"), 0)
        out, _counts = mask.mask_text("credentials:\n" + "\n".join(f"  - value: {w}\n    note: second line {w}x" for w in words) + "\n")
        self.assertEqual(sum(word in out for word in words[200:]), 0, "past the first 200 items nothing of an item is left, its second line included")

    def test_the_text_after_a_long_yaml_list_is_left_alone(self):
        words = self.words(300)
        out, _counts = mask.mask_text("credentials:\n" + "\n".join(f"  - {w}" for w in words) + "\nother: kept value here\nnext_key: also kept\n")
        self.assertIn("other: kept value here", out)
        self.assertIn("next_key: also kept", out)

    def test_every_string_of_a_list_longer_than_the_old_bound_is_masked(self):
        words = self.words(1500)
        self.assertEqual(self.left(words, "credentials = " + json.dumps(words)), 0)
        self.assertEqual(self.left(words, "credentials = [\n" + ",\n".join(json.dumps(w) for w in words) + "\n]"), 0)

    def test_the_rest_of_a_list_the_search_never_saw_the_end_of_is_masked_too(self):
        words = self.words(900)
        old = mask.LIST_BOUND
        mask.LIST_BOUND = 3000   # as if the list were longer than the bound
        try:
            self.assertEqual(self.left(words, "credentials = [\n" + ",\n".join(json.dumps(w) for w in words) + "\n]\nafter = 1\n"), 0)
            self.assertEqual(self.left(words, "credentials = " + json.dumps(words)), 0)
        finally:
            mask.LIST_BOUND = old


if __name__ == "__main__":
    unittest.main()
