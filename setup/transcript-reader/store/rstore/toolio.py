"""Capture option 4: the whole arguments and the whole result of every tool call, from the raw logs (README, "Capture: more per agent turn").

The ingest deliberately keeps a tool call as a short step (the command, a path, the first lines of an error, a small diff) and a result as a bounded
excerpt, to stay small and keep secrets out. An eval or a retrospective needs more: what exactly the agent asked a tool to do and what exactly came
back. The raw logs have both, and Claude Code deletes a transcript after `cleanupPeriodDays` (30 days by default; 365 here), so this keeps a longer, safer
copy in its own table, `tool_io`, one row per call:

  arguments   the tool's whole input (Claude's `tool_use.input`, Codex's `arguments` or `input`, Copilot's `arguments`, Pi's `toolCall.arguments`) as JSON text
  result      the tool's whole output text (Claude's `tool_result.content`, Codex's `*_output.output`, Copilot's `result.content`); an image is a note,
              not its bytes; Pi's results do not name their call and are not kept (as the adapter has always said)

**Before anything is stored**: the text is masked (mask.py: tokens, keys, passwords, cookies, connection strings, emails), then cut to `toolio_item_cap`
characters (head and tail kept, the cut marked, the true length recorded). A call whose step touched a dotfile or a credential path (the reader's own rule,
tool_steps `h`) keeps nothing at all: `hidden` is 1 and only its sizes are recorded. A result whose call is not known to the store keeps no text, because the
rule that hides a credential path's output lives in the call's step.

Rows older than `toolio_retention_days` (180; 0 keeps for ever) are purged hourly and are not stored in the first place (a backfill, or the first read of an old log); `forget` removes a session's rows. The same records are read by the
ingest pass that already parses every line, so a live log costs one more function call per tool record; logs read before this existed are filled by
`reader_store.py toolio backfill` (or the daemon, when `capture_toolio_backfill` is set).
"""

from __future__ import annotations

import json
import re
import time
from dataclasses import dataclass
from pathlib import Path

from . import adapters, capture, db, mask

bp = adapters.bp
tool_steps = adapters.tool_steps
DEFAULT_CAP = 8_000


@dataclass
class Call:
    tool_use_id: str
    name: str | None
    args: str | None
    offset: int
    at: float | None
    hidden: bool
    source_len: int = 0   # the length of the arguments as the line wrote them, when `args` is only a bounded stand-in for them (`extract`: arguments too long to read exactly)
    first_counts: dict | None = None   # what the first masking of that stand-in found (`masked_both_ways`): the second reading, in `Recorder.store`, finds only what the first left


@dataclass
class Result:
    tool_use_id: str
    text: str
    is_error: bool
    offset: int
    at: float | None
    hidden: bool
    known: bool          # the store has the call's step: the credential-path rule can be applied to the result
    name: str | None = None


# The most characters of an oversized argument text that are carried on (head and tail, the cut marked), and so the most that masking reads for it: what `mask.safe_text` reads of any text
# at the default item cap (its `pre_cap`, four times the cap), so an oversized input costs what any other long input costs. A store configured with a larger cap keeps no more of such an input.
SOURCE_BOUND = max(DEFAULT_CAP * 4, 4096)

JSON_ESCAPE = re.compile(r'\\(?:u([dD][89abAB][0-9a-fA-F]{2})\\u([dD][c-fC-F][0-9a-fA-F]{2})|u([0-9a-fA-F]{4})|(["\\/bfnrt]))')
_SIMPLE_ESCAPES = {'"': '"', "\\": "\\", "/": "/", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}


def unescape_json_text(text: str) -> str:
    """<text>, the source of a JSON document or a part of one, with the escapes of its strings decoded (`\\"`, `\\\\`, `\\n`, `\\u0041`, a surrogate pair as the one character it is, a lone
    surrogate as U+FFFD): what the strings say, as the parsed value would hold them. The text rules of masking read characters, and a secret written with an escape in the name or
    around the value (`MY_API_\\u0054OKEN=\\"...\\"`) is one a rule for the plain text does not see; the parsed value is not written that way, so the text is decoded before it is masked."""
    def one(found) -> str:
        high, low, single, simple = found.groups()
        if high:
            return chr(0x10000 + ((int(high, 16) - 0xD800) << 10) + (int(low, 16) - 0xDC00))
        if single:
            code = int(single, 16)
            return "\ufffd" if 0xD800 <= code <= 0xDFFF else chr(code)
        return _SIMPLE_ESCAPES[simple]
    return JSON_ESCAPE.sub(one, text)


