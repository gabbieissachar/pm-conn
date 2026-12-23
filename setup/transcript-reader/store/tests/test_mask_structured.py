"""Masking of structured data (rstore/mask.py), found by the independent review of the capture work: a credential field whose value is a list or a map keeps its
field name for the whole value, a tool result that is one JSON document is read as values (capture and remask), and a cookie policy setting is not a cookie.
Every value is made up and plain on purpose (letters and digits in a row, no real shape)."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase  # noqa: E402
from rstore import capture, config, mask, remask, toolio  # noqa: E402

VALUE = "aaaabbbb1111"
OTHER = "ccccdddd2222"
T0 = synth.T0
GONE = "[masked:secret]"


class CredentialFieldsHoldingContainers(unittest.TestCase):
    def test_a_list_under_a_credential_field_is_masked_whole(self):
        value, counts = mask.mask_json({"api_key": [VALUE, OTHER], "name": "kept"})
        self.assertEqual(value, {"api_key": GONE, "name": "kept"})
        self.assertEqual(counts, {"secret": 2})

    def test_a_map_under_a_credential_field_is_masked_whole_and_its_inner_names_do_not_matter(self):
        value, counts = mask.mask_json({"credentials": {"user": "alice", "pw": VALUE}, "other": {"user": "alice"}})
        self.assertEqual(value, {"credentials": GONE, "other": {"user": "alice"}})
        self.assertEqual(counts, {"secret": 2})

    def test_a_secret_deep_inside_a_list_of_maps_is_found_by_the_field_above_it(self):
        value, _ = mask.mask_json({"client_secret": [{"rows": [{"v": VALUE}]}]})
        self.assertEqual(value, {"client_secret": GONE})

    def test_a_credential_field_that_holds_only_counts_and_placeholders_keeps_them(self):
        original = {"token": [1, 2, 3], "token_counts": {"input": 5, "output": 7}, "password": ["", "your_password_here", None, True], "input_tokens": 12,
                    "max_tokens": 4096}
        value, counts = mask.mask_json(original)
        self.assertEqual(value, original)
        self.assertEqual(counts, {})

    def test_a_count_name_that_holds_text_is_not_made_a_credential_field(self):
        value, _ = mask.mask_json({"input_tokens": ["hello", "world"], "cache_read_input_tokens": {"kind": "x"}, "token_type": ["bearer"], "token_count": ["a"]})
        self.assertEqual(value, {"input_tokens": ["hello", "world"], "cache_read_input_tokens": {"kind": "x"}, "token_type": ["bearer"], "token_count": ["a"]})

    def test_a_plural_tokens_name_is_a_count_only_after_a_word_that_says_what_is_counted(self):
        """The sixth Opus review (S4): `COUNT_NAME` took any name ending in `tokens` for a count, so `{"api_tokens": [...]}`, `{"refresh_tokens": {...}}`, `refresh_tokens = [...]` and
        `tokens = {"prod": ...}` kept their values. The seventh Opus review (M1) took the bare `tokens` back out of the credential names: it holds an ACME `get_tokens` result as often
        as a credential, so it is a weak name (`test_mask_tiers.py`): a long random string under it is masked, the rest stays. A number is never masked."""
        for name in ("api_tokens", "refresh_tokens", "access_tokens", "id_tokens", "bot-tokens"):
            self.assertEqual(mask.mask_json({name: [VALUE, "x"]})[0], {name: GONE}, name)
            self.assertEqual(mask.mask_json({name: {"prod": VALUE}})[0], {name: GONE}, name)
            self.assertEqual(mask.mask_json({name: 12345678})[0], {name: 12345678}, name)
        self.assertEqual(mask.mask_json({"tokens": [VALUE, "x"]})[0], {"tokens": [GONE, "x"]})
        self.assertEqual(mask.mask_json({"tokens": {"prod": VALUE}})[0], {"tokens": {"prod": GONE}})
        self.assertEqual(mask.mask_json({"tokens": 12345678})[0], {"tokens": 12345678})
        for name in ("input_tokens", "output_tokens", "max_tokens", "total_tokens", "prompt_tokens", "completion_tokens", "cache_read_input_tokens", "cache_creation_input_tokens",
                     "reasoning_tokens", "cached_tokens", "audio_tokens", "accepted_prediction_tokens", "inputTokens", "maxTokens", "max_output_tokens"):
            self.assertEqual(mask.mask_json({name: [VALUE]})[0], {name: [VALUE]}, name)
        for text in ('api_tokens = ["%s"]' % VALUE, 'refresh_tokens: ["%s"]' % VALUE, 'tokens = {"prod": "%s"}' % VALUE, 'access_tokens=["%s"]' % VALUE):
            out, counts = mask.mask_text(text)
            self.assertNotIn(VALUE, out)
            self.assertEqual(sum(counts.values()), 1, text)
        self.assertEqual(mask.mask_text('max_tokens = ["%s"]' % VALUE), ('max_tokens = ["%s"]' % VALUE, {}))

    def test_a_session_cookie_name_asks_for_a_random_looking_value_in_a_list_too(self):
        self.assertEqual(mask.mask_json({"sessionid": [VALUE]})[0], {"sessionid": GONE})
        self.assertEqual(mask.mask_json({"sessionid": ["abc"]})[0], {"sessionid": ["abc"]})

    def test_a_second_pass_changes_nothing(self):
        once, _ = mask.mask_json({"api_key": [VALUE], "keep": [1]})
        twice, counts = mask.mask_json(once)
        self.assertEqual((twice, counts), (once, {}))

    def test_a_telemetry_attribute_that_is_an_array_is_masked_with_its_name(self):
        attrs, counts = mask.mask_attrs({"api_keys": [VALUE], "api_key": [VALUE, OTHER], "model": "m", "tool_result_sizes": [10, 20]})
        self.assertEqual(attrs, {"api_keys": GONE, "api_key": GONE, "model": "m", "tool_result_sizes": [10, 20]})
        self.assertEqual(counts, {"secret": 3})

    def test_a_tool_arguments_string_with_a_list_under_a_credential_field_is_masked_and_still_parses(self):
        text, counts = mask.mask_jsonish(json.dumps({"headers": {"x": 1}, "auth_key": [VALUE]}))
        self.assertEqual(json.loads(text), {"auth_key": GONE, "headers": {"x": 1}})
        self.assertEqual(counts, {"secret": 1})


class CookiePolicyIsNotACookie(unittest.TestCase):
    """A name that only CONTAINS cookie holds a setting (`cookieSameSite`, `cookieConsent`), in plain text and as a parsed key alike; a name that ends in cookie, or in
    cookie plus value, header, string or str, holds the cookie."""

    SETTINGS = {"cookieSameSite": "Lax", "cookieConsent": "accepted-all", "cookie_policy": "strict-origin", "cookieDomain": "example.test", "cookie_max_age": "86400"}
    COOKIES = {"cookie": VALUE, "Set-Cookie": VALUE, "cookie_header": VALUE, "cookieValue": VALUE, "SLACK_COOKIE": VALUE, "cookie_str": VALUE}

    def test_a_cookie_policy_setting_is_left_alone_as_a_parsed_key(self):
        out, counts = mask.mask_json(dict(self.SETTINGS))
        self.assertEqual((out, counts), (self.SETTINGS, {}))

    def test_the_same_names_are_left_alone_in_plain_text_and_in_json_text(self):
        text = "\n".join(f"{name}={value}" for name, value in self.SETTINGS.items())
        self.assertEqual(mask.mask_text(text), (text, {}))
        as_json = json.dumps(self.SETTINGS)
        self.assertEqual(mask.mask_jsonish(as_json)[1], {})
        self.assertEqual(json.loads(mask.mask_jsonish(as_json)[0]), self.SETTINGS)

    def test_a_cookie_is_masked_by_every_path(self):
        out, counts = mask.mask_json(dict(self.COOKIES))
        self.assertEqual(out, {name: GONE for name in self.COOKIES})
        self.assertEqual(counts, {"secret": len(self.COOKIES)})
        text, _ = mask.mask_text("\n".join(f"{name}: {VALUE}" for name in self.COOKIES))
        self.assertNotIn(VALUE, text)
        attrs, _ = mask.mask_attrs(dict(self.COOKIES))
        self.assertEqual(attrs, {name: GONE for name in self.COOKIES})

    def test_a_list_or_a_map_of_cookies_is_masked_whole_under_cookies_or_a_jar(self):
        value, counts = mask.mask_json({"cookies": ["a=" + VALUE, "b=" + OTHER], "cookieJar": {"session": VALUE}, "cookie_jar": [{"name": "s", "value": VALUE}],
                                        "cookiesEnabled": True})
        self.assertEqual(value, {"cookies": GONE, "cookieJar": GONE, "cookie_jar": GONE, "cookiesEnabled": True})
        self.assertEqual(counts, {"secret": 5})

    def test_a_name_and_a_value_in_two_fields_of_one_object_are_read_in_any_case_and_in_the_aws_shapes(self):
        """The fifth review (N4): SSM `get-parameter --with-decryption`, CloudFormation parameters and AWS tags name the field in capitals or call it Key/Value."""
        docs = [{"Name": "/prod/db/password", "Type": "SecureString", "Value": VALUE}, {"ParameterKey": "DbPassword", "ParameterValue": VALUE},
                {"Key": "api_key", "Value": VALUE}, {"key": "client_secret", "value": VALUE}, {"NAME": "SESSIONID", "VALUE": VALUE + "Xy9"}]
        for doc in docs:
            value, counts = mask.mask_json(doc)
            self.assertNotIn(VALUE, json.dumps(value), doc)
            self.assertEqual(counts, {"secret": 1}, doc)
        kept = [{"Name": "/prod/db/host", "Type": "String", "Value": "db.internal"}, {"ParameterKey": "Stage", "ParameterValue": "prod"}, {"Key": "team", "Value": "payments"}]
        for doc in kept:
            self.assertEqual(mask.mask_json(doc), (doc, {}), doc)
        listed, counts = mask.mask_json({"Parameters": [{"Name": "/a/token", "Value": VALUE}, {"Name": "/a/region", "Value": "eu"}]})
        self.assertEqual(listed, {"Parameters": [{"Name": "/a/token", "Value": GONE}, {"Name": "/a/region", "Value": "eu"}]})

    def test_keys_that_read_the_same_in_lower_case_cannot_hide_each_other(self):
        """The automated review: `{"name": "api_key", "Name": "region", "value": ...}` kept only the last of two case variants as the pair's name."""
        for doc in ({"name": "api_key", "Name": "region", "value": VALUE}, {"Name": "region", "name": "api_key", "value": VALUE},
                    {"Name": "region", "Value": VALUE, "name": "api_key"}, {"Key": "region", "key": "client_secret", "VALUE": VALUE},
                    {"Name": "region", "ParameterKey": "DbPassword", "Value": "eu", "ParameterValue": VALUE}):
            masked, counts = mask.mask_json(doc)
            self.assertNotIn(VALUE, json.dumps(masked), doc)

    def test_a_setting_that_only_ends_in_cookies_is_kept_and_a_cookie_string_under_it_is_not(self):
        """The fifth review (N3): `acceptCookies`, `thirdPartyCookies`, `sameSiteCookies` and `blockCookies` are settings; a name that is plainly the cookies is data."""
        settings = {"acceptCookies": "all", "thirdPartyCookies": "block", "sameSiteCookies": "Lax", "blockCookies": "true", "cookiesEnabled": "yes"}
        self.assertEqual(mask.mask_json(settings), (settings, {}))
        value, counts = mask.mask_json({"cookies": "a-session-token-value", "request_cookies": "x" + VALUE, "session.cookies": "y" + VALUE, "sessionCookies": "sid=" + VALUE,
                                        "acceptCookies": "sid=" + VALUE})
        self.assertEqual(value, {"cookies": GONE, "request_cookies": GONE, "session.cookies": GONE, "sessionCookies": GONE, "acceptCookies": GONE})
        self.assertEqual(counts, {"secret": 5})
        both, _ = mask.mask_json({"thirdPartyCookies": ["sid=" + VALUE]})   # a list or a map under it is masked as before
        self.assertEqual(both, {"thirdPartyCookies": GONE})
        # the automated review: only a single short word is a setting; JSON text, a jar line and a long or mixed string under such a name are still cookie data
        data = {"thirdPartyCookies": '{"sid": "%s"}' % VALUE, "blockCookies": "sid\t%s\tpath" % VALUE, "acceptCookies": VALUE, "sameSiteCookies": "aB3dE6gH9jK2mN5pQ8aB3dE6gH9jK2mN5pQ8"}
        masked, counts = mask.mask_json(data)
        self.assertEqual((masked, counts), ({k: GONE for k in data}, {"secret": 4}))

    def test_the_plural_and_the_jar_are_a_parsed_keys_cookies_only_plain_text_may_be_prose_or_code(self):
        out, _ = mask.mask_text('ROTATE_COOKIES = "https://accounts.example.test/RotateCookies"')
        self.assertEqual(out, 'ROTATE_COOKIES = "https://accounts.example.test/RotateCookies"')
        self.assertEqual(json.loads(mask.mask_jsonish(json.dumps({"cookies": [VALUE]}))[0]), {"cookies": GONE})

    def test_a_telemetry_attribute_set_keeps_the_settings_and_masks_the_cookies(self):
        attrs, counts = mask.mask_attrs({**self.SETTINGS, "cookie": VALUE})
        self.assertEqual(attrs, {**self.SETTINGS, "cookie": GONE})
        self.assertEqual(counts, {"secret": 1})


