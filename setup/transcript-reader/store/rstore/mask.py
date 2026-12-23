"""Secret masking and size caps for everything the capture options store (README, "Capture: more per agent turn").

Nothing that carries a tool's arguments, a tool's output, a prompt or a telemetry attribute reaches a table before it has been through
`mask_text` / `mask_json`, and nothing is stored above its cap. Masking comes first, the cut second, so a secret is never half-cut into a
shape no rule recognises. Standard library only: the Claude Code hook script (hooks/capture_hook.py) imports this module and must start fast.

What is masked (each replacement reads `[masked:<kind>]`, so a reader still sees that something was there and what kind it was):

  private_key   a PEM / PGP private key block, to its end line or, when the text was cut, to the end of the text
  jwt           three dot-separated base64url parts that begin like a JWT
  token         a token with a well-known prefix (Anthropic, OpenAI, GitHub, GitLab, Slack, AWS, Google, npm, PyPI, Stripe, Hugging Face ...)
  auth          the value of an Authorization / Proxy-Authorization / API-key header, and `Bearer <x>`, `Basic <x>`
  cookie        the value of a Cookie / Set-Cookie header
  secret        the value that follows a secret-looking name (`password=...`, `"api_key": "..."`, `--token abc`, `export X_SECRET=...`)
  url_password  the password (or lone token) in `scheme://user:password@host`, which is every database and broker connection string
  email         an email address (switchable: an instruction file is stored with its addresses, the other sources are not)

A tool's arguments, a telemetry `tool_parameters` string and a hook's tool input are JSON: they are parsed, masked as values (`mask_json`, `mask_jsonish`,
`safe_jsonish`) and written back, so a quote inside a string is a quote to the rules and the stored text still parses. A tool result that is one whole JSON object or
array is read the same way (`mask_result`, `safe_result`); a result the parse finds nothing in keeps the layout the tool printed. The value of a key that is named like a
credential is replaced whole, whatever holds it: a string, or a list or map with a secret string anywhere inside (the field's name is the only thing that says what the
strings in it are), and a cookie or header object (`{"name": "sessionid", "value": ...}`) is masked by its name. The text rules also read a value written `\\"..."` (the same
text inside a JSON string) and never eat the backslash. A JSON number is never masked (in text, a run of digits after a secret-looking name is a value like any other,
`token_expiry=1735689600` included), and a name that holds a count or a kind (`input_tokens`, `max_tokens`, `token_type`) is not a secret name. A name that only ever
holds a secret (an UPPER_SNAKE name ending in PASSWORD, SECRET, TOKEN or COOKIE, a `..._API_KEY`, a YAML `password:`; the name may be the suffix alone, `PASSWORD=`,
`SECRET_KEY=`) masks any plain value after it, not only one that looks random, unless the value is code: a call (an identifier with no digit, or a lower-case one with `_`
or `.` and a digit, followed by `(`: `password = read_password()`, `token: hashlib.sha256(x)`) or a reference (an UPPER_SNAKE name with a `_`, or the name's own last word:
`AUTH_TOKEN = OTHER_CONST`, `{ passphrase = PASSPHRASE }`; a quoted one only after a weak name, `tokenEnv="SOME_ENV"`). A name that ends in name, path, file, ttl, id and the
like holds no secret unless its value is long (20 or more) and random-looking (`TOKEN_ID=<a 33-character mixed string>`). A framework's session cookie name (`sessionid`,
`_<app>_session`, `connect.sid`, `ASP.NET_SessionId`, `__Secure-1PSID`, `.ASPXAUTH`) asks for a random-looking value, and the generic two start a name (`unverified_agent_session`
and `parent_sessionid` are ordinary names).

This is a filter, not a proof: it errs towards masking, it does not look for high-entropy strings on their own (a commit hash is not a
secret) and it cannot know a secret that has no name, no prefix and no shape. The credential-path rule (a step that touched a dotfile
or a credential path keeps nothing of its text) is the second line and lives with the tool steps (tool_io.py uses it).
"""

from __future__ import annotations

import json
import re

# ------------------------------------------------------------------------------------------------------------------------ patterns

PRIVATE_KEY = re.compile(
    r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----|\Z)", re.S)
JWT = re.compile(r"\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")
TOKEN = re.compile(
    r"\b(?:sk-ant-[A-Za-z0-9_-]{20,}|sk-[A-Za-z0-9_-]{32,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}"
    r"|gl(?:pat|dt|rt|cbt|imt|ptt|ft|soat|agent|ffct|oas|wt)-[A-Za-z0-9_-]{16,}|xapp-[A-Za-z0-9-]{10,}|(?:AKIA|ASIA)[0-9A-Z]{16}"
    r"|AIza[0-9A-Za-z_-]{35}|ya29\.[0-9A-Za-z_-]{20,}|npm_[A-Za-z0-9]{36}|pypi-[A-Za-z0-9_-]{50,}"
    r"|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|whsec_[A-Za-z0-9]{16,}|shp(?:at|ca|pa|ss)_[a-f0-9]{32}"
    r"|SG\.[A-Za-z0-9_-]{16,}\.[A-Za-z0-9_-]{16,}|hf_[A-Za-z0-9]{30,}|tskey-[a-z]+-[A-Za-z0-9-]{10,}"
    r"|lin_api_[A-Za-z0-9]{30,}|(?:secret|ntn)_[A-Za-z0-9]{30,})\b")
# Shapes whose characters end in a symbol, or that are a URL: each runs only when the text holds a word it needs (mask_text), so it costs nothing elsewhere.
TOKEN_LOOSE = re.compile(
    r"(?<![A-Za-z0-9_-])(?:ATATT[A-Za-z0-9_+/=-]{30,}|GOCSPX-[A-Za-z0-9_-]{20,}|1//[0-9A-Za-z_-]{30,}|figd_[A-Za-z0-9_-]{30,}"
    # Slack: xoxb/xoxp/xoxa/xoxo/xoxs/xoxr tokens and the xoxc client token, the `d` session cookie (a URL-encoded value, so it holds %, / and =) and xoxe
    r"|xox[a-z]-[A-Za-z0-9%/+=_-]{10,})")
WEBHOOK_URL = re.compile(
    r"(?i)\bhttps?://(?:hooks\.slack\.com/(?:services|workflows|triggers)/[A-Za-z0-9/_-]{20,}"
    r"|(?:ptb\.|canary\.)?discord(?:app)?\.com/api/(?:v\d+/)?webhooks/\d+/[A-Za-z0-9_-]{20,})")
SIGNED_URL = re.compile(r"(?i)([?&;](?:x-amz-signature|x-amz-security-token|x-goog-signature|signature|sig)=)([A-Za-z0-9%+/=_.~-]{16,})")
BEARER = re.compile(r"(?i)\b(Bearer)(\s+)[A-Za-z0-9._~+/=-]{16,}")
BASIC = re.compile(r"\b(Basic)(\s+)(?=[A-Za-z0-9+/]*[0-9=+/])[A-Za-z0-9+/]{16,}={0,2}")
AUTH_HEADER = re.compile(
    r"""(?ix)(["']?\b(?:authorization|proxy-authorization|x-api-key|x-auth-token|x-csrf-token|x-amz-security-token|apikey|x-goog-api-key)["']?\s*[:=]\s*)
        (\\"(?:[^"\\\r\n]|\\[^"\r\n])*?\\"|"(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*'|(?:[^\r\n"'\\]|\\[^"'\r\n])+)""")
COOKIE_HEADER = re.compile(
    r"""(?ix)(["']?(?:\b(?:cookie|set-cookie)|(?<![A-Za-z0-9])cookie[_-]?(?:header|string|str|value))["']?\s*[:=]\s*)(\\"(?:[^"\\\r\n]|\\[^"\r\n])*?\\"|"(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*'|(?:[^\r\n"'\\]|\\[^"'\r\n])+)""")

SECRET_WORDS_HEAD = (r"password|passwd|passphrase|pwd|secret|token|api[_-]?key|apikey|access[_-]?key|private[_-]?key|client[_-]?secret|credential"
                r"|auth[_-]?key|session[_-]?key|signing[_-]?key|encryption[_-]?key|csrf|connection[_-]?string|conn[_-]?str"
                # `SLACK_COOKIE=...`, `cookie_value=...`, `cookie_header=...` and `COOKIE_STR=...` (a name that ENDS in cookie, or in cookie plus value, header, string or str: `COOKIE_NAME`, `cookie_max_age`, `cookieSameSite` and `--affinity-cookie-name` hold a name, a number, a policy or a flag), `AccountKey=...`
                # (an Azure storage key), PHP and Java session ids. Not a bare `session`: `session_id`, `sessionId` and the `session.id` attribute are the store's own join
                # keys and are in every transcript
                r"|cookie(?:[_-]?(?:value|header|string|str))?(?![A-Za-z0-9_.-])|account[_-]?key|phpsessid|jsessionid")
# The cookie names of the common frameworks: Django `sessionid` and `SESSIONID` (case-sensitive, so `sessionId` stays), Express `connect.sid`, Laravel, Rails
# `_<app>_session` (lower case, `_` inside the app name allowed, and it STARTS the name or follows a `.`: `unverified_agent_session` and `parent_sessionid` are
# ordinary names, `CHROME_DEVTOOLS_AXI_SESSION` stays), ASP.NET (`ASP.NET_SessionId` with any prefix, `.ASPXAUTH`) and Google (`__Secure-1PSID`, `__Host-...`).
# They are weak names: only a random-looking value is masked (SESSION_NAME)
SECRET_WORDS = SECRET_WORDS_HEAD + (
    r"|(?<![A-Za-z0-9_-])(?-i:sessionid|SESSIONID)(?![A-Za-z0-9_.-])|connect\.sid(?![A-Za-z0-9_.-])|laravel_session(?![A-Za-z0-9_.-])"
    r"|(?<![A-Za-z0-9_-])(?-i:_[a-z0-9_]+_session)(?![A-Za-z0-9_.-])"
    r"|ASP\.NET_SessionId(?![A-Za-z0-9_.-])|(?-i:ASPXAUTH)(?![A-Za-z0-9_.-])|(?<![A-Za-z0-9_-])(?-i:__(?:Secure|Host)-[A-Za-z0-9_-]+)(?![A-Za-z0-9_.-])")
# What the scanning regex (SECRET_KV) looks for in a name: the same words, but the two generic session names are found anywhere in a name (no look-behind: it made the
# scan 26% slower on the real tool texts). `kv` then asks SECRET_KEY_NAME, the precise form above, about each name found, so `unverified_agent_session` and
# `parent_sessionid` are found here and dropped there.
SECRET_WORDS_LOOSE = SECRET_WORDS_HEAD + (
    r"|(?-i:sessionid|SESSIONID)(?![A-Za-z0-9_.-])|connect\.sid(?![A-Za-z0-9_.-])|laravel_session(?![A-Za-z0-9_.-])|(?-i:_[a-z0-9]+_session)(?![A-Za-z0-9_.-])"
    r"|ASP\.NET_SessionId(?![A-Za-z0-9_.-])|(?-i:ASPXAUTH)(?![A-Za-z0-9_.-])|(?-i:__(?:Secure|Host)-[A-Za-z0-9_-]+)(?![A-Za-z0-9_.-])")
# name, separator, value. The name is a whole run of name characters that contains a secret word (`AWS_SECRET_ACCESS_KEY`, `db.password`,
# `"tokenValue"`): the lookahead finds the word once per run and the run is then taken greedily, so the cost is linear in the text (a name
# written as lazy prefix, word and suffix backtracks quadratically on a long run that holds the word many times).
# The value does not run over a line break to the name of the next entry (`secrets:` then `  db_password: YOUR_PASSWORD_HERE` is a map whose first child is `db_password`, not a value `db_password:`): the separator is
# followed by no run of blank lines and `name:` (the fourteenth Opus review, M2; `_mask_containers` reads the map). The run is written so that no character can be read two ways: the lookahead is linear in a text of
# line breaks (`\s*` before and after a line break was quadratic: 7 s for 20,000 of them).
SECRET_KV = re.compile(
    r"""(?ix)(?<![A-Za-z0-9_.-])(?=[A-Za-z0-9_.-]*(?:""" + SECRET_WORDS_LOOSE + r"""))([A-Za-z0-9_.-]+["']?\s*[:=](?!(?:[^\S\r\n]*\r?\n)+[^\S\r\n]*["']?[A-Za-z0-9_.-]+["']?[ \t]*:(?:[ \t]|\r?\n|$))\s*)
        (\\"(?:[^"\\\r\n]|\\[^"\r\n])*?\\"|"(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*'|(?!=)(?:[^\s;,&"'`<>()\\]|\\[^"'\r\n])+)""")
SECRET_FLAG = re.compile(
    r"""(?ix)(?<![A-Za-z0-9-])(--?(?:[a-z0-9-]*?(?:password|passwd|passphrase|token|secret|api-?key|access-?key|client-?secret|credential|bearer|cookie))
        (?:=|\s+))(\\"(?:[^"\\\r\n]|\\[^"\r\n])*?\\"|"[^"\r\n]*"|'[^'\r\n]*'|(?!-)(?:[^\s"';|&<>\\]|\\[^"'\r\n])+)""")
# `"pass": "<value>"`: the whole name `pass` is a credential name only as a quoted key of an object (`bypass`, `passed` and a bare `pass:` in prose are not), in plain text as in a parsed document.
PASS_KEY = re.compile(r"""(["'])pass\1(\s*:\s*)("(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*')""")
CURL_USER = re.compile(r"(?<![A-Za-z0-9-])(-u\s+|--user[=\s]+)([^\s:\"']+:)([^\s\"']+)")
# `curl ... -b "name=value"`: curl's cookie flag (`-b` alone means other things to git, grep and tar, so the command has to be curl, within 400 characters before it)
CURL_COOKIE = re.compile(
    r"""(?x)(\bcurl\b[^\r\n]{0,400}?(?<![A-Za-z0-9-])-b(?:=|\s+))(\\"(?:[^"\\\r\n]|\\[^"\r\n])*?\\"|"(?:[^"\\\r\n]|\\.)*"|'[^'\r\n]*'|(?:[^\s"';|&<>\\]|\\[^"'\r\n])+)""")
URL_USERINFO = re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://)([^/\s:@\"'<>]+):([^/\s@\"'<>]+)@")
URL_LONE_TOKEN = re.compile(r"(?i)\b([a-z][a-z0-9+.-]*://)([A-Za-z0-9._~-]{20,})@")
EMAIL = re.compile(r"(?<![A-Za-z0-9._%+-])(?!git@)[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}\b")

