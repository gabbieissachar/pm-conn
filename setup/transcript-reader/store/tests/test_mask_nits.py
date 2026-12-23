"""The seventh Opus review's nits on the masking rules: a `"pass"` key in plain text, the text after a list that never closed, a map of credential references, and a template string.
Every value is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

SECRET = "abc12345secretvalue"
GONE = "[masked:secret]"


class PassKey(unittest.TestCase):
    def test_a_quoted_pass_key_is_masked_in_plain_text_after_headers_in_ndjson_and_after_a_name(self):
        for text, expected in (('HTTP/1.1 200 OK\n\n{"user": "x", "pass": "%s"}' % SECRET, 'HTTP/1.1 200 OK\n\n{"user": "x", "pass": "%s"}' % GONE),
                               ('{"user":"x","pass":"%s"}\n{"user":"y","pass":"%s"}' % (SECRET, "second9word"), '{"user":"x","pass":"%s"}\n{"user":"y","pass":"%s"}' % (GONE, GONE)),
                               ('auth: {"pass": "short9"}', 'auth: {"pass": "%s"}' % GONE), ("auth = {'pass': '%s'}" % SECRET, "auth = {'pass': '%s'}" % GONE)):
            with self.subTest(text=text):
                out, counts = mask.mask_text(text)
                self.assertEqual(out, expected)
                self.assertEqual(mask.mask_text(out), (out, {}))   # idempotent

    def test_a_pass_in_prose_a_longer_name_a_placeholder_and_a_number_are_not_masked(self):
        for text in ('the pass: "ok" bypass passed', '{"passed": "yes it passed", "bypass": "x y z"}', '{"pass": "your_password_here"}', '{"pass": 12345678}', '{"pass": "[masked:secret]"}',
                     'pass: the build, then ship'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)


class TailOfAnUnclosedList(unittest.TestCase):
    def test_a_date_a_version_and_a_uuid_are_not_secrets_in_the_text_after_one(self):
        text = ('API_KEYS = [\n"x"\nlater: "2026-12-04T10:11:12Z" "2026-12-04" "v1.2.3" "1.2.3-rc.1" "5e5510a1-0000-4000-8000-0000000000aa" "%s"\n' % SECRET)
        out, counts = mask.mask_text(text)
        for kept in ("2026-12-04T10:11:12Z", '"2026-12-04"', '"v1.2.3"', "1.2.3-rc.1", "5e5510a1-0000-4000-8000-0000000000aa"):
            self.assertIn(kept, out)
        self.assertNotIn(SECRET, out)
        self.assertEqual(counts, {"secret_list": 1})

    def test_a_hexadecimal_string_after_one_is_still_masked_it_is_as_often_a_key_as_a_hash(self):
        """The security review: a bare hex digest is not exempt (a 32-character one is an API key shape), and a version cannot carry an arbitrary suffix."""
        for shape in ("0123456789abcdef0123456789abcdef", "0123456789abcdef0123456789abcdef01234567", "1.2.3-aaaabbbbccccdddd1111"):
            out, counts = mask.mask_text('API_KEYS = [\n"x"\nlater: "%s"\n' % shape)
            self.assertNotIn(shape, out)
            self.assertEqual(counts, {"secret_list": 1}, shape)

    def test_the_same_shapes_inside_a_strong_list_are_still_masked(self):
        out, counts = mask.mask_text('API_KEYS = ["5e5510a1-0000-4000-8000-0000000000aa", "0123456789abcdef0123456789abcdef01234567"]')
        self.assertEqual(out, 'API_KEYS = ["%s", "%s"]' % (GONE, GONE))

    def test_a_hex_secret_under_a_weak_name_is_still_masked(self):
        out, _ = mask.mask_text('API_KEYS_PROD = {"AU": "0123456789abcdef0123456789abcdef"}')
        self.assertEqual(out, 'API_KEYS_PROD = {"AU": "%s"}' % GONE)


class CredentialReferences(unittest.TestCase):
    def test_the_id_and_the_name_of_a_credential_reference_stay(self):
        text = 'credentials: {"n8nApi": {"id": "AbC123xyz9", "name": "Basic Auth"}, "slackApi": {"id": "Qw4Er5Ty6", "name": "Slack account 2"}}'
        self.assertEqual(mask.mask_text(text), (text, {}))
        document = '{"credentials": {"n8nApi": {"id": "AbC123xyz9", "name": "Basic Auth"}}}'
        self.assertEqual(mask.mask_text(document), (document, {}))

    def test_a_secret_beside_them_is_masked(self):
        out, counts = mask.mask_text('credentials = {"slackApi": {"name": "x", "id": "y1"}, "password": "correct-horse-1"}')
        self.assertEqual(out, 'credentials = {"slackApi": {"name": "x", "id": "y1"}, "password": "%s"}' % GONE)
        self.assertEqual(counts, {"secret_list": 1})
        out, counts = mask.mask_text('credentials = {"name": "x", "id": "y1", "password": "correct-horse-1"}')   # directly under `credentials` they are values (the tenth Opus review, nit 3)
        self.assertEqual(out, 'credentials = {"name": "%s", "id": "%s", "password": "%s"}' % (GONE, GONE, GONE))


class TemplateStrings(unittest.TestCase):
    def test_the_backticks_of_a_template_string_in_a_list_stay(self):
        out, counts = mask.mask_text("const API_KEYS = [`%s`, `%s`];" % (SECRET, "second-secret-456"))
        self.assertEqual(out, "const API_KEYS = [`%s`, `%s`];" % (GONE, GONE))
        self.assertEqual(counts, {"secret_list": 2})


if __name__ == "__main__":
    unittest.main()
