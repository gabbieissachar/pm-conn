"""Capture option 5: the lines the Claude Code hook (hooks/capture_hook.py) appended to the hook spool, taken into `hook_events` (README, "Capture: more per
agent turn").

The hook script writes; this module only reads. Each tick the daemon stats `<store>/hook-spool/` and, when a file grew, takes the complete new lines (a cursor per
file in `spool_files`, committed with the rows, so a line is read once; `capture.read_spool`). A line is one hook event, already masked and capped by the script:

  hook_events   one row per event: session, event name, time, tool name and call id, prompt id, agent id, folder, permission mode, effort, and the masked payload
                (the prompt, the final message on Stop). A tool event (PreToolUse, PostToolUse ...) is metadata only: the call id, the tool, the duration and whether the
                credential-path rule hides it; its arguments and result are in `tool_io` under the same call id. A row is unique by the session, the event, its time and
                its call id, so a replayed spool is not doubled and a change to the masking rules never makes a line a new row. `source` is SessionStart's start kind
                (startup, resume, clear, compact, fork) or SessionEnd's reason: the label the logs never carried (the link to the session a resume or compact came from
                is still unknown: the hook is not given it).
  instruction_items  an InstructionsLoaded event adds an item of basis `hook`: the file's path, kind, scope (User, Project ...), the hash of the file's bytes as the
                hook read them from disk when the event arrived and, in `blobs`, their masked text (emails kept). It is the file, not what the model was given: Claude Code
                processes a file before it sends it, so this hash does not equal the `as_given` hash of the same file (README, option 2, "How the bases compare").

A line is masked again with the current rules when it is read (`current_payload`): the script masked it with the rules of the checkout it ran from, and a line that
waited in the spool through a change to the rules, or through a `remask` run, is stored as a line written now would be. Its key is the raw line's, so that changes no
row. A line of a session that was forgotten is skipped. Rows older than `hook_retention_days` (180; 0 keeps for ever) are purged hourly; `forget` removes a session's rows.
"""

from __future__ import annotations

import hashlib
import json

from . import backing, capture, db, instructions, mask, sameness, schema

SESSION_START = "SessionStart"


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def ekey_of(entry: dict) -> str:
    """What makes a line itself. Not its payload: that is masked text, and a change to the masking rules must not turn a line already read into a new row."""
    basis = [entry.get("session_id"), entry.get("event"), entry.get("at"), entry.get("tool_use_id"), entry.get("file_path"), entry.get("prompt_id"), entry.get("agent_id")]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def key_from_row(row) -> str:
    """The key a stored row's line has now (`ekey_of`), from the columns the row holds (the session, the event, the time, the call, the file, the prompt, the agent): what
    the same line gets when it is read again. `upgrade.event_keys` gives the rows an older writer keyed (it hashed their payload too) this key."""
    return ekey_of({"session_id": row["session_id"], "event": row["event"], "at": row["at"], "tool_use_id": row["tool_use_id"], "file_path": row["file_path"],
                    "prompt_id": row["prompt_id"], "agent_id": row["agent_id"]})


def current_payload(entry: dict) -> tuple[dict, dict]:
    """(the payload without its instruction text, masked with the current rules; the counts this pass found). The hook script masks a line when it writes it, with the
    rules of the checkout it ran from; a line that waited in the spool through a change to the rules (a `remask` run, a landing) is masked again here, so it is stored as
    a line written now would be. Masked text is not changed again, so a line the current script wrote adds nothing."""
    payload = entry.get("payload") if isinstance(entry.get("payload"), dict) else {}
    masked, found = mask.mask_json({k: v for k, v in payload.items() if k != "text"})
    return masked, found


# The events of a tool call. Their payload is metadata only (the call id, the tool, the duration, whether the credential-path rule hides it): the arguments and the result are in
# `tool_io` under the same call id, and `remask --slim-hooks` removes from an older row the fields `tool_io` holds. The call id is part of a row's key, so what `tool_io` holds under it is
# not compared again: a row that was slimmed and the line it was made from (or the same line as an older writer stored it, with its arguments) are one line.
TOOL_EVENTS = ("PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest")
MOVED_FIELDS = ("tool_input", "tool_input_len", "tool_input_cut", "tool_response", "tool_response_len", "tool_response_cut")

FAMILY_LIMIT = 32
FAMILY_FULL = object()   # (kept for older callers) every slot of a line's family holds another line: the line is kept under an overflow key (`overflow_key`)


def family_keys(key: str):
    """The keys a line may be stored under: its key (`ekey_of`), then a numbered slot each, in the order an ingest looks (`key_to_store`) and a migration places a row. The key holds none of
    what was said, so two prompts of one moment, or two start kinds of one session, share it and take a slot each."""
    yield key
    for number in range(1, FAMILY_LIMIT):
        yield hashlib.sha1(jdump(["hook-beyond", key, number]).encode()).hexdigest()[:20]


def payload_of(value) -> dict | None:
    """The payload a stored row holds, or a line's, as a map (None for text that is not one)."""
    if isinstance(value, dict):
        return value
    try:
        parsed = json.loads(value or "{}")
    except (TypeError, ValueError):
        return None
    return parsed if isinstance(parsed, dict) else None


