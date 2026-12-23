"""A heading that names a credential anywhere before its colon makes the list under it a credential list (the thirteenth Opus review, N5).

"Passwords you must use:", "Keep these API keys safe:" and "Admin passwords (keep private):" left a token under them in clear, because only the word right before the colon was read. A
password, a passphrase, a secret, credentials or API keys in the heading makes every bullet a value (an ambiguous bullet is masked, as for "Rules for the password:"); a token in the heading
makes a bullet that looks random a value (a design token is a word). Every value is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

GONE = "[masked:secret]"


class Headings(unittest.TestCase):
    def test_a_credential_word_in_the_middle_of_a_heading_makes_its_bullets_values(self):
        for heading in ("Passwords you must use:", "Keep these API keys safe:", "Admin passwords (keep private):", "The secrets we rotate every month:"):
            out, counts = mask.mask_text(heading + "\n  - hUnt3rXyzMadeUp\n  - plain words in a row\n")
            self.assertEqual(out, heading + "\n  - %s\n  - %s\n" % (GONE, GONE), heading)
            self.assertEqual(counts, {"secret_list": 2}, heading)

    def test_a_token_in_a_heading_masks_only_what_looks_random(self):
        out, _ = mask.mask_text("Tokens in this design system:\n  - hUnt3rXyzMadeUp\n  - plain words in a row\n")
        self.assertEqual(out, "Tokens in this design system:\n  - %s\n  - plain words in a row\n" % GONE)

    def test_a_heading_that_names_no_credential_or_is_a_sentence_is_left_alone(self):
        for heading in ("Things to buy:", "We reset the password. Then we bought these things:", "Keep these pageTokens:", "The token_names we use:"):
            text = heading + "\n  - plain words in a row\n  - another item\n"
            self.assertEqual(mask.mask_text(text)[0], text, heading)


if __name__ == "__main__":
    unittest.main()
