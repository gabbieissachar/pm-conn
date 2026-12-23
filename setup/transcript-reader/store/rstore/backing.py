"""What a hook row's tool fields say that `tool_io` also holds: the one place that decides whether a copy of a tool call's arguments or result can leave a hook row (`remask --slim-hooks`) or
a duplicate hook row (the repair, an ingest) without the store losing what the field said.

A hook line of an older writer carries a tool event's `tool_input` and `tool_response` (each with a length and a cut mark); the arguments and the result are also in `tool_io` under the
same session and call id when the transcript has been read. A field is backed when a `tool_io` row of that call holds the same content (both masked with the current rules, compared as
the text the document gave them) and says the same of its length and cut, or when the call was hidden by the credential-path rule (the store keeps nothing of such a call). Anything else
is not backed: the hook's copy is then the only one, and nothing that holds it is removed."""

from __future__ import annotations

from . import mask


def mask_value(text: str | None, *, emails: bool = True, how: str = "text") -> tuple[str | None, dict]:
    """<text> masked as `how` says: `text` (the text rules), `jsonish` (tool arguments: JSON is parsed and masked as values) or `result` (a tool result: one whole
    JSON object or array is parsed too, anything else is text)."""
    if not text:
        return text, {}
    return {"text": mask.mask_text, "jsonish": mask.mask_jsonish, "result": mask.mask_result}[how](text, emails=emails)


# The payload fields an old hook wrote for a tool event, each with its length and cut marks, and the `tool_io` column that holds the same text under the same call.
SLIM_FIELDS = {"tool_input": ("args", ("tool_input", "tool_input_len", "tool_input_cut")),
               "tool_response": ("result", ("tool_response", "tool_response_len", "tool_response_cut"))}


def canonical(text: str | None) -> str | None:
    """The text a field is compared as: one whole JSON object or array as its sorted compact form, so key order and spacing do not make two texts differ, and nothing else is
    lost. A number is compared as the text the document gave (`0.123456789012345671` and `0.123456789012345679` are two numbers, `1` and `1.0` and `1e0` are three), an object that
    names a key twice keeps every one of its values, a number is not a boolean. Anything else is compared as it is."""
    if not isinstance(text, str):
        return None
    value = mask._whole_json(text)
    return mask.dumps(value) if value is not None else text


def same_content(hook_text: str, stored: str | None, column: str) -> bool:
    """Whether the text of a hook field and the text of a `tool_io` column (<column>: `args` or `result`) are the same content. Both are masked with the rules of this
    checkout first (a dry run reads rows the write run has not changed yet; masking is idempotent, so a row already masked is not changed), then compared as `canonical`."""
    if stored is None:
        return False
    how = "jsonish" if column == "args" else "result"
    return canonical(mask_value(hook_text, how=how)[0]) == canonical(mask_value(stored, how=how)[0])


def states_the_same(item, payload: dict, keys: tuple) -> bool:
    """Whether what a hook field says about its text (the length it had before it was cut, whether it was cut) is what the `tool_io` row <item> says about its own. A field that
    states neither has nothing to disagree with. The two are the same call's text, so a disagreement means the texts are not the same text, however alike they read."""
    _, length_key, cut_key = keys
    if length_key in payload and payload[length_key] != item["length"]:
        return False
    return not (cut_key in payload and int(bool(payload[cut_key])) != int(bool(item["cut"])))


def retained(conn, row, column: str, hook_text: str | None, payload: dict, keys: tuple):
    """(None, the row) when `tool_io` holds the content of the hook field <hook_text> in its <column> (arguments or result) under the hook row's session and call id, and says
    the same of it as the hook does (`states_the_same`: any one matching row is enough, the same call can be read from more than one log); (`hidden`, None) when none does but the
    credential-path rule hid the call (the store keeps nothing of such a call, so the hook's copy is removed); otherwise (why not, None): `no_call` (no row for that session and
    call), `no_args` / `no_result` (a row is there, the text is not), `differs` (a row holds a text, and it is not this one) or `differs_length` (it is this text, but the row says
    the text was another length or cut differently: ambiguous, so the hook's copy stays)."""
    session, call = row["session_id"], row["tool_use_id"]
    if not session or not call:
        return "no_call", None
    found = conn.execute(f"SELECT {column} AS text, {column}_len AS length, {column}_cut AS cut, hidden FROM tool_io WHERE session_id = ? AND tool_use_id = ?", (session, call)).fetchall()
    if not found:
        return "no_call", None
    held = [item for item in found if item["text"] is not None]
    if hook_text is None and held:   # the field's own text is gone (only a length or a cut mark is left): nothing is lost with it, if the row says the same of it
        for item in held:
            if states_the_same(item, payload, keys):
                return None, item
        return "differs_length", None
    same = [item for item in held if same_content(hook_text, item["text"], column)]
    for item in same:
        if states_the_same(item, payload, keys):
            return None, item
    if same:
        return "differs_length", None
    if any(item["hidden"] for item in found):
        return "hidden", None
    return ("differs" if held else f"no_{column}"), None