def backed_by(conn, session, call):
    """The function `same_line` asks whether a tool field the line it would drop holds, and the row that is kept does not, is in `tool_io` under this session and call (`backing.retained`)."""
    def backed(column: str, keys: tuple, payload: dict) -> bool:
        value = payload.get(keys[0])
        text = value if isinstance(value, str) else (mask.dumps(value) if value is not None else None)
        missing, _ = backing.retained(conn, {"session_id": session, "tool_use_id": call}, column, text, payload, keys)
        return missing in (None, "hidden")
    return backed


def same_line(held, other, *, event: str, backed=None) -> bool:
    """Whether two lines are one line, on what each retained (`sameness`): every typed text column (the tool, the folder, the mode, the effort, the start kind: two `SessionStart` lines of
    one moment with the sources `startup` and `resume` are two lines), the duration, the flag that hides a call, and the payload. <held> is the row that is kept and <other> the line or the
    row that would be dropped if they are one; both are rows or maps with those names and the payload as text or a map. The tool fields of a tool event (`MOVED_FIELDS`: `tool_io` holds the
    arguments and the result under the same call) are compared where both have them; a field only <other> has is the only copy of it unless <backed>(column, keys, payload) says `tool_io`
    holds it (`backing.retained`): then the lines are two lines and both stay. A field only <held> has loses nothing when <other> goes."""
    for name in DISPLAY_COLUMNS:
        left, right = held[name] if held[name] is not None else "", other[name] if other[name] is not None else ""
        if not sameness.same_text(str(left), str(right)):
            return False
    if capture.scalar(held["duration_ms"]) != capture.scalar(other["duration_ms"]) or int(bool(held["hidden"])) != int(bool(other["hidden"])):
        return False
    left, right = payload_of(held["payload"]), payload_of(other["payload"])
    if left is None or right is None:
        return left is None and right is None
    if event in TOOL_EVENTS:
        for column, keys in backing.SLIM_FIELDS.values():
            kept, dropped = [k for k in keys if k in left], [k for k in keys if k in right]
            if kept and dropped:
                if not sameness.same_json({k: left[k] for k in kept}, {k: right[k] for k in dropped}):
                    return False   # both say something of the call's arguments or result, and not the same thing
            elif dropped and not (backed is not None and backed(column, keys, right)):
                return False   # the line holds the only copy of what the call said
        left, right = ({k: v for k, v in side.items() if k not in MOVED_FIELDS} for side in (left, right))
    return sameness.same_json(left, right)


def same_stored_line(held, late, backed=None) -> bool:
    """Whether two stored hook rows that share a key are one line: <late> is a row an older writer stored after the upgrade (`upgrade.repair_late_rows`), <held> the row this version
    holds under the key. The late row's payload is read as this version reads a line (masked as parsed values with the current rules, which leaves masked text as it is), then the rows
    are compared as an ingest compares a line with a row (`same_line`, with <backed> for the tool fields). Anything that differs is two lines."""
    late_payload = payload_of(late["payload"])
    if late_payload is None:
        return False
    masked, _found = mask.mask_json(late_payload)
    return same_line(held, {**{name: late[name] for name in (*DISPLAY_COLUMNS, "duration_ms", "hidden")}, "payload": masked}, event=held["event"], backed=backed)


def key_to_store(conn, session: str, event: str, key: str, line: dict) -> str | None:
    """The key a line is stored under, or None when it is stored already (the same line, `same_line`, is in a slot of its family). An `Overflow` key when no slot is free. <line> may carry
    the call id (`tool_use_id`): the tool fields it holds that the row it meets does not are compared with `tool_io` (`backed_by`)."""
    backed = backed_by(conn, session, line.get("tool_use_id"))
    for slot in family_keys(key):
        held = conn.execute("SELECT " + ", ".join((*DISPLAY_COLUMNS, "duration_ms", "hidden", "payload")) + " FROM hook_events WHERE session_id = ? AND event = ? AND ekey = ?",
                            (session, event, slot)).fetchone()
        if held is None:
            return slot
        if same_line(held, line, event=event, backed=backed):
            return None
    spill = Overflow(overflow_key(key, session, event, line))   # every slot holds another line: this one is kept under a key made of what it says, so a replay of it finds it
    return None if conn.execute("SELECT 1 FROM hook_events WHERE session_id = ? AND event = ? AND ekey = ?", (session, event, str(spill))).fetchone() else spill


class Overflow(str):
    """The key a line is stored under when every slot of its family holds another line: a marker so the insert counts it (`capture/hook_family_overflow`)."""


def overflow_key(key: str, session: str, event: str, line: dict) -> str:
    """The key of a line whose family is full: a digest of its key and of what it says (the typed columns, the duration, the flag and the payload)."""
    shown = [line.get(name) for name in (*DISPLAY_COLUMNS, "duration_ms", "hidden")]
    return hashlib.sha1(jdump(["hook-overflow", key, session, event, shown, line.get("payload")]).encode()).hexdigest()[:20]


