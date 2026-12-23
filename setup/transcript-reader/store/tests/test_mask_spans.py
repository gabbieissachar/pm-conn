"""Inline code spans on long lines and prose under a secret word (the eighth Opus review, S1 and N6).

A paragraph written as one line of thousands of characters (this repo's own ROADMAP.md and store README) that names a list in a code span (`API_KEYS = [`) is not a list: what
follows the span is prose. On a short line the span is paired and the list ends at its closing backtick; on a long line the pairing is a guess, and the list was read as one that never
closed, to the first closer found, which was lines further on, masking every pair of apostrophes in the prose between. An opener that has a backtick before it on its line (within 200
characters) and one after it (within 3) is the last thing in a span whatever the length of the line, and a closer found on a later line never stretches the region past the opener's line.
Prose that ends in a secret word and a colon ("Rules for the password:") is not a YAML key, and the bullets under it are not a list of credentials. Every value is made up.
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

CONN = HERE.parents[3]
ONE = "aaaabbbb1111"
GONE = "[masked:secret]"
PROSE = "the 'step' for the header and the 'next' one and a 'third' idea"   # quoted words: a pair of apostrophes is a string to the list rule


def listed(text: str) -> int:
    return mask.mask_text(text)[1].get("secret_list", 0)


class LongLines(unittest.TestCase):
    def paragraph(self, between: str = "") -> str:
        return ("A long paragraph of notes. " * 40) + "The reader keeps `API_KEYS = [` " + between + PROSE + ".\n" + "The next line holds " + PROSE + ", then a bracket ] closes.\n"

    def test_a_list_opened_in_a_code_span_on_a_long_line_masks_nothing_of_the_prose_after_it(self):
        text = self.paragraph()
        self.assertGreater(len(text.split("\n")[0]), 600)
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_the_same_with_a_map_and_with_a_curly_opener_and_a_tuple(self):
        for opener in ("`TOKENS = {`", "`passwords = [`", "`api_keys: [`", "`SECRETS = (`"):
            text = ("filler words " * 60) + "see " + opener + " and then " + PROSE + ".\nMore " + PROSE + " ) ] }\n"
            self.assertEqual(listed(text), 0, opener)

    def test_a_list_that_is_not_in_a_code_span_is_still_read_on_a_long_line(self):
        text = ("filler words " * 60) + 'API_KEYS = ["%s", "plain"] and %s' % (ONE, PROSE)
        out, counts = mask.mask_text(text)
        self.assertEqual(counts, {"secret_list": 2})
        self.assertIn('API_KEYS = ["%s", "%s"]' % (GONE, GONE), out)
        self.assertIn(PROSE, out)

    def test_a_code_span_that_is_not_at_the_opener_does_not_end_the_list(self):
        text = ("filler words " * 60) + "`a span` and then API_KEYS = [\"%s\", \"plain\"] and %s" % (ONE, PROSE)
        self.assertEqual(listed(text), 2)   # the backtick is before the opener but none follows it within three characters

    def test_only_a_mention_is_read_as_a_span_a_list_that_merely_has_backticks_near_it_is_not(self):
        """The security review of the first version of the rule: a backtick before the opener and one just after it made any list end there, so a template string before the list
        or a list that starts with a template string left its secrets unmasked. The span has to hold the name and its separator and nothing else before the opener, and what follows the
        closing backtick has to read as prose and not as another item."""
        filler = "filler words " * 60
        for text in (filler + "x = `a`; API_KEYS = [`secret`, \"%s\", \"plain\"]" % ONE,                    # a template string before the list
                     filler + "`some code` and API_KEYS = [`first`, \"%s\"]" % ONE,                           # the span before is not the name's
                     filler + "see `API_KEYS = [`\"%s\", \"plain\"]" % ONE,                                  # a quote right after the closing backtick: another item
                     filler + "see `API_KEYS = [`, \"%s\", \"plain\"]" % ONE):                               # a comma after it
            out, counts = mask.mask_text(text)
            self.assertNotIn(ONE, out, text[-80:])
            self.assertGreaterEqual(counts.get("secret_list", 0), 1, text[-80:])

    def test_a_comma_after_the_mention_is_prose_unless_an_item_follows_it(self):
        filler = "filler words " * 60
        prose = filler + "The reader shows `API_KEYS = [`, which is only a mention, and " + PROSE + ".\nand " + PROSE + " ] }\n"
        self.assertEqual(listed(prose), 0)
        for item in ("\"%s\"" % ONE, "'%s'" % ONE):
            text = filler + "see `API_KEYS = [`, " + item + ", \"plain\"]"
            self.assertGreaterEqual(listed(text), 1, item)

    def test_a_mention_with_a_quoted_or_dotted_name_and_any_separator_is_a_span(self):
        filler = "filler words " * 60
        for mention in ('`"api_keys": [`', "`config.api_keys: [`", "`API_KEYS=[`", "`self.passwords = [`", "`TOKENS: {`"):
            text = filler + "The reader shows " + mention + " " + PROSE + ".\nand " + PROSE + " ] }\n"
            self.assertEqual(listed(text), 0, mention)

    def test_a_closer_on_a_later_line_does_not_stretch_a_list_read_as_unclosed_over_the_prose_between(self):
        line = "x" * 700 + " API_KEYS = [ `tick` 'a' " + PROSE + "\n"
        text = line + "Plain prose with 'quoted words' on the next line ]\nand more\n"
        out, _ = mask.mask_text(text)
        self.assertIn("'quoted words'", out)

    def test_the_markdown_repro_of_the_seventh_review_keeps_its_prose_on_a_long_line(self):
        text = "A " * 330 + "run `API_KEYS = [` then build passed and `]` closes it, and `x`.\n"
        self.assertGreater(len(text), 600)
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_short_line_is_read_as_it_was(self):
        text = "see `API_KEYS = [` then build passed and `]` closes it"
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_masking_the_text_twice_gives_the_same_text(self):
        for text in (self.paragraph(), ("filler words " * 60) + 'API_KEYS = ["%s"] and `API_KEYS = [` %s\n' % (ONE, PROSE)):
            once, _ = mask.mask_text(text)
            self.assertEqual(mask.mask_text(once)[0], once)

    def test_the_documents_of_this_repository_that_name_a_list_in_a_code_span_lose_no_prose_to_the_list_rule(self):
        """The ROADMAP.md and the store README write one paragraph per line: the long lines that hold `API_KEYS = [` in a span are the review's own case, and a whole document is what an
        agent's tool result holds. What the list rule masked there (the first version of the rule, on the ROADMAP at 680272d: "standing rule that flakiness is fixed even when
        unrelated; the step for the header ...") was prose with spaces in it, the words between two apostrophes. The list rule alone is run over each whole document, and no piece it
        replaces holds a space: the strings it masks in the README's own examples (`["x", "b"]`) and a random-looking token after a list that never closed (the weaker rule for the text
        after one) have none."""
        import difflib
        seen = 0
        for path in (CONN / "ROADMAP.md", HERE.parent / "README.md"):
            if not path.is_file():
                continue
            text = path.read_text(encoding="utf-8")
            seen += sum(1 for line in text.split("\n") if len(line) > 600 and "`API_KEYS = [`" in line)
            out = mask._mask_containers(text, {})
            for number, (before, after) in enumerate(zip(text.split("\n"), out.split("\n")), start=1):
                if before == after:
                    continue
                for tag, a, b, _c, _d in difflib.SequenceMatcher(None, before, after, autojunk=False).get_opcodes():
                    if tag in ("replace", "delete"):
                        self.assertNotIn(" ", before[a:b].strip("\"' "), f"{path.name}:{number}: prose was masked: {before[a:b][:80]!r}")
        self.assertGreaterEqual(seen, 2)


class ProseUnderASecretWord(unittest.TestCase):
    def test_bullets_under_a_prose_line_that_ends_in_a_secret_word_are_values(self):
        for lead in ("Rules for the password:", "Notes on the token:", "Do not commit the secret:"):
            text = lead + "\n  - keep it long\n  - never reuse it\n"
            self.assertEqual(mask.mask_text(text), (lead + "\n  - [masked:secret]\n  - [masked:secret]\n", {"secret_list": 2}), lead)   # (the twelfth Codex review: no exemption for a bullet that reads as prose)
        text = "The api_keys policy says:\n  - keep it long\n  - never reuse it\n"   # the key is `says`, but the heading names the credential: its bullets are values (the thirteenth Opus review, N5)
        self.assertEqual(mask.mask_text(text), ("The api_keys policy says:\n  - [masked:secret]\n  - [masked:secret]\n", {"secret_list": 2}))

    def test_a_key_still_has_its_list_masked_whatever_its_indent_dash_or_quote(self):
        for text in ("password:\n  - hunter2hunter2\n  - x\n", "- password:\n    - hunter2hunter2\n", '  "api_keys":\n    - hunter2hunter2\n', "config:\n  tokens_prod:\n    - hunter2hunter2\n",
                     "services:\n  - name: app\n    api_keys:\n      - hunter2hunter2\n"):
            self.assertGreaterEqual(listed(text), 1, text)

    def test_only_what_clearly_reads_as_prose_is_skipped_one_word_or_syntax_before_the_name_leaves_a_key(self):
        """The security review: a key written with anything but an indent, dashes and a quote in front of it must not make its list prose. Two plain words before the name are prose;
        one word (`export password:`, `database password:`), a quote, a bracket, a colon or an equals sign are not."""
        for text in ("database password:\n  - hunter2hunter2\n", "export password:\n  - hunter2hunter2\n", "{ \"x\": 1, \"password\":\n  - hunter2hunter2\n", "env: password:\n  - hunter2hunter2\n",
                     "x = password:\n  - hunter2hunter2\n", "[section] password:\n  - hunter2hunter2\n"):
            self.assertGreaterEqual(listed(text), 1, text)

    def test_a_key_after_a_dash_and_words_is_a_key_too(self):
        self.assertEqual(mask.mask_text("- Remember the password:\n    - keep it long\n"), ("- Remember the password:\n    - [masked:secret]\n", {"secret_list": 1}))


if __name__ == "__main__":
    unittest.main()