def masked_both_ways(source: str) -> tuple[str, dict]:
    """The bounded source text of an oversized argument, masked as the line wrote it, then with the escapes of its strings decoded (`unescape_json_text`), ready for `Recorder.store` to
    mask again as text. Each reading finds what the other does not: a secret the line spelled plainly is found in the first, one it spelled with an escape (a unicode escape in a name,
    the escaped quotes of a document held in a string) in the second, and the text that reaches the second reading holds the first's marks, which decoding leaves as they are. Decoding
    alone would be a parser of its own to trust; masking first means a secret either reading finds is gone before the other reads it. Returns the text and the counts the first reading
    found: they belong to the row too (the second reading finds none of what the first already replaced), so `Call.first_counts` carries them to the recorder."""
    first, counts = mask.mask_text(source)
    return unescape_json_text(first), counts


ESCAPE_LEVELS = 4   # how many times a document held in a string held in a string ... is decoded to look for a key block: a document inside a document is one more level of escaping


def mask_key_blocks(text: str) -> tuple[str, int]:
    """(<text> with every private key block masked, how many). A block is masked in the whole text before the text is cut to its bound, as `mask.safe_text` does for any long text: a
    key whose BEGIN line is in the part that is cut away never reaches storage with its end. The text is read as written and with the escapes of its strings decoded, once for each level
    of document held in a string (`\\u0050RIVATE KEY` in a header, or the same with its backslash escaped again), and after the last decoding too. The text that comes back is the text
    as it was written when no block was found (the decoding is only a way to look: a path written `C:\\\\new` is not made a newline by a second decoding), and the fully decoded one, with
    each block a mark, when one was (the mark stands in a view that the escapes had to be read out of)."""
    blocks, view = 0, text
    for level in range(ESCAPE_LEVELS + 1):
        if "PRIVATE KEY" in view:
            view, found = mask.PRIVATE_KEY.subn(mask.MARK % "private_key", view)
            blocks += found
        if level == ESCAPE_LEVELS or "\\" not in view:
            break
        decoded = unescape_json_text(view)
        if decoded == view:
            break
        view = decoded
    return (view, blocks) if blocks else (text, 0)


def reads_a_secret_decoded(text: str) -> bool:
    """Whether decoding the escapes of the strings of <text>, one level after another (`ESCAPE_LEVELS` of them, or until a decoding changes nothing), shows a secret that the reading before
    it did not: a secret the line spelled with an escape (a name written `api\\u005fkey`, once or written again with an escaped backslash) is one a rule for the plain text does not see
    until the escapes are read out. Each level is read, not only the last: decoding further can split what an earlier level showed. What a level finds is replaced by its mark before the
    next is decoded, so a secret the text spells plainly (an address in a sibling field) is no reason to decode anything: the twelfth Codex review, should-fix 5, found a path written
    `C:\\\\new` turned into a newline and a tab because such an address stood next to it."""
    view = text
    for _ in range(ESCAPE_LEVELS):
        if "\\" not in view:
            return False
        masked = mask.mask_text(view)[0]
        decoded = unescape_json_text(masked)
        if decoded == masked:
            return False
        view = decoded
        if mask.mask_text(view)[1]:
            return True
    return False


STRING_LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"')   # a string of a JSON text as written: its source between the quotes (one reading, linear: the two alternatives share no character)


MEMBER_COLON = re.compile(r"[ \t]*:[ \t]*")   # what stands between the name of a member of a JSON text and its string value


