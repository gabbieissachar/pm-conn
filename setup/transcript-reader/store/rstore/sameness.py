"""The one rule that says two records are the same record (the eleventh round; used by telemetry rows and hook rows, whether an ingest, a migration or a repair asks).

The store never merges what it cannot prove is one thing. Two stored records are the same when everything either of them retained says the same: the typed counters, the exact
time, the name and the text of a message, every attribute and every payload field both hold. What is compared is what each writer kept after masking, so two writers that mask by
rules of their own are compared through their masks: a mark (`[masked:<kind>]`, or the note of a text cut to its cap) stands for whatever text it replaced, and a value masked whole
stands for any value. Text that differs where no mark stands is different text, however long: a record that differs from another in anything visible is another record, and both stay.
A top-level attribute (or resource value) one record holds and the other does not is no difference (a writer drops or adds attributes by rules of its own, and the typed columns already
carry what matters); a document held in a text, a payload and a value nested in an attribute is one thing, and is compared whole: the same keys, every value of a repeated key, every
number as the text the document gave it (the twelfth round: `{"a": 1}` and `{"a": 1, "b": 2}` are two arguments, `0.123456789012345671` and `0.123456789012345679` are two numbers).
"""

from __future__ import annotations

import json
import re

from . import mask

# One mark of masking (`mask.MARK`) or the note a text cut to its cap carries in the middle (`mask.cap_text`).
MARK = re.compile(r"\[masked:[a-z_]+\]|\n?\[\.\.\. \d+ characters cut \.\.\.\]\n?")
WHOLE_MARK = re.compile(r"\[masked:[a-z_]+\]")
CUT_NOTE = re.compile(r"\n?\[\.\.\. (\d+) characters cut \.\.\.\]\n?")
MIN_PRE_CAP = 4096   # `mask.safe_text`: a text longer than four times its cap (at least this) is cut once before it is masked, and the note of the final cut then forgets the first


def cut_size(text: str, single: bool = False):
    """The length <text> had before its cut, when the note of the cut says so: one note, no mark of masking (a mark stands for a run of any length, so the sizes of two texts that were
    masked differently say nothing), and a size the cut can have counted whole (a text that was long enough to be cut twice carries only the second note, which counts what that cut took
    of an already shortened text). None when the text says no size. <single> says the text was cut once whatever its length (a telemetry attribute: both writers mask the whole text and
    cut it once, `telemetry.clean_attrs`), so its note always counts the whole of what was cut and any size is known (the fourteenth Codex review, must-fix 5: two arguments that lost
    15,040 and 17,040 characters were one text, the size being thought the second note of a double cut)."""
    notes = list(CUT_NOTE.finditer(text))
    if len(notes) != 1 or "[masked:" in text:
        return None
    size = len(text) - len(notes[0].group(0)) + int(notes[0].group(1))
    return size if single or size < max(len(text) * 4, MIN_PRE_CAP) - 200 else None


def cut_differs(a: str, b: str, single: bool = False) -> bool:
    """Whether two texts that were both cut to their caps can be told apart by what the cuts took (the thirteenth Codex review, must-fix 4: two arguments that kept the same head and tail
    and lost 1,051 and 1,251 characters between them were one text to a note that stands for any run). Two sizes that the notes give whole and that differ are two texts."""
    one, other = cut_size(a, single), cut_size(b, single)
    return one is not None and other is not None and one != other


def squeeze(piece: str, inside: bool = False) -> str:
    """<piece>, a stretch of a JSON text, without its blanks outside strings (a string is read from <inside>: whether the piece starts in one)."""
    out, escaped = [], False
    for char in piece:
        if inside:
            out.append(char)
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == '"':
                inside = False
        elif char == '"':
            inside = True
            out.append(char)
        elif not char.isspace():
            out.append(char)
    return "".join(out)


def json_cut_pieces(text: str):
    """(head, tail) of a JSON document cut once to its cap (one note, no mark of masking, a document that starts with a brace or a bracket), else None."""
    notes = list(CUT_NOTE.finditer(text))
    if len(notes) != 1 or "[masked:" in text or text[:1] not in ("{", "["):
        return None
    return text[:notes[0].start()], text[notes[0].end():]


def same_layout_apart(a: str, b: str) -> bool:
    """Whether two JSON documents cut once to their caps may be one document laid out two ways (the fourteenth Opus review, S1: the deployed writer keeps the producer's layout, with blanks, this
    version writes the document compactly, and each cuts by length, so the kept head and tail begin and end at other places and differ in blanks). The pieces are compared with the blanks outside
    strings left out: one head begins the other and one tail ends the other (a tail may start inside a string, so both readings are tried). The size of the cut says nothing across two layouts."""
    one, other = json_cut_pieces(a), json_cut_pieces(b)
    if one is None or other is None:
        return False
    heads = squeeze(one[0]), squeeze(other[0])
    if not (heads[0].startswith(heads[1]) or heads[1].startswith(heads[0])) or not min(map(len, heads)):
        return False
    for inside_one in (False, True):
        for inside_other in (False, True):
            tails = squeeze(one[1], inside_one), squeeze(other[1], inside_other)
            if min(map(len, tails)) and (tails[0].endswith(tails[1]) or tails[1].endswith(tails[0])):
                return True
    return False


