"""Code that stands under a line which ends in a credential word and a colon is kept, and a real YAML block map under a credential key is still masked (the fifteenth Opus review, S1).

The block-map rule opened under any line that ended in a credential word and a colon, and masked the value of every deeper `name: value` line: `if not token:` and `class Credentials:` opened a
map, and a log call, a returned dict or an annotated field under them lost the text after its colon (55 of 8,121 real transcript texts, 129 pieces, none a secret). A block map now opens only under a
line that is not code. Only positive evidence of code (`mask.CODE_LINE`: a lower-case keyword and a space, a comparison, `=`, a call, a diff hunk header, ...) keeps its children out of the map, and under it a long
random-looking value is still masked; a heading of words, a key with a colon in it and every other ambiguous line is a key, and its children are masked. Every line of an open map is read as an entry. Every text is made up."""

from __future__ import annotations

import random
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

CODE = {
    "if not token": 'def check(token):\n    if not token:\n        log.warning("no token: please sign in again")\n        return {"status": "anonymous request"}\n    return None\n',
    "class Credentials": 'class Credentials:\n    user: str\n    note: str = "kept in the vault"\n',
    "case .password": 'switch field {\ncase .password:\n    hint: "shown under the field"\n    return view\n}\n',
    "for secret in secrets": 'for secret in secrets:\n    print(f"rotating: {secret.name}")\n    rotate(secret)\n',
    "if parts.username or parts.password": 'if parts.username or parts.password:\n    host = f"{parts.hostname}"\n    label: str = "with auth"\n',
    "a call with a credential argument": 'def load(credentials):\n    with open(credentials):\n        status: str = "opened for reading"\n',
    "a method on a credential": 'if user.has_secret():\n    detail: str = "the user has one"\n',
    "an else of a token test": 'if token:\n    use(token)\nelse:\n    reason: str = "there was none"\n',
    "a condition with a comparison": 'if token == "":\n    reason: str = "the token is empty"\n',
    "an elif on a token": 'elif not token:\n    reason: str = "there was none"\n',
    "a while on a token": 'while not token:\n    wait: str = "for the user to sign in"\n',
    "a function that takes a token": 'def refresh(token):\n    status: str = "refreshed in the background"\n',
    "a line number and an arrow from a viewer": '   12\u2192if not token:\n   13\u2192    log.warning("no token: please sign in again")\n',
    "a line of a diff": '+if not token:\n+    log.warning("no token: please sign in again")\n',
    "an assignment that ends in a class": 'new = \'\'\'class Secret:\n    user: str = "kept"\n\'\'\'\n',
    "a hunk header with prose and an added line": '@@ -35,6 +35,14 @@ how the secrets:\n+    user: str = "kept"\n',
    "a hunk header whose context is code": '@@ -35,6 +35,14 @@ class Secret:\n     user: str = "kept"\n     note: str = "in the vault"\n+    more: int = 1\n',
    "a java style condition": 'if (token == null) {\n    status: "none"\n}\n',
    "a rust impl": 'impl Credentials:\n    user: str = "kept"\n',
}


class CodeIsKept(unittest.TestCase):
    def test_code_under_a_line_that_ends_in_a_credential_word_is_not_masked(self):
        for name, text in CODE.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                self.assertEqual(masked, text)
                self.assertNotIn("secret_list", counts)

    def test_the_same_code_is_kept_when_it_follows_other_lines(self):
        for name, text in CODE.items():
            with self.subTest(name):
                around = "intro: first line\n" + text + "outro: last line\n"
                self.assertEqual(mask.mask_text(around)[0], around)

    def test_the_same_code_is_kept_under_an_indent(self):
        for name, text in CODE.items():
            with self.subTest(name):
                indented = "".join("    " + line for line in text.splitlines(True))
                self.assertEqual(mask.mask_text(indented)[0], indented)