class EmailsInJsonText(unittest.TestCase):
    """A cut argument is stored as JSON text that no longer parses, and `remask` reads it with the text rules: `\\n@pytest.mark.parametrize` there is a newline and a decorator, not an
    address (the full-history store had 114 of them waiting to be masked), and an address after an escaped newline is still an address."""

    def test_a_decorator_after_an_escaped_newline_is_not_an_address(self):
        text = json.dumps({"content": "import pytest\n\n@pytest.mark.parametrize('a', [1])\n@pytest.fixture\ndef f(): pass"})
        self.assertIn("\\n@pytest.mark.parametrize", text)
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_an_address_after_an_escaped_newline_or_tab_is_masked_without_eating_the_escape(self):
        for escape in ("n", "t", "r"):
            text = '{"content": "line one\\%sowner@example.org wrote"}' % escape
            out, counts = mask.mask_text(text)
            self.assertEqual(out, '{"content": "line one\\%s[masked:email] wrote"}' % escape)
            self.assertEqual(counts, {"email": 1})

    def test_ordinary_addresses_are_still_masked_and_a_git_remote_is_not(self):
        for text in ("mail owner@example.org now", "owner.name+tag@sub.example.org", "(owner@example.org)", "to:owner@example.org", "a\\\\owner@example.org"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("owner", out.replace("a\\\\", ""), text)
            self.assertEqual(counts, {"email": 1}, text)
        self.assertEqual(mask.mask_text("git clone git@github.com:org/repo.git"), ("git clone git@github.com:org/repo.git", {}))


class ResultsThatAreJson(unittest.TestCase):
    def test_a_json_result_is_read_as_values(self):
        text = json.dumps({"ok": True, "api_key": [VALUE, OTHER], "count": 2}, indent=2)
        out, counts = mask.mask_result(text)
        self.assertEqual(json.loads(out), {"api_key": GONE, "count": 2, "ok": True})
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 2})

    def test_a_json_result_with_nothing_to_mask_keeps_the_layout_the_tool_printed(self):
        text = json.dumps({"b": 1, "a": [1, 2], "note": "hello"}, indent=4) + "\n"
        self.assertEqual(mask.mask_result(text), (text, {}))
        self.assertEqual(mask.safe_result(text, 8000)[0], text)

    def test_text_that_only_looks_like_json_takes_the_text_rules(self):
        text = '{"api_key": "%s", broken' % VALUE
        out, counts = mask.mask_result(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 1})

    def test_text_in_a_key_is_still_read_by_the_text_rules_when_the_values_hold_a_secret_too(self):
        text = json.dumps({"secret_key": VALUE, "owner@example.org": 1})
        out, counts = mask.mask_result(text)
        self.assertNotIn(VALUE, out)
        self.assertNotIn("owner@example.org", out)
        self.assertEqual(counts, {"secret": 1, "email": 1})

    def test_safe_result_masks_then_cuts_and_reports_the_original_length(self):
        text = json.dumps({"api_key": [VALUE], "rows": ["line %04d of some output" % i for i in range(400)]})
        stored, counts, original, cut = mask.safe_result(text, 2000)
        self.assertNotIn(VALUE, stored)
        self.assertEqual((counts.get("secret"), original, cut), (1, len(text), True))
        self.assertLessEqual(len(stored), 2000)

    def test_a_result_that_is_not_json_is_safe_text_exactly(self):
        text = "line one\napi_key=%s\n" % VALUE
        self.assertEqual(mask.safe_result(text, 8000), mask.safe_text(text, 8000))


