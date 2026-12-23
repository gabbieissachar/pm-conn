"""A quoted scalar under a credential name is a value whatever punctuation it holds (the thirteenth Codex review, must-fix 5).

`- "pass: word"` was read as a mapping item because the text had a colon and a space in it, and the passphrase was returned as written; so was a value after `key:` or `value:`. A quoted
scalar is parsed first and its text masked; a quoted key (`- "k": v`) is a mapping and is read by the rules for a name and a value. Every value is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

GONE = "[masked:secret]"
SECRETS = ("pass: word of the harbour 7", "second: secret phrase here", "url: with # hash and more words", "esc: \\\" quote inside it", "it''s: a value")


class QuotedScalars(unittest.TestCase):
    def test_a_quoted_scalar_with_a_colon_and_a_space_is_masked(self):
        for heading in ("passwords:", "api_keys:", "Staging passwords:"):
            text = heading + "\n  - \"%s\"\n  - '%s'\n  - \"%s\"  # prod\n" % (SECRETS[0], SECRETS[1], SECRETS[2])
            out, counts = mask.mask_text(text)
            for secret in SECRETS[:3]:
                self.assertNotIn(secret, out, heading)
            self.assertEqual(out, heading + "\n  - \"%s\"\n  - '%s'\n  - \"%s\"  # prod\n" % (GONE, GONE, GONE), heading)
            self.assertEqual(counts, {"secret_list": 3}, heading)

    def test_a_value_after_key_or_value_is_masked_when_it_is_quoted_and_holds_a_colon(self):
        text = "passwords:\n  - id: a\n    key: \"%s\"\n  - value: '%s'\n" % (SECRETS[0], SECRETS[1])
        out, _ = mask.mask_text(text)
        self.assertNotIn(SECRETS[0], out)
        self.assertNotIn(SECRETS[1], out)

    def test_both_readings_of_a_backslash_before_a_quote_are_masked_whole(self):
        text = "passwords:\n  - \"%s\"\n" % SECRETS[3]
        out, _ = mask.mask_text(text)
        self.assertNotIn("quote inside it", out)
        self.assertEqual(out, "passwords:\n  - \"%s\"\n" % GONE)

    def test_a_doubled_single_quote_does_not_end_the_scalar(self):
        out, _ = mask.mask_text("passwords:\n  - '%s'\n" % SECRETS[4])
        self.assertEqual(out, "passwords:\n  - '%s'\n" % GONE)

    def test_a_quoted_key_is_still_a_mapping_item_and_a_placeholder_is_still_kept(self):
        self.assertIsNone(mask._yaml_quoted('"k": "some value"'))
        self.assertEqual(mask._yaml_quoted("'a: b'  # c"), ("'", "a: b", "  # c"))
        out, _ = mask.mask_text("passwords:\n  - \"${{ secrets.DB }}\"\n  - \"\"\n")
        self.assertEqual(out, "passwords:\n  - \"${{ secrets.DB }}\"\n  - \"\"\n")


if __name__ == "__main__":
    unittest.main()