YAML = {
    "a plain key": ("api_keys:\n  openai: value-of-the-openai-child\nnext: value\n", ("value-of-the-openai-child",)),
    "an indented key": ("config:\n  secrets:\n    openai: value-of-the-indented-child\nnext: value\n", ("value-of-the-indented-child",)),
    "a key in a list item": ("- credentials:\n    user: someone\n    pass: value-of-the-listed-child\n- next: value\n", ("value-of-the-listed-child",)),
    "a quoted key": ("\"api_keys\":\n  openai: value-of-the-quoted-key-child\nnext: value\n", ("value-of-the-quoted-key-child",)),
    "a single quoted key": ("'secrets':\n  openai: value-of-the-single-quoted-child\nnext: value\n", ("value-of-the-single-quoted-child",)),
    "a dotted key": ("app.secrets:\n  openai: value-of-the-dotted-key-child\nnext: value\n", ("value-of-the-dotted-key-child",)),
    "a key with hyphens": ("api-keys:\n  openai: value-of-the-hyphen-key-child\nnext: value\n", ("value-of-the-hyphen-key-child",)),
    "an upper case key": ("AWS_SECRET_ACCESS_KEYS:\n  prod: value-of-the-upper-key-child\nnext: value\n", ("value-of-the-upper-key-child",)),
    "a comment after the key": ("secrets:  # keep private\n  openai: value-of-the-commented-key-child\nnext: value\n", ("value-of-the-commented-key-child",)),
    "blanks after the key": ("secrets:   \n  openai: value-of-the-blank-key-child\nnext: value\n", ("value-of-the-blank-key-child",)),
    "carriage returns": ("secrets:\r\n  openai: value-of-the-crlf-child\r\nnext: value\r\n", ("value-of-the-crlf-child",)),
    "a tab indent": ("secrets:\n\topenai: value-of-the-tab-child\nnext: value\n", ("value-of-the-tab-child",)),
    "a child key with a space": ("passwords:\n  admin account: value-of-the-spaced-child\nnext: value\n", ("value-of-the-spaced-child",)),
    "a child key with dots": ("secrets:\n  db.prod.pass: value-of-the-dotted-child\nnext: value\n", ("value-of-the-dotted-child",)),
    "a nested map": ("credentials:\n  prod:\n    user: someone\n    pass: value-of-the-nested-child\nnext: value\n", ("value-of-the-nested-child",)),
    "a quoted child key": ("secrets:\n  \"prod\": \"value-of-the-quoted-child\"\nnext: value\n", ("value-of-the-quoted-child",)),
    "a plain scalar that goes on": ("secrets:\n  openai: first part of the value\n    and its second part: the rest of the value\nnext: value\n", ("first part of the value", "the rest of the value")),
    "a block scalar child": ("secrets:\n  key: |\n    block-line-one-of-child\n    block-line-two: of the child\nnext: value\n", ("block-line-one-of-child", "of the child")),
}


class YamlIsMasked(unittest.TestCase):
    def test_every_child_value_of_a_real_block_map_is_masked(self):
        for name, (text, secrets) in YAML.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in secrets:
                    self.assertNotIn(secret, masked)
                self.assertIn("next: value", masked, "the line after the map is not part of it")
                self.assertGreater(counts.get("secret_list", 0), 0)

    def test_masking_a_real_block_map_is_idempotent(self):
        for name, (text, _) in YAML.items():
            with self.subTest(name):
                masked, _ = mask.mask_text(text)
                self.assertEqual(mask.mask_text(masked)[0], masked)

    def test_the_keys_of_a_real_block_map_stay(self):
        masked, _ = mask.mask_text("config:\n  secrets:\n    openai: value-of-the-indented-child\n  other: value\n")
        self.assertIn("  secrets:\n", masked)
        self.assertIn("    openai: ", masked)
        self.assertIn("  other: value", masked)