def masked_in_place(text: str) -> tuple[str, dict]:
    """(<text> with the secrets that its escapes hide masked where they stand, the counts). Only a string that hides one is rewritten, as the decoded and masked text it holds, escaped again
    so that the one decoding `masked_both_ways` does gives that text back: every other string and everything between the strings stays as the line wrote it (the twelfth Codex review,
    should-fix 5: a secret found in one field decoded every field, and a path in another was changed). A secret spelled across strings (the name in one, the value in the next:
    `{"api\\u005fkey": "zzzz"}`) is in none of them alone: when one is still read after that, the whole text is decoded and masked level by level, as before."""
    counts: dict = {}

    def add(found: dict) -> None:
        for kind, number in found.items():
            counts[kind] = counts.get(kind, 0) + number

    def one(literal) -> str:
        inner = literal.group(1)
        if "\\" not in inner or not reads_a_secret_decoded(inner):
            return literal.group(0)
        value, found = masked_through_levels(inner)
        add(found)
        return '"' + json.dumps(value, ensure_ascii=False)[1:-1] + '"'

    def members(source: str) -> str:
        """Every `"name": "value"` member that hides a secret across its two strings has its value replaced by the mark of what the decoded pair holds, and no other part of the text is
        touched (the thirteenth Codex review, should-fix 3: decoding the whole text for it turned the backslashes of a path in another field into a newline and a tab). The members are found
        by one pass over the strings in order (a string, the colon, the next string: linear, and no match starts inside a string)."""
        pieces, done, previous = [], 0, None
        for literal in STRING_LITERAL.finditer(source):
            if previous is not None and MEMBER_COLON.fullmatch(source, previous.end(), literal.start()):
                pair = source[previous.start():literal.end()]
                if "\\" in pair and reads_a_secret_decoded(pair):
                    found = masked_through_levels(pair)[1]
                    add(found)
                    pieces += [source[done:literal.start()], '"' + mask.MARK % (next(iter(found)) if found else "secret") + '"']
                    done = literal.end()
            previous = literal
        return "".join(pieces) + source[done:] if pieces else source

    fixed = STRING_LITERAL.sub(one, text)
    fixed = members(fixed)
    if reads_a_secret_decoded(fixed):   # spread over more than a member: the text is read as a whole, level by level
        fixed, found = masked_through_levels(fixed)
        add(found)
    return fixed, counts


def masked_through_levels(text: str) -> tuple[str, dict]:
    """(<text> masked, decoded one level, masked again, decoded again ... up to `ESCAPE_LEVELS` levels, the counts of every reading added up). A secret that any level shows is replaced by its
    mark before the next decoding can change what is around it. The text that comes back is the decoded one."""
    view, counts = text, {}
    for level in range(ESCAPE_LEVELS + 1):
        view, found = mask.mask_text(view)
        for kind, number in found.items():
            counts[kind] = counts.get(kind, 0) + number
        if level == ESCAPE_LEVELS or "\\" not in view:
            break
        decoded = unescape_json_text(view)
        if decoded == view:
            break
        view = decoded
    return view, counts


KEY_FOOTER = re.compile(r"-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----")


def mask_orphan_footer(text: str) -> tuple[str, int]:
    """(the text, 0), or (a mark, 1) when a private key footer is left in <text>. Every block that was found has been masked with its footer (`mask_key_blocks`), so a footer that is
    still there ends a block whose header no reading found, wherever the cut fell: nothing of the text is kept (the row keeps the true length and the cut, and the count)."""
    if KEY_FOOTER.search(text):
        return mask.MARK % "private_key", 1
    return text, 0


def jtext(value) -> str:
    if isinstance(value, str):
        return value
    try:
        return mask.dumps(value)   # compact, keys sorted, as json.dumps writes it; a number read exactly (`mask.Num`) and a repeated key (`mask.Pairs`) are written as they were
    except (TypeError, ValueError):
        return str(value)


def result_text(content) -> str:
    """A tool result's content as text: text blocks as they are, anything else (an image) as a note of what was left out."""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for item in content:
            if isinstance(item, dict):
                if item.get("type") == "text" or isinstance(item.get("text"), str):
                    parts.append(str(item.get("text") or ""))
                else:
                    source = item.get("source") if isinstance(item.get("source"), dict) else {}
                    size = len(str(source.get("data") or ""))
                    parts.append(f"[{item.get('type') or 'block'} omitted{f', {size} bytes' if size else ''}]")
            elif isinstance(item, str):
                parts.append(item)
        return "\n".join(parts)
    return jtext(content) if content is not None else ""


def is_hidden(step: dict | None, name: str | None, args) -> bool:
    if step is not None:
        return bool(step.get("h"))
    if name and isinstance(args, dict):  # no step yet (Pi, or a call seen first here): ask the step rule itself
        try:
            return bool(tool_steps.make_step({"name": name, "input": args}, None, 0).get("h"))
        except Exception:  # noqa: BLE001
            return False
    return False