class JsonStaysJson(StoreCase):
    """A result that is valid JSON and was not cut stays valid JSON (the fourth review): the text rules are never run over JSON text, where a header rule read
    `"authorization": null,` as a header and ate the punctuation. Secrets are found in the parsed document, in its keys as well as its values, and the document is
    written once."""

    CLEAN = ['{"authorization": null, "ok": true}', '{"cookieSession": true, "ok": 1}', '{"cookie": false, "x": "y"}', '{"headers": {"authorization": null}, "n": 1}',
             '[{"set-cookie": null}, {"cookie": true}]', '{"proxy-authorization":null,"a":1}']

    def test_a_valid_result_with_a_null_or_a_boolean_in_a_header_like_field_is_returned_as_printed(self):
        for text in self.CLEAN:
            self.assertEqual(mask.mask_result(text), (text, {}), text)
            stored, counts, original, cut = mask.safe_result(text, 8000)
            self.assertEqual((stored, counts, original, cut), (text, {}, len(text), False), text)

    def test_the_recorder_keeps_such_a_result_valid_and_uncut(self):
        recorder = toolio.Recorder(self.conn)
        for text in self.CLEAN:
            stored, original, cut, counts = recorder.cut(text)
            self.assertEqual((json.loads(stored), original, cut, counts), (json.loads(text), len(text), 0, {}), text)

    def test_a_result_with_a_secret_and_a_null_header_field_is_masked_once_and_still_parses(self):
        text = json.dumps({"authorization": None, "api_key": VALUE, "cookie": False, "n": 3})
        stored, counts, _, cut = mask.safe_result(text, 8000)
        self.assertEqual((json.loads(stored), counts, cut), ({"api_key": GONE, "authorization": None, "cookie": False, "n": 3}, {"secret": 1}, False))
        out, found = mask.mask_result(text)
        self.assertEqual((json.loads(out), found), (json.loads(stored), {"secret": 1}))

    def test_normal_ingest_stores_such_a_result_uncut_and_valid(self):
        results = {"call-1": '{"authorization": null, "ok": true}', "call-2": '{"cookieSession": true, "ok": 1}'}
        records = [synth.c_owner(), synth.c_user("go", T0)]
        for n, (call, text) in enumerate(results.items(), start=1):
            records += [synth.c_tool("Bash", {"command": "cat conf.json"}, T0 + n * 2, call), synth.c_result(call, text, T0 + n * 2 + 1)]
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), records)
        self.ing.scan()
        stored = {r["tool_use_id"]: r for r in self.rows("SELECT tool_use_id, result, result_cut FROM tool_io")}
        for call, text in results.items():
            self.assertEqual((stored[call]["result_cut"], json.loads(stored[call]["result"])), (0, json.loads(text)), call)

    def test_a_key_that_is_a_secret_is_masked_and_two_of_them_keep_both_values(self):
        doc = {"password=%s" % VALUE: 1, "api_key=%s" % OTHER: 2, "name": "kept"}
        value, counts = mask.mask_json(doc)
        self.assertEqual(sorted(value), ["api_key=%s" % GONE, "name", "password=%s" % GONE])
        self.assertEqual(sorted(value.values(), key=str), [1, 2, "kept"])
        self.assertEqual(counts, {"secret": 2})
        twin = {"password=%s" % VALUE: 1, "password=%s" % OTHER: 2}
        value, _ = mask.mask_json(twin)
        self.assertEqual(sorted(value), ["password=%s" % GONE, "password=%s#2" % GONE])
        self.assertEqual(sorted(value.values()), [1, 2])
        self.assertNotIn(VALUE, json.dumps(value) + json.dumps(mask.mask_result(json.dumps(twin))))

    def test_a_secret_key_in_a_result_is_masked_and_the_document_still_parses(self):
        text = json.dumps({"password=%s" % VALUE: None, "authorization": None})
        stored, counts, _, cut = mask.safe_result(text, 8000)
        self.assertEqual((json.loads(stored), counts, cut), ({"authorization": None, "password=%s" % GONE: None}, {"secret": 1}, False))

    def test_a_json_text_in_a_column_has_its_keys_masked_too(self):
        # the review of the stored copies: a typed column that holds JSON text is read as values, and a key in it can be a secret
        text = json.dumps({"note": 1, "password=%s" % VALUE: 2})
        counts: dict = {}
        stored = capture.clean_value(text, counts)
        self.assertEqual((json.loads(stored), counts), ({"note": 1, "password=%s" % GONE: 2}, {"secret": 1}))

    def test_an_attribute_whose_name_is_a_secret_is_masked_and_does_not_stop_the_event(self):
        out, counts = mask.mask_attrs({"password=%s" % VALUE: "x", "model": "m", "api_key=%s" % OTHER: '{"a": 1}'})
        self.assertEqual(sorted(out), ["api_key=%s" % GONE, "model", "password=%s" % GONE])
        self.assertNotIn(VALUE, json.dumps(out))
        self.assertNotIn(OTHER, json.dumps(out))
        self.assertGreaterEqual(counts["secret"], 2)

    def test_short_and_ordinary_keys_are_left_alone_and_a_repeated_key_is_not_read_twice(self):
        doc = {"command": "ls", "file_path": "/x", "run_in_background": False, "dangerouslyDisableSandbox": False}
        self.assertEqual(mask.mask_json(doc), (doc, {}))
        self.assertIn(("run_in_background", True), mask._SAFE_KEYS)   # a long key that masking left as it was is remembered
        self.assertNotIn(("command", True), mask._SAFE_KEYS)           # a short one is not even looked at
        self.assertEqual(mask.mask_json(doc), (doc, {}))

    def test_remask_leaves_a_stored_valid_json_result_byte_for_byte(self):
        text = '{"authorization": null, "ok": true}'
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', '{}', 2, ?, ?, '{}', 1.0)",
                          (text, len(text)))
        report = remask.run(self.conn, config.paths(self.root), tables=("tool_io",), dry_run=False)
        self.assertEqual((report["tables"]["tool_io"]["changed"], self.one("SELECT result FROM tool_io")), (0, text))