# `Cookie` and `Set-Cookie` as a header name; and a `name=value` pair (no space around the `=`) as a cookie string holds it (`cookie_string` in `mask_text`).
COOKIE_FIELD = re.compile(r"(?i)cookie|set-cookie")
COOKIE_PAIR = re.compile(r"[^\s=;]+=[^\s;]")
# `cookie` is not listed again here: SECRET_WORDS already has it with its tail rule (a name that ENDS in cookie, or in cookie plus value, header, string or str), so a
# parsed key and the same name in plain text agree: `cookieSameSite`, `cookie_max_age`, `cookieConsent` and `cookieDomain` are settings in both.
SECRET_KEY_NAME = re.compile(r"(?i)(?:" + SECRET_WORDS + r"|authorization|bearer|x-api-key|^pass$)")   # `pass` is a name only as the whole name (`{"pass": "..."}`; `bypass` and `passed` are not)
# A parsed key is a name for certain (plain text may be prose or code: `ROTATE_COOKIES = "https://..."`), so the plural and the jar are cookies there: a list or map with
# a secret string in it (`cookies: [...]`, `cookieJar: {...}`), or any string that is not a placeholder, a short number or a lone URL (a cookie string, JSON text, a
# tab-separated cookie jar line). A lone URL is what a settings key such as `ROTATE_COOKIES` holds; a URL with a credential in it is masked by the URL rules anyway.
COOKIES_KEY = re.compile(r"(?i)(?:cookies(?:[_-]?jar)?|cookie[_-]?jar)$")
# ... and of those, the names that plainly ARE the cookies: `cookies`, `cookieJar`, `session.cookies`, `request_cookies`. A name that only ends in Cookies after a word (`acceptCookies`,
# `thirdPartyCookies`, `sameSiteCookies`, `blockCookies`) is a setting as often as it is data, so a string under it is kept only when it is a single short word (`all`, `block`,
# `Lax`, `none`: SETTING_WORD); anything else (a pair, JSON text, a tab-separated jar line, a long or mixed string) is masked as it always was.
COOKIES_NAME = re.compile(r"(?i)(?:^|[._-])(?:cookies(?:[_-]?jar)?|cookie[_-]?jar)$")
SETTING_WORD = re.compile(r"[A-Za-z][A-Za-z_-]{0,15}")
LONE_URL = re.compile(r"(?i)[a-z][a-z0-9+.-]*://\S*")
# A name that holds a count or a kind, not a secret, although it contains "token": `input_tokens`, `max_tokens`, `cache_read_input_tokens`, `reasoning_token_count`, `token_type`.
# A plural `tokens` is a count only after a word that says what is counted (`input_tokens`): `api_tokens`, `refresh_tokens`, `access_tokens` and a bare `tokens` list credentials
# (a JSON number under any of them is never masked, so a count under a bare `tokens` is still left alone).
class _Tail:
    """A name rule that reads only the end of a name: the rules for a count or a kind look at the last words of a name, and a name is a run of characters a harness chose, so a run
    of tens of thousands of name characters (a tool result can hold one) is cut to its last NAME_WINDOW characters before the pattern runs. The pattern is also linear: no word is
    followed by a quantifier that another quantifier repeats."""
    NAME_WINDOW = 80

    def __init__(self, pattern: str):
        self.pattern = re.compile(pattern)

    def search(self, name: str):
        # from a position, not from a slice: `^` then still means the real start of the name, so a cut cannot make the middle of a word the start of one (a name of 100
        # letters ending in `input...tokens` is not an `input_tokens` count because the window begins at its `input`)
        return self.pattern.search(name, max(0, len(name) - self.NAME_WINDOW))


COUNT_NAME = _Tail(r"(?i)(?:(?:^|[^a-z])(?:input|output|max|min|total|prompt|completion|reasoning|thinking|cache|cached|audio|image|text|prediction|accepted|rejected|context|budget|"
                   r"remaining|used|usage|num)[a-z_-]*tokens|tokens?[_-]?(?:count|limit|usage|used|budget|total|type|ttl|expires[a-z_]*))$")
# A name that ends in what says it holds a name, a place, a duration or an identifier: `COOKIE_NAME`, `TOKEN_FILE`, `API_KEY_PATH`, `auth_token_ttl`, `cookieConsentId`.
# (`secret_id`, `PHPSESSID` and `JSESSIONID` are the exceptions: they end in what looks like the tail and are credentials.)
NAME_TAIL = re.compile(r"(?i)[_.-](?:name|path|domain|prefix|extension|file|arg|age|ttl|id)$")
NAME_TAIL_CAMEL = re.compile(r"[a-z0-9](?:Name|Path|Domain|Prefix|Extension|File|Arg|Age|Ttl|Id)$")
# `token_endpoint`, `token_url`, `tokenUri`, `auth_token_url`: the place an OAuth server issues tokens, and the only URL name whose secret word is the bare `token` (`secret_url`,
# `password_url`, `api_key_url` and `connection_string_url` can hold a capability URL, so they stay credential names). Its value is exempt only as a lone URL with no userinfo, query or fragment.
TOKEN_URL_NAME = re.compile(r"(?i)token[_.-]?(?:endpoint|url|uri)$")
SECRET_ID = re.compile(r"(?i)(?:secret[_.-]?id|php[_.-]?sess[_.-]?id|j[_.-]?session[_.-]?id)$")
# A name that only ever holds a secret, so any value that is not a reference is masked, whatever it looks like: an UPPER_SNAKE name ending in one
# of these (a KEY only when the name also says what kind), and the `password:` key of a YAML or INI file.
# The name may be the suffix alone (`PASSWORD=`, `TOKEN=`, `SECRET_KEY=`, `API_KEY=`).
STRONG_UPPER = re.compile(r"^(?:[A-Z][A-Z0-9_]*)?(?:PASSWORD|PASSWD|PASSPHRASE|SECRET|TOKEN|COOKIE)$|^(?:[A-Z][A-Z0-9_]*)?(?:API|ACCESS|SECRET|PRIVATE|AUTH|SIGNING|ENCRYPTION|SESSION|MASTER|LICENSE|APP|ACCOUNT)_KEY$")
# A value that is itself an UPPER_SNAKE name (`OTHER_CONST`, `SUPABASE_AUTH_TOKEN`, `PASSPHRASE`) is a reference to a secret held elsewhere (code, a config key), not a
# secret: unquoted when it holds `_` or is the name's own last word, quoted when it holds `_` and the name is not a strong one (`_secret_like`).
UPPER_REF = re.compile(r"^[A-Z][A-Z_]*[A-Z]$")
STRONG_LOWER = frozenset(("password", "passwd", "passphrase", "pwd"))
NAME_PART = re.compile(r"[A-Za-z0-9_.-]+")
PLACEHOLDER = re.compile(r"(?ix)^(?:\$[{(]?[A-Za-z_]\w*[})]?|%[A-Za-z_]\w*%|<[^>]*>|\[masked[^\]]*\]|\*{3,}|x{4,}|your[_-].*|.*_here|none|null|nil|true|false|undefined|string|\.\.\.?"
                         r"|change[_-]?me|example|placeholder|redacted|dummy|password|secret|token|required|optional)$")