class CodeBesideYaml(unittest.TestCase):
    def test_code_after_a_real_block_map_is_kept_and_the_map_is_masked(self):
        text = "secrets:\n  openai: value-of-the-openai-child\n\nif not token:\n    log.warning(\"no token: please sign in again\")\n"
        masked, _ = mask.mask_text(text)
        self.assertNotIn("value-of-the-openai-child", masked)
        self.assertIn('    log.warning("no token: please sign in again")\n', masked)

    def test_code_before_a_real_block_map_is_kept_and_the_map_is_masked(self):
        text = "if not token:\n    log.warning(\"no token: please sign in again\")\nsecrets:\n  openai: value-of-the-openai-child\n"
        masked, _ = mask.mask_text(text)
        self.assertNotIn("value-of-the-openai-child", masked)
        self.assertIn('    log.warning("no token: please sign in again")\n', masked)


def random_looking(seed: int) -> str:
    random.seed(seed)
    return f"zq{random.randrange(10 ** 9):09d}x"


class AmbiguousLinesAreKeys(unittest.TestCase):
    """Only positive evidence of code keeps a map from being read as a credential map: a heading of words, a key with a colon in it or a bracket after a word is a key, and its children are masked."""

    HEADINGS = ("My passwords:", "prod secrets:", "aws:secrets:", "Gmail (work) passwords:", "env=prod secrets:", "For work credentials:", "- the shared passwords:", "The first token:")

    def test_the_children_under_such_a_line_are_masked(self):
        for heading in self.HEADINGS:
            with self.subTest(heading):
                indent = "    " if heading.startswith("-") else "  "
                masked, _ = mask.mask_text(f"{heading}\n{indent}Gmail: value-of-the-gmail-note\nnext: value\n")
                self.assertNotIn("value-of-the-gmail-note", masked)
                self.assertIn(f"{indent}Gmail: ", masked)
                self.assertIn("next: value", masked)

    def test_a_capitalised_keyword_that_starts_a_sentence_is_not_code(self):
        masked, _ = mask.mask_text("If you need the passwords:\n  Gmail: value-of-the-gmail-note\nnext: value\n")
        self.assertNotIn("value-of-the-gmail-note", masked)

    def test_a_random_looking_value_in_code_under_a_condition_is_masked_and_the_words_around_it_are_kept(self):
        secret = random_looking(99)
        text = f'if not token:\n    log.warning("no token: please sign in again")\n    fallback: {secret}\n'
        masked, _ = mask.mask_text(text)
        self.assertNotIn(secret, masked)
        self.assertIn('log.warning("no token: please sign in again")', masked)

    def test_a_map_under_a_key_inside_a_code_region_is_read_at_its_own_tier(self):
        text = 'if not token:\n    log.warning("no token: please sign in again")\n    secrets:\n      Gmail: value-of-the-nested-note\nnext: value\n'
        masked, _ = mask.mask_text(text)
        self.assertNotIn("value-of-the-nested-note", masked)
        self.assertIn('log.warning("no token: please sign in again")', masked)
        self.assertIn("next: value", masked)

    def test_a_one_word_line_that_is_a_key_opens_a_map_even_when_prose_follows(self):
        # The accepted display loss: output under a line like `Passwords:` is read as the entries of its map.
        masked, _ = mask.mask_text("Passwords:\n  INFO installer ready\n  INFO for a robust install, try: value-of-the-hint\nnext: value\n")
        self.assertNotIn("value-of-the-hint", masked)

    def test_a_line_under_a_real_map_is_an_entry_whatever_punctuation_its_key_holds(self):
        for line, secret in (("  Gmail (work): value-of-the-gmail-note", "value-of-the-gmail-note"), ("  Bank, main: value-of-the-bank-note", "value-of-the-bank-note"), ("  site=prod: value-of-the-site-note", "value-of-the-site-note")):
            with self.subTest(line):
                masked, _ = mask.mask_text("passwords:\n" + line + "\nnext: value\n")
                self.assertNotIn(secret, masked)
                self.assertIn("next: value", masked)


if __name__ == "__main__":
    unittest.main()
