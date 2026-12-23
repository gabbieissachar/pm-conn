"""YAML that opens inside a string on a line of code is read from the string's start (the sixteenth Opus review, R1).

`cfg = yaml.safe_load(\"\"\"credentials:` holds ` = ` and a call before the opening quote, so the whole key line was read as code and the map under it at the weak tier, where a short or worded value under a
neutral child name stays in clear. The line is now read from where the string it leaves open begins: what follows the opener is the key (`credentials`), and the map is read at the strong tier. A line that
opens no string, or whose strings close before the colon, is read whole, as before; code inside the opened string (`f(\"\"\"if not token:`) is still code. Every text is made up."""

from __future__ import annotations

import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

CHILDREN = "  prod: value-of-the-prod-child\n  staging: value-of-the-staging-child\n"
MASKED = {
    "a triple double quote after a call": 'cfg = yaml.safe_load("""credentials:\n' + CHILDREN + '""")\n',
    "a triple single quote after a call": "FIXTURE = textwrap.dedent('''secrets:\n" + CHILDREN + "''')\n",
    "a backtick after an assignment": "const cfg = `passwords:\n" + CHILDREN + "`\n",
    "a lone double quote": 'run("echo api_keys:\n' + CHILDREN + '")\n',
    "a prefixed string": 'x = yaml.safe_load(f"""credentials:\n' + CHILDREN + '""")\n',
    "a quote with a comparison before it": 'if mode == "dev": cfg = load("""secrets:\n' + CHILDREN + '""")\n',
    "a string after a keyword": 'return textwrap.dedent("""passwords:\n' + CHILDREN + '""")\n',
    "a string after an earlier closed one": 'x = join("a", "b", """credentials:\n' + CHILDREN + '""")\n',
    "carriage returns": 'cfg = yaml.safe_load("""credentials:\r\n  prod: value-of-the-crlf-child\r\n""")\r\n',
    "an indented line": '    cfg = yaml.safe_load("""credentials:\n' + "".join("    " + line + "\n" for line in CHILDREN.splitlines()) + '    """)\n',
}
SECRETS = ("value-of-the-prod-child", "value-of-the-staging-child", "value-of-the-crlf-child")