def covers(pattern: str, text: str, single: bool = False) -> bool:
    """Whether <text> is a text <pattern> can stand for, each mark in <pattern> standing for any run of characters (nothing, if the other writer kept the words). The match is the
    plain one of a pattern with wildcards only: the pieces between the marks have to come in order, the first at the start and the last at the end, so it costs one scan. A cut note
    stands for a run of the length it says: two texts that were cut from sizes that are known to differ are not one text (`cut_differs`)."""
    parts = MARK.split(pattern)
    if len(parts) == 1:
        return pattern == text
    head, tail = parts[0], parts[-1]
    if len(text) < len(head) + len(tail) or not text.startswith(head) or not text.endswith(tail):
        return same_layout_apart(pattern, text) if len(parts) == 2 else False   # (the kept pieces say nothing of the sizes when the layouts differ)
    if cut_differs(pattern, text, single):
        return False
    at, end = len(head), len(text) - len(tail)
    for part in parts[1:-1]:
        found = text.find(part, at, end)
        if found < 0:
            return False
        at = found + len(part)
    return True


JSON_TEXT_LIMIT = 100_000   # the longest text read as a JSON document when two texts are compared (an attribute is capped far below it)


def json_value(text: str):
    """The value of <text> when it is a JSON object or array, read losing nothing the text says (`mask.parse`: a number keeps its text, an object that names a key twice keeps every
    value), else None (and None for an empty or an unreadable one: `same_text` then compares the characters)."""
    stripped = text.strip()
    if stripped[:1] not in ("{", "[") or len(stripped) > JSON_TEXT_LIMIT:
        return None
    try:
        return mask.parse(stripped)
    except (ValueError, RecursionError):
        return None


def same_text(a: str, b: str, wild: bool = True, single: bool = False) -> bool:
    """Whether two texts are one text as two writers kept it: equal, equal wherever a mark in either stands, or two JSON documents that hold the same value (a document held in an
    attribute is written compactly by this version's masking and as the producer wrote it by the deployed writer: `{"cmd": "ls"}` and `{"cmd":"ls"}` are one document).

    Two documents are compared as documents, whole, before any mark is read as a wildcard (the thirteenth round: a mark in `{"to":"[masked:email]"}` stood for `carol@x.test","zone":"north`
    in `{"to":"[masked:email]","zone":"north"}` and two requests became one): inside a document a mark stands for the text of its own value only (`same_json`). A text that is no document
    (prose, a text cut to its cap, a document that is too long or is cut) is compared by its marks, and a document against such a text only by that text's marks."""
    if a == b:
        return True
    left, right = json_value(a), json_value(b)
    if left is not None and right is not None:
        return same_json(left, right, wild=wild, single=single)
    if not wild:
        return False   # two texts one writer masked: equal input gives equal marks, so a mark is no wildcard between them
    if left is not None:
        return covers(b, a, single)
    if right is not None:
        return covers(a, b, single)
    return covers(a, b, single) or covers(b, a, single)


def is_mark(value) -> bool:
    return isinstance(value, str) and WHOLE_MARK.fullmatch(value) is not None


MAX_DEPTH = 40   # how deep two values are compared: a document nested deeper than any attribute or payload is (`mask._shorten` stops at the same depth) is not proved the same


def number_text(value) -> str:
    """A JSON number as the text the document gave it (a `mask.Num` or `mask.Int` remembers it; any other number is the text Python writes), so `1`, `1.0` and `1e0` are three numbers and
    two numbers that a float would round to one are two."""
    token = getattr(value, "token", None)
    return token if isinstance(token, str) else repr(value)


def members(value) -> dict:
    """The (key, values) of a parsed object, every value of a key that is named more than once in the order the text gave them (`mask.Pairs`)."""
    if isinstance(value, mask.Pairs):
        out: dict = {}
        for key, item in value:
            out.setdefault(key, []).append(item)
        return out
    return {key: [item] for key, item in value.items()}


def same_json(a, b, *, strict: bool = True, depth: int = 0, wild: bool = True, single: bool = False) -> bool:
    """Whether two parsed values say one thing: objects hold the same keys (with <strict> False, agree in the keys both hold) and, for a key named more than once, every one of its values
    in order, lists agree in length and in every item, texts as `same_text`, numbers as the text the document gave them, flags exactly. A value that one writer masked whole
    (`[masked:secret]`: the deployed writer masks a token count it takes for a secret, where this version keeps the number) stands for any value. <strict> is for the top level only (a
    record's attributes are compared with `same_attrs`: a writer drops and adds attributes by rules of its own); everything nested in a value is compared whole."""
    if depth > MAX_DEPTH:
        return False   # deeper than a document of ours is: not proved the same, so both records stay (and the recursion is bounded)
    a_map, b_map = isinstance(a, (dict, mask.Pairs)), isinstance(b, (dict, mask.Pairs))
    if a_map and b_map:
        left, right = members(a), members(b)
        if strict and left.keys() != right.keys():
            return False
        for key in left.keys() & right.keys():
            if len(left[key]) != len(right[key]) or not all(same_json(x, y, depth=depth + 1, wild=wild, single=single) for x, y in zip(left[key], right[key])):
                return False
        return True
    if isinstance(a, list) and isinstance(b, list) and not a_map and not b_map:
        return len(a) == len(b) and all(same_json(x, y, depth=depth + 1, wild=wild, single=single) for x, y in zip(a, b))
    if isinstance(a, str) and isinstance(b, str):
        return same_text(a, b, wild, single)
    if wild and (is_mark(a) or is_mark(b)):
        return True
    if isinstance(a, bool) or isinstance(b, bool):
        return a is b
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return number_text(a) == number_text(b)
    return a == b


def same_attrs(a: dict, b: dict, *, skip=(), wild: bool = True, single: bool = False) -> bool:
    """Whether two maps of attributes (or of resource values) agree: every key both hold has the same value (`same_json`), a key only one holds is no difference (a writer drops and adds
    attributes by rules of its own). <skip> names keys left out. With <wild> False (two texts that this version masked, each by the same rules: the thirteenth Opus review, S2) a mark is no
    wildcard and a text is compared as it is."""
    return all(same_json(a[key], b[key], wild=wild, single=single) for key in a.keys() & b.keys() if key not in skip)