def claude_items(record: dict, offset: int, steps) -> list:
    at = bp.iso_to_epoch(record.get("timestamp"))
    content = (record.get("message") or {}).get("content")
    if not isinstance(content, list):
        return []
    items: list = []
    kind = record.get("type")
    for block in content:
        if not isinstance(block, dict):
            continue
        if kind == "assistant" and block.get("type") == "tool_use" and isinstance(block.get("id"), str):
            args = block.get("input")
            name = str(block.get("name") or "tool")
            items.append(Call(block["id"], name, jtext(args if args is not None else {}), offset, at, is_hidden(steps.get(block["id"]), name, args)))
        elif kind == "user" and block.get("type") == "tool_result" and isinstance(block.get("tool_use_id"), str):
            step = steps.get(block["tool_use_id"])
            items.append(Result(block["tool_use_id"], result_text(block.get("content")), block.get("is_error") is True, offset, at,
                                bool(step and step.get("h")), step is not None, step.get("n") if step else None))
    return items


def codex_items(record: dict, offset: int, steps) -> list:
    if record.get("type") != "response_item":
        return []
    payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
    sub = payload.get("type")
    at = bp.iso_to_epoch(record.get("timestamp") or payload.get("timestamp"))
    if sub in ("custom_tool_call", "function_call"):
        call_id = payload.get("call_id") or payload.get("id")
        if not isinstance(call_id, str):
            return []
        raw = payload.get("input") if sub == "custom_tool_call" else payload.get("arguments")
        name = "Bash" if payload.get("name") == "exec" else str(payload.get("name") or "tool")
        return [Call(call_id, name, raw if isinstance(raw, str) else jtext(raw if raw is not None else {}), offset, at,
                     is_hidden(steps.get(call_id), name, bp.codex_tool_input(raw)))]
    if sub in ("custom_tool_call_output", "function_call_output"):
        call_id = payload.get("call_id")
        if not isinstance(call_id, str):
            return []
        step = steps.get(call_id)
        return [Result(call_id, bp.codex_output_text(payload.get("output")), payload.get("status") == "failed", offset, at, bool(step and step.get("h")),
                       step is not None, step.get("n") if step else None)]
    return []


def copilot_items(record: dict, offset: int, steps) -> list:
    kind = record.get("type")
    data = record.get("data") if isinstance(record.get("data"), dict) else {}
    at = bp.iso_to_epoch(record.get("timestamp"))
    if kind == "tool.execution_start" and isinstance(data.get("toolCallId"), str):
        args = data.get("arguments")
        return [Call(data["toolCallId"], data.get("toolName"), jtext(args if args is not None else {}), offset, at,
                     is_hidden(steps.get(data["toolCallId"]), data.get("toolName"), args if isinstance(args, dict) else None))]
    if kind == "assistant.message":
        out = []
        for request in data.get("toolRequests") or []:
            if isinstance(request, dict) and isinstance(request.get("toolCallId"), str):
                args = request.get("arguments")
                out.append(Call(request["toolCallId"], request.get("name"), jtext(args if args is not None else {}), offset, at,
                                is_hidden(steps.get(request["toolCallId"]), request.get("name"), args if isinstance(args, dict) else None)))
        return out
    if kind == "tool.execution_complete" and isinstance(data.get("toolCallId"), str):
        result = data.get("result") if isinstance(data.get("result"), dict) else {}
        step = steps.get(data["toolCallId"])
        return [Result(data["toolCallId"], result.get("content") if isinstance(result.get("content"), str) else "", data.get("success") is False, offset, at,
                       bool(step and step.get("h")), step is not None, step.get("n") if step else None)]
    return []


def pi_items(record: dict, offset: int, steps) -> list:
    if record.get("type") != "message":
        return []
    message = record.get("message") if isinstance(record.get("message"), dict) else {}
    at = bp.iso_to_epoch(record.get("timestamp"))
    out = []
    for block in message.get("content") if isinstance(message.get("content"), list) else []:
        if isinstance(block, dict) and block.get("type") in ("toolCall", "tool_use") and isinstance(block.get("id"), str):
            args = block.get("arguments") if "arguments" in block else block.get("input")
            name = str(block.get("name") or "tool")
            out.append(Call(block["id"], name, jtext(args if args is not None else {}), offset, at, is_hidden(None, name, args if isinstance(args, dict) else None)))
    return out