class LayoutIsKept(unittest.TestCase):
    """A finding in a JSON result (an email is enough) no longer flattens the document to one sorted line (the fifth review: 490 multi-line results of the full history): it is
    written in the indent, the separators and the key order the tool printed, with the whitespace around it, once."""

    DOC = {"zeta": 1, "alpha": {"mail": "owner@example.org", "list": [1, 2]}, "api_key": VALUE, "name": "kept"}

    def test_each_layout_comes_back_as_it_was_with_only_the_values_changed(self):
        expected = dict(self.DOC, alpha={"mail": "[masked:email]", "list": [1, 2]}, api_key=GONE)
        for kw in ({"indent": 2}, {"indent": 4}, {"indent": "\t"}, {"separators": (", ", ": ")}, {"separators": (",", ":")}):
            text = "\n" + json.dumps(self.DOC, **kw) + "\n"
            out, counts = mask.mask_result(text)
            self.assertEqual(out, "\n" + json.dumps(expected, **kw) + "\n", kw)
            self.assertEqual(counts, {"email": 1, "secret": 1})
            self.assertEqual(mask.mask_result(out), (out, {}))   # a second pass changes nothing
            stored, found, _, cut = mask.safe_result(text, 8000)
            self.assertEqual((stored, found, cut), (out, counts, False))

    def test_only_an_email_in_a_pretty_result_keeps_the_pretty_layout_and_the_key_order(self):
        text = json.dumps({"b": 1, "a": ["owner@example.org"]}, indent=2) + "\n"
        self.assertEqual(mask.mask_result(text), (json.dumps({"b": 1, "a": ["[masked:email]"]}, indent=2) + "\n", {"email": 1}))

    def test_a_wide_indent_or_an_amplifying_layout_is_not_copied(self):
        """The automated review: an indent of 100,000 spaces, or a wide list inside deep nesting with an 8-space indent, would make the output many times the input before the cap."""
        wide = '{\n' + " " * 100_000 + '"a": {"mail": "owner@example.org"}}'
        out, counts = mask.mask_result(wide)
        self.assertEqual((counts, json.loads(out), len(out) < 200), ({"email": 1}, {"a": {"mail": "[masked:email]"}}, True))
        nested = [1] * 20_000
        for _ in range(30):
            nested = [nested]
        text = '{\n        ' + json.dumps({"mail": "owner@example.org", "a": nested})[1:]
        out, counts = mask.mask_result(text)
        self.assertEqual(counts, {"email": 1})
        self.assertLess(len(out), 4 * len(text) + 4096)
        self.assertEqual(json.loads(out)["mail"], "[masked:email]")
        tabs = "{\n\t\t\t\t\t\t\t\t\t\t\"mail\": \"owner@example.org\"}"   # ten tabs: not a short run
        self.assertNotIn("\n", mask.mask_result(tabs)[0])

    def test_the_text_of_a_non_ascii_result_is_not_escaped(self):
        text = json.dumps({"name": "caf\u00e9", "mail": "owner@example.org"}, ensure_ascii=False, indent=2)
        self.assertIn("caf\u00e9", mask.mask_result(text)[0])


