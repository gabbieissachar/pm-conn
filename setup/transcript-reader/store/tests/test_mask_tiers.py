"""Two tiers of credential names for a list or a map (the seventh review: Codex must-fix 3, Opus must-fix 1 and should-fix 1).

A STRONG name says its value is a credential list: the secret word ends it (`api_keys`, `credentials`, `refresh_tokens`), and every string in it that is not a placeholder or a
reference is masked. A WEAK name only holds a secret word somewhere (`tokens`, `design_tokens`, `token_endpoint_auth_methods_supported`, `API_KEYS_PROD`, `*_SECRETS_JSON`): a list or
a map under it is read leaf by leaf and only a string that is long and looks random is masked, so a result of the ACME `get_tokens` tool, an OAuth server's metadata and a list of
words stay whole, and a map of secrets under an unusual name is still found. The parsed-JSON path and the text path read names the same way (`mask._container_tier`).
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

ONE = "aaaabbbb1111"
TWO = "ccccdddd2222"
GONE = "[masked:secret]"


class Weak(unittest.TestCase):
    def test_a_design_token_result_stays_whole_as_a_tool_result_and_as_text(self):
        document = {"category": "color", "tokens": {"acme-color-brand-500": {"value": "#2f855a", "type": "color"}, "acme-space-4": {"value": "16px"},
                                                     "acme-font-body": {"value": "Inter, sans-serif"}, "acme-radius": {"value": "4 px"}}}
        text = json.dumps(document)
        out, counts, *_ = mask.safe_result(text, 8000)
        self.assertEqual((out, counts), (text, {}))
        self.assertEqual(mask.mask_result(text), (text, {}))
        self.assertEqual(mask.mask_json(document), (document, {}))
        as_text = 'tokens = {"acme-color-brand-500": {"value": "#2f855a", "type": "color"}, "acme-space-4": {"value": "16px"}}'
        self.assertEqual(mask.mask_text(as_text), (as_text, {}))
        yaml = "design_tokens:\n  - acme color brand\n  - '#2f855a'\n  - 16px\n"
        self.assertEqual(mask.mask_text(yaml), (yaml, {}))

    def test_a_long_random_string_under_a_weak_name_is_masked_and_its_neighbours_are_not(self):
        out, counts = mask.mask_json({"tokens": {"prod": ONE, "note": "words stay here", "size": "16px"}})
        self.assertEqual(out, {"tokens": {"prod": GONE, "note": "words stay here", "size": "16px"}})
        self.assertEqual(counts, {"secret": 1})
        out, counts = mask.mask_text('tokens = {"prod": "%s", "note": "words stay here"}' % ONE)
        self.assertEqual((out, counts), ('tokens = {"prod": "%s", "note": "words stay here"}' % GONE, {"secret_list": 1}))

    def test_the_names_the_review_found_mask_a_map_or_list_of_random_values(self):
        for name in ("api_keys_prod", "TOKENS_V2", "passwords_backup", "tokens_by_env", "CREDENTIALS_BY_ENV", "apiKeysProd", "SHARED_SECRETS_JSON", "design_tokens"):
            text = '%s = {"AU": "%s", "DE": "%s", "word": "plain words"}' % (name, ONE, TWO)
            out, counts = mask.mask_text(text)
            self.assertEqual(out, '%s = {"AU": "%s", "DE": "%s", "word": "plain words"}' % (name, GONE, GONE), name)
            self.assertEqual(counts, {"secret_list": 2}, name)
            as_json, found = mask.mask_json({name: {"AU": ONE, "DE": TWO, "word": "plain words"}})
            self.assertEqual(as_json, {name: {"AU": GONE, "DE": GONE, "word": "plain words"}}, name)
            self.assertEqual(found, {"secret": 2}, name)

    def test_a_yaml_list_under_a_weak_name_masks_only_what_looks_random(self):
        out, _ = mask.mask_text("api_keys_prod:\n  - %s\n  - plain item\n" % ONE)
        self.assertEqual(out, "api_keys_prod:\n  - %s\n  - plain item\n" % GONE)

    def test_oauth_server_metadata_stays_whole_as_a_document_and_as_text(self):
        document = {"issuer": "https://auth.example.org", "token_endpoint": "https://auth.example.org/token", "token_endpoint_auth_methods_supported":
                    ["client_secret_basic", "client_secret_post", "private_key_jwt", "tls_client_auth"], "grant_types_supported": ["authorization_code", "refresh_token"]}
        text = json.dumps(document)
        self.assertEqual(mask.mask_result(text), (text, {}))
        out, counts = mask.mask_text('token_endpoint_auth_methods_supported: ["client_secret_basic", "private_key_jwt"]')
        self.assertEqual(counts, {})

    def test_the_names_of_a_count_a_cursor_and_a_list_of_names_are_no_names_at_all(self):
        for name in ("input_tokens", "pageToken", "token_names", "cookie_path", "max_tokens", "token_fields"):
            self.assertIsNone(mask._container_tier(name), name)
            self.assertEqual(mask.mask_json({name: [ONE]})[0], {name: [ONE]}, name)

    def test_an_upper_snake_name_with_a_digit_in_a_weak_list_is_a_name(self):
        text = 'TOKENS_V2 = ["AWS_REGION_2", "DB_HOST_V2", "%s"]' % ONE
        self.assertEqual(mask.mask_text(text)[0], 'TOKENS_V2 = ["AWS_REGION_2", "DB_HOST_V2", "%s"]' % GONE)

    def test_a_string_that_only_looks_like_an_upper_snake_name_is_still_masked_under_a_weak_name(self):
        """The security review: a run of letters and digits inside a part is not a name."""
        for value in ("ABCD_1A2B3C4D5E6F_7G8H9I0J1K2L", "TOKEN_A1B2C3D4E5F6", "ABCDEFGHIJKL_X9Z8Y7W6V5U4"):
            self.assertEqual(mask.mask_text('TOKENS_V2 = ["%s"]' % value)[0], 'TOKENS_V2 = ["%s"]' % GONE, value)

    def test_a_package_locks_integrity_string_is_a_hash_of_a_file_and_not_a_credential(self):
        text = '"@csstools/css-tokenizer": ["sha512-AbCdEf0123456789", "x y z"]'
        self.assertEqual(mask.mask_text(text), (text, {}))


class Strong(unittest.TestCase):
    def test_a_name_the_secret_word_ends_masks_every_string_that_is_not_a_placeholder(self):
        for name in ("api_keys", "credentials", "refresh_tokens", "access_tokens", "api_tokens", "authTokens", "id_tokens", "secrets", "passwords", "pass"):
            self.assertEqual(mask._container_tier(name), "strong", name)
            out, counts = mask.mask_json({name: ["short", ONE]})
            self.assertEqual(out, {name: GONE}, name)
        out, counts = mask.mask_text('api_keys = ["plain words", "%s"]' % ONE)
        self.assertEqual(out, 'api_keys = ["%s", "%s"]' % (GONE, GONE))

    def test_the_names_a_plural_tokens_makes_weak(self):
        for name in ("tokens", "design_tokens", "theme.tokens", "acme_tokens", "color-tokens"):
            self.assertEqual(mask._container_tier(name), "weak", name)
        for name in ("api_tokens", "access_tokens", "refresh_tokens", "authTokens", "bearer_tokens", "session_tokens", "client_tokens", "oauth_tokens", "id_tokens"):
            self.assertEqual(mask._container_tier(name), "strong", name)

    def test_a_name_with_no_secret_word_is_no_name(self):
        for name in ("steps", "items", "keys", "names", "", "settings"):
            self.assertIsNone(mask._container_tier(name), name)


if __name__ == "__main__":
    unittest.main()