EXTRACTORS = {"claude": claude_items, "codex": codex_items, "copilot": copilot_items, "pi": pi_items}
RECORD_TYPES = {"claude": {"assistant", "user"}, "codex": {"response_item"}, "copilot": {"tool.execution_start", "tool.execution_complete", "assistant.message"},
                "pi": {"message"}}


_scan = json.decoder.JSONDecoder().scan_once   # (the C scanner: a value from an index, its end)
_scan_string = json.decoder.scanstring


def _skip_blank(text: str, at: int) -> int:
    while at < len(text) and text[at] in " \t\n\r":
        at += 1
    return at


def _member_start(text: str, at: int, step) -> int | None:
    """Where the value of the key <step> (a str) of the object that starts at <at> in <text> begins, or of the element <step> (an int) of the array that does; the last place a repeated
    key is written, as the parse that made the record read it. None when the text there is not that kind of container or has no such member. Siblings are skipped with the scanner of
    the standard parser (C speed, no hook), and nothing past the container's own end is read."""
    try:
        if isinstance(step, str):
            if text[at:at + 1] != "{":
                return None
            at, found = _skip_blank(text, at + 1), None
            if text[at:at + 1] == "}":
                return None
            while True:
                key, at = _scan_string(text, at + 1, True)
                at = _skip_blank(text, at)
                if text[at:at + 1] != ":":
                    return None
                at = _skip_blank(text, at + 1)
                if key == step:
                    found = at
                _, at = _scan(text, at)
                at = _skip_blank(text, at)
                if text[at:at + 1] == ",":
                    at = _skip_blank(text, at + 1)
                    continue
                return found if text[at:at + 1] == "}" else None
        if text[at:at + 1] != "[":
            return None
        at, number = _skip_blank(text, at + 1), 0
        while text[at:at + 1] not in ("]", ""):
            if number == step:
                return at
            _, at = _scan(text, at)
            at = _skip_blank(text, at)
            number += 1
            if text[at:at + 1] != ",":
                return None
            at = _skip_blank(text, at + 1)
    except (StopIteration, ValueError, IndexError):
        return None
    return None


def value_text(text: str, path: tuple) -> str | None:
    """The text of the JSON value at <path> (keys and element numbers) in the document <text>, or None when it is not there (or the text does not read as the path says)."""
    at = _skip_blank(text, 0)
    for step in path:
        at = _member_start(text, at, step)
        if at is None:
            return None
    try:
        _, end = _scan(text, at)
    except (StopIteration, ValueError):
        return None
    return text[at:end]


def call_inputs(harness: str, record: dict) -> list[tuple[str, tuple]]:
    """(the call's id, the path of its arguments in the record) for each tool call of <record> whose arguments are a JSON value of the line (Claude's `input`, Pi's `arguments` or `input`,
    Copilot's `arguments`, and a Codex call's `input` or `arguments` when it is an object or an array and not the text it usually is): what `value_text` reads from the line. A Codex
    call that holds its arguments as a string has the text the call wrote already."""
    found: list[tuple[str, tuple]] = []
    if harness == "codex":
        payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
        key = "input" if payload.get("type") == "custom_tool_call" else "arguments"
        call_id = payload.get("call_id") or payload.get("id")
        if record.get("type") == "response_item" and payload.get("type") in ("custom_tool_call", "function_call") and isinstance(call_id, str) and isinstance(payload.get(key), (dict, list)):
            found.append((call_id, ("payload", key)))
        return found
    if harness in ("claude", "pi"):
        message = record.get("message") if isinstance(record.get("message"), dict) else {}
        for number, block in enumerate(message.get("content") if isinstance(message.get("content"), list) else []):
            if not isinstance(block, dict) or not isinstance(block.get("id"), str):
                continue
            if harness == "claude" and record.get("type") == "assistant" and block.get("type") == "tool_use":
                found.append((block["id"], ("message", "content", number, "input")))
            elif harness == "pi" and block.get("type") in ("toolCall", "tool_use"):
                found.append((block["id"], ("message", "content", number, "arguments" if "arguments" in block else "input")))
    elif harness == "copilot":
        data = record.get("data") if isinstance(record.get("data"), dict) else {}
        if record.get("type") == "tool.execution_start" and isinstance(data.get("toolCallId"), str):
            found.append((data["toolCallId"], ("data", "arguments")))
        elif record.get("type") == "assistant.message" and isinstance(data.get("toolRequests"), list):
            for number, request in enumerate(data["toolRequests"]):
                if isinstance(request, dict) and isinstance(request.get("toolCallId"), str):
                    found.append((request["toolCallId"], ("data", "toolRequests", number, "arguments")))
    return found


