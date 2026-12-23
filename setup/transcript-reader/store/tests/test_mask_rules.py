"""Masking rules that the review of the capture work found missing (rstore/mask.py): a quoted value inside JSON text, a count that is not a token, a plain
word after a name that only ever holds a secret. Every value here is made up and plain on purpose (letters and digits in a row, no real shape)."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from rstore import mask  # noqa: E402

VALUE = "aaaabbbb1111"


class QuotedValues(unittest.TestCase):
    def test_a_quoted_value_in_shell_text_is_masked(self):
        out, counts = mask.mask_text('export MY_API_TOKEN="%s"' % VALUE)
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 1})

    def test_the_same_value_inside_json_text_is_masked_and_the_json_still_parses(self):
        text = json.dumps({"command": 'export MY_API_TOKEN="%s" && run' % VALUE})
        self.assertIn('\\"', text)  # the quote really is escaped in the text the old code saw
        out, counts = mask.mask_text(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 1})
        self.assertIn("&& run", json.loads(out)["command"])

    def test_a_header_value_in_json_text_does_not_eat_the_escape(self):
        text = json.dumps({"command": 'curl -H "PRIVATE-TOKEN: %s" https://example.test/x' % VALUE})
        out, counts = mask.mask_text(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 1})
        self.assertTrue(json.loads(out)["command"].endswith('" https://example.test/x'))

    def test_a_cookie_and_an_authorization_header_in_json_text_keep_the_json_whole(self):
        for name in ("Cookie", "Authorization"):
            text = json.dumps({"command": 'curl -H "%s: %s" https://example.test/x' % (name, VALUE)})
            out, _ = mask.mask_text(text)
            self.assertNotIn(VALUE, out)
            json.loads(out)

    def test_the_parsed_value_is_masked_as_values(self):
        value = {"command": 'export MY_API_TOKEN="%s"' % VALUE, "nested": [{"note": "PASSWORD='%s'" % VALUE}], "api_key": VALUE}
        out, counts = mask.mask_json(value)
        self.assertNotIn(VALUE, json.dumps(out))
        self.assertEqual(counts["secret"], 3)

    def test_mask_jsonish_masks_a_json_string_and_leaves_other_text_to_the_text_rules(self):
        text = json.dumps({"command": 'export MY_API_TOKEN="%s"' % VALUE}, sort_keys=True)
        out, counts = mask.mask_jsonish(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(json.loads(out)["command"], 'export MY_API_TOKEN="[masked:secret]"')
        plain, _ = mask.mask_jsonish('export MY_API_TOKEN="%s"' % VALUE)
        self.assertEqual(plain, 'export MY_API_TOKEN="[masked:secret]"')
        self.assertEqual(mask.mask_jsonish("{not json")[0], "{not json")

    def test_safe_jsonish_masks_then_cuts_and_reports_the_original_length(self):
        args = json.dumps({"command": 'export MY_API_TOKEN="%s"' % VALUE, "body": "word " * 5000}, sort_keys=True)
        stored, counts, original, cut = mask.safe_jsonish(args, 300)
        self.assertNotIn(VALUE, stored)
        self.assertEqual(original, len(args))
        self.assertTrue(cut)
        self.assertLessEqual(len(stored), 340)
        small, _, _, small_cut = mask.safe_jsonish(json.dumps({"command": 'export MY_API_TOKEN="%s"' % VALUE}), 8000)
        self.assertFalse(small_cut)
        self.assertEqual(json.loads(small), {"command": 'export MY_API_TOKEN="[masked:secret]"'})

    def test_a_long_string_inside_json_is_cut_before_masking_reads_it(self):
        args = json.dumps({"content": "line one\n" * 200_000 + 'export MY_API_TOKEN="%s"' % VALUE})
        stored, _, original, cut = mask.safe_jsonish(args, 1000)
        self.assertTrue(cut)
        self.assertGreater(original, 1_000_000)
        self.assertNotIn(VALUE, stored)


class WordsThatLookLikeAPrefix(unittest.TestCase):
    def test_ordinary_words_that_start_like_a_token_prefix_are_left_alone(self):
        text = "see global-configuration-service-name and glossary-of-terms-and-definitions and glob-patterns-for-everything-here"
        self.assertEqual(mask.mask_text(text), (text, {}))   # a first draft read `gl<letters>-` as a GitLab token and masked 4,337 of these in the real history


class CountsAreNotSecrets(unittest.TestCase):
    def test_a_number_is_never_masked(self):
        value = {"input_tokens": 123456, "output_tokens": 7, "cache_creation_5m_tokens": 900, "reasoning_token_count": 12, "tool_token_count": 3,
                 "cache_write_token_count": 4, "max_tokens": 32000, "api_key": 12345678}
        out, counts = mask.mask_json(value)
        self.assertEqual(out, value)
        self.assertEqual(counts, {})

    def test_a_name_that_holds_a_kind_is_not_a_secret_name_and_a_real_one_still_is(self):
        out, counts = mask.mask_json({"token_type": "Bearer", "max_tokens": "32000", "access_token": VALUE, "tokens": 5})
        self.assertEqual(out, {"token_type": "Bearer", "max_tokens": "32000", "access_token": "[masked:secret]", "tokens": 5})
        self.assertEqual(counts, {"secret": 1})

    def test_text_that_names_a_count_is_left_alone(self):
        text = "max_tokens=32000 --max-tokens 4096 input_tokens: 123456789 cache_read_tokens=98765432"
        self.assertEqual(mask.mask_text(text), (text, {}))


class PlainWordsAfterSecretNames(unittest.TestCase):
    def test_a_plain_word_after_a_name_that_only_holds_a_secret_is_masked(self):
        for text in ("GMAIL_APP_PASSWORD=aaaabbbbcccc", "DB_PASSWORD=aaaabbbbcccc", "password: aaaabbbbcccc", "STRIPE_WEBHOOK_SECRET=aaaabbbbcccc",
                     "GITHUB_TOKEN=aaaabbbbcccc", "OPENAI_API_KEY=aaaabbbbcccc"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbbcccc", out, text)
            self.assertEqual(counts, {"secret": 1}, text)

    def test_code_and_references_are_left_alone(self):
        for text in ("self.token = token_value", "password = os.environ.get", "SORT_KEY=name_of_column", "DB_PASSWORD=${DB_PASSWORD}", "password: changeme",
                     "API_TOKEN=<your token>", "password = getpass()", "max_tokens = tokens_left"):
            self.assertEqual(mask.mask_text(text)[0], text, text)

    def test_masking_twice_changes_nothing(self):
        once, _ = mask.mask_text('DB_PASSWORD=aaaabbbbcccc and export X_TOKEN="%s"' % VALUE)
        self.assertEqual(mask.mask_text(once), (once, {}))


class CookieWordAndNameTails(unittest.TestCase):
    """The third review's SF3: `cookie` as a word anywhere in a name masked 36 harmless values in the full history (`COOKIE_NAME = "..."`, `--affinity-cookie-name="value"`,
    `COOKIES_ARG="--cookies $2"`, a grep line `cookie-manager.ts:14:async`). Masks are never undone, so the name has to END in cookie, and a name that ends in what says it
    holds a name, a path, a file, a duration or an identifier holds no secret."""

    def test_a_name_that_ends_in_cookie_masks_its_value(self):
        for text in ("SLACK_COOKIE=aaaabbbbcccc", "AUTH_COOKIE: aaaabbbbcccc", "session-cookie=aaaabbbb1111", 'cookie: "aaaabbbb1111"', "export AUTH_COOKIE='aaaabbbbcccc'"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb", out, text)
            self.assertEqual(sum(counts.values()), 1, text)

    def test_a_name_that_only_contains_cookie_is_left_alone(self):
        for text in ('COOKIE_NAME = "draft_session"', 'COOKIE_1PSID = "__Secure-1PSID"', 'ROTATE_COOKIES = "https://accounts.example.test/RotateCookies"',
                     '--affinity-cookie-name="session-affinity-value"', 'COOKIES_ARG="--cookies $2"', "cookie-manager.ts:14:async function load()", "cookie_max_age=31536000",
                     'COOKIE_DOMAIN=".example.test"', 'cookiePath: "/account/settings"', "COOKIE_CACHE_PREFIX = '.cached_cookies_'", "hasConsent = !!keys?.cookieConsentId",
                     'cookie_file = "cookies-1234.txt"'):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_name_that_ends_in_a_name_a_path_a_file_a_duration_or_an_id_holds_no_secret(self):
        for text in ('SECRET_NAME="aaaabbbb-service-secret"', "TOKEN_FILE=/home/aaaabbbb/.token-file-2", "API_KEY_PATH=/etc/aaaabbbb/key.pem", "PASSWORD_FILE=/run/secrets/aaaabbbb1111",
                     "auth_token_ttl=3600000", 'tokenId: "aaaabbbb1111"', 'accessKeyId = "aaaabbbb1111"', "PASSWORD_ARG=--password-stdin", "api_key_prefix=aaaabbbb1111"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_cookie_string_or_header_name_masks_its_value(self):
        """A whole cookie string is the secret: `cookie_header=`, `COOKIE_STR=`, `cookieString:` (the automated security review of 6e53dac asked for these)."""
        for text in ("cookie_header=aaaabbbb1111", "COOKIE_STR=aaaabbbb1111", 'cookieString: "aaaabbbb1111"', "cookie-value=aaaabbbb1111", "cookieHeader = 'aaaabbbb1111'"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(sum(counts.values()), 1, text)

    def test_a_cookie_string_is_masked_to_its_end_like_a_cookie_header(self):
        """The second automated review: `cookie_header: a=1; sid=...` holds several pairs, and the name rule's value stops at the first `;`."""
        for text in ("cookie_header: a=1; sid=aaaabbbb1111", "COOKIE_STR=a=1; sid=aaaabbbb1111; theme=dark", 'cookieString = "a=1; sid=aaaabbbb1111"', "cookie_value: sid=aaaabbbb1111; b=2"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"cookie": 1}, text)
            self.assertEqual(mask.mask_text(out), (out, {}))
        self.assertEqual(mask.mask_text("cookie_name: draft_session; theme=dark"), ("cookie_name: draft_session; theme=dark", {}))

    def test_php_and_java_session_ids_are_not_made_plain_by_ending_in_id(self):
        for text in ("PHPSESSID=aaaabbbb1111", "phpSessId=aaaabbbb1111", "JSESSIONID=aaaabbbb1111", "jSessionId: aaaabbbb1111"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        self.assertEqual(mask.mask_json({"PHPSESSID": "aaaabbbb1111", "tokenId": "aaaabbbb1111"})[0], {"PHPSESSID": "[masked:secret]", "tokenId": "aaaabbbb1111"})

    def test_a_skipped_name_does_not_hide_a_secret_the_other_rules_know(self):
        """The name rule stands aside for `TOKEN_FILE=` and `PASSWORD_ARG=`; the shape, header, flag and URL rules still read the same text."""
        for text in ('PASSWORD_ARG="--password aaaabbbb1111"', "TOKEN_FILE=https://user:aaaabbbb1111@example.test/x", 'COOKIE_NAME="Authorization: Bearer aaaabbbb1111cccc2222dddd"'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertGreaterEqual(sum(counts.values()), 1, text)

    def test_a_secret_id_is_still_a_secret(self):
        """A HashiCorp AppRole secret id is a credential, so `secret_id` is the one id that stays a secret name."""
        for text in ("VAULT_SECRET_ID=aaaabbbb1111", 'secret_id: "aaaabbbb1111"', 'clientSecretId: "aaaabbbb1111"'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)

    def test_the_same_names_as_parsed_keys(self):
        value = {"cookie_name": "draft_session", "cookie": "aaaabbbb1111", "tokenId": "aaaabbbb1111", "client_secret_id": "aaaabbbb1111", "token_file": "/tmp/aaaabbbb1111",
                 "api_key": "aaaabbbb1111"}
        out, counts = mask.mask_json(value)
        self.assertEqual(out, {"cookie_name": "draft_session", "cookie": "[masked:secret]", "tokenId": "aaaabbbb1111", "client_secret_id": "[masked:secret]",
                               "token_file": "/tmp/aaaabbbb1111", "api_key": "[masked:secret]"})
        self.assertEqual(counts, {"secret": 3})
        attrs, found = mask.mask_attrs({"cookie_name": "x", "cookie": "aaaabbbb1111", "tool_parameters": '{"cookie_file": "a.txt", "cookie": "aaaabbbb1111"}'})
        self.assertEqual((attrs["cookie_name"], attrs["cookie"]), ("x", "[masked:secret]"))
        self.assertEqual(__import__("json").loads(attrs["tool_parameters"]), {"cookie_file": "a.txt", "cookie": "[masked:secret]"})
        self.assertEqual(found, {"secret": 2})


class FourthReviewNits(unittest.TestCase):
    """The fourth review's nits, one test each: the cookie-string names in code, a digit in a call name, the name-tail skip for a long random value, the parsed keys, and the
    cookie object shape. Every value is made up (letters and digits in a row)."""

    LONG = "aaaabbbbccccdddd11112222"

    def test_a_cookie_string_name_is_masked_to_the_end_of_the_line_only_when_the_value_holds_a_pair(self):
        for text in ("def parse(cookie_header: str) -> dict:", "const cookieValue = getCookie('lang');", "cookie_str = '; '.join(pairs)", "COOKIE_HEADER = /^(set-)?cookie$/i",
                     "cookieHeader = res.headers['set-cookie'] || []", "def load(cookieString: str = \"\"):"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        for text in ("cookie_header: a=1; sid=aaaabbbb1111", "COOKIE_STR=a=1; sid=aaaabbbb1111; theme=dark", 'cookieString = "a=1; sid=aaaabbbb1111"', "cookie_value: sid=aaaabbbb1111; b=2",
                     "Cookie: a=1; sid=aaaabbbb1111", "Set-Cookie: sid=aaaabbbb1111; Path=/"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"cookie": 1}, text)
        self.assertEqual(mask.mask_text("Cookie: x")[0], "Cookie: [masked:cookie]")   # a header is a cookie whatever follows
        self.assertEqual(mask.mask_text("cookie_value=aaaabbbb1111"), ("cookie_value=[masked:secret]", {"secret": 1}))   # a single value is the name rule's

    def test_a_digit_makes_a_call_only_in_a_lower_case_name_with_an_underscore_or_a_dot(self):
        for text in ("password = get_password2()", "token: hashlib.sha256(x)", "password = read_password_from_vault()"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        for text, kept in (("DB_PASSWORD=Pass_w0rd2024(x)", "Pass_w0rd2024"), ("password: My.Secret9(1)", "My.Secret9"), ("API_KEY=Pa55w0rd(x)y", "Pa55w0rd"),
                           ("DB_PASSWORD=aaaa1111(x)y", "aaaa1111")):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, {"secret": 1}, text)
            self.assertNotIn(kept, out, text)   # the value stops at the paren, so what follows it stays

    def test_a_name_that_only_ends_like_a_tail_is_read_when_its_value_is_long_and_random(self):
        for text in ("TOKEN_ID=%s" % self.LONG, 'api_key_id: "%s"' % self.LONG, "SECRET_ARG=%s" % self.LONG):
            out, counts = mask.mask_text(text)
            self.assertNotIn(self.LONG, out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        for text in ("TOKEN_ID=aaaabbbb1111", 'tokenId: "aaaabbbb1111"', "TOKEN_FILE=/home/aaaabbbb/.config/tokens/file-%s" % self.LONG, "TOKEN_FILE=~/.config/aaaabbbb/%s" % self.LONG,
                     "API_KEY_PATH=https://example.test/keys/%s" % self.LONG, "COOKIE_NAME=%s" % "teach-session-affinity-cookie", "SECRET_NAME=a-service-secret-for-the-nightly-job"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        self.assertEqual(mask.mask_json({"token_id": self.LONG, "tokenId": "aaaabbbb1111", "api_key_id": [self.LONG]}), ({"token_id": "[masked:secret]", "tokenId": "aaaabbbb1111",
                                                                                                                           "api_key_id": [self.LONG]}, {"secret": 1}))
        self.assertEqual(mask.mask_attrs({"token_id": self.LONG, "tokenId": "aaaabbbb1111"})[0], {"token_id": "[masked:secret]", "tokenId": "aaaabbbb1111"})

    def test_parsed_keys_use_the_text_rule_for_cookie_names(self):
        value = {"cookieConsent": "accepted", "ROTATE_COOKIES": "https://accounts.example.test/RotateCookies", "cookieSameSite": "Lax", "cookies": "https://example.test/a=1"}
        self.assertEqual(mask.mask_json(dict(value)), (value, {}))
        self.assertEqual(mask.mask_json({"cookies": "a=aaaabbbb1111; b=2"}), ({"cookies": "[masked:secret]"}, {"secret": 1}))
        for text in ('[{"name": "sid", "value": "aaaabbbb1111"}]', "# Netscape HTTP Cookie File\n.example.test\tTRUE\t/\tFALSE\t0\tsid\taaaabbbb1111", "https://example.test/x; sid=aaaabbbb1111",
                     "sid=https://example.test/aaaabbbb1111"):
            self.assertEqual(mask.mask_json({"cookies": text}), ({"cookies": "[masked:secret]"}, {"secret": 1}), text)
            self.assertEqual(mask.mask_attrs({"cookieJar": text})[0], {"cookieJar": "[masked:secret]"}, text)
        self.assertEqual(mask.mask_json({"cookies": "true", "cookieJar": ""}), ({"cookies": "true", "cookieJar": ""}, {}))
        self.assertEqual(mask.mask_json({"cookies": ["a=aaaabbbb1111"], "cookieJar": {"s": "aaaabbbb1111"}}), ({"cookies": "[masked:secret]", "cookieJar": "[masked:secret]"}, {"secret": 2}))
        self.assertEqual(mask.mask_attrs({"cookies": '["a=aaaabbbb1111"]'})[0], {"cookies": "[masked:secret]"})

    def test_a_cookie_object_is_masked_by_its_name(self):
        """`{"name": "sessionid", "value": ...}`: a browser's storage state, a DevTools cookie dump, a HAR file's headers."""
        state = {"cookies": [{"name": "sessionid", "value": "aaaabbbb1111", "domain": ".example.test", "path": "/", "httpOnly": True},
                             {"name": "theme", "value": "dark", "domain": ".example.test"}, {"name": "__Secure-1PSID", "value": "aaaabbbb1111cccc2222"}],
                 "headers": [{"name": "Authorization", "value": "something"}, {"name": "Accept", "value": "text/html"}, {"name": "token_count", "value": 5}]}
        out, counts = mask.mask_json(state)
        self.assertEqual(out["cookies"], "[masked:secret]")   # a `cookies` key holds a list with a secret string in it: the whole list goes
        listed, counts_listed = mask.mask_json(state["cookies"])
        self.assertEqual([c["value"] for c in listed], ["[masked:secret]", "dark", "[masked:secret]"])
        self.assertEqual(listed[0]["domain"], ".example.test")
        headers, _ = mask.mask_json(state["headers"])
        self.assertEqual([h["value"] for h in headers], ["[masked:secret]", "text/html", 5])
        self.assertEqual(mask.mask_json({"name": "sessionid", "value": "short"})[0], {"name": "sessionid", "value": "short"})   # the session rule asks for a random-looking value
        again, found = mask.mask_json(listed)
        self.assertEqual((again, found), (listed, {}))


class EscapesAndSymbolValues(unittest.TestCase):
    """The third review's nits: a value that ends in a backslash just before a JSON string's closing quote broke the JSON in all five value rules (an escape is now
    consumed as a pair), and a value with no letter or digit (`TOKEN: -----------------`) is not a secret."""

    TEMPLATES = ("export MY_API_TOKEN={v}", "password: {v}", "Authorization: {v}", "Cookie: {v}", "--password {v}", "--password={v}", "--cookie {v}", "curl -b {v} u",
                 "x-api-key: {v}", "SECRET_KEY={v}", "token={v}", "cookie={v}", "--token {v}", "api_key = {v}", "sessionid={v}", "set-cookie: {v}")
    VALUES = ("F", "ab", "abcd1234", "ab\\", "ab\\\\", "abcd1234\\", "abcd1234\\\\", "ab\\cd", 'ab"cd', "a b\\", "ab\\n")
    WRAPS = ("{v}", '"{v}"', "'{v}'")

    def test_masked_json_text_still_parses_whatever_the_value_ends_in(self):
        import itertools
        documents = broken = 0
        for template, value, wrap, tail in itertools.product(self.TEMPLATES, self.VALUES, self.WRAPS, ("", " next", "\nnext")):
            doc = json.dumps({"output": template.format(v=wrap.format(v=value)) + tail})
            out, _ = mask.mask_text(doc)
            documents += 1
            try:
                json.loads(out)
            except ValueError:
                broken += 1
            self.assertEqual(mask.mask_text(out)[0], out, doc)   # and a second run changes nothing
        self.assertEqual((documents, broken), (documents, 0))

    def test_a_value_that_ends_in_two_backslashes_keeps_the_closing_quote(self):
        for text in ("--password abcd1234\\", "x-api-key: abcd1234\\", "Cookie: abcd1234\\", "token=abcd1234\\", "--cookie k=abcd1234\\"):
            doc = json.dumps({"output": text})
            out, counts = mask.mask_text(doc)
            self.assertEqual(json.loads(out)["output"].count("[masked:"), 1, text)
            self.assertNotIn("abcd1234", out, text)

    def test_a_value_with_no_letter_or_digit_is_not_a_secret(self):
        for text in ("TOKEN: -----------------", "password: ********", 'api_key: "----------"', "SECRET=~~~~~~~~~~", "| TOKEN | -------- |"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        self.assertEqual(mask.mask_json({"token": "----------", "api_key": "aaaabbbb1111"}), ({"token": "----------", "api_key": "[masked:secret]"}, {"secret": 1}))

    def test_a_value_with_one_letter_among_symbols_is_still_a_secret(self):
        out, counts = mask.mask_text("TOKEN: ----------a---")
        self.assertEqual(counts, {"secret": 1})

    def test_only_a_drawn_line_is_skipped_a_mixed_symbol_or_non_latin_value_is_a_password(self):
        """The automated security review of a3e3d53: the first draft skipped any value with no ASCII letter or digit, which left `!@#$%^*_+=-` and a password written in
        another alphabet in clear. The skip is one repeated rule character."""
        for text in ("password: !@#$%^*_+=-", "password: парольпароль", 'api_key: "пароль"', "SECRET=!@#$%^*_+=", "password: ----*----", "password: -=-=-=-=-="):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, {"secret": 1}, text)
            self.assertIn("[masked:secret]", out, text)
        out, counts = mask.mask_json({"token": "----------", "api_key": "!@#$%^&*_", "password": "парольпароль", "secret": "=========="})
        self.assertEqual(out, {"token": "----------", "api_key": "[masked:secret]", "password": "[masked:secret]", "secret": "=========="})
        self.assertEqual(counts, {"secret": 2})


class SessionCookies(unittest.TestCase):
    """The third review: `session` stays out of the secret words (about 45,000 harmless values sit after `session` keys, the store's join keys among them), but the
    cookies a framework hands out are secrets, and `curl --cookie "sessionid=..."` and `cookies={"sessionid": ...}` were stored in clear."""

    UUID = "00000000-1111-2222-3333-444444444444"

    def test_a_framework_session_cookie_name_masks_a_random_looking_value(self):
        for text in ("sessionid=aaaabbbb1111", "connect.sid=s%3Aaaaabbbb1111.cccc2222", "laravel_session=aaaabbbb1111cccc", "_myapp_session=aaaabbbb1111--cccc2222",
                     "ASP.NET_SessionId=aaaabbbb1111", 'requests.get(u, cookies={"sessionid": "aaaabbbb1111"})', "_garden_web_session=aaaabbbb1111--cccc2222", "sessionid: aaaabbbb1111",
                     "SESSIONID=aaaabbbb1111", "__Secure-1PSID=aaaabbbb1111cccc", "__Host-next-auth.session-token=aaaabbbb1111", ".ASPXAUTH=aaaabbbb1111cccc2222"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb", out, text)
            self.assertEqual(counts, {"secret": 1}, text)

    def test_a_uuid_is_a_join_key_after_the_generic_sessionid_only(self):
        """Django's `sessionid` is also what code calls a session id, so a UUID after it is left alone; `connect.sid`, `laravel_session` and `_app_session` are cookie names
        and a UUID after them is the credential (the automated review of cc13903)."""
        for name in ("connect.sid", "laravel_session", "_myapp_session", "ASP.NET_SessionId"):
            out, counts = mask.mask_text("%s=%s" % (name, self.UUID))
            self.assertEqual((out, counts), ("%s=[masked:secret]" % name, {"secret": 1}), name)
        self.assertEqual(mask.mask_text("sessionid=%s" % self.UUID), ("sessionid=%s" % self.UUID, {}))
        self.assertEqual(mask.mask_json({"connect.sid": self.UUID, "sessionid": self.UUID}), ({"connect.sid": "[masked:secret]", "sessionid": self.UUID}, {"secret": 1}))

    def test_a_session_name_is_the_whole_name_or_its_last_dotted_part(self):
        for text in ("cookies.sessionid=aaaabbbb1111", "request.cookies.connect.sid=aaaabbbb1111", "x_ASP.NET_SessionId=aaaabbbb1111"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
        self.assertEqual(mask.mask_text("x_token_sessionid=aaaabbbb1111")[1], {"secret": 1})   # a name that is also a strong one keeps the stricter rules

    def test_a_longer_name_that_only_ends_like_a_session_cookie_is_an_ordinary_name(self):
        """The fourth review's SF1: the end of any name matched, so a sentence after `unverified_agent_session:` in Conn's own reader code was masked 24 times in the full
        history, and `parent_sessionid=<uuid>` was masked while `sessionid=<uuid>` was not."""
        for text in ("unverified_agent_session: 'has an agent without a verified resumable session'", 'fm_tmux_session="fm-main"', 'user_login_session = "pending"',
                     "claude_code_session=fm-ship-12", "parent_sessionid=%s" % self.UUID, "django_sessionid=aaaabbbb1111", "herdr_pane_session=w1-p2"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        self.assertEqual(mask.mask_json({"herdr_pane_session": "w1-p2", "parent_sessionid": self.UUID, "unverified_agent_session": "has an agent"}),
                         ({"herdr_pane_session": "w1-p2", "parent_sessionid": self.UUID, "unverified_agent_session": "has an agent"}, {}))

    def test_a_name_the_scan_found_and_dropped_does_not_hide_a_secret_inside_its_value(self):
        """The automated review of bab550c: the scan takes a name and its value together, so a rejected name must not hand back a value that holds a secret name."""
        for text in ("parent_sessionid=password=aaaabbbb1111", "unverified_agent_session: token=aaaabbbb1111", 'fm_tmux_session="api_key=aaaabbbb1111"', "TOKEN_FILE=password=aaaabbbb1111",
                     "input_tokens=secret=aaaabbbb1111", "token=PLACEHOLDER_VALUE password=aaaabbbb1111"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        for text in ("parent_sessionid=%s" % self.UUID, "unverified_agent_session: 'has an agent without a verified resumable session'", "TOKEN_FILE=/tmp/aaaabbbb1111"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_rails_app_name_with_an_underscore_gets_the_session_rule_not_the_generic_one(self):
        """`_garden_web_session` is a cookie name; its random value is masked, a UUID after it is the credential, a plain word is left alone."""
        self.assertEqual(mask.mask_text("_garden_web_session=%s" % self.UUID), ("_garden_web_session=[masked:secret]", {"secret": 1}))
        self.assertEqual(mask.mask_text("_garden_web_session=pending"), ("_garden_web_session=pending", {}))
        self.assertEqual(mask.mask_text('_garden_web_session: "a sentence that says pending"'), ('_garden_web_session: "a sentence that says pending"', {}))
        self.assertEqual(mask.mask_json({"_garden_web_session": "aaaabbbb1111--cccc2222"})[0], {"_garden_web_session": "[masked:secret]"})

    def test_upper_case_sessionid_google_and_aspnet_cookie_names(self):
        for text in ("SESSIONID=aaaabbbb1111", "__Secure-3PSID: aaaabbbb1111cccc", ".ASPXAUTH=aaaabbbb1111cccc2222"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        for text in ("SESSIONID=short", ".ASPXAUTH=pending", "sessionId=aaaabbbb1111"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)
        self.assertEqual(mask.mask_json({"SESSIONID": "aaaabbbb1111", "__Secure-1PSID": "aaaabbbb1111cccc", ".ASPXAUTH": "aaaabbbb1111cccc2222"})[1], {"secret": 3})

    def test_a_cookie_flag_whose_value_another_rule_masked_in_part_is_masked_whole(self):
        for text in ('curl --cookie "a=aaaabbbb1111; sessionid=aaaabbbb1111" https://example.test/', 'curl -b "a=aaaabbbb1111; sessionid=aaaabbbb1111" https://example.test/'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(mask.mask_text(out), (out, {}), text)
        done = 'curl --cookie "sessionid=[masked:secret]" https://example.test/'
        self.assertEqual(mask.mask_text(done), (done, {}))   # every pair is already masked: left as it is

    def test_a_prefixed_asp_net_name_is_not_made_plain_by_ending_in_id(self):
        """The automated review of 0a13f3f: SESSION_NAME is anchored (the whole name or its last dotted part), and the Id exception must not be."""
        for text in ("x_ASP.NET_SessionId=aaaabbbb1111", "app.ASP.NET_SessionId: aaaabbbb1111", "Asp.Net_SessionId=aaaabbbb1111"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        self.assertEqual(mask.mask_json({"x_ASP.NET_SessionId": "aaaabbbb1111"})[0], {"x_ASP.NET_SessionId": "[masked:secret]"})

    def test_a_cookie_flag_is_left_alone_only_when_it_names_a_file_or_every_part_is_exactly_a_marker(self):
        for done in ('curl --cookie "sessionid=[masked:secret]" u', 'curl --cookie "a=[masked:secret]; b=[masked:cookie]" u', "curl -b cookies.txt u", "curl --cookie jar.txt u"):
            self.assertEqual(mask.mask_text(done), (done, {}), done)
        for text in ('curl --cookie "a=[masked:secret]extra; b=[masked:secret]" u', 'curl --cookie "flagcookie; sid=[masked:secret]" u', 'curl -b "a=aaaabbbb1111; b=[masked:secret]" u',
                     'curl --cookie "sid=[masked:secret] a=aaaabbbb1111" u'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertNotIn("extra", out, text)
            self.assertNotIn("flagcookie", out, text)
            self.assertEqual(out.count("[masked:secret]"), 1, text)
            self.assertEqual(mask.mask_text(out), (out, {}), text)

    def test_the_join_keys_and_the_names_that_only_end_in_session_are_left_alone(self):
        for text in ("session_id=%s" % self.UUID, 'sessionId: "%s"' % self.UUID, "session.id=%s" % self.UUID, "parent_session_id=%s" % self.UUID, "sessionid=%s" % self.UUID,
                     'sessionid="%s"' % self.UUID, "SESSION=aaaabbbb1111", "session: aaaabbbb1111", 'sessionId: "aaaabbbb1111"', "CHROME_DEVTOOLS_AXI_SESSION=aaaabbbb1111",
                     "herdr_session=aaaabbbb1111", "SESSION_ID=aaaabbbb1111", "sessionid=short", "sessionid=sessionname"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_the_same_names_as_parsed_keys(self):
        value = {"sessionid": "aaaabbbb1111", "connect.sid": "aaaabbbb1111", "_myapp_session": "aaaabbbb1111--cccc", "ASP.NET_SessionId": "aaaabbbb1111",
                 "sessionId": "aaaabbbb1111", "session_id": self.UUID, "session": "aaaabbbb1111", "sessionid_note": "aaaabbbb1111"}
        out, counts = mask.mask_json(value)
        self.assertEqual({k: v for k, v in out.items() if v == "[masked:secret]"}.keys(), {"sessionid", "connect.sid", "_myapp_session", "ASP.NET_SessionId"})
        self.assertEqual(counts, {"secret": 4})
        self.assertEqual(mask.mask_json({"sessionid": self.UUID, "sessionid2": "x"}), ({"sessionid": self.UUID, "sessionid2": "x"}, {}))

    def test_the_cookie_flag_of_curl_and_the_b_flag_in_a_curl_command_mask_cookie_data(self):
        for text in ('curl --cookie "sessionid=aaaabbbb1111" https://example.test/', "curl --cookie sessionid=aaaabbbb1111 https://example.test/",
                     "curl --cookie='k=aaaabbbb1111' https://example.test/", 'curl -b "k=aaaabbbb1111" https://example.test/', "curl -s https://example.test/ -b k=aaaabbbb1111",
                     "curl -b 'a=1; k=aaaabbbb1111' https://example.test/"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb", out, text)
            self.assertEqual(sum(counts.values()), 1, text)
        for text in ("curl -b cookies.txt https://example.test/", "curl --cookie cookies.txt https://example.test/", "curl --cookie-jar cookies.txt https://example.test/",
                     "git checkout -b feature-aaaabbbb1111", "grep -b needle file", "tar -b 20 -cf out.tar dir", "ls -b ; curl https://example.test/"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_the_b_flag_in_json_text_keeps_the_json_whole_and_a_second_run_changes_nothing(self):
        text = json.dumps({"command": 'curl -b "k=%s" https://example.test/ --cookie "sessionid=%s"' % (VALUE, VALUE)})
        out, counts = mask.mask_text(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(json.loads(out)["command"].count("[masked:secret]"), 2)
        self.assertEqual(mask.mask_text(out), (out, {}))


class StrongNamesAndCode(unittest.TestCase):
    """The second review (N4): the rule that masks any plain value after a name that only holds a secret also masked code (about 52 of 487 new masks in the full
    history), and its suffix needed a character before it, so a bare `PASSWORD=` or `SECRET_KEY=` was missed."""

    CODE = ("password = read_password_from_vault()", "const AUTH_TOKEN = SUPABASE_AUTH_TOKEN || ''", "const { SOME_APP_SECRET: APP_SECRET } = process.env",
            "{ passphrase = PASSPHRASE } = {}", "API_KEY=OTHER_SETTING_NAME", "GMAIL_APP_PASSWORD=get_app_password()", 'tokenEnv="SOME_ENV_VARIABLE_NAME"',
            "password: load_password_from_keychain()", "export DB_PASSWORD=$DB_PASSWORD_FROM_VAULT", "TOKEN=<token from the settings page>")

    def test_code_and_references_are_left_alone(self):
        for text in self.CODE:
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_the_same_code_inside_json_text_is_left_alone_and_parses(self):
        for line in self.CODE:
            text = json.dumps({"content": "before\n" + line.replace("\n", " ")})
            self.assertEqual(mask.mask_text(text), (text, {}), line)

    def test_a_bare_suffix_is_a_strong_name(self):
        for text in ("PASSWORD=aaaabbbbcccc", "SECRET_KEY=aaaabbbbcccc", "API_KEY=aaaabbbbcccc", "TOKEN=aaaabbbbcccc", "SECRET=aaaabbbbcccc", "ACCOUNT_KEY=aaaabbbbcccc",
                     "export SECRET_KEY=aaaabbbbcccc", 'PASSWORD: "aaaabbbbcccc"'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb", out, text)
            self.assertEqual(counts, {"secret": 1}, text)

    def test_a_quoted_capitals_value_without_an_underscore_and_a_plain_word_are_still_masked(self):
        """(The values with digits or mixed case, the other edge of the capitals rule, are in the held-out test_mask_strong_values.py: the commit-time scanner blocks them.)"""
        for text in ('API_KEY="HUNTERHUNTER"', "PASSWORD=abcdefghijkl"):
            out, counts = mask.mask_text(text)
            self.assertEqual(counts, {"secret": 1}, text)
            self.assertIn("[masked:secret]", out, text)

    def test_a_value_with_digits_before_a_paren_is_a_secret_and_not_a_call(self):
        """The third review's SF1: the value stops at `(`, and a first draft took every such value for a call. A call is an identifier with no digit, or with `_` or `.`."""
        for text in ("DB_PASSWORD=aaaa1111(x)y", "password: aaaa1111(1)", "API_KEY=aaaabbbb1111cccc2222(z"):   # the connection-string form (Password=...( ;) is in the held-out test_mask_probes.py: the scanner blocks it
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaa1111", out, text)
            self.assertNotIn("aaaabbbb1111", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        for text in ("password = read_password_from_vault()", "password = getpass.getpass()", "token: get_token2(x)", "GMAIL_APP_PASSWORD=load_password()", "password = askpass()"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_a_capitals_value_is_a_reference_only_with_an_underscore_or_the_names_own_last_word(self):
        for text in ("TOTP_SECRET=AAAABBBBCCCCDDDD", "password: AAAABBBBCCCCDDDD", "PASSWORD=AAAABBBBCCCCDDDD", 'DB_PASSWORD="AAAA_BBBB_CCCC"', 'API_KEY="AAAABBBBCCCC"'):
            out, counts = mask.mask_text(text)
            self.assertNotIn("AAAA", out, text)
            self.assertEqual(counts, {"secret": 1}, text)
        for text in ("AUTH_TOKEN = OTHER_SETTING_NAME", "{ passphrase = PASSPHRASE }", "TOKEN=ANOTHER_TOKEN_NAME", 'tokenEnv="SOME_ENV_VARIABLE_NAME"', "PASSPHRASE_ENV='SOME_ENV_NAME'",
                     "const { SOME_APP_SECRET: APP_SECRET } = process.env", "db_password = DB_PASSWORD"):
            self.assertEqual(mask.mask_text(text), (text, {}), text)

    def test_the_quoted_and_the_unquoted_form_of_one_value_agree(self):
        for name in ("API_KEY", "TOTP_SECRET", "DB_PASSWORD", "password"):
            for value in ("AAAABBBBCCCCDDDD", "aaaabbbbcccc", "aaaa1111bbbb"):
                quoted = mask.mask_text('%s="%s"' % (name, value))
                plain = mask.mask_text("%s=%s" % (name, value) if name != "password" else "password: %s" % value)
                self.assertEqual((quoted[1], plain[1]), ({"secret": 1}, {"secret": 1}), (name, value))

    def test_a_name_that_is_not_a_secret_name_is_not_made_one_by_the_bare_suffix(self):
        for text in ("SORT_KEY=name_of_column", "PRIMARY_KEY=identifier_column", "KEY=abcdefghijkl", "MONKEY=abcdefghijkl"):
            self.assertEqual(mask.mask_text(text)[0], text, text)

    def test_a_masked_value_is_left_alone(self):
        once, _ = mask.mask_text("SECRET_KEY=aaaabbbbcccc and PASSWORD=aaaabbbbcccc")
        self.assertEqual(mask.mask_text(once), (once, {}))


class FlagValuesInJsonText(unittest.TestCase):
    """`--password="v"` inside a JSON string is `--password=\\"v\\"`. A value of four characters or more is found by the name rule first. A shorter one is left to the
    flag rule, which took the backslash for the value, masked it and left `"[masked:secret]\\"` behind, and the text no longer parsed (the second review's N2). The
    module says its rules never eat the backslash."""

    SHORT = "abc"
    FLAGS = ("--password", "--token", "--api-key", "--client-secret")

    def test_a_short_escaped_quoted_value_is_masked_whole_and_the_json_still_parses(self):
        for flag in self.FLAGS:
            text = json.dumps({"output": 'run %s="%s" now' % (flag, self.SHORT)})
            self.assertIn('\\"', text)
            out, counts = mask.mask_text(text)
            self.assertNotIn(self.SHORT + '\\"', out, flag)
            self.assertEqual(counts, {"secret": 1}, flag)
            self.assertEqual(json.loads(out)["output"], "run %s=[masked:secret] now" % flag, flag)

    def test_the_space_form_and_single_quotes_in_json_text_parse_too(self):
        for shown in ('--token "%s" next', "--token '%s' next", "--token %s next"):
            for value in (self.SHORT, VALUE):
                text = json.dumps({"output": shown % value})
                out, counts = mask.mask_text(text)
                self.assertNotIn(value, out, shown)
                self.assertEqual(counts, {"secret": 1}, shown)
                self.assertTrue(json.loads(out)["output"].endswith(" next"), shown)

    def test_a_long_value_in_every_form_is_masked_in_plain_text_and_in_json_text(self):
        for shown in ('--password="%s"', "--password='%s'", "--password=%s", "--password %s"):
            for text in ("go " + shown % VALUE + " now", json.dumps({"output": "go " + shown % VALUE + " now"})):
                out, counts = mask.mask_text(text)
                self.assertNotIn(VALUE, out, text)
                self.assertEqual(counts, {"secret": 1}, text)
        out, _ = mask.mask_text(json.dumps({"output": 'go --password="%s" now' % VALUE}))
        self.assertEqual(json.loads(out)["output"], 'go --password="[masked:secret]" now')

    def test_a_value_that_is_already_masked_is_left_alone_in_every_form(self):
        for shown in ('--password=\\"[masked:secret]\\"', '--password="[masked:secret]"', "--password=[masked:secret]", "--token \\\"[masked:secret]\\\" x"):
            self.assertEqual(mask.mask_text("go %s now" % shown), ("go %s now" % shown, {}), shown)
        for value in (self.SHORT, VALUE):
            once, _ = mask.mask_text(json.dumps({"output": 'run --password="%s" now' % value}))
            self.assertEqual(mask.mask_text(once), (once, {}))

    def test_a_count_flag_is_not_a_secret_in_json_text_either(self):
        text = json.dumps({"output": 'run --max-tokens="4096" --token-limit=9 now'})
        self.assertEqual(mask.mask_text(text), (text, {}))


class CookieAndAccountNames(unittest.TestCase):
    """The second review found `SLACK_COOKIE=...` and an Azure `AccountKey=...` left in tool results: neither name held a secret word."""

    def test_a_cookie_name_masks_its_value_with_or_without_a_secret_shape(self):
        for text in ("SLACK_COOKIE=aaaabbbbcccc", "SESSION_COOKIE: aaaabbbbcccc", "export AUTH_COOKIE='aaaabbbbcccc'", "cookie_value=aaaabbbb1111", "PHPSESSID=aaaabbbb1111",
                     "JSESSIONID=aaaabbbb1111", "AccountKey=aaaabbbb1111", "AZURE_ACCOUNT_KEY=aaaabbbbcccc"):
            out, counts = mask.mask_text(text)
            self.assertNotIn("aaaabbbb", out, text)
            self.assertEqual(sum(counts.values()), 1, text)   # `cookie_value=` is read by the cookie rule, the others by the name rule

    def test_the_same_inside_json_text_keeps_the_json_whole(self):
        text = json.dumps({"command": 'env SLACK_COOKIE="%s" AccountKey="%s" run' % (VALUE, VALUE)})
        out, counts = mask.mask_text(text)
        self.assertNotIn(VALUE, out)
        self.assertEqual(counts, {"secret": 2})
        self.assertIn(" run", json.loads(out)["command"])

    def test_a_parsed_key_named_like_a_cookie_is_masked_as_a_value(self):
        out, counts = mask.mask_json({"SLACK_COOKIE": VALUE, "accountKey": VALUE, "note": "x"})
        self.assertEqual(out, {"SLACK_COOKIE": "[masked:secret]", "accountKey": "[masked:secret]", "note": "x"})
        self.assertEqual(counts, {"secret": 2})

    def test_a_session_id_is_not_a_secret(self):
        """`session_id`, `sessionId` and the `session.id` attribute are the store's own join keys and are in every transcript: masking them would break every read."""
        uuid = "00000000-1111-2222-3333-444444444444"
        value = {"session_id": uuid, "sessionId": uuid, "session.id": uuid, "parent_session_id": uuid}
        self.assertEqual(mask.mask_json(value), (value, {}))
        text = 'session_id=%s sessionId: "%s" session.id=%s' % (uuid, uuid, uuid)
        self.assertEqual(mask.mask_text(text), (text, {}))

    def test_words_that_only_mention_a_cookie_are_left_alone(self):
        for text in ("accept the cookie banner", "cookie_policy=true", "cookies=none", "see cookie-consent-manager-settings docs", "COOKIE_NAME=session"):
            self.assertEqual(mask.mask_text(text)[0], text, text)


if __name__ == "__main__":
    unittest.main()
