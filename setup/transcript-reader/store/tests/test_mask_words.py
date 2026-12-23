"""Whole words in credential names, references to credentials in parsed objects, and paired fields (the eighth review, must-fix 3 and 5).

`grid_tokens` was read as a list of credentials because `grid` ends in `id`, one of the words that make a plural `tokens` a credential list (`id_tokens`, `api_tokens`): the rule
looked for the word anywhere in the name, so `fluid`, `hybrid`, `specific` (`ci`) and `robot` (`bot`) did the same, and a remask replaced a layout's whole `{"columns": "repeat(12,
1fr)"}` with one mark. A word counts only as a whole word of the name. A parsed credential field was also replaced whole when its strings were only the `id` and the `name` of a
reference to a credential, which the text rules read as references and keep (n8n: `"credentials": {"httpBasicAuth": {"id": ..., "name": "Basic Auth"}}`). And a list or a map in a
field that a pair names (`{"name": "API_KEYS_PROD", "value": {...}}`) is read by the name the pair gives it, not by the word `value`. Every value is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from base import StoreCase  # noqa: E402
from rstore import config, mask, remask  # noqa: E402

ONE = "aaaabbbb1111"
TWO = "ccccdddd2222"
GONE = "[masked:secret]"
NOW = 1796284800.0
GRID = {"columns": "repeat(12, 1fr)", "gutter": "16px", "breakpoints": "(min-width: 768px)"}


def jtext(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


class WholeWords(unittest.TestCase):
    def test_a_word_that_only_ends_in_one_of_the_credential_words_is_not_that_word(self):
        for name in ("grid_tokens", "fluid_tokens", "hybrid_tokens", "gridTokens", "fluidTokens", "specific_tokens", "robot_tokens", "pacific.tokens", "android_tokens", "avoid-tokens"):
            self.assertEqual(mask._container_tier(name), "weak", name)

    def test_a_whole_credential_word_still_makes_a_credential_list(self):
        for name in ("api_tokens", "access_tokens", "refresh_tokens", "authTokens", "githubTokens", "id_tokens", "idTokens", "GITHUB_TOKENS", "apitokens", "theme.id_tokens", "bot_tokens",
                     "ci_tokens", "userIdTokens", "slack-tokens", "AWS_TOKENS"):
            self.assertEqual(mask._container_tier(name), "strong", name)

    def test_the_distinctive_words_count_wherever_they_stand_and_in_any_case(self):
        """The security review of the first version of the rule: it matched a capitalized word after a lower-case letter, so an acronym (`userAPITokens`, `myGitHubTokens`) and a word
        joined to another (`slackbot_tokens`) stopped being credential lists. Only the three short words that end other words (`id`, `ci`, `bot`) need a whole word."""
        for name in ("userAPITokens", "myGitHubTokens", "slackbot_tokens", "SlackBotTokens", "myapitokens", "MY_GITHUB_TOKENS", "discordbot.tokens", "superuser_tokens", "my-slack-tokens"):
            self.assertEqual(mask._container_tier(name), "strong", name)

    def test_a_layout_under_such_a_name_is_kept_whole_as_a_parsed_object_and_as_text_and_as_a_tool_result(self):
        for name in ("grid_tokens", "fluid_tokens", "hybrid_tokens", "specific_tokens"):
            self.assertEqual(mask.mask_json({name: GRID}), ({name: GRID}, {}), name)
            as_text = "%s = %s" % (name, jtext(GRID))
            self.assertEqual(mask.mask_text(as_text), (as_text, {}), name)
            as_result = jtext({name: GRID})
            self.assertEqual(mask.mask_result(as_result), (as_result, {}), name)

    def test_a_random_looking_secret_under_such_a_name_is_still_found_beside_the_layout(self):
        out, counts = mask.mask_json({"grid_tokens": {**GRID, "prod": ONE}})
        self.assertEqual(out, {"grid_tokens": {**GRID, "prod": GONE}})
        self.assertEqual(counts, {"secret": 1})


class ReferencesToCredentials(unittest.TestCase):
    REFERENCE = {"credentials": {"httpBasicAuth": {"id": "k3Qx9", "name": "Basic Auth account"}, "slackApi": {"id": "m1Zp7", "name": "Slack"}}}

    def test_the_id_and_the_name_of_a_reference_are_kept_as_a_parsed_object_as_they_are_as_text(self):
        self.assertEqual(mask.mask_json(self.REFERENCE), (self.REFERENCE, {}))
        text = jtext(self.REFERENCE)
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_a_token_in_a_reference_is_still_found_by_the_rules_for_what_a_token_looks_like(self):
        """The exemption lifts only the rule that a credential field's name makes every string in it a secret: a string that is itself shaped like a token is masked as it is anywhere."""
        out, counts = mask.mask_json({"credentials": {"slack": {"id": "xoxb-1234567890-1234567890123-AbCdEfGhIjKlMnOpQrStUvWx", "name": "ghp_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"}}})
        self.assertEqual(out, {"credentials": {"slack": {"id": "[masked:token]", "name": "[masked:token]"}}})
        self.assertEqual(counts, {"token": 2})

    def test_a_secret_beside_them_is_found_and_the_whole_field_goes_as_it_always_did(self):
        mixed = {"credentials": {"httpBasicAuth": {"id": "k3Qx9", "name": "Basic Auth account", "password": ONE}}}
        out, counts = mask.mask_json(mixed)
        self.assertEqual(out, {"credentials": GONE})
        self.assertEqual(counts, {"secret": 1})

    def test_only_a_map_under_credentials_is_read_so_and_only_the_id_and_the_name(self):
        for text in ({"credentials": [{"id": "k3Qx9", "name": "Basic Auth account"}]},   # a list: the text rules read it as credentials too
                     {"api_keys": {"slack": {"id": "k3Qx9", "name": "Slack"}}},   # not a map of references: the id of an API key is a key
                     {"credentials": {"slack": {"token": ONE}}}):
            out, counts = mask.mask_json(text)
            self.assertNotEqual(out, text)
            self.assertTrue(counts)

    def test_the_parsed_object_and_the_text_agree_on_whether_each_case_holds_a_secret(self):
        """(A parsed field that holds a secret goes whole and the text is masked string by string: they agree on what is a secret, not on how much goes with it.)"""
        for document in (self.REFERENCE, {"credentials": [{"id": "k3Qx9", "name": "Slack"}]}, {"api_keys": {"slack": {"id": "k3Qx9", "name": "Slack"}}},
                         {"credentials": {"slack": {"id": "k3Qx9", "name": "Slack", "note": "x"}}}):
            parsed, _ = mask.mask_json(document)
            text, _ = mask.mask_text(jtext(document))
            self.assertEqual(parsed != document, json.loads(text) != document, jtext(document))