class JsonHeldInAString(unittest.TestCase):
    """A string of a document that is itself one JSON object or array (an escaped document: a tool's arguments in a field, a response body) is read as a document too: its keys
    as well as its values, valid after masking, in its own layout (the fifth review: "escaped JSON keys inside JSON text are still in clear"). And a result is read as one
    document only up to a size that bounds the cost (the same review: about 90 ms of CPU a MB, not bounded by the pre-cut)."""

    def test_a_secret_key_and_a_credential_list_inside_json_text_are_masked_and_the_text_still_parses(self):
        inner = json.dumps({"password=%s" % VALUE: 1, "api_keys": [OTHER], "note": "x"})
        out, counts = mask.mask_json({"body": inner, "n": 2})
        found = json.loads(out["body"])
        self.assertEqual(found, {"api_keys": GONE, "note": "x", "password=%s" % GONE: 1})
        self.assertNotIn(VALUE, json.dumps(out))
        self.assertNotIn(OTHER, json.dumps(out))
        self.assertEqual(counts, {"secret": 2})

    def test_json_text_with_a_null_header_field_is_not_broken_and_json_text_with_nothing_in_it_is_returned_as_it_is(self):
        inner = '{"authorization": null, "ok": true}'
        self.assertEqual(mask.mask_json({"args": inner}), ({"args": inner}, {}))
        pretty = json.dumps({"b": 1, "a": ["owner@example.org"]}, indent=2)
        out, counts = mask.mask_json({"args": pretty})
        self.assertEqual((out["args"], counts), (json.dumps({"b": 1, "a": ["[masked:email]"]}, indent=2), {"email": 1}))

    def test_text_that_only_starts_like_json_takes_the_text_rules_and_a_second_pass_changes_nothing(self):
        out, counts = mask.mask_json({"note": "[1] see api_key=%s" % VALUE, "doc": json.dumps({"api_key": VALUE})})
        self.assertNotIn(VALUE, json.dumps(out))
        again = mask.mask_json(out)
        self.assertEqual(again, (out, {}))

    def test_a_json_text_inside_a_hook_or_tool_argument_field_is_masked_through_the_same_door(self):
        masked, found = mask.mask_jsonish(json.dumps({"command": "x", "input": json.dumps({"token": VALUE, "keep": "y"})}))
        self.assertEqual(json.loads(json.loads(masked)["input"]), {"keep": "y", "token": GONE})

    def test_a_result_over_a_megabyte_is_not_parsed_as_one_document_and_the_text_rules_still_mask_a_credential_list(self):
        text = json.dumps({"api_keys": [VALUE], "rows": ["line %d" % i for i in range(120_000)]})
        self.assertGreater(len(text), mask.RESULT_PARSE_LIMIT)
        self.assertIsNone(mask._whole_json(text, mask.RESULT_PARSE_LIMIT))
        stored, counts, original, cut = mask.safe_result(text, 8000)
        self.assertNotIn(VALUE, stored)
        self.assertEqual((counts, original, cut), ({"secret_list": 1}, len(text), True))
        self.assertNotIn(VALUE, mask.mask_result(text)[0])


