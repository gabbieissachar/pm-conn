"""Three rules of the list masking, tuned on what the live store holds (the Opus review of round 9: should-fix 1 and 2, nit 3).

S1. A line of prose before a key made the whole YAML list under it prose, so "The staging passwords:" followed by two bullets of secrets was left in clear. Round 9 let the bullets
decide (a bullet of plain words, "keep it long", was a rule; a single token was masked); the twelfth Codex review closed the exemption, because a passphrase can be a sentence and no test of
its words tells it from a rule: every bullet under a credential name is a value, whatever heading stands over it.

S2. A list of key names (`SESSION_KEYS = ("session.id", "conversation.id", "conversation_id", "thread.id")`, the store's own tuple, quoted in 26 texts) and a list of the names of files
that hold credentials (`[".env", "id_rsa", "credentials.json", "server.pem"]`) were masked as if they were secrets: about 200 permanent masks on a copy of the live store. Under a name
that ends in `keys` a dotted identifier, or an `_` one that ends in `id`, `name` and the like, is a name; and a file name of the kinds such files have is a name wherever it stands. A
passphrase of lower-case words (`plain_words_in_a_row`, `correct-horse-battery`) is still masked.

N3. In a parsed document only the `id` and the `name` of a typed reference one level below `credentials` (`{"httpBasicAuth": {"id": ..., "name": ...}}`) are kept; a `name` directly
under `credentials` is a value, as it was.
Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

GONE = "[masked:secret]"
FILES = [".env", ".env.production", "id_rsa", "credentials.json", "server.pem", "tls.key", ".npmrc", ".pgpass"]
IDS = ["session.id", "conversation.id", "conversation_id", "thread.id"]


class HeadingsOfPassword(unittest.TestCase):
    def test_a_list_of_tokens_under_a_heading_of_a_few_words_is_masked(self):
        for heading in ("The staging passwords:", "Staging DB passwords:", "Old admin passwords:", "The production api_keys:"):
            text = heading + "\n  - hunter2xyz\n  - corrB4tt3ry\n"
            out, counts = mask.mask_text(text)
            self.assertEqual(out, heading + "\n  - %s\n  - %s\n" % (GONE, GONE), heading)
            self.assertEqual(counts, {"secret_list": 2}, heading)

    def test_a_bullet_of_plain_words_is_a_value_too_under_a_heading_that_gives_instructions(self):
        for heading in ("Rules for the password:", "Notes on the admin passwords:", "Guidelines for the api_keys:"):
            text = heading + "\n  - keep them long\n  - hunter2xyz\n  - never reuse them\n"
            self.assertEqual(mask.mask_text(text)[0], heading + "\n  - %s\n  - %s\n  - %s\n" % (GONE, GONE, GONE), heading)
        quoted = 'Rules for the passwords:\n  - "keep them long"\n  - "hunter2xyz"\n'
        self.assertEqual(mask.mask_text(quoted)[0], 'Rules for the passwords:\n  - "%s"\n  - "%s"\n' % (GONE, GONE))

    def test_a_passphrase_of_plain_words_under_a_heading_that_only_names_the_thing_is_a_value(self):
        """The tenth review, must-fix 5: the exemption for a bullet that reads as prose was given to any line of two words or more before the name, so "Staging server password:" followed by
        a passphrase of plain words ("correct horse battery staple") copied the passphrase. Only a heading that says what follows is instructions (rules, notes, what to do, do not)
        has the exemption."""
        for heading in ("The staging passwords:", "Staging server password:", "Admin login password:", "Our shared api_keys:", "The old production passwords:", "- Staging server password:"):
            text = heading + "\n  - correct horse battery staple\n  - keep them long\n"
            out, counts = mask.mask_text(text)
            self.assertNotIn("correct horse battery staple", out, heading)
            self.assertNotIn("keep them long", out, heading)
            self.assertEqual(counts, {"secret_list": 2}, heading)

    def test_no_heading_gives_a_list_under_a_credential_name_the_exemption(self):
        """The twelfth Codex review, must-fix 3: the words of a heading say nothing of what a bullet is (`the quick brown fox jumps over the lazy dog` is a passphrase as much as a sentence)."""
        for heading in ("Rules for the password:", "Notes on the token:", "Do not commit the secret:", "Best practices for the api_keys:", "How to handle the passwords:",
                        "- Remember the password:"):
            text = heading + "\n  - keep it long\n  - never reuse it\n"
            self.assertEqual(mask.mask_text(text), (heading + "\n  - %s\n  - %s\n" % (GONE, GONE), {"secret_list": 2}), heading)

    def test_a_passphrase_of_words_with_no_spaces_is_one_token_and_is_masked(self):
        out, counts = mask.mask_text("The staging passwords:\n  - correct-horse-battery\n")
        self.assertEqual(counts, {"secret_list": 1})


class KeyNamesAndFileNames(unittest.TestCase):
    def test_the_stores_own_tuple_of_session_key_names_is_left_whole_in_a_text_a_list_and_yaml(self):
        for text in ("SESSION_KEYS = (" + ", ".join(json.dumps(i) for i in IDS) + ")", "SESSION_KEYS = " + json.dumps(IDS), "session_keys: " + json.dumps(IDS),
                     "SESSION_KEYS:\n" + "".join("  - %s\n" % i for i in IDS)):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_passphrase_or_a_token_in_a_list_of_keys_is_still_masked_beside_the_names(self):
        out, counts = mask.mask_text('api_keys = ["session.id", "aaaabbbb1111", "plain_words_in_a_row", "correct-horse-battery", "correct_horse_battery"]')
        self.assertEqual(out, 'api_keys = ["session.id", "%s", "%s", "%s", "%s"]' % (GONE, GONE, GONE, GONE))
        self.assertEqual(counts, {"secret_list": 4})

    def test_a_list_of_the_names_of_credential_files_is_left_whole_under_every_credential_name(self):
        for name in ("credentials", "secrets", "api_keys", "private_keys", "CREDENTIALS"):
            text = "%s = %s" % (name, json.dumps(FILES))
            self.assertEqual(mask.mask_text(text), (text, {}), name)
        yaml = "secrets:\n" + "".join("  - %s\n" % f for f in FILES)
        self.assertEqual(mask.mask_text(yaml), (yaml, {}))

    def test_a_secret_beside_the_file_names_is_masked(self):
        out, counts = mask.mask_text('secrets = [".env", "id_rsa", "aaaabbbb1111"]')
        self.assertEqual((out, counts), ('secrets = [".env", "id_rsa", "%s"]' % GONE, {"secret_list": 1}))

    def test_what_is_a_file_name_and_what_is_not(self):
        for item in FILES + [".gitconfig", "id_ed25519", "id_ed25519.pub", "known_hosts", "keystore.jks", "settings.yaml", ".env.staging"]:
            self.assertIsNotNone(mask.FILE_NAME_ITEM.fullmatch(item), item)
        # the security review: a value must not pass for a file name by wearing a dot or an extension
        for item in ("aaaabbbb1111", "hunter2xyz", "correct-horse-battery", "AbCd3fGh1jKl", ".", "", "a.b/c", ".Xk9aBq7ZrT2vLm", "Pr0dS3cret.cfg", ".env_Hunter2", ".ENV", "Server.PEM",
                     "server2.pem", ".hunter2", ".abcdefghijkl"):
            self.assertIsNone(mask.FILE_NAME_ITEM.fullmatch(item), item)

    def test_a_value_that_looks_like_a_file_name_under_a_key_is_still_masked(self):
        """The exemption is for the items of a list. The value of a key (a password, a key, a token) is a value whatever it looks like."""
        for text in ('secrets = {"password": ".env"}', 'credentials = {"value": "server.pem"}', 'api_keys = {"key": "tls.key"}', 'secrets = {"token": ".npmrc"}'):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, {"secret_list": 1}, text)
            self.assertIn(GONE, out, text)

    def test_a_value_dressed_as_a_file_name_is_masked_in_a_list(self):
        for item in (".Xk9aBq7ZrT2vLm", "Pr0dS3cret.cfg", "server2.pem"):
            self.assertEqual(mask.mask_text('secrets = ["%s"]' % item), ('secrets = ["%s"]' % GONE, {"secret_list": 1}), item)

    def test_what_is_a_key_identifier(self):
        for item in ("session.id", "conversation.id", "conversation_id", "thread.id", "user.email", "api_key", "secret_name", "key.name"):
            self.assertIsNotNone(mask.KEY_IDENTIFIER.fullmatch(item), item)
        # the security review: the name of a field ends in a word that names an identifier and has at most one word before it
        for item in ("plain_words_in_a_row", "correct-horse-battery", "correct_horse_battery", "session.id2", "a_b2", "aaaabbbb1111", "Session.Id", "abc.def.ghi", "hunter.xyz.pass",
                     "correct.horse.battery.id", "my_old_api_key", "correct_horse_battery_staple_name"):
            self.assertIsNone(mask.KEY_IDENTIFIER.fullmatch(item), item)


class ReferencesToCredentials(unittest.TestCase):
    def test_the_id_and_the_name_of_a_typed_reference_one_level_in_are_kept(self):
        document = {"credentials": {"httpBasicAuth": {"id": "7", "name": "Basic Auth"}, "slackApi": {"id": "9", "name": "Slack account"}}}
        self.assertEqual(mask.mask_json(document), (document, {}))

    def test_the_text_rules_count_the_depth_as_the_parsed_ones_do(self):
        """The Opus review, nit 3: `credentials = {"name": "<secret>"}` in text kept the value (the depth rule was only in the parsed path)."""
        for text in ('credentials = {"name": "hunter2plain"}', 'credentials = {"id": "hunter2plain"}', 'credentials = {"a": {"b": {"name": "hunter2plain"}}}', 'credentials = [{"name": "hunter2plain"}]',
                     'credentials = {\n  "name": "hunter2plain"\n}'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("hunter2plain", out, text)
            self.assertEqual(counts, {"secret_list": 1}, text)
        for text in ('credentials = {"httpBasicAuth": {"id": "7", "name": "Basic Auth"}, "slackApi": {"id": "9", "name": "Slack account"}}',
                     'credentials = {\n  "httpBasicAuth": {\n    "id": "7",\n    "name": "Basic Auth"\n  }\n}'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_the_depth_is_counted_in_one_pass_over_the_body(self):
        """The automated security review: the depth of each string was made from the text before it, so a long map of references cost time that grew with the square of its size."""
        import time
        references = ",\n".join('  "type%d": {"id": "%d", "name": "Account %d"}' % (n, n, n) for n in range(6000))
        text = 'credentials = {\n' + references + '\n}'
        started = time.perf_counter()
        self.assertEqual(mask.mask_text(text), (text, {}))
        self.assertLess(time.perf_counter() - started, 5.0)
        flat = 'credentials = {\n' + ",\n".join('  "name": "hunter2plain%d"' % n for n in range(300)) + '\n}'
        out, counts = mask.mask_text(flat)
        self.assertNotIn("hunter2plain", out)
        self.assertEqual(counts, {"secret_list": 300})

    def test_a_name_directly_under_credentials_or_a_level_further_in_is_a_value(self):
        for document in ({"credentials": {"name": "hunter2plain"}}, {"credentials": {"id": "hunter2plain"}}, {"credentials": {"a": {"b": {"name": "hunter2plain"}}}},
                         {"credentials": [{"name": "hunter2plain"}]}):
            out, counts = mask.mask_json(document)
            self.assertEqual(out, {"credentials": GONE}, document)
            self.assertEqual(counts, {"secret": 1}, document)

    def test_a_secret_beside_the_reference_masks_the_whole_value_as_before(self):
        out, counts = mask.mask_json({"credentials": {"httpBasicAuth": {"id": "7", "name": "Basic Auth", "password": "hunter2plain"}}})
        self.assertEqual(out, {"credentials": GONE})
        self.assertEqual(counts, {"secret": 1})


if __name__ == "__main__":
    unittest.main()