# The cookie names above, tested on a whole name: a value after one is masked only when it looks random, and a UUID is a session id, not a session cookie.
SESSION_NAME = re.compile(r"(?:^|\.)(?:sessionid|SESSIONID|connect\.sid|laravel_session|_[a-z0-9_]+_session|(?i:ASP\.NET_SessionId)|ASPXAUTH|__(?:Secure|Host)-[A-Za-z0-9_-]+)$")
GENERIC_SESSION_NAME = re.compile(r"(?:^|\.)(?:sessionid|SESSIONID)$")
# The same names as the END of any name, for the three the text rule matches after any prefix (laravel_session, connect.sid, ASP.NET_SessionId): a prefix does not make
# `x_ASP.NET_SessionId` a name that holds an identifier (`_plain_name`). The generic `sessionid` and `_<app>_session` are not here: they are names only at the start of a
# name (SECRET_WORDS), and `parent_sessionid` is an identifier like any other that ends in Id.
SESSION_NAME_SUFFIX = re.compile(r"(?:connect\.sid|laravel_session|(?i:ASP\.NET_SessionId))$|(?:^|\.)(?:sessionid|SESSIONID|_[a-z0-9_]+_session)$")
UUID = re.compile(r"(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
IDENTIFIER = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*$")

MARK = "[masked:%s]"

# The words each rule needs somewhere in the (lower-cased) text before it is worth running (mask_text).
AUTH_HEADER_WORDS = ("authorization", "x-api-key", "x-auth-token", "x-csrf-token", "x-amz-security-token", "apikey", "x-goog-api-key")
SECRET_GATE = re.compile(r"password|passwd|passphrase|pwd|secret|token|key|credential|csrf|conn|cookie|sessid|jsessionid|session|\.sid|psid|aspxauth")


def _bump(counts: dict, kind: str, by: int = 1) -> None:
    counts[kind] = counts.get(kind, 0) + by


def _unquote(value: str) -> tuple[str, str, str]:
    if len(value) >= 4 and value.startswith('\\"') and value.endswith('\\"'):  # a value inside a JSON string: \"...\"
        return '\\"', value[2:-2], '\\"'
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[0], value[1:-1], value[0]
    return "", value, ""


def _strong_name(name: str) -> bool:
    return name in STRONG_LOWER or bool(STRONG_UPPER.match(name))


def _long_random(value: str | None) -> bool:
    """Whether <value> looks like a credential and not like a name, a path or an identifier: 20 characters or more in one piece, not a path or a URL, and random-looking
    (`_random_value`). A short value after `tokenId` is an id; a 33-character mixed string after `TOKEN_ID` is a token somebody named badly."""
    if not value:
        return False
    value = value.strip()
    return len(value) >= 20 and not re.search(r"\s", value) and not value.startswith(("/", "~", ".", "$")) and "://" not in value and _random_value(value)


def _plain_name(name: str, value: str | None = None) -> bool:
    """Whether a name that contains a secret word still holds something that is not a secret: a count or a kind (`input_tokens`, `token_type`), or a name, a path, a
    file, a duration or an identifier (`COOKIE_NAME`, `TOKEN_FILE`, `auth_token_ttl`, `tokenId`). A name that only ends like one of those (`TOKEN_ID`, `api_key_id`,
    `SECRET_ARG`) is still read when its <value> is a long random string (`_long_random`)."""
    if COUNT_NAME.search(name):
        return True
    if value is not None and TOKEN_URL_NAME.search(name) and LONE_URL.fullmatch(value.strip()) and not re.search(r"[@?#]", value):
        return True
    if SECRET_ID.search(name) or SESSION_NAME_SUFFIX.search(name):   # a framework's session cookie name can end in Id (`ASP.NET_SessionId`)
        return False
    return bool(NAME_TAIL.search(name) or NAME_TAIL_CAMEL.search(name)) and not _long_random(value)


def _is_rule(value: str) -> bool:
    """Whether <value> is a drawn line and not a secret: one rule character repeated (`-----------------` in a table, `********`, `~~~~`). A value of mixed symbols, or in
    another alphabet, is a password like any other."""
    value = value.strip()
    return len(value) >= 3 and len(set(value)) == 1 and value[0] in "-=_~*|+:.#"


def _last_word(name: str) -> str:
    return re.split(r"[_.-]", name)[-1].lower()


def _cookie_done(inner: str) -> bool:
    """Whether a cookie string is already masked: every `;`-separated part, stripped, is exactly `name=[masked:<kind>]`. Anything else (a pair a rule left, text after
    a marker, a part with no `=`) means the whole value is masked, so a rule that masked one pair cannot leave its neighbours in clear."""
    parts = [part.strip() for part in inner.split(";") if part.strip()]
    return bool(parts) and all(re.fullmatch(r"[^=;\s]+=\[masked:[a-z_]+\]", part) for part in parts)


def _call_name(value: str) -> bool:
    """Whether <value> reads as the name of a function that is about to be called: an identifier with no digit (`read_password_from_vault`, `getpass.getpass`), or
    a lower-case one that holds `_` or `.` with its digit (`get_password2`, `hashlib.sha256`). `Pa55w0rd` and `Pass_w0rd2024` before a `(` are the start of a password."""
    if not IDENTIFIER.match(value):
        return False
    return not re.search(r"[0-9]", value) or (("_" in value or "." in value) and value == value.lower())


def _secret_like(inner: str, quoted: bool, name: str = "") -> bool:
    """Whether the value after a secret-looking name is a secret and not a placeholder, an empty value or a piece of code."""
    inner = inner.strip()
    if not inner or PLACEHOLDER.match(inner) or _is_rule(inner):
        return False
    if name and SESSION_NAME.search(name):
        # quoted or not: `sessionid="..."` is a cookie; a UUID after the generic `sessionid` is a join key, but after `connect.sid` or `laravel_session` it is the credential
        return _random_value(inner) and not (UUID.match(inner) and GENERIC_SESSION_NAME.search(name))
    if quoted:
        # `tokenEnv="VIDEO_ACCESS_TOKEN"` names a variable, but only a weak name says so: after a name that only holds a secret, a quoted value is the secret
        # (`DB_PASSWORD="CORRECT_HORSE_BATTERY"`)
        reference = bool(UPPER_REF.match(inner)) and "_" in inner and not _strong_name(name)
        return len(inner) >= 4 and not reference
    if len(inner) < 8 or re.search(r"[()\[\]{}]", inner):
        return False
    if UPPER_REF.match(inner) and ("_" in inner or inner.lower() == _last_word(name)):
        return False   # `AUTH_TOKEN = SUPABASE_AUTH_TOKEN`, `{ passphrase = PASSPHRASE }`; `TOTP_SECRET=JBSWYDPEHPKPXPAB` has neither, so it is a value
    if name and _strong_name(name) and "." not in inner and "://" not in inner:
        return True  # `GMAIL_APP_PASSWORD=abcdefghijklmnop`, `password: hunterhunter`: the name says it is a secret, so a plain word is one too
    return _random_value(inner)


def _random_value(inner: str) -> bool:
    """Whether an unquoted value looks like a secret and not like code or a word: eight characters or more, no brackets, and a digit, two kinds of symbol, or mixed case."""
    if len(inner) < 8 or re.search(r"[()\[\]{}]", inner):
        return False
    has_digit = bool(re.search(r"[0-9]", inner))
    if IDENTIFIER.match(inner) and not has_digit:  # `self.token = token_value`: code, not a secret
        return False
    symbols = set(re.findall(r"[-_/+=!@#$%^*~:]", inner))
    return has_digit or len(symbols) >= 2 or bool(re.search(r"[A-Z]", inner) and re.search(r"[a-z]", inner) and len(inner) >= 12)


# A list or a map under a credential-named key in plain text (the review found 112 such results in the full history against 7 inside one whole JSON document): `API_KEYS =
# ["..."]`, `passwords = ["...", "x"]`, `API_KEYS = ("...",)`, `config: {"credentials": {"pass": "..."}}` after an HTTP status line or in NDJSON, and a YAML list under `api_keys:`.
# The value is masked the way a parsed credential field is: every string in it, up to the closer (the keys of a map stay), within a bound; when no closer comes, only the opener's
# own line and the lines indented deeper than the key are read, never the rest of the text.
CONTAINER_OPEN = re.compile(r"[:=][ \t]*[\[{(]")
YAML_LIST_OPEN = re.compile(r":[ \t]*(?:#[^\r\n]*)?\r?\n(?:[ \t]*(?:#[^\r\n]*)?\r?\n)*(?=[ \t]*-[ \t]+)")
YAML_SKIP = re.compile(r"(?:[ \t]*(?:#[^\r\n]*)?\r?\n)+")
YAML_ITEM = re.compile(r"([ \t]*-[ \t]+)([^\r\n]*)(\r?\n|$)")
YAML_LINE = re.compile(r"([^\r\n]*)(\r?\n|$)")
YAML_KEY_LINE = re.compile(r"(?i)([ \t]*(?:-[ \t]+)?(?:key|value)[ \t]*:[ \t]*)([^\r\n]*)")
# A quoted string has two readings and they disagree on a backslash before a closing quote (`['a\', 'b']`): as an escape (Python, JS, JSON: the string runs on) or as a letter (YAML,
# SQL, shell: the string ends). Neither can be trusted for text of unknown origin, so every reader of the rule reads both and a string either finds is a string: the strings
# masked are those of both readings (overlapping ones as one range), a comment starts only outside the strings of both, and a list ends where the later of its two ends is.
QUOTED = re.compile(r"\"(?:[^\"\\\r\n]|\\.)*\"|'[^'\r\n]*'")                    # a backslash is a letter inside single quotes
QUOTED_ESCAPED = re.compile(r"\"(?:[^\"\\\r\n]|\\.)*\"|'(?:[^'\\\r\n]|\\.)*'")   # a backslash escapes the next character inside single quotes too
TUPLE_OF_STRINGS = re.compile(r"""\(\s*(?:"[^"\n]*"|'[^'\n]*')(?:\s*,\s*(?:"[^"\n]*"|'[^'\n]*'))*(?:\s*,)?\s*\)""")   # one way to read each run of spaces: linear on a long one
CONTAINER_BOUND = 20_000   # how far after a list that never closed the strings that look like secrets are masked
LIST_BOUND = 400_000       # how far a list's closer is looked for (a list of thousands of strings is longer than CONTAINER_BOUND): a list longer than this is masked over the rest of its own line and the lines that continue it
# The characters the closer searches of one text may read in all (`_container_end`): each opener looks up to CONTAINER_BOUND characters ahead for its closer, in two readings, so a text
# of thousands of openers that never close (grep output of `API_KEYS = [` lines: 4,000 of them took 12 CPU-seconds) read the same stretch again for each. The budget is a small
# multiple of the text and a floor that lets a few lists look all the way; an opener that finds it spent is read as an unclosed list, its own line and the lines indented under it.
SCAN_BUDGET_FACTOR = 8
SCAN_BUDGET_FLOOR = 4 * CONTAINER_BOUND
YAML_ITEMS = 200   # the items of a YAML list masked one by one; the items past them are each masked whole (`_mask_yaml_rest`)
NAME_RUN = 200   # the most characters of a name that are read before a separator: a longer run is not a name a harness chose, and the rules for a name are quadratic in a run of underscores


def _name_before(text: str, at: int) -> str:
    """The name that stands before the separator at <at> (spaces, then one quote, are skipped): the run of name characters, possibly empty."""
    end = at
    while end > 0 and text[end - 1] in " \t":
        end -= 1
    if end > 0 and text[end - 1] in "\"'":
        end -= 1
    start = end
    while start > max(end - NAME_RUN, 0) and (text[start - 1].isalnum() or text[start - 1] in "_.-"):
        start -= 1
    return text[start:end]


# A cursor is called a token and is not a credential (`pageToken`, `nextPageToken`, `page_token`, `snapshotToken`, `syncToken`): a list or a map under one is a schema or a
# response, not a secret.
CURSOR_NAME = re.compile(r"(?i)(?:page|next|prev|previous|cursor|continuation|sync|snapshot|resume|delta)[_-]?tokens?$")
# A list or a map under a name that ends, after a separator, in what says it lists names or places (`CREDENTIAL_DIRS`, `secret_names`, `token_fields`) holds those, not secrets.
# Not here: `keys` (`api_keys` is a list of credentials), `ids` (`secret_ids`), and what holds values (`env`, `vars`, `variables`, `headers`, `refs`).
LISTS_NAMES = re.compile(r"(?i)[_.-](?:dirs?|folders?|paths?|files?|names?|types?|kinds?|fields?|columns?|patterns?|globs?|extensions?|prefix(?:es)?)$")
# The name a list or a map is a credential list by: the secret word ENDS the name (`api_keys`, `refresh_token`, `credentials`, `fooSecret`, `AWS_SECRET_ACCESS_KEY`), with at most a
# plural and one word that says the list holds the values (`password_env`, `token_headers`, `credentialRefs`, `secret_ids`). A secret word inside a longer name is not enough
# (`token_endpoint_auth_methods_supported`, `output_tokens_details`, `css-tokenizer`, `credentials_required`, `refresh_token_present`, `token_keys`): the review found those held
# words, paths and format strings, and 4 of 776 masks on the live store looked random.
CONTAINER_NAME = re.compile(r"(?i)(?:" + SECRET_WORDS + r"|authorization|bearer|x-api-key)s?(?:[_.-]?(?:env|headers?|refs?|ids?|values?|vars?|list|map))?$")
# A string that is only the name of an environment variable or a constant (`GITHUB_TOKEN`, `SLACK_BOT_TOKEN`): UPPER_SNAKE with a `_`, and a secret word in it. A list of names of
# credentials in code or configuration (`secrets: ["GITHUB_TOKEN"]`) holds no credential. A lower-case or mixed-case word is not exempt: `correct_horse_battery` is a password.
NAME_ONLY = re.compile(r"[A-Z]{1,12}[0-9]{0,2}(?:_[A-Z]{1,12}[0-9]{0,2})+")   # words, with at most two digits after the letters (`OAUTH2_TOKEN`, `S3_SECRET_KEY`): not a run of letters and digits
# A string that is a reference to a value held elsewhere and not a value: a GitHub Actions or Helm expression (`${{ secrets.X }}`, `{{ .Values.key }}`), a shell variable (`${X}`),
# a format string (`%s`, `%(name)s`).
# an UPPER_SNAKE constant that may end in a number (`AWS_REGION_2`, `DB_HOST_V2`), which NAME_ONLY (every part starts with letters) does not read: parts of letters with at most two digits after
# them, or a number of at most two digits; at most six parts and 64 characters (a string with a run of letters and digits in a part is not a name: the security review)
UPPER_NAME = re.compile(r"(?=.{1,64}$)[A-Z]{2,12}[0-9]{0,2}(?:_(?:[A-Z]{1,12}[0-9]{0,2}|[0-9]{1,2})){1,5}")
# A printf verb with at most a short flag, width and precision (`%s`, `%v`, `%-5d`, `%08.3f`, `%(name)s`): a format string and not a value. A `{{ ... }}` expression holds no `}}` inside
# (`{{a}}hunter2{{b}}` is not one expression: a secret between two of them is not a reference).
FORMAT_VERB = re.compile(r"%(?:\([A-Za-z_]\w*\))?[-+ #0]?[0-9]{0,3}(?:\.[0-9]{1,3})?[sdvxXfFeEgGqQtTcpbBoUria]")
TEMPLATE = re.compile(r"\$?\{\{(?:(?!\}\}).)*\}\}|\$\{[^{}]*\}|" + FORMAT_VERB.pattern)
# What the value of a `pass` key is when `pass` is a test or a check result and not a password (`{"pass": "yes"}`, `"pass": "PASS"`, a table of checks): a status word, in any case.
PASS_STATUS = frozenset(("yes", "no", "y", "n", "true", "false", "on", "off", "pass", "passed", "fail", "failed", "ok", "okay", "skip", "skipped", "none", "null", "na", "n/a", "error",
                         "warn", "warning", "success", "unknown", "pending", "unset", "default", "required", "optional"))
# The keys of a map under a singular `secret` whose values name or describe the secret and are not it.
SECRET_MAP_NAMES = frozenset(("name", "type", "kind", "namespace", "secretname", "secret_name", "description", "label"))
# The name of a key as a list of key names holds it (`token_keys = ["access_token", "api_key"]`): lower-case words, letters only, joined by `_`, `-` or `.`.
KEY_NAME_ITEM = re.compile(r"[a-z]+(?:[_.-][a-z]+)+")
# An identifier that clearly names a field, in a list of key names with no secret word in it (`SESSION_KEYS = ("session.id", "conversation.id", "conversation_id")`): at most one lower-case
# word, then a `.` or an `_`, then a word that names an identifier (`id`, `uuid`, `name`, `type`, `email`; `key` after an `_`). No digit, no capital, no dash: a passphrase of words is written
# with dashes or spaces, one written with `_` or `.` (`plain_words_in_a_row`, `correct.horse.battery`) does not end in such a word or has more words before it, and is still masked.
KEY_IDENTIFIER = re.compile(r"[a-z]+(?:\.[a-z]+)?\.(?:ids?|uuids?|names?|types?|emails?)|[a-z]+(?:_[a-z]+)?_(?:ids?|uuids?|names?|types?|keys?)")
# The name of a file that holds credentials, in a list of the files to leave out or to look for (`[".env", "id_rsa", "credentials.json", "server.pem"]`). Lower case only and no digit, so
# a value cannot pass for one by wearing a dot or an extension (`.Xk9aBq7ZrT2vLm`, `Pr0dS3cret.cfg`): a dotfile of the well-known kinds (`.env` and `.env.production`, `.npmrc`, `.pgpass`),
# lower-case words with an extension of the kind such files have, or one of the well-known names without one. It is the name of an item of a list, never the value of a key
# (`_is_credential_item`: <key> is empty for a list item).
FILE_NAME_ITEM = re.compile(r"\.(?:env(?:\.[a-z]+)?|npmrc|pypirc|pgpass|netrc|yarnrc|gitconfig|git-credentials|htpasswd|dockercfg|s3cfg|boto|bashrc|zshrc|profile)"
                            r"|[a-z]+(?:[_-][a-z]+)*\.(?:json|pem|key|crt|cer|p12|pfx|jks|keystore|ya?ml|toml|ini|env|conf|cfg|txt|xml|properties|ppk|pub|asc|gpg|crl|csr|der|p8|kdbx)"
                            r"|id_(?:rsa|dsa|ecdsa|ed25519)(?:\.pub)?|credentials|known_hosts|authorized_keys|netrc")


# `tokens` ends a name that holds design tokens, a tokenizer's words or a model's counts as often as credentials (`tokens`, `design_tokens`, `theme.tokens`): a list or a map under it is a
# credential list only after a word that says so (`api_tokens`, `access_tokens`, `refresh_tokens`, `authTokens`), and is otherwise read as a weak name.
PLURAL_TOKENS = re.compile(r"(?i)tokens$")
# The words that name who the tokens open. The distinctive ones count wherever they stand in the name, in any case (`userAPITokens`, `myGitHubTokens`, `slackbot_tokens`, `apitokens`).
CREDENTIAL_TOKEN_WORDS = ("api", "access", "refresh", "auth", "authentication", "bearer", "session", "client", "oauth", "secret", "private", "personal", "csrf", "jwt", "login", "device",
                          "service", "user", "admin", "root", "master", "deploy", "publish", "signing", "webhook", "github", "gitlab", "slack", "slackbot", "discordbot", "telegrambot", "discord",
                          "npm", "pypi", "aws", "gcp", "azure", "google", "stripe", "openai", "anthropic", "twilio", "sendgrid", "vault")
# The short ones end other words (`grid`, `fluid`, `hybrid`, `android` end in `id`; `specific`, `pacific` in `ci`; `robot` in `bot`), and a name that holds a grid's or a theme's design tokens
# (`grid_tokens`) is not a list of credentials: they count only as a whole word of the name: it starts the name or follows a `_`, a `.` or a `-` (any case), or it is capitalized after a
# lower-case letter or a digit (`idTokens`, `slackBotTokens`).
CREDENTIAL_TOKEN_SHORT_WORDS = ("id", "ci", "bot")
CREDENTIAL_TOKENS = re.compile(r"(?i:(?:" + "|".join(CREDENTIAL_TOKEN_WORDS) + r")[_.-]?tokens$)"
                               r"|(?:(?i:(?:^|[_.-])(?:" + "|".join(CREDENTIAL_TOKEN_SHORT_WORDS) + r"))|(?<=[a-z0-9])(?:" + "|".join(w.capitalize() for w in CREDENTIAL_TOKEN_SHORT_WORDS) + r"))[_.-]?(?i:tokens)$")


def _container_tier(name: str) -> str | None:
    """How a list or a map under <name> is read: `strong` when the name says its value is a credential list (the secret word ends the name, `CONTAINER_NAME`: `api_keys`,
    `credentials`, `refresh_tokens`), and every string in it that is not a placeholder or a reference is masked; `weak` when the name only holds a secret word somewhere
    (`token_endpoint_auth_methods_supported`, `API_KEYS_PROD`, `tokens`, `design_tokens`, `*_SECRETS_JSON`), and only a string that is long and looks random is masked (a map of
    secrets under such a name is still found; a list of words, paths or metadata is left alone); None for any other name, and for a count, a cursor, a list of names and a
    name that ends in what says it holds a name or a place (`input_tokens`, `pageToken`, `token_names`, `cookie_path`)."""
    if len(name) >= NAME_RUN:   # a run of 200 name characters or more is cut where `_name_before` stopped reading it; no harness names a list so, and a cut must not make its tail a plain name: read it as a credential
        return "strong"
    if not name or COUNT_NAME.search(name) or CURSOR_NAME.search(name) or LISTS_NAMES.search(name) or _plain_name(name):
        return None
    if CONTAINER_NAME.search(name) or name.lower() == "pass":   # `pass` is a name only as the whole name
        return "weak" if PLURAL_TOKENS.search(name) and not CREDENTIAL_TOKENS.search(name) else "strong"
    return "weak" if SECRET_KEY_NAME.search(name) else None


HEADING_STRONG = re.compile(r"(?i)(?<![\w.-])(?:passwords?|passphrases?|passcodes?|secrets?|credentials?|api[ _-]?keys?)(?![\w-])")
HEADING_WEAK = re.compile(r"(?i)(?<![\w.-])tokens?(?![\w-])")
HEADING_LENGTH = 120   # the longest heading line read for a credential word


def _heading_tier(text: str, at: int) -> str | None:
    """How a YAML list under a heading that names a credential somewhere before its colon is read ("Passwords you must use:", "Keep these API keys safe:", "Admin passwords (keep private):":
    the thirteenth Opus review, N5): `strong` for a heading with a password, a passphrase, a secret, credentials or API keys in it, `weak` for tokens (a design token is a word, a list of
    them is no secret), None for any other, for a heading that is not one line of at most HEADING_LENGTH characters, and for a line that holds a sentence end before its colon. The name
    right before the colon is read by `_container_tier` first; this is for the line whose last word is not the credential word."""
    line = text[text.rfind("\n", 0, at) + 1:at]
    if len(line) > HEADING_LENGTH or re.search(r"[.!?]\s", line):
        return None
    if HEADING_STRONG.search(line):
        return "strong"
    return "weak" if HEADING_WEAK.search(line) else None


def _credential_name(name: str) -> bool:
    """Whether <name> says its value is a credential list (`_container_tier`: strong)."""
    return _container_tier(name) == "strong"


SPAN_WINDOW = 2000   # how far either way on its line a markdown code span is looked for
YAML_KEY_COLUMN = re.compile(r"[ \t]*(?:-[ \t]+)*")
# There is no exemption for a bullet that reads as prose (the twelfth Codex review, must-fix 3): a passphrase can be a sentence (`the quick brown fox jumps over the lazy dog`), no test of
# its words tells it from a rule (`never reuse it`), and the store cannot ask. Every item of a YAML list under a credential name is read as a value, whatever heading stands over it
# ("Rules for the password:" included): an ambiguous item is masked, and the display loss is bullets of instructions under a heading that names a credential.


SPAN_LINE = 600   # the longest line a markdown code span is looked for on: prose is short, and a long line (JSON-escaped text, minified code) has backticks that pair by luck


def _code_span(text: str, at: int) -> tuple[int, int] | None:
    """(where the text of the markdown code span that holds <at> starts, where it ends) when <at> stands inside one on its own line (a run of backticks, the text, a run of as many
    again; an unmatched run is an ordinary character), else None. Only a short line is read (SPAN_WINDOW either way, and the line no longer than SPAN_LINE), and one whose backtick
    runs do not pair up (an odd number of them outside the strings) is not read at all: its pairing is a guess, and masking that takes a backtick out of a line changes the guess,
    so a text would be masked differently the second time (a hook's copy of a source file, written as one escaped line, was)."""
    bounds = _short_line_bounds(text, at)
    if bounds is None or "`" not in text[bounds[0]:bounds[1]]:
        return None
    line_start, line_end = bounds
    begin, end = max(line_start, at - SPAN_WINDOW), min(line_end, at + SPAN_WINDOW)
    # A backtick inside a quoted string (either reading) is part of the string, as it can be of a value: it opens and closes no span. The strings are read as `_container_end` reads
    # them: before the opener and after it are two readings that never pair a quote across it, so the span and the list see the same strings.
    line = text[begin:end]
    cut = at - begin
    before, after = _string_spans(line[:cut]), _string_spans(line[cut:])
    runs = [(m.start() + begin, len(m.group())) for m in re.finditer(r"`+", line)
            if not any(a <= m.start() < b for a, b in before) and not any(a <= m.start() - cut < b for a, b in after)]
    if len(runs) % 2:
        return None
    i = 0
    while i < len(runs):
        start, width = runs[i]
        closer = next((j for j in range(i + 1, len(runs)) if runs[j][1] == width), None)
        if closer is None:
            return None   # a run with no partner of its width: the pairing is a guess
        inside = (start + width, runs[closer][0])
        if inside[0] <= at < inside[1]:
            return inside
        if at < inside[0]:
            return None
        i = closer + 1
    return None


def _short_line_bounds(text: str, at: int) -> tuple[int, int] | None:
    """(the start, the end) of the line of <at> when it is at most SPAN_LINE characters, else None. Both searches stop SPAN_LINE characters away from <at>, so a long line costs
    the same as a short one however long it is (a text of one huge line and thousands of backticks is not quadratic)."""
    low = max(0, at - SPAN_LINE - 1)
    found = text.rfind("\n", low, at)
    if found < 0 and low > 0:
        return None
    start = found + 1
    high = min(len(text), at + SPAN_LINE + 1)
    end = text.find("\n", at, high)
    if end < 0:
        if high < len(text):
            return None
        end = len(text)
    return (start, end) if end - start <= SPAN_LINE else None


INLINE_BEFORE = 200   # how far before an opener on its line the backtick that opens its inline code span may stand
INLINE_AFTER = 3      # how far after it the backtick that closes the span may stand (`API_KEYS = [` in backticks: the closer is the next character)
INLINE_NAME = re.compile(r"[\"']?[A-Za-z0-9_.-]+[\"']?[ \t]*[:=]?[ \t]*")   # all that the span holds before the opener: the name and its separator
INLINE_LIST_ITEM = "\"'[{(]`"   # a character that makes what follows the span read as more of the list and not as prose (after a comma too: ``API_KEYS = [`, "x"``)


def _inline_span_end(text: str, at: int) -> int | None:
    """Where the inline code span that an opener at <at> ends, on a line too long for `_code_span`, or None. Whatever the length of the line, an opener that is the last thing in a code
    span (`` `API_KEYS = [` ``, in a paragraph that is one line of thousands of characters, as this repo's own docs are written) ends its list at the span's closing backtick, and what
    follows is prose. It is read locally, so a long line costs what a short one does, and only for what a mention looks like: the backtick that opens the span stands within
    INLINE_BEFORE characters on the same line and holds nothing but the name and its separator before the opener (a template string before the list, `x = `a`; API_KEYS = [`b`, ...]`, is
    not one), the closing backtick follows the opener within INLINE_AFTER characters, and what comes after it does not read as another item (a quote, a bracket, another backtick: also after a comma). Anything else is read as a list that never closed, as before the rule."""
    low = max(0, at - INLINE_BEFORE)
    newline = text.rfind("\n", low, at)
    before = text.rfind("`", newline + 1 if newline >= 0 else low, at)
    if before < 0 or not INLINE_NAME.fullmatch(text, before + 1, at):
        return None
    after = text.find("`", at + 1, at + 1 + INLINE_AFTER)
    if after < 0 or "\n" in text[at:after]:
        return None
    follows = text[after + 1:after + 1 + 40].lstrip(" \t")
    if follows[:1] == ",":   # a comma is prose ("`API_KEYS = [`, which ...") unless an item comes after it
        follows = follows[1:].lstrip(" \t")
    if follows[:1] and follows[:1] in INLINE_LIST_ITEM:
        return None
    return after


def _short_line(text: str, at: int) -> bool:
    """Whether the line of <at> is short enough for its backticks to be read as code spans (SPAN_LINE): on a longer one they are ordinary characters."""
    return _short_line_bounds(text, at) is not None


def _skip_code_span(text: str, i: int, limit: int) -> int:
    """The index after the markdown code span that opens at the backtick run at <i> (on its own line, before <limit>), or after the run when none closes it."""
    width = 1
    while i + width < limit and text[i + width] == "`":
        width += 1
    line_end = text.find("\n", i, limit)
    line_end = limit if line_end < 0 else line_end
    mark = "`" * width
    pos = i + width
    while True:
        k = text.find(mark, pos, line_end)
        if k < 0:
            return i + width
        if text[k - 1] != "`" and text[k + width:k + width + 1] != "`":
            return k + width
        pos = k + 1


def _comment_at(text: str, i: int) -> bool:
    """Whether a comment starts at <i>: `#` or `//` at the start of a line or after a space (a URL's `//` and a colour's `#` follow a letter or a quote and are not one)."""
    ch = text[i]
    return (ch == "#" or (ch == "/" and text.startswith("//", i))) and (i == 0 or text[i - 1] in " \t\n")


def _container_end(text: str, start: int, escapes: bool = True, budget: list | None = None) -> tuple[int, bool]:
    """(the index after the closer of the `[`, `{` or `(` at <start>, True), reading strings (quotes and escapes) as strings and a comment (`#` or `//` after a space, to the end
    of its line) as a comment, so a bracket or an apostrophe in one is not read. When no closer comes within the bound (a text that was cut, a closer the text never had, a bracket
    the reading cannot tell from the list's own) the end is that of the part that is read as the list: the opener's own line and the lines indented deeper than the line of the key,
    and False. The rest of the text up to the bound is then read for strings that look like secrets only (`_mask_random_strings`), not for every string: a list that stays open must
    not make every quoted word to the end of a tool result a secret (38 lists did, and 412 of the first rule's 776 masks were theirs), and must not leave an unindented item in clear.
    <budget> (a one-element list: the characters the searches of this text may still read, `SCAN_BUDGET_FACTOR`) is spent as the search reads; a search that finds it spent reads
    nothing and answers as for a list that never closed."""
    depth, quote, i = 0, "", start
    limit = min(len(text), start + LIST_BOUND)
    bound = limit if start + LIST_BOUND < len(text) else None   # the search ends where the text goes on: what follows is not looked at
    span = _code_span(text, start)
    if span:
        limit = min(limit, span[1])   # an opener inside a markdown code span ends where the span does: what follows is prose, and a closer in another span is not this list's
    elif not _short_line(text, start):
        inline = _inline_span_end(text, start)   # the same on a long line, where the pairing of backticks is a guess but this one is local
        if inline is not None:
            limit = min(limit, inline)
    reach = limit if budget is None else min(limit, start + max(budget[0], 0))
    unsure = False
    spent = reach < limit   # the budget ends this search before its bound: whatever it did not read is read as the closer might be there
    try:
        while i < reach:
            ch = text[i]
            if ch == "`" and not quote:
                if _short_line(text, i):   # a code span (or a JavaScript template string) on a short line is skipped whole: a bracket in it is no closer
                    i = _skip_code_span(text, i, reach)
                    continue
                unsure = True   # on a long line a backtick may open a span the closer hides in: a closer found after one is not trusted
            if quote:
                if ch == "\\" and (escapes or quote == '"'):   # (`escapes` False: a backslash is a letter inside single quotes)
                    i += 2
                    continue
                if ch == quote or ch == "\n":   # a quote does not run over a line: a stray apostrophe in prose must not swallow the closer
                    quote = ""
            elif ch in "\"'":
                quote = ch
            elif _comment_at(text, i):
                newline = text.find("\n", i, reach)
                if newline < 0:
                    break
                i = newline
                continue
            elif ch in "[{(":
                depth += 1
            elif ch in "]})":
                depth -= 1
                if depth == 0:
                    if unsure:   # fail closed: the list is read as one that never closed, to the later of this closer and the end of its own line and the lines under it; a closer on a later line does not stretch it over the prose between (the eighth Opus review)
                        end = _open_list_end(text, start, limit)
                        own_line_end = text.find("\n", start, limit)
                        end = max(i + 1, end) if own_line_end < 0 or i < own_line_end else end
                        line_end = text.find("\n", end, limit)
                        if line_end >= 0 and _continuation_end(text, line_end, limit) > line_end:   # and the lines under it that read as more of the list (an item to a line with no indentation: the thirteenth Opus review, S3)
                            end = _continuation_end(text, line_end, limit)
                        return end, False
                    return i + 1, True
            i += 1
        if bound is not None and limit == bound and not spent:   # no closer within the bound, and the text goes on: the rest of the list's own line and the lines that continue it are the list's too, masked as such
            line_end = text.find("\n", limit)
            return _continuation_end(text, len(text) if line_end < 0 else line_end, len(text), BOUND_CONTINUATION_LINES), False
        if spent:   # the budget ended the search before its bound, so where the closer is, if there is one, was not seen: everything up to the bound is read as the list (the twelfth Codex review, must-fix 3)
            return limit, False
        return _open_list_end(text, start, limit), False
    finally:
        if budget is not None:
            budget[0] -= max(min(i, reach) - start, 0)


CONTINUATION_LINES = 200
BOUND_CONTINUATION_LINES = 100_000   # the lines read as more of a list that is longer than LIST_BOUND (a line is read once: the work is linear)
CONTINUATION_START = re.compile(r"[ \t]*[\"'`\]})]")   # (a line that starts with a backtick is a template string item: the fourteenth Opus review, S2)


def _continuation_end(text: str, end: int, limit: int, lines: int | None = None) -> int:
    """<end> (the end of the part of an unclosed list that is read) moved over the lines after it that read as more of the list (a line that starts with a quote or a closing bracket:
    a list written one item to a line with no indentation), up to CONTINUATION_LINES of them and <limit>. Only a search the budget cut short uses it: it could not look for the closer,
    so the lines that the closer would have enclosed are masked as a list's rather than left to the weaker rule for the text after one."""
    for _ in range(lines if lines is not None else CONTINUATION_LINES):
        if end >= limit or text[end:end + 1] != "\n":
            break
        following = text.find("\n", end + 1, limit + 1)
        line_end = following if following >= 0 and following < limit else limit
        if not CONTINUATION_START.match(text, end + 1, line_end):
            break
        end = line_end
    return end


def _open_list_end(text: str, start: int, limit: int) -> int:
    """The end of the part of an unclosed list that is read: the end of the opener's line, then each following line that is indented deeper than the line of the key (the lines of a
    list or a map written one item to a line), never past <limit>. A line that is blank or not indented deeper ends it."""
    key_line = text[text.rfind("\n", 0, start) + 1:start]
    indent = len(key_line) - len(key_line.lstrip(" \t"))
    end = text.find("\n", start, limit)
    tick = text.find("`", start, limit if end < 0 else end)
    if tick >= 0:
        return tick   # a bracket inside a markdown code span ends where the span does: what follows is prose
    if end < 0:
        return limit
    while end < limit:
        following = text.find("\n", end + 1, limit + 1)
        line = text[end + 1:following if following >= 0 else limit]
        if not line.strip() or len(line) - len(line.lstrip(" \t")) <= indent:
            break
        end = following if following >= 0 and following < limit else limit
        if end == limit:
            break
    return end


def _is_credential_item(item: str, name: str = "", opener: str = "", key: str = "", depth=None) -> bool:
    """Whether a string held by a credential-named list or map is one: anything but a placeholder, a short number, a drawn line, the name of a credential
    (`GITHUB_TOKEN`), a reference to a value held elsewhere (`${{ secrets.X }}`, `%s`), the name of a key in a list of key names (`token_keys = ["access_token"]`: lower-case
    words with a secret word in them, no digit; under a name that ends in `keys`, a dotted identifier or an `_` one that ends in `id`, `name` and the like, `KEY_IDENTIFIER`), the name of a file that holds credentials
    (`.env`, `id_rsa`, `server.pem`), or, in a map under a singular `secret`, the value of a key that names or types the secret (<key>: `name`, `type`, ...) when it
    has no digit (a Kubernetes `secret: {name: app-secret}` names a secret; the value of `key` or `value` is the secret). <depth>, when given, is a function that says how many
    brackets are open at the string (the text rules read a map's strings at any depth and have to count it): the `id` and the `name` of a typed reference are kept only one map in
    (`{"<type>": {"id": ..., "name": ...}}`), as in a parsed document (`_credential_leaves`); a `name` directly under `credentials` is a value."""
    item = item.strip()
    if NAME_ONLY.fullmatch(item) and SECRET_KEY_NAME.search(item):   # the name of a credential, not a credential
        return False
    if not item or PLACEHOLDER.match(item) or (item.isdigit() and len(item) < 8) or _is_rule(item) or TEMPLATE.fullmatch(item):
        return False
    if re.search(r"(?i)keys?$", name) and ((KEY_NAME_ITEM.fullmatch(item) and SECRET_KEY_NAME.search(item)) or KEY_IDENTIFIER.fullmatch(item)):   # `access_token`, `api_key`, `session.id`: the name of a key, not `correct-horse-battery`
        return False
    if not key and len(item) <= 64 and FILE_NAME_ITEM.fullmatch(item):   # `.env`, `id_rsa`, `server.pem` as an item of a list: the name of a file that holds credentials, not a credential
        return False
    if opener == "{" and re.split(r"[_.-]", name)[-1].lower() in ("credentials", "credential") and key.lower() in ("id", "name") and (depth is None or depth() == 2):
        return False   # a map of references to credentials (n8n: `{"<type>": {"id": ..., "name": "Basic Auth"}}`): the id and the name say which credential, not what it is
    return not (opener == "{" and re.split(r"[_.-]", name)[-1].lower() == "secret" and key.lower() in SECRET_MAP_NAMES and not re.search(r"[0-9]", item))


def _depth_profile(line: str) -> list[int]:
    """For each index of <line> (and one past its end), how many brackets (`{` and `[`) are open before it, not counting any inside a string: one pass over the line. The last item is
    the line's net change."""
    inside = bytearray(len(line))
    for a, b in _string_spans(line):
        inside[a:b] = b"\x01" * (b - a)
    profile, depth = [0] * (len(line) + 1), 0
    for index, char in enumerate(line):
        profile[index] = depth
        if not inside[index]:
            depth += (char in "{[") - (char in "}]")
    profile[len(line)] = depth
    return profile


def _string_spans(line: str) -> list[tuple[int, int]]:
    """The (start, end) of every quoted string either reading finds in <line>, sorted, the same span once."""
    return sorted({(m.start(), m.end()) for pattern in (QUOTED, QUOTED_ESCAPED) for m in pattern.finditer(line)})


def _code_part(line: str) -> int:
    """Where the code of <line> ends: the index of the first comment that starts outside every string either reading finds (the strings that are masked are the strings that
    are not comment, whatever escapes they hold), else its length."""
    spans = _string_spans(line)
    for i, ch in enumerate(line):
        if ch in "#/" and _comment_at(line, i) and not any(a <= i < b for a, b in spans if a <= i):
            return i
    return len(line)


def _key_before(line: str, at: int) -> str:
    """The key of the `"key": ` that stands just before a value at <at> in <line> (its last 80 characters are read), or ''."""
    found = re.search(r"""["']?([A-Za-z_][\w.-]*)["']?\s*:\s*$""", line[max(0, at - 80):at])
    return found.group(1) if found else ""


def _mask_strings(body: str, found: list, name: str = "", opener: str = "", random_only: bool = False, weak: bool = False) -> str:
    """<body> (a list or a map literal) with each string value masked; a string that is a map's key, a placeholder, a short number or one of the other things `_is_credential_item`
    leaves stays, and so does a comment. A list of bare items (a YAML flow list, `api_keys: [abc12345, def67890]`) has each item that is random-looking masked too. With <random_only>
    (the text after a list that never closed) or <weak> (a list under a weak name, `_container_tier`) only a string that looks like a secret (`_long_random_string`) is masked."""
    profiles: dict[int, list[int]] = {}   # the depth profile of each line, made when a string asks for its depth (once per line: the work is linear in the body)
    starts: list[int] = []   # how many brackets are open at the start of each line

    def depth_at(number: int, a: int) -> int:
        if not starts:
            open_now = 0
            for text in lines:
                starts.append(open_now)
                open_now += _depth_profile(text)[-1] if ("{" in text or "[" in text or "}" in text or "]" in text) else 0
        if number not in profiles:
            profiles[number] = _depth_profile(lines[number])
        return max(0, starts[number] + profiles[number][a])

    def worth(line: str, a: int, b: int, number: int) -> bool:
        inner = line[a + 1:b - 1]
        if line[b:b + 8].lstrip().startswith(":") or not _is_credential_item(inner, name, opener, _key_before(line, a), lambda: depth_at(number, a)):
            return False
        if random_only and NOT_A_SECRET_SHAPE.fullmatch(inner.strip()):
            return False
        if weak and UPPER_NAME.fullmatch(inner.strip()):
            return False   # an UPPER_SNAKE name with a digit (`AWS_REGION_2`, `DB_HOST_V2`) is a name: a random string is not written with `_` between short upper-case words
        return not (random_only or weak) or _long_random_string(inner)

    lines = body.split("\n")
    for number, line in enumerate(lines):
        code = _code_part(line)
        chosen = [(a, b) for a, b in _string_spans(line[:code]) if worth(line, a, b, number)]
        merged: list[list[int]] = []
        for a, b in chosen:   # a string either reading finds is masked; two that overlap are one range
            if merged and a < merged[-1][1]:
                merged[-1][1] = max(merged[-1][1], b)
            else:
                merged.append([a, b])
        out, at = [], 0
        for a, b in merged:
            found[0] += 1
            out += [line[at:a], line[a] + MARK % "secret" + line[b - 1]]
            at = b
        lines[number] = "".join(out) + line[at:]
    masked = "\n".join(lines)
    return _mask_bare_items(masked, found, name, weak) if opener == "[" and not random_only else masked


# Shapes that read as random and are not secrets, in the text after a list that never closed (only what looks like a secret is masked there, and these are everywhere in a result:
# the dates, versions and ids of the lines that follow): a UUID, an ISO date or time, a short version. Not a hexadecimal digest: a 32-character hex string is as often an API key as a
# hash, and over-masking a commit hash after a list that never closed is the safer error (the security review).
NOT_A_SECRET_SHAPE = re.compile(r"(?i)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?)?"
                                r"|v?\d{1,4}(?:\.\d{1,4}){1,3}(?:-(?:alpha|beta|rc|dev|pre)(?:\.\d{1,3})?)?")


# A part of a name written as words: a lower-case word, a Capitalized one, a short acronym, a short number, or camel-case words of three letters or more joined (`brand`, `Regular`, `SF`,
# `500`, `ProDisplay`). The letters of a random string alternate (`AbCdEfGh`), and a camel-case word of two letters is not a word.
NAME_WORD = re.compile(r"[a-z]+|[A-Z][a-z]{2,}|[A-Z]{1,5}|[0-9]{1,4}|(?:[A-Z]{1,5}|[A-Z][a-z]{2,})(?:[A-Z][a-z]{2,})+")
CAMEL_WORDS = re.compile(r"(?:[A-Z]{1,5}|[A-Z][a-z]{2,})(?:[A-Z][a-z]{2,})+")


def _made_of_words(item: str) -> bool:
    """Whether <item> is a name written as words and not a random string: parts joined by `-`, `_` or `.` that are each a word or a short number and at least two of them words of three
    letters or more (`acme-color-brand-500`, `Inter-Regular`, `font_size_4`), or camel-case words of three letters or more with no separator (`SFProDisplay`, `InterRegular`). A
    random string has no such parts: its letters and digits mix inside one (`aaaabbbb1111`, `AbCd3fGh1jKl`), its letters alternate in case (`AbCdEfGhIjKl`), and a token with dashes
    between random runs (`AbCd-3fGh-1jKl`) has runs that are not words. Only the two tiers that read a string by how it looks use this (`_long_random_string`)."""
    parts = re.split(r"[-_.]", item)
    if len(parts) == 1:
        return bool(CAMEL_WORDS.fullmatch(item))
    return all(NAME_WORD.fullmatch(part) for part in parts if part) and sum(1 for part in parts if len(part) >= 3 and part.isalpha()) >= 2


def _long_random_string(item: str) -> bool:
    """Whether a string reads as a secret and nothing else: twelve characters or more in one piece, not a path, a URL or a reference, not a name written as words
    (`_made_of_words`: `acme-color-brand-500`, `SFProDisplay-Semibold`), and random-looking (`_random_value`)."""
    item = item.strip()
    return (len(item) >= 12 and not re.search(r"\s", item) and not item.startswith(("/", "~", ".", "$", "sha512-", "sha384-", "sha256-", "sha1-")) and "://" not in item
            and not _made_of_words(item) and _random_value(item))   # (a package lock's integrity string, `sha512-...`, is a hash of a file and not a credential)


def _mask_bare_items(body: str, found: list, name: str, weak: bool = False) -> str:
    """The items of a list that are not strings, not lists or maps and not code: `[abc12345, def67890]` in YAML flow style. An item is masked when it looks like a secret (eight
    characters or more with a digit, two kinds of symbol or mixed case) and is not a name of a credential or a reference."""
    inner, depth, quote, begin, pieces, done = body[1:-1] if body.endswith("]") else body[1:], 0, "", 0, [], 0
    offset = 1
    spans = []
    for i, ch in enumerate(inner + ","):
        if quote:
            if ch == quote or ch == "\n":
                quote = ""
        elif ch in "\"'":
            quote = ch
        elif ch in "[{(":
            depth += 1
        elif ch in "]})":
            depth -= 1
        elif ch == "," and depth == 0:
            spans.append((begin, i))
            begin = i + 1
    for begin, end in spans:
        raw = inner[begin:end]
        item = raw.strip()
        ticks = len(item) > 2 and item[0] == "`" and item[-1] == "`" and "`" not in item[1:-1]   # a template string: its text is the item, its backticks stay
        if ticks:
            item = item[1:-1]
        if not item or item[0] in "\"'[{(" or any(c in item for c in "\"'[](){}:`") or " " in item or item.startswith("#"):
            continue
        if not _is_credential_item(item, name, "[") or NAME_ONLY.fullmatch(item) or not _secret_like(item, False) or (weak and not _long_random_string(item)):
            continue
        found[0] += 1
        at = begin + (len(raw) - len(raw.lstrip())) + int(ticks)
        pieces += [inner[done:at], MARK % "secret"]
        done = at + len(item)
    if not pieces:
        return body
    tail = inner[done:]
    return body[:offset] + "".join(pieces) + tail + (body[-1] if body.endswith("]") else "")


YAML_COMMENT_TAIL = re.compile(r"[ \t]*|[ \t]+#.*", re.S)


def _yaml_quote_readings(value: str) -> list:
    """The readings of the quoted scalar <value> starts (one for a single-quoted scalar, two for a double-quoted one: a backslash escapes the next character, or it does not), each as
    (the offset of the closing quote, what follows it) when the scalar closes under that reading and as None when it does not."""
    quote = value[0]
    readings = []
    for escapes in ((True, False) if quote == '"' else (False,)):
        at = 1
        closed = False
        while at < len(value):
            char = value[at]
            if escapes and char == "\\":
                at += 2
                continue
            if char == quote:
                if quote == "'" and value[at + 1:at + 2] == "'":
                    at += 2
                    continue
                closed = True
                break
            at += 1
        readings.append((at, value[at + 1:]) if closed else None)
    return readings


def _yaml_quoted(value: str):
    """(quote, the text between the quotes, what follows) when <value> is one quoted scalar and nothing else but, perhaps, a comment (`'<value>'  # prod`), else None. Read as the text of
    an unknown origin has to be (the two readings of a quoted string, above): a double-quoted scalar ends at its first quote after a backslash escape, or at its first quote, and a single-quoted one at the first
    quote that is not doubled; the reading that gives the longer scalar is the one taken, so what is masked is never less than either reading holds. A quoted key (`"k": v`) is no scalar:
    its colon follows the closing quote. The thirteenth Codex review, must-fix 5: a quote followed by `: ` inside the scalar was read as a mapping item and the item was returned as written."""
    if not value or value[0] not in "\"'":
        return None
    best = None
    for reading in _yaml_quote_readings(value):
        if reading is not None and YAML_COMMENT_TAIL.fullmatch(reading[1]) and (best is None or reading[0] > best[0]):
            best = reading
    if best is None:
        return None
    return value[0], value[1:best[0]], best[1]


def _yaml_quote_open(value: str) -> bool:
    """Whether the quoted scalar <value> starts is still open at its end under any reading of its escapes: the scalar goes on to the next line, and the lines after it are its text (the least
    that is masked is the most that either reading holds, `_yaml_quoted`; where the scalar ends is read the other way round, so a reading that closes it early never leaves the rest in clear)."""
    return any(reading is None for reading in _yaml_quote_readings(value))


def _mask_yaml_item(content: str, found: list, name: str = "", weak: bool = False) -> str:
    lead = content[:len(content) - len(content.lstrip())]
    value = content.strip()
    tail = ""
    if " #" in value and value[:1] not in "\"'":
        bare = value.split(" #", 1)[0].rstrip()
        value, tail = bare, content[len(lead) + len(bare):]
    scalar = _yaml_quoted(value)   # a quoted scalar is a value whatever punctuation it holds: parsed before the colon of a mapping is looked for
    if scalar is not None:
        quote, inner, tail = scalar
    else:
        # A quote that is not closed, a quoted text with more after it and a flow collection are one item, masked whole: a colon inside them is text (the fourteenth Opus review, N1). A quoted key
        # (`"k": v`) and a plain `key: value` are mapping items, read by the rules for a name and a value (`key:` and `value:` lines by `_mask_yaml_map_line`).
        text_item = value[:1] in ("[", "{") or (value[:1] in "\"'" and YAML_QUOTED_KEY.match(value) is None)
        if not text_item and (not value or value.endswith(":") or ": " in value):
            return content
        quote, inner = "", value
    if not _is_credential_item(inner, name) or (weak and not _long_random_string(inner)):
        return content
    found[0] += 1
    return lead + quote + MARK % "secret" + quote + tail


def _mask_yaml_map_line(line: str, found: list, name: str = "", weak: bool = False) -> str:
    """A `key: <value>` or `value: <value>` line of a map in a list under a credential name (`- id: x` / `  key: <value>`): the value is masked. The other names are read by the
    rules for a name and a value (`password:`, `token:`) like any line."""
    match = YAML_KEY_LINE.fullmatch(line)
    if not match:
        return line
    return match.group(1) + _mask_yaml_item(match.group(2), found, name, weak)


YAML_BLOCK_HEADER = re.compile(r"[|>](?:[+-][0-9]?|[0-9][+-]?)?(?:[ \t]+#.*)?")   # `|`, `>-`, `|2`, `>+1  # note`: the line that opens a block scalar
YAML_KEY_PART = r"""(?:"[^"\r\n]*"|'[^'\r\n]*'|[^\s#:\-"'\[{][^:\r\n]*)"""   # a key: quoted, or a run of text that holds no colon
YAML_KEY_SHAPE = re.compile(r"[ \t]*(?:-[ \t]+)*" + YAML_KEY_PART + r":(?:[ \t]|$)")   # a line that opens a mapping entry (`name: x`, `items:`), not text that goes on (a colon and a tab is none: `_mask_yaml_item` reads such an item as a scalar too)
YAML_KEY_VALUE = re.compile(r"[ \t]*(?:-[ \t]+)*" + YAML_KEY_PART + r":[ \t]*([^\r\n]*)")
YAML_QUOTED_KEY = re.compile(r"""(?:"[^"\r\n]*"|'[^'\r\n]*')[ \t]*:(?:[ \t]|$)""")
YAML_STORED_FORM = re.compile(r"([ \t]*\[masked:[a-z_]+\][ \t]+)(?=\S)")   # `[masked:secret] <value>`: what the deployed writer left of a block map (the name of the first child taken for the value of its parent)
YAML_MAP_OPEN = re.compile(r":[ \t]*(?:#[^\r\n]*)?\r?\n(?=[ \t]*(?:#[^\r\n]*)?\r?\n|[ \t]+[^\s#])")   # a key line's colon at the end of its line, and a child or a comment or blank line after it (the lines between the key and its first child are skipped once by `_mask_block_maps`: the fifteenth Opus review, S2)
YAML_CHILD = re.compile(r"[ \t]+[^\s#]")   # the first line of a map's children: indented, and no comment
# A line a block map opens under that is code, not a key (the fifteenth Opus review, S1: `if not token:` and `class Credentials:` opened a map, and the code under them lost the text after each colon).
# Only positive evidence of code counts, so an ambiguous line is read as a key and its children are masked (a heading such as `My passwords:`, a key with a colon in it): a lower-case keyword and a space
# at the start (after dashes, bullets, quote marks, a diff's `+` and the line number a viewer prints), a diff hunk header, a comparison, `=>`, `&&`, `||`, a spaced `=` or an `=` before a quote, or an identifier directly followed by `(`. A bracket
# after a word (`Passwords (work):`) and a word with an `=` in it (`env=prod secrets:`) are not code. Under such a line the map is read at the weak tier: only a long random-looking value is masked. A shape of code that none of these names is read as a key, and loses its display.
CODE_KEYWORDS = ("if", "elif", "else", "for", "foreach", "while", "until", "unless", "class", "struct", "enum", "impl", "interface", "def", "fn", "func", "function", "case", "switch", "match", "when",
                 "with", "try", "except", "catch", "finally", "async")
CODE_LINE = re.compile(r"(?:[ \t]*(?:[-*>+][ \t]*|\d+[:.)\t\u2192][ \t]*)*(?:" + "|".join(CODE_KEYWORDS) + r")[ \t]+\S|.*(?:==|!=|<=|>=|=>|&&|\|\||[ \t]=[ \t]|=['\"`]|\w\())")
HUNK_HEADER = re.compile(r"[ \t]*@@@?[ \t]+-\d+(?:,\d+)?(?:[ \t]+[-+]\d+(?:,\d+)?)+[ \t]+@@@?")   # `@@ -3,6 +3,7 @@`: what git puts after it is the nearest top-level line of the file, and that is read as any line is (the sixteenth Opus review, R2)


def _open_string(text: str, start: int, end: int) -> int:
    """Where the text a string still open at <end> holds begins, for the line <text>[<start>:<end>] (a `\"\"\"`, `\'\'\'`, a backtick, or a quote that nothing closes before <end>); <start> when no string is open there. A
    quote between two letters is an apostrophe (`don't`, `the user's`), not a string. The sixteenth Opus review, R1: YAML that opens inside a string on a line of code (`cfg = yaml.safe_load(\"\"\"credentials:`) is read from the
    string's own start, where what follows the opener is a key."""
    at = start
    while at < end:
        char = text[at]
        if char not in "\"'`":
            at += 1
            continue
        if char == "'" and at > start and text[at - 1].isalpha() and text[at + 1:at + 2].isalpha():
            at += 1
            continue
        opener = char * 3 if text.startswith(char * 3, at, end) and char != "`" else char
        close, scan = -1, at + len(opener)
        while scan < end:
            if text[scan] == "\\" and char != "`":
                scan += 2
                continue
            if text.startswith(opener, scan, end):
                close = scan
                break
            scan += 1
        if close < 0:
            return at + len(opener)
        at = close + len(opener)
    return start


def _is_code_line(text: str, start: int, end: int) -> bool:
    """Whether the key line <text>[<start>:<end>] is code (`CODE_LINE`), after a diff hunk header (`HUNK_HEADER`). When the line leaves a string open (`_open_string`), the text after the opener has to read as code
    too (`f(\"\"\"if not token:` is code, `cfg = load(\"\"\"credentials:` is a key): the strong tier wins whenever the line and the string disagree, so a prose heading with a quote and a keyword in it
    (`He said \"if you need passwords:`) is not read as code (the automated security review of the string-opener commit)."""
    hunk = HUNK_HEADER.match(text, start, end)
    base = hunk.end() if hunk else start
    if CODE_LINE.match(text, base, end) is None:
        return False
    line_end = text.find("\n", end)
    inner = _open_string(text, base, len(text) if line_end < 0 else line_end)   # (where the physical line ends: a string that closes after the colon, `for x in ("a", "  # passwords: # b"):`, is no string left open)
    return inner == base or inner > end or CODE_LINE.match(text, inner, end) is not None


def _scalar_opening(value: str):
    """How the scalar that starts with <value> (what follows a dash or a `key:`) goes on past its line: "block" (`|` or `>`, the lines under it are its text), "quote" (a quoted scalar that is
    not closed on its line: the lines up to the closing quote are its text) or "plain" (a plain scalar, which a deeper line may continue); None for an empty value, a flow collection, an anchor,
    a tag, an alias, a comment. The fourteenth Codex review, must-fix 6: the lines of a multi-line scalar under a credential list were read as map lines, and a line that is not `key: value` was
    returned as written."""
    value = value.strip()
    if not value:
        return None
    if YAML_BLOCK_HEADER.fullmatch(value):
        return "block"
    if value[0] in "\"'":
        return "quote" if _yaml_quote_open(value) else None
    return None if value[0] in "[{#&*!%@`" else "plain"


SINGLE_KEY = re.compile(r"""[ \t]*(?:-[ \t]+)*("[^"\r\n]*"|'[^'\r\n]*'|[^\s#:"'\[{][^\s:]*):""")   # a key of one word (a name, perhaps dotted) or a quoted key, and its colon


def _empty_opening(line: str, value: str, weak: bool):
    """`_scalar_opening` of <value>, the text after the colon of the key line <line>, and "plain" when the key has no value on its line: a deeper line that is no key is then the key's scalar (`openai:` /
    `    <value>`), and it is masked as the text of a scalar (the fifteenth Opus review, S2, and the last shape of the fourteenth Codex review's must-fix 6: `- name: prod` / `value:` / the secret on the next
    deeper line). A deeper line that is a key is an entry of a map under the key, read as every entry is. Only in a map of credentials (not at the weak tier, where code is read: measured on the real texts, the
    lines under `except Exception as exc:` and `if not token:` were the pieces it masked) and only for a key of one word that is no code keyword (`else:` and `try:` are code)."""
    opening = _scalar_opening(value)
    if opening or value.strip() or weak:
        return opening
    key = SINGLE_KEY.match(line)
    return "plain" if key is not None and key.group(1).strip("\"'") not in CODE_KEYWORDS else None


def _mask_yaml_text_line(line: str, found: list, name: str, weak: bool) -> str:
    """A line that is text of a multi-line scalar of a credential list: everything after its indentation (and the dashes of a list in it) is masked, or kept when it is a placeholder or a
    reference as an item would be (`_is_credential_item`). It is never read as a mapping entry: a block scalar holds any text."""
    indent = line[:len(line) - len(line.lstrip(" \t"))]
    body = line[len(indent):]
    dashes = ""
    while body.startswith("- "):
        dashes, body = dashes + body[:2], body[2:].lstrip(" \t")
    inner = body.strip()
    if not inner or not _is_credential_item(inner, name) or (weak and not _long_random_string(inner)):
        return line
    found[0] += 1
    return indent + dashes + MARK % "secret"


def _yaml_quote_closes(quote: str, line: str) -> bool:
    """Whether <line>, a later line of a quoted scalar the first line left open, closes it under every reading of the escapes (`_yaml_quote_open`): a line a reading does not close leaves the
    scalar open for it, and the lines after it are masked as its text."""
    return not _yaml_quote_open(quote + line.strip())


def _mask_yaml_entry(line: str, found: list, name: str, weak: bool, all_keys: bool = False) -> tuple:
    """(the line as masked, how the scalar its key opens goes on, the column of the key, the quote it opened) for a line of the region of a list item or of a block map that may be a map entry
    (`key: value`, `password: |`, `- id: x`): the entry the item rules read (`_mask_yaml_map_line`, the names `key` and `value`), and the start of a quoted value that goes on past the line, which is
    the text's own start. With <all_keys> (the block map under a credential name: its children are the credentials, whatever they are called) the value of every key is masked, a block
    scalar keeps its header and its text is masked by the lines under it, a dash item that is no entry is text, and the stored form the deployed writer left (`[masked:secret] <value>`) loses
    its value (the fourteenth Opus review, M2)."""
    shown = _mask_yaml_map_line(line, found, name, weak)
    held = YAML_KEY_VALUE.match(line) if YAML_KEY_SHAPE.match(line) is not None else None
    if held is None:
        if all_keys:
            stored = YAML_STORED_FORM.match(line)
            if stored is not None and not YAML_STORED_FORM.fullmatch(line[:stored.end()] + ""):
                tail = line[stored.end():]
                if not PLACEHOLDER.match(tail.strip()) and _is_credential_item(tail, name) and not (weak and not _long_random_string(tail.strip())):
                    found[0] += 1
                    return line[:stored.end()] + MARK % "secret", None, 0, ""
            elif line.lstrip(" \t").startswith("- "):
                return _mask_yaml_text_line(line, found, name, weak), None, 0, ""
        return shown, None, 0, ""
    value = held.group(1)
    opening = _empty_opening(line, value, weak)
    if opening == "quote" and shown == line and _is_credential_item(value, name):
        found[0] += 1
        shown = line[:held.start(1)] + MARK % "secret"
    elif all_keys and shown == line and opening != "block" and value.strip() and not value.lstrip().startswith("#"):
        masked = _mask_yaml_item(value, found, name, weak)
        shown = line[:held.start(1)] + masked
    return shown, opening, YAML_KEY_COLUMN.match(line).end(), value.strip()[:1]


def _yaml_region(text: str, cursor: int, dash_indent: int, parent: int, opening, quote: str, found: list, name: str, weak: bool, all_keys: bool = False) -> tuple:
    """(the masked text of the lines under an item or a key, where they end, whether a line break ends the last): the lines indented deeper than <dash_indent> from <cursor> on. A scalar that
    goes on past its line (<opening>: a block, a quoted or a plain scalar, `_scalar_opening`) has its lines masked as text; the other lines are map entries (`_mask_yaml_entry`)."""
    chunk, newline = "", True
    while newline and cursor < len(text):
        following = YAML_LINE.match(text, cursor)
        line = following.group(1)
        indent = len(line) - len(line.lstrip(" \t"))
        if not line.strip():   # a blank line stays in the region when a block or a quoted scalar goes on under it
            ahead, hold = cursor, ""
            while ahead < len(text) and not YAML_LINE.match(text, ahead).group(1).strip():
                step = YAML_LINE.match(text, ahead)
                hold += step.group(0)
                if not step.group(2):
                    break
                ahead = step.end()
            nxt = YAML_LINE.match(text, ahead).group(1) if ahead < len(text) else ""
            deeper = len(nxt) - len(nxt.lstrip(" \t"))
            if nxt.strip() and ((opening and deeper > (dash_indent if opening == "quote" else parent) and (opening != "plain" or YAML_KEY_SHAPE.match(nxt) is None))
                                or (all_keys and deeper > dash_indent)):   # (a block map under a credential name goes on past a blank line to a child that is indented deeper than its key)
                chunk += hold
                cursor = ahead
                continue
            break
        if indent <= dash_indent:
            break
        newline = following.group(2)
        if opening == "block" and indent > parent:
            chunk += _mask_yaml_text_line(line, found, name, weak) + newline
        elif opening == "quote":
            chunk += _mask_yaml_text_line(line, found, name, weak) + newline
            if _yaml_quote_closes(quote, line):
                opening = None
        elif opening == "plain" and indent > parent and YAML_KEY_SHAPE.match(line) is None:
            chunk += _mask_yaml_text_line(line, found, name, weak) + newline
        else:   # a map line may open a scalar of its own (`password: |`): its text goes on under the key
            shown, opening, parent, quote = _mask_yaml_entry(line, found, name, weak, all_keys)
            chunk += shown + newline
        cursor = following.end()
    return chunk, cursor, newline


def _mask_containers(text: str, counts: dict) -> str:
    """<text> with the strings of every list or map that stands under a credential-named key masked (a map's keys are kept), and the items of a YAML list under one."""
    found = [0]
    pieces: list[str] = []
    done = 0
    tail_until = 0   # the text up to here follows a list that never closed: only what looks like a secret is masked in it
    budget = [SCAN_BUDGET_FLOOR + SCAN_BUDGET_FACTOR * len(text)]   # what the closer searches of this text may read in all

    def gap(begin: int, stop: int) -> str:
        cut = min(stop, tail_until)
        if cut > begin:
            return _mask_strings(text[begin:cut], found, random_only=True) + text[max(begin, cut):stop]
        return text[begin:stop]

    for opener in CONTAINER_OPEN.finditer(text):
        name = _name_before(text, opener.start())
        if opener.start() < done or text.startswith("[masked:", opener.end() - 1) or not (tier := _container_tier(name)):
            continue   # (a marker an earlier rule left after the name is not a list)
        start = opener.end() - 1
        (end, closed), (end_literal, closed_literal) = _container_end(text, start, budget=budget), _container_end(text, start, escapes=False, budget=budget)
        end, closed = max(end, end_literal), closed and closed_literal   # the later end of the two readings: a bracket one reading hides in a string is a closer for the other
        if text[start] == "(" and not TUPLE_OF_STRINGS.fullmatch(text[start:end]):
            continue   # a tuple of strings is a list; any other parenthesis is a call or an expression
        pieces += [gap(done, start), _mask_strings(text[start:end], found, name, text[start], weak=tier == "weak")]
        done = end
        if not closed:
            tail_until = max(tail_until, min(len(text), start + CONTAINER_BOUND))
    if done:
        text = "".join(pieces) + gap(done, len(text))
    if "\n" in text and "- " in text:
        pieces, done = [], 0
        for opener in YAML_LIST_OPEN.finditer(text):
            name = _name_before(text, opener.start())
            if opener.start() < done or not (tier := _container_tier(name) or _heading_tier(text, opener.start())):
                continue
            weak = tier == "weak"
            cursor, items, item_indent = opener.end(), [], None
            key_line = text.rfind("\n", 0, opener.start()) + 1
            key_column = YAML_KEY_COLUMN.match(text, key_line, opener.start()).end() - key_line   # where the key starts, after the dashes of a list item it belongs to
            while len(items) < YAML_ITEMS:
                skipped = YAML_SKIP.match(text, cursor)   # blank and comment lines between the items
                at = skipped.end() if skipped else cursor
                item = YAML_ITEM.match(text, at)
                if not item:
                    break
                lead, first, newline = item.group(1), item.group(2), item.group(3)
                dash_indent = len(lead) - len(lead.lstrip(" \t"))
                # A dash that stands left of the key's column (the first item) or left of the first item (the later ones) is a sibling: a step of the list the key is in. That is the only
                # evidence the list is over; any other indentation (further in, uneven, a tab among spaces) keeps masking, as a hand-edited file may hold it.
                if "\t" not in lead and dash_indent < (key_column if item_indent is None else item_indent):
                    break
                item_indent = dash_indent if item_indent is None else min(item_indent, dash_indent)
                # How the item's value goes on past its line: a scalar item (`- text`) holds its text, a map item (`- key: value`) the value of its key, at the column of the key.
                masked = _mask_yaml_map_line(lead + first, found, name, weak) if YAML_KEY_LINE.fullmatch(lead + first) else lead + _mask_yaml_item(first, found, name, weak)
                held = YAML_KEY_VALUE.match(first) if YAML_KEY_SHAPE.match(first) is not None else None
                if held is not None:   # `- key: value`: the item's text is the value of its key, at the column of the key
                    opening, parent, quote = _empty_opening(first, held.group(1), weak), len(lead), held.group(1).strip()[:1]
                    if opening == "quote" and masked == lead + first and _is_credential_item(held.group(1), name):   # the start of a quoted text that goes on is the text's own start
                        found[0] += 1
                        masked = lead + first[:held.start(1)] + MARK % "secret"
                else:
                    opening, parent, quote = _scalar_opening(first), dash_indent, first.strip()[:1]
                chunk = text[cursor:at] + masked + newline
                cursor = item.end()
                if newline:   # the lines of the item: the lines indented deeper than its dash
                    more, cursor, newline = _yaml_region(text, cursor, dash_indent, parent, opening, quote, found, name, weak)
                    chunk += more
                items.append(chunk)
                if not newline:
                    break
            if len(items) >= YAML_ITEMS:   # the items past the cap are not read one by one: each is masked whole, so nothing of a long list is left in clear
                cursor, rest = _mask_yaml_rest(text, cursor, item_indent, found)
                items.append(rest)
            if items:
                pieces += [text[done:opener.end()], "".join(items)]
                done = cursor
        if done:
            text = "".join(pieces) + text[done:]
    if "\n" in text and ":" in text:
        text = _mask_block_maps(text, found, code=True)    # the maps under code first, at the weak tier, and then the maps under a key: a credential map inside a code region is not skipped because the region was read first
        text = _mask_block_maps(text, found, code=False)
    if found[0]:
        _bump(counts, "secret_list", found[0])
    return text


def _mask_block_maps(text: str, found: list, code: bool) -> str:
    """<text> with the block maps under a credential-named key masked: every child is a credential, whatever it is called (the fourteenth Opus review, M2). <code> says which keys are read: the lines that
    are code (`CODE_LINE`: `if not token:`, `class Credentials:`), whose lines are not credentials and are read at the weak tier (only a long random-looking value is masked), or every other line, whose
    children are all masked (the fifteenth Opus review, S1). The two are read one after the other, so a map under a key that stands inside a code region is read at its own tier."""
    pieces: list[str] = []
    done = 0
    skipped = 0   # the comment and blank lines up to a map's first child are read once: a colon in one of them is no key's colon, and a run of such lines is not read again from each of them
    for opener in YAML_MAP_OPEN.finditer(text):
        name = _name_before(text, opener.start())
        if opener.start() < done or opener.start() < skipped or not (tier := _container_tier(name)):
            continue
        key_line = text.rfind("\n", 0, opener.start()) + 1
        if _is_code_line(text, key_line, opener.start()) != code:
            continue
        gap = YAML_SKIP.match(text, opener.end())
        begin = skipped = gap.end() if gap else opener.end()
        if YAML_CHILD.match(text, begin) is None:
            continue
        key_column = YAML_KEY_COLUMN.match(text, key_line, opener.start()).end() - key_line
        first = YAML_LINE.match(text, begin).group(1)
        if len(first) - len(first.lstrip(" \t")) <= key_column or first.lstrip(" \t").startswith("- "):
            continue   # not a block map under this key (a list is read above)
        chunk, cursor, _ = _yaml_region(text, begin, key_column, key_column, None, "", found, name, tier == "weak" or code, all_keys=True)
        if cursor > begin:
            pieces += [text[done:begin], chunk]
            done = cursor
    return "".join(pieces) + text[done:] if done else text


def _mask_yaml_rest(text: str, cursor: int, item_indent: int | None, found: list) -> tuple[int, str]:
    """(where the items of a YAML list end, the items after the first YAML_ITEMS masked whole): each item line that stands at the list's indent or deeper becomes its dash and a mark, and so does
    each line indented under it (the lines of a map item). Blank and comment lines between items stay. The work is one pass."""
    out = []
    while True:
        skipped = YAML_SKIP.match(text, cursor)
        at = skipped.end() if skipped else cursor
        item = YAML_ITEM.match(text, at)
        if not item:
            return cursor, "".join(out)
        lead, newline = item.group(1), item.group(3)
        dash_indent = len(lead) - len(lead.lstrip(" \t"))
        if "\t" not in lead and dash_indent < (item_indent if item_indent is not None else 0):
            return cursor, "".join(out)
        out.append(text[cursor:at] + lead + MARK % "secret" + newline)
        found[0] += 1
        cursor = item.end()
        while newline and cursor < len(text):
            following = YAML_LINE.match(text, cursor)
            line = following.group(1)
            if not line.strip() or len(line) - len(line.lstrip(" \t")) <= dash_indent:
                break
            newline = following.group(2)
            out.append(line[:len(line) - len(line.lstrip(" \t"))] + MARK % "secret" + newline)
            cursor = following.end()
        if not newline:
            return cursor, "".join(out)


def mask_text(text: str, *, emails: bool = True, containers: bool = True) -> tuple[str, dict]:
    """(<text> with its secrets replaced, how many of each kind). Idempotent: masked text is not changed again. <emails> False keeps addresses (text kept as wording);
    <containers> False skips the list-and-map rule (a tool definition's schema)."""
    counts: dict = {}
    if not text or len(text) < 6:
        return text or "", counts

    def sub(pattern: re.Pattern, kind: str, repl, source: str) -> str:
        def wrapped(match: re.Match) -> str:
            out = repl(match)
            if out != match.group(0):
                _bump(counts, kind)
            return out
        return pattern.sub(wrapped, source)

    # Each rule runs only when the text holds a word it needs: a lower-cased copy and a few substring tests (C speed) skip most rules for most text, which is
    # most of the cost of masking a tool result.
    low = text.lower()
    out = text
    if "private key" in low:
        out = sub(PRIVATE_KEY, "private_key", lambda m: MARK % "private_key", out)
    if "eyj" in low:
        out = sub(JWT, "jwt", lambda m: MARK % "jwt", out)
    out = sub(TOKEN, "token", lambda m: MARK % "token", out)
    if "xox" in low or "atatt" in low or "gocspx" in low or "1//" in low or "figd_" in low:
        out = sub(TOKEN_LOOSE, "token", lambda m: MARK % "token", out)
    if "hooks.slack.com" in low or "discord" in low:
        out = sub(WEBHOOK_URL, "token", lambda m: MARK % "token", out)
    if "sig" in low:
        out = sub(SIGNED_URL, "token", lambda m: m.group(0) if m.group(2).startswith("[masked") else f"{m.group(1)}{MARK % 'token'}", out)
    if "bearer" in low:
        out = sub(BEARER, "auth", lambda m: f"{m.group(1)}{m.group(2)}{MARK % 'auth'}", out)
    if "basic" in low:
        out = sub(BASIC, "auth", lambda m: f"{m.group(1)}{m.group(2)}{MARK % 'auth'}", out)

    def header(kind: str):
        def repl(m: re.Match) -> str:
            quote, inner, close = _unquote(m.group(2))
            if inner.startswith("[masked"):
                return m.group(0)
            return f"{m.group(1)}{quote}{MARK % kind}{close}"
        return repl

    def cookie_string(m: re.Match) -> str:
        quote, inner, close = _unquote(m.group(2))
        if inner.startswith("[masked"):
            return m.group(0)
        # `Cookie:` and `Set-Cookie:` hold a cookie whatever follows; `cookie_header`, `cookieString`, `cookie_str` and `cookie_value` also name variables and parameters
        # (`def parse(cookie_header: str)`, `const cookieValue = getCookie('lang')`), so those are masked only when the value holds a `name=value` pair
        if not COOKIE_FIELD.fullmatch(re.sub(r"""["'\s:=]""", "", m.group(1))) and not COOKIE_PAIR.search(inner):
            return m.group(0)
        return f"{m.group(1)}{quote}{MARK % 'cookie'}{close}"

    if any(word in low for word in AUTH_HEADER_WORDS):
        out = sub(AUTH_HEADER, "auth", header("auth"), out)
    if "cookie" in low:
        out = sub(COOKIE_HEADER, "cookie", cookie_string, out)

    def url_pw(m: re.Match) -> str:
        return m.group(0) if m.group(3).startswith("[masked") else f"{m.group(1)}{m.group(2)}:{MARK % 'url_password'}@"

    if "://" in low and "@" in low:
        out = sub(URL_USERINFO, "url_password", url_pw, out)
        out = sub(URL_LONE_TOKEN, "url_password", lambda m: f"{m.group(1)}{MARK % 'url_password'}@", out)

    nested = [0]

    def kv(m: re.Match) -> str:
        def not_secret() -> str:
            # The match took the value with it, so a name inside that value was not looked at (`parent_sessionid=password=...`): read the value for names too, a few
            # levels deep (a value that is 60,000 characters of `token=token=...` must not make the recursion as deep as the text is long).
            if nested[0] >= 6:
                return m.group(0)
            nested[0] += 1
            try:
                return m.group(1) + SECRET_KV.sub(kv, m.group(2))
            finally:
                nested[0] -= 1

        name = NAME_PART.match(m.group(1)).group(0)
        if not SECRET_KEY_NAME.search(name):   # found by the loose scan (SECRET_WORDS_LOOSE), not a secret name: `unverified_agent_session`
            return not_secret()
        quote, inner, close = _unquote(m.group(2))
        if _plain_name(name, inner):
            return not_secret()
        if not quote and m.string[m.end():m.end() + 1] == "(" and _call_name(inner):   # `password = read_password_from_vault()`: a call, not a value
            return m.group(0)
        if not _secret_like(inner, bool(quote), name):
            return not_secret()
        return f"{m.group(1)}{quote}{MARK % 'secret'}{close}"

    def flag(m: re.Match) -> str:
        name = m.group(1).rstrip("= \t").lstrip("-")
        inner = _unquote(m.group(2))[1]
        if inner.startswith("[masked") or COUNT_NAME.search(name):
            return m.group(0)
        if name.lower().endswith("cookie") and ("=" not in inner or _cookie_done(inner)):   # `--cookie name=value` is cookie data; `--cookie jar.txt` names a file
            return m.group(0)
        return f"{m.group(1)}{MARK % 'secret'}"

    def curl_cookie(m: re.Match) -> str:
        quote, inner, close = _unquote(m.group(2))
        if "=" not in inner or _cookie_done(inner):   # `-b cookies.txt` names a file; a string whose every pair is already masked is done
            return m.group(0)
        return f"{m.group(1)}{quote}{MARK % 'secret'}{close}"

    if SECRET_GATE.search(low):
        if containers and ("[" in out or "{" in out or "(" in out or "\n" in out):   # a list or a map under a credential name (`API_KEYS = ["..."]`, a YAML list): the strings in it
            out = _mask_containers(out, counts)   # (<containers> is off only for a tool definition: a JSON schema whose `password` property is a description, not a value)
        out = sub(SECRET_KV, "secret", kv, out)
        out = sub(SECRET_FLAG, "secret", flag, out)
    if "pass" in low and ('"pass"' in low or "'pass'" in low):
        def pass_value(m: re.Match) -> str:
            inner = m.group(3)[1:-1]
            if inner.startswith("[masked") or not _credential_text(inner, "pass"):
                return m.group(0)
            return f"{m.group(1)}pass{m.group(1)}{m.group(2)}{m.group(3)[0]}{MARK % 'secret'}{m.group(3)[-1]}"
        out = sub(PASS_KEY, "secret", pass_value, out)
    if "curl" in low and "-b" in low:
        out = sub(CURL_COOKIE, "secret", curl_cookie, out)
    if "-u" in low or "--user" in low:
        out = sub(CURL_USER, "secret", lambda m: f"{m.group(1)}{m.group(2)}{MARK % 'secret'}" if not m.group(3).startswith("[masked") else m.group(0), out)
    def email(m: re.Match) -> str:
        # In JSON text (a cut argument is no longer JSON, so the text rules read it) a newline is the two characters `\n`: the `n` is not the start of an address
        # (`\n@pytest.mark.parametrize` was masked as one, 114 times in the full history), and an address after it starts after the `n` (`\nowner@example.org`)
        text = m.group(0)
        if m.start() and m.string[m.start() - 1] == "\\" and text[0] in "nrtbf":
            return text if text[1:2] == "@" else text[0] + MARK % "email"
        return MARK % "email"

    if emails and "@" in low:
        out = sub(EMAIL, "email", email, out)
    return out, counts


# ---------------------------------------------------------------------------------------------------------------------------- a JSON document as written
# Masking reads a JSON document as values and writes it back (a finding in it, or a layout the store keeps, makes it a rewrite). A Python parse changes what the text said in three
# ways, and the rewrite must not: a number goes through a float (`0.123456789012345671` becomes `0.12345678901234568`, `1E5` becomes `100000.0`, `1e400` becomes `Infinity`, which is
# not JSON), and an object that names a key twice keeps only the last value. A number whose text does not survive the float is read as a `Num` (or `Int`) that remembers its text and
# is written back as it was; an object with a repeated key is read as `Pairs`, every (key, value) in the order the text gave them, so masking reads each value and the rewrite keeps each.

class Num(float):
    """A JSON number whose text does not survive a Python float (`0.123456789012345671`, `1E5`, `1e400`, `NaN`): it is the float for every comparison, and `token` is the text
    the document gave, which is what is written back."""
    __slots__ = ("token",)

    def __new__(cls, token: str):
        self = float.__new__(cls, token)
        self.token = token
        return self


class Int(int):
    """A JSON integer whose text is not what Python prints for it (`-0`): `token` is the text the document gave."""

    def __new__(cls, token: str):
        self = int.__new__(cls, token)
        self.token = token
        return self


class Pairs(list):
    """A JSON object that names a key more than once, as the list of its (key, value) pairs in the order the text gave them (a dict would keep only the last value of the key)."""


def _float_token(token: str):
    value = float(token)
    return value if repr(value) == token else Num(token)


def _int_token(token: str):
    value = int(token)
    return value if str(value) == token else Int(token)


def _object(items):
    value = dict(items)
    return value if len(value) == len(items) else Pairs(items)


def parse(text: str):
    """The value of <text> as JSON, losing nothing the text says: a number whose text a float would change is a `Num` or `Int`, an object with a repeated key is `Pairs`, and
    NaN / Infinity (which Python accepts) are `Num` with their text. Raises ValueError (or RecursionError) for text that is not JSON."""
    return json.loads(text, parse_float=_float_token, parse_int=_int_token, parse_constant=Num, object_pairs_hook=_object)


def _key_text(key) -> str:
    """An object key as JSON text writes it (a parsed key is always a string; a dict built in code may use another scalar)."""
    if isinstance(key, str):
        return key
    if key is None or isinstance(key, bool):
        return "null" if key is None else "true" if key else "false"
    if isinstance(key, (int, float)):
        return "".join(_chunks(key, None, ",", ":", False))
    raise TypeError(f"keys must be str, int, float, bool or None, not {type(key).__name__}")


def _chunks(value, indent: str | None, item_sep: str, key_sep: str, sort_keys: bool, level: int = 0):
    """<value> as JSON text in pieces, the way `json.JSONEncoder(ensure_ascii=False)` writes it for the same <indent> and separators, except that a `Num` or `Int` is written as the
    text it was read from and `Pairs` as an object with each of its pairs. (`json.dumps` cannot: a float subclass is written by `float.__repr__` whatever it says.)"""
    if isinstance(value, str):
        yield json.dumps(value, ensure_ascii=False)
    elif value is None:
        yield "null"
    elif value is True:
        yield "true"
    elif value is False:
        yield "false"
    elif isinstance(value, (Num, Int)):
        yield value.token
    elif isinstance(value, int):
        yield int.__repr__(value)
    elif isinstance(value, float):
        yield "NaN" if value != value else "Infinity" if value == float("inf") else "-Infinity" if value == float("-inf") else float.__repr__(value)
    elif isinstance(value, (dict, Pairs, list, tuple)):
        is_object = isinstance(value, (dict, Pairs))
        items = list(value.items()) if isinstance(value, dict) else list(value)
        if is_object and sort_keys:
            items.sort(key=lambda pair: _key_text(pair[0]))
        opener, closer = ("{", "}") if is_object else ("[", "]")
        if not items:
            yield opener + closer
            return
        newline, separator = "", item_sep
        if indent is not None:
            newline = "\n" + indent * (level + 1)
            separator = item_sep + newline
        yield opener + newline
        for number, item in enumerate(items):
            if number:
                yield separator
            if is_object:
                yield json.dumps(_key_text(item[0]), ensure_ascii=False) + key_sep
                yield from _chunks(item[1], indent, item_sep, key_sep, sort_keys, level + 1)
            else:
                yield from _chunks(item, indent, item_sep, key_sep, sort_keys, level + 1)
        yield ("\n" + indent * level if indent is not None else "") + closer
    else:
        raise TypeError(f"Object of type {type(value).__name__} is not JSON serializable")


def _credential_text(item: str, key: str) -> bool:
    """Whether a string held by a key that is named like a secret is one: any text but a placeholder, a short number or a drawn line (a session cookie's name asks
    for a random-looking value, as in the text rules)."""
    if SESSION_NAME.search(key):
        return _secret_like(item, True, key)
    if key.lower() == "pass" and item.strip().lower() in PASS_STATUS:
        return False   # a test's or a check's result, not a password
    return bool(item) and not PLACEHOLDER.match(item) and not (item.isdigit() and len(item) < 8) and not _is_rule(item) and not FORMAT_VERB.fullmatch(item.strip())


def _credential_reference(name: str, opener: str, key: str) -> bool:
    """Whether a string under <key> in a map held by <name> says which credential and not what it is: in a map under `credentials` (n8n: `{"<type>": {"id": ..., "name": "Basic Auth"}}`)
    the `id` and the `name` of a reference to a credential. The text rules (`_is_credential_item`) read a map's own strings at any depth, as they cannot count it; the parsed value is read
    only one level in (`_credential_leaves`: a typed reference is a map held by a map held by `credentials`), and only those two keys."""
    return opener == "{" and re.split(r"[_.-]", name)[-1].lower() in ("credentials", "credential") and key.lower() in ("id", "name")


def _credential_leaves(value, key: str, depth: int = 0, opener: str | None = None, inner: str = "") -> int:
    """How many strings inside a list or map held by a credential-named key are text that is a secret. A number, a boolean, a null and a placeholder are not: a
    credential field that holds only counts (`token_counts: [1, 2]`) keeps them. Nor is the id or the name of a reference to a credential (`_credential_reference`): <opener> is the
    kind of container held by <key> (`{` or `[`) and <inner> the key a string stands under, as the text rules read them."""
    if depth > 40:
        return 1
    if opener is None:
        opener = "{" if isinstance(value, (dict, Pairs)) else "["
    if isinstance(value, str):
        return int(_credential_text(value, key) and not (depth == 2 and _credential_reference(key, opener, inner)))   # the reference is one level in: `credentials: {<type>: {id, name}}`; a `name` directly under `credentials` is a value
    if isinstance(value, Pairs):
        return sum(_credential_leaves(item, key, depth + 1, opener, name if isinstance(name, str) else "") for name, item in value)
    if isinstance(value, dict):
        return sum(_credential_leaves(item, key, depth + 1, opener, name if isinstance(name, str) else "") for name, item in value.items())
    if isinstance(value, (list, tuple)):
        return sum(_credential_leaves(item, key, depth + 1, opener, "") for item in value)
    return 0


def _credential_field(key, item) -> int:
    """How many secret strings the value <item> of the parsed key <key> holds when the key's name says it is a credential, else 0: the whole value of such a key is
    replaced. A secret name (SECRET_KEY_NAME) takes a string or the strings inside a list or map; the cookie plural and jar (COOKIES_KEY) take a list or map with a secret
    string in it, or any string that is not a lone URL (`_credential_text` still skips a placeholder and a short number)."""
    if not isinstance(key, str) or not isinstance(item, (str, list, tuple, dict)):
        return 0
    if SECRET_KEY_NAME.search(key) and not _plain_name(key, item if isinstance(item, str) else None):
        if isinstance(item, str):
            return int(_credential_text(item, key))
        return _credential_leaves(item, key) if _container_tier(key) == "strong" else 0   # a weak name's list or map is masked leaf by leaf (`mask_json`), a name that is not one's is not
    if COOKIES_KEY.search(key):
        if isinstance(item, str):
            if not COOKIES_NAME.search(key) and SETTING_WORD.fullmatch(item.strip()):   # `"thirdPartyCookies": "block"`: a setting
                return 0
            return int(not LONE_URL.fullmatch(item.strip()) and _credential_text(item, key))
        return _credential_leaves(item, key)
    return 0


_SAFE_KEYS: set = set()   # keys that masking left as they were (never a secret: only unchanged keys are remembered), so a key seen again costs a set lookup


def _mask_key(key: str, emails: bool) -> tuple[str, dict]:
    """(<key> masked as text, counts): a key can itself be a secret (a map keyed by token), and the parse alone never reads a key. A key too short to hold a token shape and
    with no `=`, `:`, `@` or space in it is left alone without a look (no rule matches it), and a key seen unchanged before is not looked at again."""
    if len(key) < 12 and "=" not in key and ":" not in key and " " not in key and "@" not in key:
        return key, {}
    remembered = (key, emails)
    if remembered in _SAFE_KEYS:
        return key, {}
    masked, found = mask_text(key, emails=emails)
    if found and masked != key:
        return masked, found
    if len(_SAFE_KEYS) > 50_000:
        _SAFE_KEYS.clear()
    _SAFE_KEYS.add(remembered)
    return key, {}


def _free_key(name: str, taken, original) -> str:
    """<name>, or <name> with a number after it when another key already has it (two secret keys both read `[masked:token]`; neither value may be lost)."""
    if name not in taken and (name not in original or name == ""):
        return name
    number = 2
    while f"{name}#{number}" in taken or f"{name}#{number}" in original:
        number += 1
    return f"{name}#{number}"


# The shapes a name and its value come in as two fields of one object: a browser's cookie `{"name", "value"}`, AWS's tag `{"Key", "Value"}`, an SSM parameter
# `{"Name", "Type", "Value"}`, a CloudFormation parameter `{"ParameterKey", "ParameterValue"}` and the same in any case.
PAIRS = (("name", "value"), ("key", "value"), ("parametername", "parametervalue"), ("parameterkey", "parametervalue"), ("variablename", "variablevalue"))


def _pairs(items) -> dict:
    """{the key that holds a value: the names the object gives it} for every pair shape in <items>, the (key, value) pairs of an object (any case; every key that reads the same
    in lower case counts, so a `name` and a `Name` side by side are both names, and none can hide the other)."""
    lowered: dict = {}
    for key, item in items:
        if isinstance(key, str):
            lowered.setdefault(key.lower(), []).append((key, item))
    out: dict = {}
    for name_key, value_key in PAIRS:
        for _, name in lowered.get(name_key, ()):
            if isinstance(name, str):
                for value_original, _ in lowered.get(value_key, ()):
                    out.setdefault(value_original, []).append(name)
    return out


def _mask_string(text: str, emails: bool, depth: int, weak: bool = False):
    """A string of a parsed document, masked. A string that is itself one whole JSON object or array (an escaped document: a tool's arguments held in a field, a response body)
    is read as a document too, keys and values, and written back in its own layout when masking found anything, as it is when nothing was found; any other string takes the text
    rules. <weak> is the rule the string stands under (a list or map under a weak credential name is read leaf by leaf, `_container_tier`): the document inside it is read under the
    same rule, as the same document written as values would be."""
    if len(text) >= 2 and text[:64].lstrip()[:1] in ("{", "["):
        parsed = _whole_json(text, RESULT_PARSE_LIMIT)
        if parsed is not None:
            masked, counts = mask_json(parsed, emails=emails, depth=depth + 1, weak=weak)
            if counts or masked != parsed:
                return _written_like(masked, text), counts
            return text, {}
    return mask_text(text, emails=emails)


def mask_json(value, *, emails: bool = True, depth: int = 0, weak: bool = False, named_weak: bool = False):
    """(a copy of <value> with every string masked, and with the whole value of any key that is named like a secret replaced; counts).
    The value of a credential-named key is replaced whole, whatever holds it: a string, or a list or map with a secret string anywhere inside (the field's name is
    the only thing that says what the strings in it are, and it is lost once the masker has gone down a level). A number is never masked (a token count is not a
    token), and a name that holds a count or a kind (`input_tokens`, `token_type`) is not a secret name. A list or a map under a weak name (`_container_tier`: `tokens`,
    `token_endpoint_auth_methods_supported`, `API_KEYS_PROD`) is read leaf by leaf (<weak>, passed down): a string that is long and looks random is masked, the rest stays.
    A string that is a whole document written as text reads under the rule it stands under, the same as the document as a list or a map: <weak> inherited, or <named_weak> (the key
    that holds the string is a weak credential name)."""
    counts: dict = {}
    if depth > 40:
        return "[masked:depth]", {"depth": 1}   # counted: a document that was cut here is a document that was changed
    if isinstance(value, str):
        if weak and _long_random_string(value):
            return MARK % "secret", {"secret": 1}
        return _mask_string(value, emails, depth, weak or named_weak)
    if isinstance(value, (dict, Pairs)):
        items = list(value.items()) if isinstance(value, dict) else list(value)
        original = value if isinstance(value, dict) else {key for key, _ in value}
        taken: dict = {}
        out_items = []
        # a cookie or header object: `{"name": "sessionid", "value": "..."}` (a browser's storage state, a HAR file): the name says what the value is
        pair_names = _pairs(items)
        for key, item in items:
            shown = key
            if isinstance(key, str) and key:
                shown, key_found = _mask_key(key, emails)
                if key_found:
                    shown = _free_key(shown, taken, original)
                    for kind, number in key_found.items():
                        _bump(counts, kind, number)
            leaves = _credential_field(key, item)
            if not leaves and key in pair_names:
                leaves = max(_credential_field(name, item) for name in pair_names[key])
            if leaves:
                out_items.append((shown, MARK % "secret"))
                taken[shown] = True
                _bump(counts, "secret", leaves)
                continue
            # a list or a map is read by the name that holds it, and by the name a paired field gives it (`{"name": "API_KEYS_PROD", "value": {...}}`: the field is called `value`, the name says what it is)
            resolved = [key, *pair_names.get(key, ())] if isinstance(key, str) else []
            held_by_weak_name = any(_container_tier(name) == "weak" and bool(SECRET_KEY_NAME.search(name)) for name in resolved)
            below = weak or (isinstance(item, (list, tuple, dict)) and held_by_weak_name)
            masked, sub_counts = mask_json(item, emails=emails, depth=depth + 1, weak=below, named_weak=isinstance(item, str) and held_by_weak_name)
            out_items.append((shown, masked))
            taken[shown] = True
            for kind, number in sub_counts.items():
                _bump(counts, kind, number)
        return (dict(out_items) if isinstance(value, dict) else Pairs(out_items)), counts
    if isinstance(value, (list, tuple)):
        out_list = []
        for item in value:
            masked, sub_counts = mask_json(item, emails=emails, depth=depth + 1, weak=weak)
            out_list.append(masked)
            for kind, number in sub_counts.items():
                _bump(counts, kind, number)
        return out_list, counts
    return value, counts


# ------------------------------------------------------------------------------------------------------------------------- caps

def _boundary_head(text: str, limit: int) -> str:
    cut = text[:limit]
    if len(text) > limit and not text[limit].isspace():
        space = max(cut.rfind(" "), cut.rfind("\n"), cut.rfind("\t"))
        if space > limit - 200 and space > 0:
            cut = cut[:space]
    return cut


def _boundary_tail(text: str, limit: int) -> str:
    cut = text[-limit:] if limit > 0 else ""
    if len(text) > limit and cut and not text[-limit - 1].isspace():
        for index, char in enumerate(cut[:200]):
            if char.isspace():
                return cut[index + 1:]
    return cut


def cap_text(text: str, limit: int) -> tuple[str, int, bool]:
    """(the text cut to <limit> characters with a marker in the middle, its original length, whether it was cut). Cuts fall on whitespace
    when one is near, so a token is not split into a piece no masking rule would recognise."""
    size = len(text)
    if limit <= 0 or size <= limit:
        return text, size, False
    keep = max(limit - 40, 0)
    head = _boundary_head(text, keep * 3 // 4)
    tail = _boundary_tail(text, keep - len(head))
    return f"{head}\n[... {size - len(head) - len(tail)} characters cut ...]\n{tail}", size, True


def safe_text(text: str, limit: int, *, emails: bool = True, pre_cap: int | None = None) -> tuple[str, dict, int, bool]:
    """Mask, then cap: (stored text, counts, original length, cut). A very long input is first cut to <pre_cap> (default four times the cap,
    on whitespace) so masking costs a bounded amount; what was cut away is not stored either way. A private key block is masked in the whole text
    before that cut, so a key whose first line is in the kept part never reaches storage with its rest."""
    original = len(text or "")
    if not text:
        return "", {}, 0, False
    cut_first = False
    keys: dict = {}
    pre = pre_cap if pre_cap is not None else max(limit * 4, 4096)
    if original > pre > 0:
        if "PRIVATE KEY" in text:
            text, keys = mask_text(text, emails=False)
        text, _, cut_first = cap_text(text, pre)
    masked, counts = mask_text(text, emails=emails)
    for kind, number in keys.items():
        _bump(counts, kind, number)
    stored, _, cut = cap_text(masked, limit)
    return stored, counts, original, cut or cut_first


def _shorten(value, limit: int, counts: dict, depth: int = 0):
    """(<value> with every string longer than <limit> cut in the middle, whether any was): bounds what masking has to read. A private key block in a long string
    is masked first, in the whole string (as `safe_text` does), so a key whose BEGIN line is in the kept part never reaches storage with its body; those blocks
    are counted in <counts>."""
    if isinstance(value, str):
        if len(value) <= limit:
            return value, False
        if "PRIVATE KEY" in value:
            value, blocks = PRIVATE_KEY.subn(MARK % "private_key", value)
            if blocks:
                _bump(counts, "private_key", blocks)
        text, _, was_cut = cap_text(value, limit)   # a string the key's removal made short enough is not cut
        return text, was_cut
    if isinstance(value, Pairs) and depth < 40:
        pairs = [(key, _shorten(item, limit, counts, depth + 1)) for key, item in value]
        return Pairs([(key, shortened[0]) for key, shortened in pairs]), any(shortened[1] for _, shortened in pairs)
    if isinstance(value, dict) and depth < 40:
        changed = False
        out = {}
        for key, item in value.items():
            out[key], was = _shorten(item, limit, counts, depth + 1)
            changed = changed or was
        return out, changed
    if isinstance(value, list) and depth < 40:
        pairs = [_shorten(item, limit, counts, depth + 1) for item in value]
        return [p[0] for p in pairs], any(p[1] for p in pairs)
    return value, False


JSON_PARSE_LIMIT = 4_000_000
# A tool RESULT is read as one JSON document only up to this size (about 90 ms of CPU a MB: the fifth review measured the parse of a 4 MB result at 0.36 s, and the pre-cut that
# bounds `safe_text` does not bound it): a longer result takes the text rules over its pre-cut head and tail, which read a list or a map under a credential name too. A JSON text
# held in a string of a document (an escaped document) is read as a document up to the same size.
RESULT_PARSE_LIMIT = 1_000_000


def dumps(value) -> str:
    """<value> as compact JSON with its keys sorted, losing nothing a document said (`Num`, `Int` and `Pairs` are written as they were read)."""
    return "".join(_chunks(value, None, ",", ":", True))


def mask_jsonish(text: str, *, emails: bool = True) -> tuple[str, dict]:
    """Mask <text>. When it is a JSON object or array (a tool's arguments, a telemetry `tool_parameters` string) the parsed value is masked and written
    back, so a quote inside a string is a quote to the rules and the stored text still parses; anything else is masked as text."""
    if text and len(text) <= JSON_PARSE_LIMIT and text.lstrip()[:1] in ("{", "["):
        try:
            value = parse(text)
        except (ValueError, RecursionError):
            value = None
        else:
            masked, counts = mask_json(value, emails=emails)
            return dumps(masked), counts
    return mask_text(text, emails=emails)


def _whole_json(text: str, limit: int = JSON_PARSE_LIMIT):
    """The value of <text> when it is one whole JSON object or array (a tool result that is the JSON a command printed), else None. Nothing the text says is lost in it: a
    number keeps its text (`Num`, `Int`) and an object that names a key twice keeps every value (`Pairs`), so masking reads all of them and a rewrite writes all of them."""
    if not text or len(text) > limit or text.lstrip()[:1] not in ("{", "["):
        return None
    try:
        value = parse(text)
    except (ValueError, RecursionError):
        return None
    return value if isinstance(value, (dict, list)) else None


def _written_like(masked, text: str) -> str:
    """<masked> (the parsed, masked document) written as <text> was: its indent (spaces or tabs, up to 8 of one kind), or its separators when it was on one line, its key order,
    and the whitespace around it. Written once; the text is not read again. The indent is copied only while the output stays within four times the size of the text it
    replaces (a wide list inside deep nesting, with a wide indent, would otherwise be many times the input): past that, or for an indent that is not a short run of one
    whitespace character, the document is written compactly. Numbers are written as the text gave them."""
    lead, trail = text[:len(text) - len(text.lstrip())], text[len(text.rstrip()):]
    body = text.strip()
    indented = re.match(r"[\[{][ \t]*\r?\n([ \t]+)\S", body)
    written = None
    if indented and len(indented.group(1)) <= 8 and len(set(indented.group(1))) == 1:
        parts, size, bound = [], 0, 4 * len(text) + 4096
        for chunk in _chunks(masked, indented.group(1), ",", ": ", False):
            size += len(chunk)
            if size > bound:
                break
            parts.append(chunk)
        else:
            written = "".join(parts)
    elif not indented:
        loose = '": ' in body[:2000] or '", ' in body[:2000] or '], ' in body[:2000] or '}, ' in body[:2000]
        written = "".join(_chunks(masked, None, ", " if loose else ",", ": " if loose else ":", False))
    return lead + (written if written is not None else dumps(masked)) + trail


def mask_result(text: str, *, emails: bool = True) -> tuple[str, dict]:
    """Mask a tool result that may be one whole JSON object or array. The parsed document is masked, keys and values (a credential field keeps its name, so a list under it is
    masked whole), and written back once, in the layout the tool printed (its indent, its separators, its key order, its numbers as printed), when masking found anything. A document it finds
    nothing in is returned as the tool printed it, layout and all, and is still valid JSON (the text rules are never run over JSON text: a header rule reads `"authorization": null,` as a
    header and eats the punctuation). The parse shows everything the text says (a key named twice keeps both values, a number keeps its text), so what masking does not find is what the tool printed.
    Anything that is not one whole JSON document is masked as the text it is. (text, counts)"""
    value = _whole_json(text, RESULT_PARSE_LIMIT)
    if value is None:
        return mask_text(text, emails=emails)
    masked, counts = mask_json(value, emails=emails)
    return (_written_like(masked, text), counts) if counts or masked != value else (text, {})


def safe_result(text: str, limit: int, *, emails: bool = True, pre_cap: int | None = None) -> tuple[str, dict, int, bool]:
    """`safe_text` for a tool result. A result that is one whole JSON object or array is read as values first, as `mask_result` does, and a document nothing was found in is
    kept as printed (cut to <limit> when it is longer) on the same conditions. Anything else takes the text rules. Same result shape as `safe_text`: a result that was not cut
    is, when it was JSON, still JSON."""
    original = len(text or "")
    value = _whole_json(text, RESULT_PARSE_LIMIT)
    if value is None:
        return safe_text(text, limit, emails=emails, pre_cap=pre_cap)
    pre = pre_cap if pre_cap is not None else max(limit * 4, 4096)
    keys: dict = {}
    value, shortened = _shorten(value, pre, keys)
    masked, counts = mask_json(value, emails=emails)
    for kind, number in keys.items():
        _bump(counts, kind, number)
    if not counts and not shortened and masked == value:   # nothing found, nothing cut away: the text as the tool printed it
        stored, _, cut = cap_text(text, limit)
        return stored, {}, original, cut
    stored, _, cut = cap_text(_written_like(masked, text), limit)
    return stored, counts, original, cut or shortened


def stored_text(value, *, emails: bool = True):
    """<value> as a stored text column holds it, the one rule for every typed copy of a text (the reader's `capture.clean_value` and the hook script both use it): a string is
    masked (one that is a whole JSON object or array is read as values, so a quoted secret inside it is found and the text still parses), a list or a map is masked as values and
    written as compact JSON text, anything else (a number, a boolean, None, an empty string) is left as it is. (the value, what masking found)"""
    if isinstance(value, (dict, list, tuple)):
        masked, found = mask_json(value, emails=emails)
        return json.dumps(masked, ensure_ascii=False, separators=(",", ":"), sort_keys=True, default=str), found
    if isinstance(value, str) and value:
        return mask_jsonish(value, emails=emails)
    return value, {}


def mask_attrs(attrs: dict, *, emails: bool = True) -> tuple[dict, dict]:
    """`mask_json` for a flat dict of attributes whose string values may themselves be JSON text (a telemetry event's `tool_parameters`): such a value is parsed and
    masked as a value, so a quoted secret inside it is found and the text still parses. A key that is itself a secret is masked too. (the masked dict, counts)"""
    out: dict = {}
    counts: dict = {}
    for key, value in attrs.items():
        named = isinstance(key, str) and bool((SECRET_KEY_NAME.search(key) and not _plain_name(key, value if isinstance(value, str) else None)) or COOKIES_KEY.search(key))
        if isinstance(value, str) and not named and value.lstrip()[:1] in ("{", "["):
            shown, key_found = _mask_key(key, emails) if isinstance(key, str) and key else (key, {})
            item, found = mask_jsonish(value, emails=emails)
            found = {**found, **{kind: found.get(kind, 0) + number for kind, number in key_found.items()}}
        else:
            masked, found = mask_json({key: value}, emails=emails)   # the key is masked in there too, and counted
            (shown, item), = masked.items()
        out[_free_key(shown, out, attrs) if shown != key else key] = item
        for kind, number in found.items():
            _bump(counts, kind, number)
    return out, counts


def safe_jsonish(text: str, limit: int, *, emails: bool = True, pre_cap: int | None = None) -> tuple[str, dict, int, bool]:
    """`safe_text` for a value that may be JSON (tool arguments): the parsed value is masked, then written compactly and cut. Same result shape."""
    original = len(text or "")
    if not text or original > JSON_PARSE_LIMIT or text.lstrip()[:1] not in ("{", "["):
        return safe_text(text, limit, emails=emails, pre_cap=pre_cap)
    try:
        value = parse(text)
    except (ValueError, RecursionError):
        return safe_text(text, limit, emails=emails, pre_cap=pre_cap)
    keys: dict = {}
    value, shortened = _shorten(value, pre_cap if pre_cap is not None else max(limit * 4, 4096), keys)
    masked, counts = mask_json(value, emails=emails)
    for kind, number in keys.items():
        _bump(counts, kind, number)
    stored, _, cut = cap_text(dumps(masked), limit)
    return stored, counts, original, cut or shortened