class WhatTheParseHides(unittest.TestCase):
    """A document is returned as printed only when the parse shows everything the text says. A key named twice is read as every one of its values (`Pairs`: a dict would keep
    only the last, and the first would be a text masking never saw), so each is masked and each is written back, and a value nested deeper than the masker reads is replaced, not kept."""

    def test_a_key_named_twice_has_each_of_its_values_masked_and_kept(self):
        text = '{"api_key": "%s", "n": 1, "api_key": null}' % VALUE
        for stored, counts in (mask.mask_result(text), mask.safe_result(text, 8000)[:2]):
            self.assertNotIn(VALUE, stored)
            self.assertEqual(stored, '{"api_key": "[masked:secret]", "n": 1, "api_key": null}')
            self.assertEqual(counts, {"secret": 1})

    def test_a_key_named_twice_inside_a_list_of_objects_too(self):
        text = '[{"password": "%s", "password": "x"}, {"ok": true}]' % VALUE
        stored = mask.safe_result(text, 8000)[0]
        self.assertNotIn(VALUE, stored)
        self.assertEqual(stored, '[{"password": "[masked:secret]", "password": "[masked:secret]"}, {"ok": true}]')

    def test_a_document_without_a_repeated_key_is_still_returned_as_printed(self):
        text = '{"api_key": null, "a": {"api_key": null}, "b": [{"api_key": 3}]}'
        self.assertEqual(mask.mask_result(text), (text, {}))
        self.assertEqual(mask.safe_result(text, 8000)[0], text)

    def test_a_secret_below_the_depth_the_masker_reads_is_not_kept(self):
        deep = "token=%s" % VALUE
        for _ in range(45):
            deep = {"a": deep}
        text = json.dumps(deep)
        for stored, counts in (mask.mask_result(text), mask.safe_result(text, 100_000)[:2]):
            self.assertNotIn(VALUE, stored)
            self.assertEqual(counts.get("depth"), 1)
        self.assertEqual(mask.mask_json(deep)[1], {"depth": 1})