class PairedFields(unittest.TestCase):
    def test_a_map_in_the_value_of_a_pair_is_read_by_the_name_the_pair_gives_it(self):
        out, counts = mask.mask_json({"name": "API_KEYS_PROD", "value": {"AU": ONE, "DE": TWO, "word": "plain words"}})
        self.assertEqual(out, {"name": "API_KEYS_PROD", "value": {"AU": GONE, "DE": GONE, "word": "plain words"}})
        self.assertEqual(counts, {"secret": 2})

    def test_and_so_is_a_list_and_a_pair_in_any_case(self):
        out, _ = mask.mask_json({"Key": "SHARED_SECRETS_JSON", "Value": [ONE, "plain words"]})
        self.assertEqual(out, {"Key": "SHARED_SECRETS_JSON", "Value": [GONE, "plain words"]})
        out, _ = mask.mask_json({"ParameterName": "API_KEYS_PROD", "ParameterValue": {"AU": ONE}})
        self.assertEqual(out, {"ParameterName": "API_KEYS_PROD", "ParameterValue": {"AU": GONE}})

    def test_a_strong_name_replaces_the_whole_value_and_a_name_that_is_not_one_changes_nothing(self):
        out, counts = mask.mask_json({"name": "refresh_tokens", "value": {"AU": "plain", "DE": "words"}})
        self.assertEqual((out, counts), ({"name": "refresh_tokens", "value": GONE}, {"secret": 2}))
        document = {"name": "design_tokens", "value": ["repeat(12, 1fr)", "16px"]}
        self.assertEqual(mask.mask_json(document), (document, {}))
        document = {"name": "grid_tokens", "value": GRID}
        self.assertEqual(mask.mask_json(document), (document, {}))

    def test_a_nested_object_keeps_the_name_it_was_given_for_everything_below_it(self):
        out, _ = mask.mask_json({"env": [{"name": "API_KEYS_PROD", "value": {"nested": {"AU": ONE, "word": "plain words"}}}]})
        self.assertEqual(out, {"env": [{"name": "API_KEYS_PROD", "value": {"nested": {"AU": GONE, "word": "plain words"}}}]})


class InAStore(StoreCase):
    """The remask command's own path: a stored row is masked again with the current rules, and a layout under a name that ends in `id` comes through unchanged."""

    def test_a_remask_leaves_the_layout_and_the_reference_and_finds_the_secret_beside_them(self):
        where = config.paths(self.root)
        reference = {"credentials": {"httpBasicAuth": {"id": "k3Qx9", "name": "Basic Auth account"}}}
        self.conn.execute("INSERT INTO hook_events(session_id, event, at, received_at, tool_use_id, payload, masked, ekey) VALUES ('s1', 'PreToolUse', 1.0, ?, 't1', ?, '{}', 'k1')",
                          (NOW, jtext({"tool_input": jtext({"grid_tokens": GRID, **reference, "prod": ONE, "env": [{"name": "API_KEYS_PROD", "value": {"AU": TWO}}]})})))
        report = remask.run(self.conn, where, tables=("hook_events",), dry_run=False, now=NOW)
        self.assertEqual(report["tables"]["hook_events"]["changed"], 1)
        stored = json.loads(json.loads(self.one("SELECT payload FROM hook_events"))["tool_input"])
        self.assertEqual(stored["grid_tokens"], GRID)
        self.assertEqual(stored["credentials"], reference["credentials"])
        self.assertEqual(stored["env"], [{"name": "API_KEYS_PROD", "value": {"AU": GONE}}])
        self.assertEqual(stored["prod"], ONE)   # a bare key that no rule names: not a secret to a name rule, and left alone as it always was
        self.assertEqual(remask.run(self.conn, where, tables=("hook_events",), dry_run=False, now=NOW)["tables"]["hook_events"]["changed"], 0)


if __name__ == "__main__":
    unittest.main()