def extract(harness: str, record: dict, offset: int, steps, text: str | None = None) -> list:
    """The tool calls and results of one log record (nothing for nearly every record: one `type` comparison). <text> is the record's line when it holds a tool call (`adapters.Line.text`):
    the arguments of each call are then read again from the text with the exact reader (`mask.parse`), so a number keeps its text (`0.123456789012345671`, `1e400`) and a key written
    twice keeps both values, as `mask.safe_jsonish` goes on to keep them. The call is found by the record's decoded structure (`call_inputs`) and only its own arguments are read
    again, so how large the rest of the line is (a long message, an image) changes nothing. Arguments of more than `mask.JSON_PARSE_LIMIT` characters (an object padded with blanks
    to that size, or a very large one) are too long for the exact reader: they keep a bounded piece of the source text (`SOURCE_BOUND`, head and tail, the cut marked) with the escapes of
    its strings decoded after a first masking of the text as written (`masked_both_ways`: the text rules of masking read what the strings say and not only how the line spelled it), and
    the true length in `Call.source_len`:
    `Recorder.store` masks the text, cuts it to the item cap and records the true length and the cut. What the parse gave (a number through a float, `Infinity`, the last of a repeated
    key) is not stored as if it were the call. The step rule (is the call hidden) reads the parsed record as it always did."""
    if record.get("type") not in RECORD_TYPES.get(harness, ()):
        return []
    items = EXTRACTORS[harness](record, offset, steps)
    if text is not None and any(isinstance(item, Call) for item in items):
        known, longer, first = {}, {}, {}
        for call_id, path in call_inputs(harness, record):
            raw = value_text(text, path)
            if raw is None or raw[:1] not in ("{", "["):
                continue
            if len(raw) > mask.JSON_PARSE_LIMIT:
                length = len(raw)
                raw, blocks = mask_key_blocks(raw)   # in the whole text, before it is cut (as `mask.safe_text` does)
                window, chain = mask.cap_text(raw, SOURCE_BOUND)[0], {}
                if reads_a_secret_decoded(window):   # some decoding shows a secret that the text as written does not: it is masked where it stands (nothing found at any level: as written)
                    window, chain = masked_in_place(window)
                known[call_id], counts = masked_both_ways(window)
                for kind, number in chain.items():
                    counts[kind] = counts.get(kind, 0) + number
                known[call_id], orphan = mask_orphan_footer(known[call_id])
                blocks += orphan
                first[call_id], longer[call_id] = ({**counts, "private_key": counts.get("private_key", 0) + blocks} if blocks else counts), length
                continue
            try:
                known[call_id] = jtext(mask.parse(raw))
            except (ValueError, RecursionError):
                continue   # arguments the exact reader cannot read keep what the parse gave
        for item in items:
            if isinstance(item, Call) and item.tool_use_id in known:
                item.args = known[item.tool_use_id]
                item.source_len = longer.get(item.tool_use_id, 0)
                item.first_counts = first.get(item.tool_use_id)
    return items


# ------------------------------------------------------------------------------------------------------------------------ the store