class CaptureAndRemaskReadResultsAsValues(StoreCase):
    def ingest(self, records):
        synth.write_jsonl(synth.claude_path(self.home, synth.sid(1)), records)
        self.ing.scan()

    def test_the_capture_masks_a_list_under_a_credential_field_in_a_result(self):
        result = json.dumps({"api_key": [VALUE, OTHER], "n": 2})
        self.ingest([synth.c_owner(), synth.c_user("go", T0), synth.c_tool("Bash", {"command": "cat conf.json"}, T0 + 1, "call-1"), synth.c_result("call-1", result, T0 + 2)])
        row = self.rows("SELECT result, masked FROM tool_io")[0]
        self.assertEqual(json.loads(row["result"]), {"api_key": GONE, "n": 2})
        self.assertEqual(json.loads(row["masked"]), {"secret": 2})

    def test_remask_reads_a_stored_json_result_as_values_and_a_second_run_changes_nothing(self):
        result = json.dumps({"api_key": [VALUE], "n": 2}, indent=2)
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', '{}', 2, ?, ?, '{}', 1.0)",
                          (result, len(result)))
        where = config.paths(self.root)
        dry = remask.run(self.conn, where, tables=("tool_io",), dry_run=True)
        self.assertEqual(dry["tables"]["tool_io"]["changed"], 1)
        remask.run(self.conn, where, tables=("tool_io",), dry_run=False)
        stored = self.one("SELECT result FROM tool_io")
        self.assertEqual(json.loads(stored), {"api_key": GONE, "n": 2})
        self.assertEqual(remask.run(self.conn, where, tables=("tool_io",), dry_run=False)["tables"]["tool_io"]["changed"], 0)

    def test_remask_leaves_a_clean_pretty_printed_json_result_byte_for_byte(self):
        result = json.dumps({"b": 1, "a": [1, 2]}, indent=2)
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's1', 't1', 'Bash', '{}', 2, ?, ?, '{}', 1.0)",
                          (result, len(result)))
        report = remask.run(self.conn, config.paths(self.root), tables=("tool_io",), dry_run=False)
        self.assertEqual(report["tables"]["tool_io"]["changed"], 0)
        self.assertEqual(self.one("SELECT result FROM tool_io"), result)

    def test_the_recorder_still_masks_plain_text_results(self):
        recorder = toolio.Recorder(self.conn)
        stored, original, cut, counts = recorder.cut("note\napi_key=%s\n" % VALUE)
        self.assertNotIn(VALUE, stored)
        self.assertEqual((cut, counts), (0, {"secret": 1}))


if __name__ == "__main__":
    unittest.main()