def overflow_key_of_row(conn, hook_id, key: str) -> str | None:
    """The overflow key of the line a stored hook row holds (`overflow_key` made from the row, its payload read as a line's is, `same_stored_line`): what an upgrade or a repair gives a
    row for which no slot of <key> is free, so the same line arriving again, or an older writer storing it again, finds it. None for a row whose payload is not a map."""
    row = conn.execute("SELECT session_id, event, payload, hidden, duration_ms, " + ", ".join(DISPLAY_COLUMNS) + " FROM hook_events WHERE hook_id = ?", (hook_id,)).fetchone()
    payload = payload_of(row["payload"]) if row is not None else None
    if payload is None:
        return None
    line = {**{name: row[name] for name in (*DISPLAY_COLUMNS, "duration_ms", "hidden")}, "payload": mask.mask_json(payload)[0]}
    return overflow_key(key, row["session_id"], row["event"], line)


# The typed columns of a hook row that are text the hook was handed (a tool's name, the folder, the mode, the start kind, a rule file's kind and why it loaded): masked like any
# stored text. The ids (`session_id`, `tool_use_id`, `prompt_id`, `agent_id`) and `file_path` are not: they are how the row joins the log, `tool_io` and `instruction_items`
# (which hold the same values from the log, unmasked), and the hook never records the path of a credential file's content.
DISPLAY_COLUMNS = ("tool_name", "cwd", "permission_mode", "effort", "source", "memory_type", "load_reason")


def insert(conn, entry: dict, now: float, blobs: instructions.Blobs) -> int:
    event = entry.get("event")
    if not isinstance(event, str) or not event:
        raise ValueError("event")
    ekey = ekey_of(entry)   # the key is the line as the spool holds it, never the masked copy: a replay of the same line is the same row
    body, found = current_payload(entry)
    counts = dict(entry.get("masked") if isinstance(entry.get("masked"), dict) else {})
    for kind, number in found.items():
        counts[kind] = counts.get(kind, 0) + number
    payload = entry.get("payload") if isinstance(entry.get("payload"), dict) else {}
    at = entry.get("at") if isinstance(entry.get("at"), (int, float)) else None
    scalar = capture.scalar
    shown = {column: capture.clean_value(entry.get(column), counts) for column in DISPLAY_COLUMNS}   # every copy of a text is derived from the masked value
    duration = entry.get("duration_ms") if isinstance(entry.get("duration_ms"), (int, float)) and not isinstance(entry.get("duration_ms"), bool) else None
    session = scalar(str(entry.get("session_id") or ""))
    # the key holds none of what was said: a line that meets a row under its key is a repeat only when it is that line (`same_line`), else it goes to the next free slot
    ekey = key_to_store(conn, session, event, ekey, {**{column: scalar(shown[column]) for column in DISPLAY_COLUMNS}, "duration_ms": duration, "hidden": int(bool(entry.get("hidden"))), "payload": body, "tool_use_id": entry.get("tool_use_id")})
    if isinstance(ekey, Overflow):
        db.bump(conn, "capture", "hook_family_overflow", now=now)
    count = 0 if ekey is None else conn.execute(
        "INSERT OR IGNORE INTO hook_events(session_id, event, at, received_at, tool_name, tool_use_id, prompt_id, agent_id, cwd, permission_mode, effort, source, "
        "file_path, memory_type, load_reason, duration_ms, hidden, payload, masked, ekey, key_version) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (session, event, at, now, scalar(shown["tool_name"]), scalar(entry.get("tool_use_id")), scalar(entry.get("prompt_id")),
         scalar(entry.get("agent_id")), scalar(shown["cwd"]), scalar(shown["permission_mode"]), scalar(shown["effort"]), scalar(shown["source"]),
         scalar(entry.get("file_path")), scalar(shown["memory_type"]), scalar(shown["load_reason"]), duration,
         int(bool(entry.get("hidden"))), jdump(body), jdump(counts), ekey, schema.KEY_VERSION)).rowcount
    text, digest = payload.get("text"), entry.get("sha256")
    if event == "InstructionsLoaded" and isinstance(text, str) and isinstance(digest, str) and isinstance(entry.get("file_path"), str):
        path = entry["file_path"]
        blobs.put(text, instructions.file_kind(path), now, full_hash=digest)
        meta = {k: capture.clean_value(entry[k], {}) for k in ("load_reason", "parent_file_path") if entry.get(k)}
        if body.get("globs"):   # the masked copy the event row holds, not the line's own
            meta["globs"] = body["globs"]
        conn.execute(
            "INSERT OR IGNORE INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s, offset, source_id, meta) "
            "VALUES (?, 'hook', ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, ?)",
            (str(entry.get("session_id") or ""), instructions.file_kind(path), path, str(shown["memory_type"] or ""), digest, int(entry.get("size") or len(text)),
             at or now, jdump(meta)))
    return count


def ingest_spool(conn, folder, now: float, *, kind: str = "hooks", max_lines: int = 5000) -> dict:
    blobs = instructions.Blobs(conn)
    return capture.read_spool(conn, folder, now, kind, lambda entry: insert(conn, entry, float(entry.get("received_at") or now), blobs), max_lines=max_lines)
