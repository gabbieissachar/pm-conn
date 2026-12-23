#!/usr/bin/env python3
"""The Claude Code hook that records exactly what happened, for the reader store (README, "Capture: more per agent turn", option 5).

Claude Code runs this on session start, on every prompt, before and after every tool call, when an instruction file is loaded, and at the end. It reads
the event on standard input, masks it, and appends one JSON line to `<store>/hook-spool/<UTC day>.jsonl` (owner-only); the store's daemon takes the lines
into `hook_events`. It prints NOTHING (a SessionStart or UserPromptSubmit hook's output would be added to the model's context), never blocks, never asks,
and always exits 0: any failure is swallowed and, at most, noted as a `hook_error` line. It is installed asynchronously (`"async": true`), so it never delays
a tool call, and only by `reader_store.py capture-install apply --go` after the owner's go.

What a line holds: session id, event, time, folder, permission mode, effort, prompt id, agent id; for a tool event (PreToolUse, PostToolUse, PostToolUseFailure,
PermissionRequest) only the tool name, the call id, the duration and whether the credential-path rule hides the call: the call's arguments and result are in
`tool_io`, read from the log under the same call id, and are not written twice; for a prompt its text; for InstructionsLoaded the file's path, kind, load reason, and
its content as it is on disk when the event arrives (a hash of those bytes, the size and the masked text); for Stop the final message. Every text is masked and
cut at `CONN_HOOK_ITEM_CAP` characters (default 8,000). Standard library only, and the store's mask.py and the reader's tool_steps.py read from the checkout
this file sits in.
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
STORE = HERE.parent
sys.path.insert(0, str(STORE))
CAP = int(os.environ.get("CONN_HOOK_ITEM_CAP", "8000") or 8000)
FILE_CAP = 200_000
# The fields of a record that are text the harness handed the hook and that are not an id or a path the row joins the log by (`session_id`, `tool_use_id`, `prompt_id`, `agent_id`,
# `file_path`): masked before the line is written (rstore/hooks.py DISPLAY_COLUMNS, and the instruction file's parent path and the agent's type and model).
# The harness also hands the hook the path of its transcript (`transcript_path`); no consumer reads it (the store finds the log by the session id), and it holds the user's and the
# project's folder names, so the record does not carry it.
TEXT_FIELDS = ("tool_name", "cwd", "permission_mode", "effort", "source", "memory_type", "load_reason", "parent_file_path", "agent_type", "model")


def store_dir() -> Path:
    named = os.environ.get("CONN_READER_STORE_DIR")
    return Path(named).expanduser() if named else Path.home() / ".config" / "conn-transcript-reader" / "store"


def spool_append(record: dict) -> None:
    import fcntl
    folder = store_dir() / "hook-spool"
    if not folder.is_dir():
        for part in (folder.parent, folder):
            if not part.is_dir():
                part.mkdir(mode=0o700)
            os.chmod(part, 0o700)
    path = folder / (time.strftime("%Y%m%d", time.gmtime(record["at"])) + ".jsonl")
    data = (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        os.write(fd, data)
    finally:
        os.close(fd)  # closing releases the lock


def tool_steps_module():
    prototype = STORE.parent / "prototype"
    if str(prototype) not in sys.path:
        sys.path.insert(0, str(prototype))
    import tool_steps  # noqa: E402
    return tool_steps


def field(mask, value, name: str, out: dict, counts: dict, emails: bool = True, cap: int = CAP) -> None:
    if value is None:
        return
    if isinstance(value, (dict, list)):  # an object is masked as values (a quote in a string is a quote), not as the JSON text it is written as
        stored, found, original, cut = mask.safe_jsonish(json.dumps(value, ensure_ascii=False, separators=(",", ":")), cap, emails=emails)
    else:
        stored, found, original, cut = mask.safe_text(value if isinstance(value, str) else str(value), cap, emails=emails)
    out[name] = stored
    out[name + "_len"] = original
    if cut:
        out[name + "_cut"] = 1
    for kind, number in found.items():
        counts[kind] = counts.get(kind, 0) + number


def build(payload: dict, now: float) -> dict:
    from rstore import mask
    event = str(payload.get("hook_event_name") or "")
    effort = payload.get("effort")
    record: dict = {"v": 1, "at": now, "event": event, "session_id": str(payload.get("session_id") or ""), "cwd": payload.get("cwd"),
                    "permission_mode": payload.get("permission_mode"), "prompt_id": payload.get("prompt_id"),
                    "agent_id": payload.get("agent_id"), "agent_type": payload.get("agent_type"),
                    "effort": effort.get("level") if isinstance(effort, dict) else effort}
    body: dict = {}
    counts: dict = {}
    if event in ("PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"):
        name = payload.get("tool_name")
        record.update(tool_name=name, tool_use_id=payload.get("tool_use_id"), duration_ms=payload.get("duration_ms"))
        # Metadata only: the call's arguments and result are in `tool_io` under the same call id (read from the log, masked once, with the reader's
        # credential-path rule), and a second copy of them here was 2.7 times the size of that table. What the log cannot say stays: the permission
        # mode and effort in force, the duration, and whether the credential-path rule hid the call.
        steps = tool_steps_module()
        tool_input = payload.get("tool_input") if isinstance(payload.get("tool_input"), dict) else {}
        record["hidden"] = bool(steps.make_step({"name": str(name or "tool"), "input": tool_input}, None, 0).get("h"))
    elif event == "UserPromptSubmit":
        field(mask, payload.get("prompt"), "prompt", body, counts)
    elif event == "SessionStart":
        record.update(source=payload.get("source"), model=payload.get("model"))
    elif event == "SessionEnd":
        record.update(source=payload.get("reason"))
    elif event == "InstructionsLoaded":
        path = str(payload.get("file_path") or "")
        record.update(file_path=path, memory_type=payload.get("memory_type"), load_reason=payload.get("load_reason"), parent_file_path=payload.get("parent_file_path"))
        steps = tool_steps_module()
        if path and not steps.sensitive_path(path):
            try:
                data = Path(path).read_bytes()[:8_000_000]
                record["sha256"], record["size"] = hashlib.sha256(data).hexdigest(), len(data)
                field(mask, data.decode("utf-8", errors="replace"), "text", body, counts, emails=False, cap=FILE_CAP)
            except OSError:
                pass
        if payload.get("globs"):
            body["globs"], found = mask.mask_json(payload["globs"])   # the reader masks it again (idempotent): the spool file must not hold a secret in a glob either
            for kind, number in found.items():
                counts[kind] = counts.get(kind, 0) + number
    elif event in ("Stop", "SubagentStop"):
        field(mask, payload.get("last_assistant_message"), "last_assistant_message", body, counts)
    elif event == "PreCompact":
        record["source"] = payload.get("trigger")
    for column in TEXT_FIELDS:   # the text the hook was handed and records beside the ids: masked here, as the reader masks it, so the spool file holds none of it in clear
        if column in record:
            record[column], found = mask.stored_text(record[column])
            for kind, number in found.items():
                counts[kind] = counts.get(kind, 0) + number
    record["payload"] = body
    record["masked"] = counts
    return {k: v for k, v in record.items() if v is not None}


def main() -> int:
    try:
        payload = json.loads(sys.stdin.read() or "{}")
        if not isinstance(payload, dict):
            return 0
        spool_append(build(payload, time.time()))
    except BaseException as error:  # noqa: BLE001 - nothing a hook does may reach the session: note it if possible and leave
        try:
            spool_append({"v": 1, "at": time.time(), "event": "hook_error", "session_id": "", "payload": {"error": type(error).__name__}})
        except BaseException:  # noqa: BLE001
            pass
    return 0


if __name__ == "__main__":
    main()
    sys.exit(0)