class Openers(unittest.TestCase):
    def test_yaml_that_opens_inside_a_string_on_a_line_of_code_is_masked(self):
        for name, text in MASKED.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in SECRETS:
                    self.assertNotIn(secret, masked)
                self.assertGreaterEqual(counts.get("secret_list", 0), 1)
                self.assertIn(":\n" if "\r" not in text else ":\r\n", masked)

    def test_it_is_masked_when_the_string_opens_on_its_own_line_too(self):
        text = 'yaml.safe_load("""\ncredentials:\n' + CHILDREN + '""")\n'
        masked, _ = mask.mask_text(text)
        self.assertNotIn("value-of-the-prod-child", masked)

    def test_code_inside_the_opened_string_is_still_code(self):
        for text in ('x = f("""if not token:\n    log.warning("no token: sign in again")\n""")\n',
                     "x = f('''class Credentials:\n    user: str = \"kept\"\n''')\n",
                     'x = f(`for secret in secrets:\n    print(f"rotating: {secret.name}")\n`)\n',
                     'x = f("""def load(token):\n    status: str = "opened for reading"\n""")\n'):
            with self.subTest(text=text):
                self.assertEqual(mask.mask_text(text)[0], text)

    def test_a_heading_of_prose_with_a_quote_and_a_keyword_in_it_is_not_code(self):
        # the automated security review of the string-opener commit: the text after an opening quote was read alone, so `He said "if you need passwords:` read as an `if` line and its map at the weak tier
        for heading in ('He said "if you need passwords:', 'The README says "for prod credentials:', 'Heading: "when on staging, use secrets:', "It's \"if you need them, passwords:", "Note: 'while on the vpn, api_keys:"):
            with self.subTest(heading):
                masked, _ = mask.mask_text(heading + "\n" + CHILDREN)
                for secret in SECRETS:
                    self.assertNotIn(secret, masked)

    def test_the_text_after_the_string_has_to_read_as_code_and_so_has_the_line(self):
        self.assertTrue(mask._is_code_line('x = f("""if not token', 0, len('x = f("""if not token')))
        self.assertFalse(mask._is_code_line('cfg = load("""credentials', 0, len('cfg = load("""credentials')))
        self.assertFalse(mask._is_code_line('He said "if you need passwords', 0, len('He said "if you need passwords')))
        self.assertTrue(mask._is_code_line("if token == ''", 0, len("if token == ''")))
        self.assertFalse(mask._is_code_line("My passwords", 0, len("My passwords")))

    def test_a_string_that_closes_after_the_colon_is_no_string_left_open(self):
        # the seventeenth Opus review, N1: `# ...` after a colon runs to the end of the line, so the key line could end at a colon inside a string literal that closes later on the line, and the
        # text inside it was read as the line: `check("linear: keep these words")` under the loop lost its text. The open string is read where the physical line ends.
        for text in ('for unit in ("x", "  # passwords: # b"):\n    check("linear: keep these words")\n',
                     'for unit in ("x", "  # passwords: # b"):\n    log("a: keep these words", status="b: and these")\n',
                     'for unit in ("x", \'  # secrets: # b\'):\n    check("linear: keep these words")\n',
                     'if token in ("x", "  # token: # b"):\n    note: str = "kept"\n'):
            with self.subTest(text):
                self.assertEqual(mask.mask_text(text)[0], text)
        line = 'for unit in ("x", "  # passwords: # b"):'
        self.assertTrue(mask._is_code_line(line + "\n", 0, line.index(":", line.index("#"))))
        self.assertTrue(mask._is_code_line('x = f("""if not token:  # note\n', 0, len('x = f("""if not token')))

    def test_a_line_whose_strings_close_before_the_colon_is_read_whole(self):
        for text in ('if token == "":\n    reason: str = "the token is empty"\n',
                     "if user.get('name') and not token:\n    reason: str = \"there was none\"\n",
                     'log.warning("no token") if not token:\n    reason: str = "x"\n',
                     "class Credentials:  # it's the vault\n    user: str = \"kept\"\n"):
            with self.subTest(text=text):
                self.assertEqual(mask.mask_text(text)[0], text)

    def test_an_apostrophe_is_not_a_string(self):
        # a heading of prose with a possessive or a contraction is a key, as it was; the apostrophe opens no string whose text would be read as the line
        for text in ("Don't share the passwords:\n  gmail: value-of-the-gmail-child\n",
                     "the user's credentials:\n  gmail: value-of-the-gmail-child\n",
                     "if you don't need them, passwords:\n  gmail: value-of-the-gmail-child\n"):
            with self.subTest(text=text):
                masked, _ = mask.mask_text(text)
                self.assertIn("passwords:\n" if "passwords" in text else "credentials:\n", masked)

    def test_the_text_a_string_still_open_at_the_colon_begins_with(self):
        cases = [("cfg = load(\"\"\"credentials", 'cfg = load("""'), ("x = '''secrets", "x = '''"), ("const c = `passwords", "const c = `"), ("run(\"api_keys", 'run("'),
                 ('a = "b", c = d', None), ("don't", None), ("the user's token", None), ('x = "a" + """b', 'x = "a" + """'), ("x = 'a\\'b'", None), ("x = 'a\\'b' + 'c", "x = 'a\\'b' + '")]
        for line, opener in cases:
            with self.subTest(line=line):
                self.assertEqual(mask._open_string(line, 0, len(line)), 0 if opener is None else len(opener))

    def test_a_key_line_of_many_quotes_is_read_in_time_in_proportion_to_its_length(self):
        for unit in ('"', "'", '"\'', '"""', "`", "\\\"", "a'b"):
            with self.subTest(unit=unit):
                text = "x = f(" + unit * (200_000 // len(unit)) + "credentials:\n  prod: v\n"
                start = time.process_time()
                mask.mask_text(text)
                self.assertLess(time.process_time() - start, 5.0, "linear: a few hundredths of a second")


if __name__ == "__main__":
    unittest.main()