class Recorder:
    """Writes tool calls and results into `tool_io`, masked and capped, inside the caller's transaction."""

    def __init__(self, conn, cap: int = DEFAULT_CAP, retention_days: int = 0):
        self.conn, self.cap, self.retention_days = conn, cap, retention_days

    def cut(self, text: str | None, *, arguments: bool = False) -> tuple[str | None, int, int, dict]:
        """(masked and capped text, its original length, cut, counts). Arguments are JSON (or, for a Codex custom tool, plain text): they are parsed and masked as values,
        so a quoted secret inside a string is found and the stored text still parses. A result that is one whole JSON object or array is read the same way, so a
        credential field keeps its name when the value under it is a list (`mask.safe_result`)."""
        if text is None:
            return None, 0, 0, {}
        stored, counts, original, cut = (mask.safe_jsonish if arguments else mask.safe_result)(text, self.cap)
        return stored, original, int(cut), counts

    @staticmethod
    def merge(old_json: str | None, counts: dict) -> str:
        merged = json.loads(old_json or "{}")
        for kind, number in counts.items():
            merged[kind] = merged.get(kind, 0) + number
        return json.dumps(merged, separators=(",", ":"), sort_keys=True)

    def store(self, session_id: str, source_id: int, items: list, now: float) -> dict:
        stats = {"calls": 0, "results": 0, "no_step": 0}
        cutoff = now - self.retention_days * 86400.0 if self.retention_days > 0 else None
        for item in items:
            if cutoff is not None and item.at is not None and item.at < cutoff:
                continue  # older than the retention window: the hourly purge would remove it at once (a backfill, or a first read of an old log)
            if isinstance(item, Call):
                text, length, cut, counts = (None, len(item.args or ""), 0, {}) if item.hidden else self.cut(item.args, arguments=True)
                if item.source_len:   # `args` stands for arguments too long to read exactly: the length is the source's, and what is stored of them is a cut
                    length, cut = item.source_len, int(not item.hidden)
                    if item.first_counts and not item.hidden:   # what the first masking replaced is gone from the text the second one reads: its counts are the row's too
                        counts = {kind: counts.get(kind, 0) + item.first_counts.get(kind, 0) for kind in {*counts, *item.first_counts}}
                row = self.conn.execute("SELECT masked FROM tool_io WHERE source_id = ? AND tool_use_id = ?", (source_id, item.tool_use_id)).fetchone()
                if row is None:
                    self.conn.execute(
                        "INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, call_offset, call_at, args, args_len, args_cut, hidden, masked, at) "
                        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                        (source_id, session_id, item.tool_use_id, item.name, item.offset, item.at, text, length, cut, int(item.hidden), self.merge(None, counts), item.at or now))
                else:
                    self.conn.execute(
                        "UPDATE tool_io SET tool_name = COALESCE(tool_name, ?), call_offset = COALESCE(call_offset, ?), call_at = COALESCE(call_at, ?), "
                        "args = COALESCE(args, ?), args_len = ?, args_cut = ?, hidden = MAX(hidden, ?) WHERE source_id = ? AND tool_use_id = ?",
                        (item.name, item.offset, item.at, text, length, cut, int(item.hidden), source_id, item.tool_use_id))
                stats["calls"] += 1
            elif isinstance(item, Result):
                if not item.known and self.conn.execute("SELECT 1 FROM tool_io WHERE source_id = ? AND tool_use_id = ?", (source_id, item.tool_use_id)).fetchone() is None:
                    stats["no_step"] += 1  # the call is not in the store: its credential-path rule cannot be applied, so nothing of the output is kept
                    continue
                row = self.conn.execute("SELECT hidden, masked FROM tool_io WHERE source_id = ? AND tool_use_id = ?", (source_id, item.tool_use_id)).fetchone()
                hidden = item.hidden or bool(row and row["hidden"])
                text, length, cut, counts = (None, len(item.text), 0, {}) if hidden else self.cut(item.text)
                if row is None:
                    self.conn.execute(
                        "INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, result_offset, result_at, result, result_len, result_cut, is_error, hidden, masked, at) "
                        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                        (source_id, session_id, item.tool_use_id, item.name, item.offset, item.at, text, length, cut, int(item.is_error), int(hidden), self.merge(None, counts), item.at or now))
                else:
                    self.conn.execute(
                        "UPDATE tool_io SET result = ?, result_len = ?, result_cut = ?, is_error = ?, result_offset = ?, result_at = ?, hidden = ?, masked = ?, at = ? "
                        "WHERE source_id = ? AND tool_use_id = ?",
                        (text, length, cut, int(item.is_error), item.offset, item.at, int(hidden), self.merge(row["masked"], counts), item.at or now, source_id, item.tool_use_id))
                stats["results"] += 1
        return stats


