"""Capture option 5: the lines the Claude Code hook (hooks/capture_hook.py) appended to the hook spool, taken into `hook_events` (README, "Capture: more per
agent turn").

The hook script writes; this module only reads. Each tick the daemon stats `<store>/hook-spool/` and, when a file grew, takes the complete new lines (a cursor per
file in `spool_files`, committed with the rows, so a line is read once). A line is one hook event, already masked and capped by the script:

  hook_events   one row per event: session, event name, time, tool name and call id, prompt id, agent id, folder, permission mode, effort, and the masked payload
                (the prompt, a tool's whole input on PreToolUse, its whole response and the duration on PostToolUse, the final message on Stop). A row is unique by a
                digest of the line, so a replayed spool is not doubled. `source` is SessionStart's start kind (startup, resume, clear, compact, fork) or SessionEnd's reason:
                the label the logs never carried (the link to the session a resume or compact came from is still unknown: the hook is not given it).
  instruction_items  an InstructionsLoaded event adds an item of basis `hook`: the file's path, kind, scope (User, Project ...), the hash of the bytes the agent had
                loaded and, in `blobs`, their masked text (emails kept): exactly the wording at the moment it was loaded, nothing inferred.

Rows older than `hook_retention_days` (180; 0 keeps for ever) are purged hourly; `forget` removes a session's rows.
"""

from __future__ import annotations

import hashlib
import json

from . import capture, instructions

SESSION_START = "SessionStart"


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def ekey_of(entry: dict) -> str:
    basis = [entry.get("session_id"), entry.get("event"), entry.get("at"), entry.get("tool_use_id"), entry.get("file_path"), jdump(entry.get("payload") or {})]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def insert(conn, entry: dict, now: float, blobs: instructions.Blobs) -> int:
    event = entry.get("event")
    if not isinstance(event, str) or not event:
        raise ValueError("event")
    payload = entry.get("payload") if isinstance(entry.get("payload"), dict) else {}
    at = entry.get("at") if isinstance(entry.get("at"), (int, float)) else None
    count = conn.execute(
        "INSERT OR IGNORE INTO hook_events(session_id, event, at, received_at, tool_name, tool_use_id, prompt_id, agent_id, cwd, permission_mode, effort, source, "
        "file_path, memory_type, load_reason, duration_ms, hidden, payload, masked, ekey) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        (str(entry.get("session_id") or ""), event, at, now, entry.get("tool_name"), entry.get("tool_use_id"), entry.get("prompt_id"), entry.get("agent_id"),
         entry.get("cwd"), entry.get("permission_mode"), entry.get("effort"), entry.get("source"), entry.get("file_path"), entry.get("memory_type"), entry.get("load_reason"),
         entry.get("duration_ms") if isinstance(entry.get("duration_ms"), (int, float)) else None, int(bool(entry.get("hidden"))),
         jdump({k: v for k, v in payload.items() if k != "text"}), jdump(entry.get("masked") or {}), ekey_of(entry))).rowcount
    text, digest = payload.get("text"), entry.get("sha256")
    if event == "InstructionsLoaded" and isinstance(text, str) and isinstance(digest, str) and isinstance(entry.get("file_path"), str):
        path = entry["file_path"]
        blobs.put(text, instructions.file_kind(path), now, full_hash=digest)
        meta = {k: entry[k] for k in ("load_reason", "parent_file_path") if entry.get(k)}
        if payload.get("globs"):
            meta["globs"] = payload["globs"]
        conn.execute(
            "INSERT OR IGNORE INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s, offset, source_id, meta) "
            "VALUES (?, 'hook', ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, ?)",
            (str(entry.get("session_id") or ""), instructions.file_kind(path), path, str(entry.get("memory_type") or ""), digest, int(entry.get("size") or len(text)),
             at or now, jdump(meta)))
    return count


def ingest_spool(conn, folder, now: float, *, kind: str = "hooks", max_lines: int = 5000) -> dict:
    blobs = instructions.Blobs(conn)
    return capture.read_spool(conn, folder, now, kind, lambda entry: insert(conn, entry, float(entry.get("received_at") or now), blobs), max_lines=max_lines)
