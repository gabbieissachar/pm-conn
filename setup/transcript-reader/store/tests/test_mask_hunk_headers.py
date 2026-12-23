"""A diff hunk header is read by what follows it, not as code (the sixteenth Opus review, R2).

`@@ -3,6 +3,7 @@ credentials:` is what `git diff` prints for a YAML secrets file: git puts the nearest top-level line into the header. Every hunk header counted as code, so the context lines under such a header
(`   staging: <value>`) were read at the weak tier and a short value stayed in clear. The `@@ -a,b +c,d @@` prefix is now read apart and the text after it is read as any line is: a key (`credentials:`)
opens a map of credentials, and code (`class Credentials:`, `def load(token):`, `if not token:`) is still code. Only the context lines before the first added or removed line are in the map. Every text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

SECRETS = ("value-of-the-staging-child", "value-of-the-prod-child", "value-of-the-admin-child", "value-of-the-pass-child", "value-of-the-crlf-child")
MASKED = {
    "a key": "@@ -3,6 +3,7 @@ credentials:\n   staging: value-of-the-staging-child\n   prod: value-of-the-prod-child\n+  new: added-line\n",
    "passwords": "@@ -1,4 +1,5 @@ passwords:\n   admin: value-of-the-admin-child\n   other: kept-words\n+  more: added-line\n",
    "a nested key": "@@ -5,6 +5,7 @@ secrets:\n   pass: value-of-the-pass-child\n+  new: added-line\n",
    "carriage returns": "@@ -3,6 +3,7 @@ credentials:\r\n   staging: value-of-the-crlf-child\r\n+  new: added-line\r\n",
    "a log of a dotfile": "commit 0123abc\n\n@@ -1,3 +1,4 @@ passwords:\n   admin: value-of-the-admin-child\n-  old: removed-line\n",
    "a combined diff": "@@@ -3,6 -3,6 +3,7 @@@ credentials:\n   staging: value-of-the-staging-child\n",
    "a header with one line number": "@@ -3 +3 @@ credentials:\n   staging: value-of-the-staging-child\n",
    "a prose context": "@@ -3,6 +3,7 @@ Keep these credentials:\n   staging: value-of-the-staging-child\n",
    "a diff with a leading indent": "  @@ -3,6 +3,7 @@ credentials:\n     staging: value-of-the-staging-child\n",
}
KEPT = {
    "a class": '@@ -3,6 +3,7 @@ class Credentials:\n     user: str\n     note: str = "kept in the vault"\n+    more: int = 1\n',
    "a call": '@@ -3,6 +3,7 @@ def load(token):\n     status: str = "opened for reading"\n     other: str = "x"\n',
    "a keyword": '@@ -3,6 +3,7 @@ if not token:\n     log.warning("no token: sign in again")\n     return {"status": "anonymous request"}\n',
    "a method": '@@ -3,6 +3,7 @@ if user.has_secret():\n     detail: str = "the user has one"\n',
    "a comparison": '@@ -3,6 +3,7 @@ if token == "":\n     reason: str = "the token is empty"\n',
    "a header of a diff of code": '@@ -35,6 +35,14 @@ for secret in secrets:\n     print(f"rotating: {secret.name}")\n',
    "a header with no context": "@@ -3,6 +3,7 @@\n   staging: kept-words\n",
    "a header that names no credential": "@@ -3,6 +3,7 @@ settings:\n   mode: fast\n   retries: three\n",
}


class Hunks(unittest.TestCase):
    def test_context_lines_under_a_header_that_names_a_credential_key_are_masked(self):
        for name, text in MASKED.items():
            with self.subTest(name):
                masked, counts = mask.mask_text(text)
                for secret in SECRETS:
                    self.assertNotIn(secret, masked)
                self.assertGreaterEqual(counts.get("secret_list", 0), 1)
                self.assertIn("added-line" if "added-line" in text else "@@", masked)
                self.assertEqual(mask.mask_text(masked)[0], masked, "masking is idempotent")

    def test_the_added_and_removed_lines_and_the_keys_stay(self):
        masked, _ = mask.mask_text(MASKED["a key"])
        self.assertEqual(masked, "@@ -3,6 +3,7 @@ credentials:\n   staging: [masked:secret]\n   prod: [masked:secret]\n+  new: added-line\n")

    def test_code_in_a_header_is_still_code(self):
        for name, text in KEPT.items():
            with self.subTest(name):
                self.assertEqual(mask.mask_text(text)[0], text)

    def test_the_header_is_read_the_same_after_other_lines_and_under_an_indent(self):
        for name, text in KEPT.items():
            with self.subTest(name):
                around = "diff --git a/f b/f\n--- a/f\n+++ b/f\n" + text + "\\ No newline at end of file\n"
                self.assertEqual(mask.mask_text(around)[0], around)
        for name, text in MASKED.items():
            with self.subTest(name):
                around = "diff --git a/f b/f\n--- a/f\n+++ b/f\n" + text
                for secret in SECRETS:
                    self.assertNotIn(secret, mask.mask_text(around)[0])

    def test_a_line_that_only_looks_like_a_header_is_read_as_any_line(self):
        for text in ("@@ not a header @@ credentials:\n   staging: value-of-the-staging-child\n", "@@ credentials:\n   staging: value-of-the-staging-child\n"):
            with self.subTest(text=text):
                self.assertNotIn("value-of-the-staging-child", mask.mask_text(text)[0])

    def test_the_header_pattern(self):
        for header in ("@@ -3,6 +3,7 @@", "@@ -1 +1 @@", "@@@ -1,2 -1,2 +1,3 @@@", "  @@ -10,0 +11,2 @@"):
            with self.subTest(header=header):
                self.assertIsNotNone(mask.HUNK_HEADER.match(header))
        for header in ("@@ credentials", "@@ -x +y @@", "@@@@", "@@ -3,6 @@"):
            with self.subTest(header=header):
                self.assertIsNone(mask.HUNK_HEADER.match(header))


if __name__ == "__main__":
    unittest.main()