class _Steps(dict):
    """The tool steps of a log read on its own (the backfill): built from its tool calls as they pass, in memory."""

    def remember(self, harness: str, record: dict, at: float | None) -> None:
        if harness == "claude" and record.get("type") == "assistant":
            for block in (record.get("message") or {}).get("content") or []:
                if isinstance(block, dict) and block.get("type") == "tool_use" and isinstance(block.get("id"), str):
                    self[block["id"]] = tool_steps.make_step(block, at, 0)
        elif harness == "codex" and record.get("type") == "response_item":
            payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
            if payload.get("type") in ("custom_tool_call", "function_call"):
                call_id = payload.get("call_id") or payload.get("id")
                raw = payload.get("input") if payload.get("type") == "custom_tool_call" else payload.get("arguments")
                name = "Bash" if payload.get("name") == "exec" else payload.get("name") or "tool"
                if isinstance(call_id, str):
                    self[call_id] = tool_steps.make_step({"name": name, "input": bp.codex_tool_input(raw), "id": call_id}, at, 0)
        elif harness == "copilot":
            data = record.get("data") if isinstance(record.get("data"), dict) else {}
            if record.get("type") == "tool.execution_start" and isinstance(data.get("toolCallId"), str):
                self[data["toolCallId"]] = adapters.copilot_step(data.get("toolName"), data.get("arguments"), at, "")


def backfill_source(conn, recorder: Recorder, source: dict, now: float) -> dict | None:
    """Read one still-present log from its start for its tool calls and results. The whole read is one transaction with the completion mark: a log that cannot be read
    (gone, locked, a read that fails half way) leaves nothing of the pass behind (the batches already stored are rolled back), is counted
    (`capture_error/toolio_backfill:OSError`), is not marked done, and returns None, so a later pass reads it again. Otherwise the totals."""
    totals = {"calls": 0, "results": 0, "no_step": 0}
    steps = _Steps()
    try:
        with db.transaction(conn):
            batch: list = []
            for line in adapters.read_lines(Path(source["path"]), 0):
                record = line.record
                if record is None:
                    continue
                steps.remember(source["harness"], record, bp.iso_to_epoch(record.get("timestamp")))
                batch.extend(extract(source["harness"], record, line.offset, steps, line.text))
                if len(batch) >= 300:
                    for key, number in recorder.store(source["session_id"], source["source_id"], batch, now).items():
                        totals[key] += number
                    batch = []
            for key, number in recorder.store(source["session_id"], source["source_id"], batch, now).items():
                totals[key] += number
            capture.mark_read(conn, "tool_io", source["source_id"], now)
    except OSError:
        with db.transaction(conn):
            db.bump(conn, "capture_error", "toolio_backfill:OSError", now=now)
            capture.note_failed(conn, "tool_io", source["source_id"], now)   # tried again, after the logs that have not been tried
        return None
    return totals


def backfill(conn, settings, *, limit: int | None = None, budget_s: float | None = None, clock=time.time) -> dict:
    """Backfill the sources not done yet, newest first, until <limit> sources or <budget_s> seconds. `sources` counts the logs read; a log that could not be read is in
    `failed`, stays not done and is tried again by a later pass (the daemon looks again after its quiet period), after the logs that have not been tried: a pass that reads a
    few logs is never spent on the same unreadable one."""
    recorder = Recorder(conn, settings.toolio_item_cap, settings.toolio_retention_days)
    started = time.perf_counter()
    done = failed = 0
    totals = {"calls": 0, "results": 0, "no_step": 0}
    rows = conn.execute(capture.pending_sources_sql("tool_io", "'claude', 'codex', 'copilot', 'pi'"), (limit or 100000,)).fetchall()
    for row in rows:
        got = backfill_source(conn, recorder, dict(row), clock())
        if got is None:
            failed += 1
        else:
            for key, number in got.items():
                totals[key] += number
            done += 1
        if budget_s is not None and time.perf_counter() - started >= budget_s:
            break
    remaining = conn.execute("SELECT COUNT(*) FROM sources s WHERE s.state = 'active' AND s.harness IN ('claude', 'codex', 'copilot', 'pi') AND NOT EXISTS "
                             "(SELECT 1 FROM capture_progress p WHERE p.kind = 'tool_io' AND p.source_id = s.source_id)").fetchone()[0] if done or failed else None
    return {"sources": done, "failed": failed, **totals, "remaining": remaining}
