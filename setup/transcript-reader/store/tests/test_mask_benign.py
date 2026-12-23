"""Masking guards that hold no secret-shaped value (rstore/mask.py): ordinary text and code is left alone, a short text is not cut, and no pattern backtracks on a
long run of the characters it is built from. They sat in held-out files (the commit-time scanner blocks the shaped values their neighbours use) until the third review
asked for them to be committed: the backtracking test is the only guard on the value patterns, and each review round changed those."""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

BENIGN = [
    "def tokenize(text): return text.split()",
    "self.token = token_value",
    "password = None",
    "password: str = ''",
    "token = os.environ['TOKEN']",
    "export PATH=$HOME/bin:$PATH",
    "api_key = ${API_KEY}",
    "SECRET=<your secret>",
    "git clone git@github.com:acmecorp/conn.git",
    "commit 87d3063eac2327242a53219441efed92a1e127eb",
    "uuid 01a23663-f292-7ae1-b0fd-c52416893ac6 and 4fca4d70-546c-42c4-a2ef-f868fa9f36e0",
    "npm install @types/node pkg@1.2.3",
    "Basic Authentication is described in the RFC",
    "the tokens in this file are counted by tokens.count()",
    "https://example.com/a/b?c=d#e",
    "x = os.path.join(a, 'b')   # nothing here",
    "if token == None: return",
    "Bearer",
    "",
]


class OrdinaryText(unittest.TestCase):
    def test_ordinary_text_and_code_is_untouched(self):
        for text in BENIGN:
            with self.subTest(text=text):
                masked, counts = mask.mask_text(text)
                self.assertEqual(masked, text)
                self.assertEqual(counts, {})

    def test_ordinary_text_with_the_words_of_the_token_shapes_is_left_alone(self):
        text = "see https://hooks.slack.com/ for the docs, a 1//2 ratio, the figd_ prefix, a sig=short value, and ATATT alone"
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_short_or_unrelated_xox_word_is_left_alone(self):
        text = "xoxo-friends and xox-short and xoxd-abc and xoxb-tiny"
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_short_text_is_not_cut(self):
        self.assertEqual(mask.cap_text("short", 100), ("short", 5, False))
        stored, counts, original, cut = mask.safe_text("short", 100)
        self.assertEqual((stored, original, cut), ("short", 5, False))


class NoBacktracking(unittest.TestCase):
    """Each input is a long run of what a pattern is made of. A pattern that backtracks on it would stall the daemon on one tool result. The time is the process's CPU time, not
    the wall clock: a backtracking stall is CPU, and a busy machine (a load average over 100 was seen) made the wall clock fail a pattern that took 0.04 s."""

    TEXTS = ("a" * 200_000, "-" * 100_000, "=" * 100_000, "password " * 30_000, "token" * 40_000, "://" * 30_000 + "@", "a@" * 50_000,
             "\\" * 100_000, '\\"' * 50_000, "\\\\" * 50_000 + '"', "--password " * 30_000, "--password=\\" * 30_000, 'password="' * 30_000, "password=\\\"" * 30_000,
             "cookie" * 40_000, "cookie " * 30_000, "--cookie " * 30_000, "curl -b " * 30_000, "Cookie: " * 30_000, "xoxd-" + "A%2B" * 40_000, "xox" * 60_000,
             "sessionid=" * 30_000, "_a_session=" * 30_000, "AccountKey=" * 30_000, "TOKEN: " + "-" * 100_000, "PASSWORD=" * 30_000, "password = f(" * 30_000)

    def test_pathological_text_does_not_backtrack(self):
        for text in self.TEXTS:
            start = time.process_time()
            mask.mask_text(text)
            self.assertLess(time.process_time() - start, 3.0, text[:20])

    def test_the_same_inside_parsed_arguments_does_not_backtrack(self):
        for text in self.TEXTS[:12]:
            start = time.process_time()
            mask.safe_jsonish('{"command": ' + json.dumps(text) + "}", 8000)
            self.assertLess(time.process_time() - start, 5.0, text[:20])

    def test_a_long_input_costs_a_bounded_amount(self):
        text = "lorem ipsum dolor sit amet " * 200_000
        start = time.process_time()
        stored, _, original, cut = mask.safe_text(text, 4000)
        self.assertLess(time.process_time() - start, 2.0)
        self.assertTrue(cut)
        self.assertEqual(original, len(text))
        self.assertLessEqual(len(stored), 4100)


if __name__ == "__main__":
    unittest.main()
