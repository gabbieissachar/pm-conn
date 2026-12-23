"""Capture option 3: OpenTelemetry events from Claude Code and Codex, received locally and kept beside the log (README, "Capture: more per agent turn").

Both harnesses can export structured events (the model request with its tokens and cost, the tool decision, the tool result) to an OTLP/HTTP
endpoint. This module is that endpoint and its reader:

  receiver   `Receiver`: a loopback-only HTTP server on a thread of the daemon (`otel_port`, default 0 = off). It accepts OTLP/HTTP **JSON** logs
             (POST /v1/logs; gzip accepted), normalizes each log record, masks it and appends it to `<store>/otel-spool/<day>.jsonl` (owner-only).
             It never touches the database: the daemon stays the one writer. Metrics and traces are acknowledged and dropped (the log events
             carry the same tokens and cost); protobuf is refused with a message naming the setting that fixes it. It never answers an error that would
             make the harness retry for ever, and it never stops the daemon.
  reader     `ingest_spool`: each tick the daemon takes the lines the spool gained (a cursor per file in `spool_files`, committed with the rows) into
             `telemetry_events`, one row per event, unique by a digest of the record, so a line read twice is one row.
  purge      `telemetry_retention_days` (default 365; 0 keeps for ever), in capture.purge.

What is logged is the harness's own choice, and the settings that turn it on keep prompts off by default: Claude Code adds the prompt text only with
`OTEL_LOG_USER_PROMPTS=1`, tool arguments with `OTEL_LOG_TOOL_DETAILS=1`, raw request bodies with `OTEL_LOG_RAW_API_BODIES`; Codex adds the prompt
only with `log_user_prompt = true`. Whatever arrives is masked (mask.py) and every attribute is capped before it is written. The user's email and
id attributes are dropped; the account and organisation ids stay (they name the session's owner, which `sessions` already holds).

Turning telemetry on is a change to the owner's harness settings and is not done here: `capture_install.py` prints it and applies it only on the owner's `go`.
"""

from __future__ import annotations

import gzip
import hashlib
import http.server
import json
import os
import re
import threading
import time
from datetime import datetime
from pathlib import Path

from . import capture, db, mask, sameness, schema

# Events that say what the harness started (its hooks, plugins and servers registering, its settings resolving) and repeat dozens of times a session:
# counted by name (`telemetry_dropped/<name>`), never stored. The 70-odd of them at a Claude Code start carried about 120 KB of attributes.
NOISE_EVENTS = {"hook_registered", "plugin_loaded", "plugin_installed", "mcp_server_connection", "managed_settings_resolved", "hook_execution_start",
                "feedback_survey", "startup_phase", "websocket_connect", "websocket_request", "turn_ttft"}
KEEP_SSE_KINDS = {"response.completed"}  # Codex's stream events: the completed one carries the tokens, the rest are deltas
# The stream event types of the Responses API, which is what Codex's `sse_event` carries: the only kinds a dropped stream event is counted under by name (`telemetry_dropped/
# sse_event:<kind>`). Any other text in `event.kind`, a kind a newer harness adds included, is counted as `sse_event:other`: a counter key is never made from what an attribute said.
KNOWN_SSE_KINDS = frozenset(
    {"response.created", "response.in_progress", "response.completed", "response.failed", "response.incomplete", "response.queued",
     "response.output_item.added", "response.output_item.done", "response.content_part.added", "response.content_part.done",
     "response.output_text.delta", "response.output_text.done", "response.output_text.annotation.added", "response.refusal.delta", "response.refusal.done",
     "response.function_call_arguments.delta", "response.function_call_arguments.done", "response.custom_tool_call_input.delta", "response.custom_tool_call_input.done",
     "response.reasoning_summary_part.added", "response.reasoning_summary_part.done", "response.reasoning_summary_text.delta", "response.reasoning_summary_text.done",
     "response.reasoning_text.delta", "response.reasoning_text.done", "error"}
    | {f"response.{tool}.{step}" for tool in ("file_search_call", "web_search_call", "code_interpreter_call", "image_generation_call", "mcp_call", "mcp_list_tools")
       for step in ("in_progress", "searching", "completed", "interpreting", "generating", "failed")}
    | {"response.code_interpreter_call_code.delta", "response.code_interpreter_call_code.done", "response.image_generation_call.partial_image",
       "response.mcp_call_arguments.delta", "response.mcp_call_arguments.done"})
DROP_ATTRS = {"user.email", "user.id", "terminal.type", "host.name", "host.id"}
SESSION_KEYS = ("session.id", "conversation.id", "conversation_id", "thread.id")
TOKEN_KEYS = {
    "input_tokens": ("input_tokens", "input_token_count"),
    "output_tokens": ("output_tokens", "output_token_count"),
    "cache_read_tokens": ("cache_read_tokens", "cached_token_count", "cache_read_input_tokens"),
    "cache_creation_tokens": ("cache_creation_tokens", "cache_creation_input_tokens"),
}
SPOOL_VERSION = 1
ATTR_CAP = 4000
TOTAL_CAP = 24000
COLUMN_CAP = 200
# An event name is a lower-case identifier the harness chose (`api_request`, `tool_result`, `skill_activated`). Any other text that reached the name (the body of a free-form
# log record, which is the whole message) is not a name: the event is named `log` and the text, masked, is kept in the attribute `log.body`.
EVENT_NAME = re.compile(r"^[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*){0,2}$")
FREE_FORM = "log"
NAME_PREFIXES = ("claude_code.", "codex.")


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


# ------------------------------------------------------------------------------------------------------------------------ OTLP JSON

def any_value(value):
    """An OTLP AnyValue as a Python value."""
    if not isinstance(value, dict):
        return value
    for key in ("stringValue", "boolValue", "doubleValue"):
        if key in value:
            return value[key]
    if "intValue" in value:
        try:
            return int(value["intValue"])
        except (TypeError, ValueError):
            return value["intValue"]
    if "arrayValue" in value:
        return [any_value(v) for v in (value["arrayValue"] or {}).get("values", [])]
    if "kvlistValue" in value:
        return key_values((value["kvlistValue"] or {}).get("values", []))
    if "bytesValue" in value:
        return "[bytes]"
    return None


def key_values(items) -> dict:
    out = {}
    for item in items or []:
        if isinstance(item, dict) and isinstance(item.get("key"), str):
            out[item["key"]] = any_value(item.get("value"))
    return out


def number(value):
    if isinstance(value, bool) or value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def exact_nanos_text(value) -> str | None:
    """A time in nanoseconds as a spool line holds it (text of digits), or None for anything else."""
    return value if isinstance(value, str) and value.isascii() and value.isdigit() and len(value) <= 20 else None


def exact_nanos(record: dict) -> str | None:
    """The record's time as OTLP gives it, in whole nanoseconds, as text (a 64-bit integer, which OTLP/JSON writes as a string; a float is not exact and is not used). Two
    records a nanosecond apart have the same time as a float of seconds (`at`), and differ here."""
    for name in ("timeUnixNano", "observedTimeUnixNano"):
        value = record.get(name)
        if isinstance(value, bool):
            continue
        if isinstance(value, int) and value > 0:
            return str(value)
        if isinstance(value, str) and value.isascii() and value.isdigit() and int(value) > 0:
            return str(int(value))
    return None


ISO_TIME = re.compile(r"^(\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2})(?:[.,](\d+))?(Z|[+-]\d{2}(?::?\d{2})?)?$")


def iso_nanos(value) -> str | None:
    """The time of an ISO 8601 timestamp text (`event.timestamp`, which Claude Code gives to the millisecond and another exporter may give to the nanosecond) in whole nanoseconds, as
    text, or None when the text is not one. The fraction is read digit by digit: `datetime` keeps six, so two stamps a nanosecond apart gave one time (`at`), and a record that has
    no `timeUnixNano` had no exact time to tell them apart by. Digits past the ninth are not nanoseconds and are cut. The whole seconds are read as `outcomes.iso_epoch` reads them
    (a stamp with no zone is in local time there too), so the float and the exact time say the same second."""
    if not isinstance(value, str) or len(value) > 64:
        return None
    found = ISO_TIME.match(value.strip())
    if not found:
        return None
    base, fraction, zone = found.groups()
    if zone == "Z":
        zone = "+00:00"
    elif zone and ":" not in zone:
        zone = zone[:3] + ":" + (zone[3:] or "00")
    try:
        seconds = datetime.fromisoformat(base.replace(" ", "T") + (zone or "")).timestamp()
    except (ValueError, OverflowError, OSError):
        return None
    whole = int(seconds)
    if whole <= 0:
        return None
    return str(whole * 1_000_000_000 + int((fraction or "")[:9].ljust(9, "0")))


def integer(value):
    parsed = number(value)
    return int(parsed) if parsed is not None else None


def boolean(value):
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, str) and value.lower() in ("true", "false"):
        return int(value.lower() == "true")
    return None


def first(attrs: dict, names):
    for name in names:
        if attrs.get(name) not in (None, ""):
            return attrs[name]
    return None


def is_event_name(name) -> bool:
    """Whether <name> is an event name and not text: a short lower-case identifier that masking leaves as it is."""
    return isinstance(name, str) and len(name) <= 64 and bool(EVENT_NAME.match(name)) and mask.mask_text(name)[0] == name


def event_name_of(record: dict, attrs: dict) -> tuple[str, str | None]:
    """(the event's name, the free-form text that was in its place). The name is the `event.name` attribute, or a body that begins with the harness's own prefix
    (`claude_code.user_prompt`), without the prefix, and only when it is an event name (`is_event_name`). Any other body or name is a free-form log message, not a
    name: the event is named `log` and the text is returned for the caller to keep, masked, as an attribute."""
    raw = attrs.get("event.name")
    from_body = not isinstance(raw, str) or not raw
    if from_body:
        body = any_value(record.get("body"))
        raw = body if isinstance(body, str) else ""
    name = raw
    prefixed = False
    for prefix in NAME_PREFIXES:
        if name.startswith(prefix):
            name, prefixed = name[len(prefix):], True
            break
    if name and (prefixed or not from_body) and is_event_name(name):
        return name, None
    return FREE_FORM, raw or None


def legacy_name_of(record: dict, attrs: dict) -> str:
    """The name an event carried before free-form text was told apart from a name (the first receiver): the `event.name` attribute, or the body, with the harness's own
    prefix cut off, whatever text that was. It is part of an event's identity (`ekey_of`): the key of a free-form log line is made from the text the line said, so two
    different messages are two rows, a resend of one is one row, and a line stored by the first receiver is the same row when its export arrives again."""
    name = attrs.get("event.name")
    if not isinstance(name, str) or not name:
        body = any_value(record.get("body"))
        name = body if isinstance(body, str) else ""
    for prefix in NAME_PREFIXES:
        if name.startswith(prefix):
            return name[len(prefix):]
    return name


def source_of(service: str, raw_name: str) -> str:
    if service in ("claude-code", "claude-code-desktop") or service.startswith("claude"):
        return "claude_code"
    if service.startswith("codex"):
        return "codex"
    return "codex" if raw_name.startswith("codex.") else "claude_code" if raw_name.startswith("claude_code.") else service or "unknown"


# Typed text columns that are copies of an attribute (the model, the tool, the decision, the ids) or of a resource value: each is masked and capped like any other text.
TEXT_COLUMNS = ("source", "session_id", "prompt_id", "model", "tool_name", "tool_use_id", "decision")


def clean_column(value, counts: dict, cap: int = COLUMN_CAP):
    """<value> as a typed column holds it (`capture.clean_value`, the rule every typed copy of a text follows): a string is masked, a list or a map is masked as values
    and written as JSON text (an attribute can hold either, and `capture.scalar` would otherwise write it out as it came), a number is left as it is; the text is capped.
    What is found is counted in <counts>."""
    return capture.clean_value(value, counts, cap)


def drop_label(name, kind=None) -> str:
    """The label a dropped event is counted under (`telemetry_dropped/<label>`, and the spool's `dropped`): the name of one of the harness's own noise events, or
    `sse_event:<kind>` for a Codex stream event whose kind is one of the Responses API's documented stream event types (`KNOWN_SSE_KINDS`), else `sse_event:other`, and `other`
    for anything else. Nothing of an attribute's text reaches a counter key or the spool that way: the label is one of a closed set."""
    if name in NOISE_EVENTS:
        return name
    if name == "sse_event":
        return "sse_event:" + kind if isinstance(kind, str) and kind in KNOWN_SSE_KINDS else "sse_event:other"
    return "other"


def clean_drop_label(label) -> str:
    """A label read back from a spool line or the counters table, in the same closed set as `drop_label` (a line written by an older receiver may carry any text)."""
    if isinstance(label, str) and label in NOISE_EVENTS:
        return label
    if isinstance(label, str) and label.startswith("sse_event:"):
        return drop_label("sse_event", label[len("sse_event:"):])
    return "other"


def clean_attrs(attrs: dict, attr_cap: int = ATTR_CAP) -> tuple[dict, dict]:
    """(attributes masked as parsed values, each string capped, and the whole set replaced by its key list when it is still over TOTAL_CAP; counts)."""
    masked, counts = mask.mask_attrs(attrs)
    out = {}
    for key, value in masked.items():
        if isinstance(value, str) and len(value) > attr_cap:
            value = mask.cap_text(value, attr_cap)[0]
        out[key] = value
    if len(jdump(out)) > TOTAL_CAP:
        out = {"truncated": True, "keys": sorted(out)[:40]}
    return out, counts


def clean_resource(resource: dict) -> tuple[dict, dict]:
    """The resource values kept (service, os, host architecture, telemetry sdk), masked and capped: a harness or an exporter in front of it can put any text there."""
    kept = {k: v for k, v in (resource or {}).items() if isinstance(k, str) and k not in DROP_ATTRS and k.startswith(("service.", "os.", "host.arch", "telemetry."))}
    masked, counts = mask.mask_attrs(kept)
    return {k: (mask.cap_text(v, COLUMN_CAP)[0] if isinstance(v, str) and len(v) > COLUMN_CAP else v) for k, v in masked.items()}, counts


def sanitize_event(event: dict, attr_cap: int = ATTR_CAP) -> dict:
    """A copy of <event> with nothing in it that the current masking rules would change: the attributes and the resource masked as parsed values, every text column
    masked and capped, and a name that is not an event name replaced by `log` with its text, masked, in the attribute `log.body`. The receiver runs it before an event
    reaches the spool; the reader runs it again before an event reaches the table, so a line the spool took under older rules and the daemon has not read yet is stored
    as the current rules would have written it. The counts of what this pass found are added to `masked`. Idempotent."""
    counts: dict = {}
    out = dict(event)
    attrs = dict(event.get("attrs") if isinstance(event.get("attrs"), dict) else {})
    name = event.get("name")
    if not is_event_name(name):
        if isinstance(name, str) and name:
            attrs.setdefault("log.body", name)
        name = FREE_FORM
    out["name"] = name
    for column in TEXT_COLUMNS:
        out[column] = clean_column(event.get(column), counts)
    out["attrs"], found = clean_attrs(attrs, attr_cap)
    resource, more = clean_resource(event.get("resource") if isinstance(event.get("resource"), dict) else {})
    out["resource"] = resource
    for source in (found, more):
        for kind, number in source.items():
            counts[kind] = counts.get(kind, 0) + number
    if counts:
        merged = dict(event.get("masked") if isinstance(event.get("masked"), dict) else {})
        for kind, number in counts.items():
            merged[kind] = merged.get(kind, 0) + number
        out["masked"] = merged
    return out


def normalize_logs(body: dict, *, attr_cap: int = ATTR_CAP, dropped: dict | None = None) -> list[dict]:
    """The log records of an OTLP/JSON export as flat, masked event dicts (what the spool holds and `telemetry_events` stores). Events in
    NOISE_EVENTS are left out and counted by name in <dropped>. Everything a record's text reaches (the attributes, the resource, the typed columns copied from them, the
    event name) goes through `sanitize_event` before the event is returned."""
    events: list[dict] = []
    for resource_logs in body.get("resourceLogs") or []:
        if not isinstance(resource_logs, dict):
            continue
        resource = key_values((resource_logs.get("resource") or {}).get("attributes"))
        service = str(resource.get("service.name") or "")
        for scope_logs in resource_logs.get("scopeLogs") or []:
            for record in (scope_logs or {}).get("logRecords") or []:
                if not isinstance(record, dict):
                    continue
                attrs = key_values(record.get("attributes"))
                name, free = event_name_of(record, attrs)
                raw_name = str(attrs.get("event.name") or "")
                source = source_of(service, raw_name)
                kind = attrs.get("event.kind")
                drop = drop_label(name, kind) if name in NOISE_EVENTS or (name == "sse_event" and not (isinstance(kind, str) and kind in KEEP_SSE_KINDS)) else None
                if drop:
                    if dropped is not None:
                        dropped[drop] = dropped.get(drop, 0) + 1
                    continue
                nanos = number(record.get("timeUnixNano")) or number(record.get("observedTimeUnixNano"))
                at = nanos / 1e9 if nanos else None
                at_ns = exact_nanos(record)
                if at is None and isinstance(attrs.get("event.timestamp"), str):
                    from .outcomes import iso_epoch
                    at = iso_epoch(attrs["event.timestamp"])
                    at_ns = iso_nanos(attrs["event.timestamp"])   # the exact time of a record that has no `timeUnixNano`: the stamp's own digits, past what a float of seconds holds
                extra = {k: v for k, v in attrs.items() if k not in DROP_ATTRS and not k.startswith("user.email")}
                if free:
                    extra["log.body"] = free
                tool_input = attrs.get("tool_parameters")
                session = str(first(attrs, SESSION_KEYS) or "")
                event = {
                    "source": source, "name": name, "at": at, "session_id": session, "session_digest": capture.owner_digest(session) if session else None,
                    "prompt_id": first(attrs, ("prompt.id", "prompt_id")),
                    "sequence": integer(attrs.get("event.sequence")), "model": first(attrs, ("model", "request_model")),
                    **{key: integer(first(attrs, names)) for key, names in TOKEN_KEYS.items()},
                    "cost_usd": number(first(attrs, ("cost_usd", "cost"))), "duration_ms": number(first(attrs, ("duration_ms", "duration"))),
                    "tool_name": first(attrs, ("tool_name", "tool", "tool.name")), "tool_use_id": first(attrs, ("tool_use_id", "call_id")),
                    "success": boolean(attrs.get("success")), "decision": first(attrs, ("decision",)),
                    "at_ns": at_ns, "attrs": extra, "resource": resource, "masked": {}, "has_tool_parameters": tool_input is not None}
                # The key is made here, from what the record said before any of it was masked or turned into `log`, and travels with the event (the spool, then the table) as
                # a digest, never as text: a free-form line is told apart by what it said, and the key is the one the first receiver made for the same record.
                identity = {**event, "name": legacy_name_of(record, attrs)}
                event = sanitize_event(event, attr_cap)
                # Read only for a record with neither a sequence number nor a time. The text of a free-form line is already the identity's name, and the deployed writer's attributes
                # (which a stored row of it holds) never had `log.body`: leave it out, so a line the deployed writer stored and its resend are one row.
                identity["attrs"] = {k: v for k, v in event["attrs"].items() if k != "log.body"}
                supplied = attrs.get("log.body")
                if not free and isinstance(supplied, str):   # a message the producer itself put in `log.body` is the identity of the line, as it said it (not masked: two secrets that mask to one text are two messages)
                    identity["attrs"]["log.body"] = supplied
                event["ekey"] = derive_key(identity)
                events.append(event)
    return events


# --------------------------------------------------------------------------------------------------------------------- the receiver

class Spool:
    """Append-only JSONL files of normalized events, one per UTC day, owner-only."""

    def __init__(self, folder: Path, clock=time.time):
        self.folder, self.clock = Path(folder), clock
        self.lock = threading.Lock()

    def path(self, now: float | None = None) -> Path:
        return self.folder / (time.strftime("%Y%m%d", time.gmtime(now if now is not None else self.clock())) + ".jsonl")

    def append(self, line: dict) -> None:
        from . import config
        data = (jdump(line) + "\n").encode("utf-8")
        with self.lock:
            config.private_folder(self.folder)
            fd = os.open(self.path(), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            try:
                os.write(fd, data)
            finally:
                os.close(fd)


class Receiver:
    """A loopback OTLP/HTTP-JSON logs endpoint writing to a Spool. `port` 0 picks a free one (tests); read it back from `.port`."""

    def __init__(self, spool: Spool, port: int, host: str = "127.0.0.1", max_body: int = 8_000_000, attr_cap: int = ATTR_CAP, clock=time.time):
        self.spool, self.host, self.requested, self.max_body, self.attr_cap, self.clock = spool, host, port, max_body, attr_cap, clock
        self.server: http.server.ThreadingHTTPServer | None = None
        self.thread: threading.Thread | None = None
        self.counts: dict[str, int] = {}
        self.port = 0

    def count(self, key: str) -> None:
        self.counts[key] = self.counts.get(key, 0) + 1

    def start(self) -> "Receiver":
        receiver = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_args):  # nothing to stderr: the daemon's log is not a place for request lines
                pass

            def reply(self, code: int, body: dict) -> None:
                data = json.dumps(body).encode()
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_POST(self):  # noqa: N802
                try:
                    length = int(self.headers.get("Content-Length") or 0)
                    if length > receiver.max_body:
                        receiver.count("too_large")
                        self.rfile.read(min(length, 1 << 20))
                        return self.reply(413, {"error": "body too large"})
                    raw = self.rfile.read(length)
                    if (self.headers.get("Content-Encoding") or "").lower() == "gzip":
                        raw = gzip.decompress(raw)
                        if len(raw) > receiver.max_body * 4:
                            receiver.count("too_large")
                            return self.reply(413, {"error": "body too large"})
                    kind = (self.headers.get("Content-Type") or "").split(";")[0].strip().lower()
                    path = self.path.split("?")[0]
                    if path in ("/v1/metrics", "/v1/traces"):
                        receiver.count(path.rsplit("/", 1)[1] + "_dropped")
                        return self.reply(200, {})  # acknowledged, not kept: the log events carry the same numbers
                    if path != "/v1/logs":
                        receiver.count("not_found")
                        return self.reply(404, {"error": "only /v1/logs"})
                    if kind != "application/json":
                        receiver.count("not_json")
                        return self.reply(415, {"error": "this endpoint reads OTLP/HTTP JSON: set OTEL_EXPORTER_OTLP_PROTOCOL=http/json (Claude Code) or protocol = \"json\" (Codex)"})
                    dropped: dict = {}
                    events = normalize_logs(json.loads(raw), attr_cap=receiver.attr_cap, dropped=dropped)
                    if events or dropped:
                        receiver.spool.append({"v": SPOOL_VERSION, "received_at": receiver.clock(), "events": events, "dropped": dropped})
                    receiver.count("logs_ok")
                    return self.reply(200, {})
                except (ValueError, OSError, EOFError, UnicodeDecodeError, gzip.BadGzipFile):
                    receiver.count("bad_request")
                    try:
                        self.reply(400, {"error": "unreadable request"})
                    except OSError:
                        pass

        self.server = http.server.ThreadingHTTPServer((self.host, self.requested), Handler)
        self.server.daemon_threads = True
        self.port = self.server.server_address[1]
        self.thread = threading.Thread(target=self.server.serve_forever, name="otel-receiver", daemon=True)
        self.thread.start()
        return self

    def stop(self) -> None:
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()
            self.server = None


# ------------------------------------------------------------------------------------------------------------------------ the reader

EKEY_FORMAT = re.compile(r"^[0-9a-f]{20}$")


def derive_key(event: dict) -> str:
    """A digest of what makes an event itself: a line read twice, or a harness that resends a batch, is one row. The attributes are masked text and are not part of it
    (a change to the masking rules must not make an event already read a new row) unless the event has neither a sequence number nor a time. A free-form log line (named
    `log`, its text in `log.body`) is told apart by a digest of its text, so two messages at the same moment are two rows."""
    attrs = event.get("attrs") if isinstance(event.get("attrs"), dict) else {}
    basis = [event.get("source"), event.get("session_id"), event.get("name"), event.get("sequence"), event.get("at"), event.get("prompt_id"), event.get("tool_use_id")]
    if event.get("name") == FREE_FORM and isinstance(attrs.get("log.body"), str):
        basis.append(hashlib.sha1(attrs["log.body"].encode()).hexdigest()[:20])
    if event.get("sequence") is None and event.get("at") is None:
        basis.append(jdump(attrs))
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


# What an event says about itself besides who, when and in which request: the typed columns a harness fills for the kinds of event that carry them. Two records of one session that
# share a key (the key keeps the time as a float of seconds, so records a nanosecond apart have one) are one event when these agree, and two events when they do not.
STABLE_FIELDS = ("model", "input_tokens", "output_tokens", "cache_read_tokens", "cache_creation_tokens", "cost_usd", "duration_ms", "tool_name", "success", "decision")


def normal(value):
    """A typed column as this version stores it: a text masked and cut to COLUMN_CAP (`capture.clean_value`, idempotent: text already masked and cut is left as it is), anything else as it is.
    A row the deployed writer stored holds the text uncut and unmasked; the same request as this version stores it holds the cut and masked text, and the two are one text here."""
    return capture.clean_value(value, {}, COLUMN_CAP) if isinstance(value, str) else value


def stable_digest(values) -> str:
    """A digest of the STABLE_FIELDS of <values> (an event, or a stored row: both are read by column name), as `stable_values` reads them."""
    return hashlib.sha1(jdump(list(stable_values(values))).encode()).hexdigest()[:20]


def beyond_first_key(key: str, stable: str, at_ns: str | None = None) -> str:
    """The key of an event that shares <key> with an event already stored but is another event (`same_event`): the key and the digest of the stable fields hashed again. Without <at_ns>
    this is slot 1 of the key's family (`slot_key`), the one key every build since the tiers began has used for the second event of a key. With <at_ns> it is the third tier an earlier
    build of this version (never released) used and the current slots replaced (`historical_key`): it is looked for, never made. The first event of a key keeps the key itself, so every
    row that was stored before this existed is found as it always was."""
    basis = ["beyond", key, stable] if at_ns is None else ["beyond", key, stable, at_ns]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


# The slots of a key's family: the key itself, then the key and the stable fields hashed again (the second), then a numbered slot each. An event whose key a stored row holds goes to
# the first slot in this order whose row it is not (`same_event`), and a row an upgrade finds sharing its key with another goes the same way (`upgrade.tiers`): the slots do not hold
# the exact time or any text, so an event, a migrated row and a resend of either find one another whatever clock stamped it and however the text was masked. The first event of a key
# keeps the key itself, so every row stored before this existed is found as it always was.
FAMILY_LIMIT = 32
FAMILY_FULL = object()   # every slot of a family holds another event: the event is kept under an overflow key (`overflow_key`)


def slot_key(key: str, stable: str, number: int) -> str:
    """The key of slot <number> (1 or more) of the family of <key>."""
    if number == 1:
        return beyond_first_key(key, stable)
    return hashlib.sha1(jdump(["beyond", key, stable, "slot", number]).encode()).hexdigest()[:20]


def family_keys(key: str, stable: str):
    """The keys of a family in the order an event is looked for and a row is placed: <key>, then slots 1 to FAMILY_LIMIT - 1."""
    yield key
    for number in range(1, FAMILY_LIMIT):
        yield slot_key(key, stable, number)


class Retained:
    """What a stored row or an event says of itself, in one shape (`row_view`, `event_view`): the typed counters (STABLE_FIELDS), the exact time as the column or the event says it
    (`exact`) or only as the row's own stamp still says it (`inferred`), that stamp's text (`stamp`), the name and the text of a message, the attributes and the resource values, and
    the two typed columns that say which prompt and which call an event belongs to (`ident`; None for a row read without them). The twelfth Codex review, must-fix 2: two
    identical progress messages whose prompt ids were written under two attribute names (`prompt.id`, `prompt_id`) hold no attribute both share, so only these columns tell them apart.
    `deployed` says the record may have been masked by the deployed writer's rules (a row with no key version or a legacy key: a mark then stands for what it replaced); two records this
    version masked are compared as they are (the thirteenth Opus review, S2). `owner` is the digest of the whole session id (`owner_of`, `row_owner`; None when it cannot be told): the session column holds a display form, which two sessions can share, so only
    the digest says whose a record is (the thirteenth Codex review, must-fix 3: the same untimed message of a second session was the first session's row, and a forget of the first left none)."""

    def __init__(self, stable, exact, inferred, stamp, message, attrs, resource=None, ident=None, owner=None, deployed=False):
        self.stable, self.exact, self.inferred, self.stamp, self.message, self.attrs = stable, exact, inferred, stamp, message, attrs
        self.resource = resource if resource is not None else {}
        self.ident = ident
        self.owner = owner
        self.deployed = deployed


def column(values, name):
    """The column <name> of a stored row or the key <name> of an event dict (None when it has neither)."""
    return values.get(name) if isinstance(values, dict) else (values[name] if name in values.keys() else None)


def stable_values(values) -> tuple:
    return tuple(normal(capture.scalar(column(values, name))) for name in STABLE_FIELDS)


def ident_of(prompt, call) -> tuple:
    """(the prompt id, the call id) as text, each as this version stores a typed column (`normal`): the deployed writer's row holds them uncut and unmasked."""
    return tuple(None if value is None else str(normal(capture.scalar(value))) for value in (prompt, call))


def stamp_of(attrs: dict) -> str | None:
    stamp = attrs.get("event.timestamp")
    return stamp if isinstance(stamp, str) and stamp else None


def row_owner(row) -> str | None:
    """The digest of the session a stored row belongs to: the column, else (the deployed writer stored the id whole and no digest) the digest of the id the row holds, when that is not a display
    form. None when the row says neither (a row an earlier build stored under a display form, or one read without the columns)."""
    keys = row.keys()
    digest = row["session_digest"] if "session_digest" in keys else None
    if isinstance(digest, str) and capture.DIGEST_FORMAT.match(digest):
        return digest
    session = row["session_id"] if "session_id" in keys else None
    if isinstance(session, str) and session and not capture.is_shown_form(session):
        return capture.owner_digest(session)
    return None


FOUND_BY = "own:"   # what `absorb` puts before the key in `legacy_key` of a row of this version's own: "found by this key", which says nothing about who wrote the row


def found_by(ekey: str) -> str:
    """The `legacy_key` of a row of this version's own that took in what a copy said and is no longer keyed from the columns it holds (`absorb`)."""
    return FOUND_BY + ekey


def from_deployed_writer(legacy) -> bool:
    """Whether a row's `legacy_key` says the deployed writer wrote the record: the key the deployed writer made for it (an upgraded row, a row stored from a line its receiver queued), which is
    why a mark in the row stands for what it replaced. A row of this version's own that was only marked as found by its key (`found_by`) holds no such key (the fifteenth Opus review, S3: it
    was read as the deployed writer's, so its marks became wildcards against this version's own records, and two requests that differ only after a mark were one). The provenance is in the
    value of the column `legacy_key` and not in a column of its own, because the work that fixed this took no schema level."""
    return legacy is not None and not legacy.startswith(FOUND_BY)


def row_view(row) -> Retained:
    attrs = stored_attrs(row)
    exact = column(row, "at_ns")
    exact = str(exact) if exact is not None else None
    inferred = retained_nanos(row) if exact is None and {"at", "attrs"} <= set(row.keys()) else None
    ident = ident_of(row["prompt_id"], row["tool_use_id"]) if {"prompt_id", "tool_use_id"} <= set(row.keys()) else None
    keys = row.keys()
    deployed = "key_version" not in keys or row["key_version"] is None or ("legacy_key" in keys and from_deployed_writer(row["legacy_key"]))
    return Retained(stable_values(row), exact, inferred, stamp_of(attrs), message_of(row), attrs, stored_map(row, "resource"), ident, row_owner(row), deployed)


def event_view(event: dict) -> Retained:
    attrs = event.get("attrs") if isinstance(event.get("attrs"), dict) else {}
    name = event.get("name")
    body = attrs.get("log.body")
    resource = event.get("resource") if isinstance(event.get("resource"), dict) else {}
    return Retained(stable_values(event), exact_nanos_text(event.get("at_ns")), None, stamp_of(attrs), (name, body if name == FREE_FORM and isinstance(body, str) else None), attrs, resource,
                    ident_of(event.get("prompt_id"), event.get("tool_use_id")), owner_of(event), deployed_line(event))   # (a line this version's receiver wrote carries its key; one the deployed receiver wrote does not, and holds the deployed writer's marks)


def times_agree(a: Retained, b: Retained) -> bool:
    """Whether two records' exact times allow that they are one record: either time unknown is no objection, equal times agree, and two times that differ disagree, except when one is
    only inferred from the stamp a row kept (a record that carried a time of its own took its `at` from that, and a stamp and `timeUnixNano` come from two clocks a nanosecond
    apart) and both carry the same stamp text: that is one record seen twice."""
    one, other = a.exact or a.inferred, b.exact or b.inferred
    if one is None or other is None or one == other:
        return True
    return (a.exact is None or b.exact is None) and a.stamp is not None and a.stamp == b.stamp


def same_retained(a: Retained, b: Retained) -> bool:
    """The rule (`sameness`): the same counters, times that agree, the same message, and attributes that say the same wherever both hold one. The two records that share a key and
    differ in anything visible are two records, and both stay; one that cannot be told apart from another is one."""
    if a.stable != b.stable or not times_agree(a, b):
        return False
    if a.owner is not None and b.owner is not None and a.owner != b.owner:
        return False   # another session is another record, whatever the two say: two sessions can share the display form the column holds
    if a.ident is not None and b.ident is not None and a.ident != b.ident:
        return False   # another prompt or another call is another record, whatever the attributes both hold say
    (name_a, text_a), (name_b, text_b) = a.message, b.message
    wild = a.deployed or b.deployed   # a mark stands for what it replaced only against a record the deployed writer may have masked
    if name_a != name_b or (text_a is None) != (text_b is None) or (text_a is not None and not sameness.same_text(text_a, text_b, wild, single=True)):
        return False
    skip = ("log.body",) if name_a == FREE_FORM else ()   # a free-form message is compared above; a named event's own `log.body` attribute is an attribute like any other
    return sameness.same_attrs(a.attrs, b.attrs, skip=skip, wild=wild, single=True) and sameness.same_attrs(a.resource, b.resource, wild=wild, single=True)   # (a telemetry text is cut once, whole: `sameness.cut_size`)


def same_event(row, event: dict) -> bool:
    """Whether the stored <row> that holds one of an event's slots is that event again: the rule `same_retained` applies to what the row retained and what the event says now.
    The event's sequence number is no proof (two requests of one moment can carry one), and neither is its key."""
    return same_retained(row_view(row), event_view(event))


def learn_time(conn, source, session, key: str, event: dict) -> bool:
    """The event is the row under <key> again (`same_event`): the row keeps what only the event holds, and True says the event can be dropped as a copy. A row stored before the exact time
    was kept has none; the event carries its exact time, and the row keeps it from then on, so a record a nanosecond away with the same fields is told from it (a request resent, and then
    another one a nanosecond later). It also keeps the attributes and resource values the event carries and the row lacks (`additions`). False, with nothing written, when the event says a field the row
    cannot keep (`absorb`): the row is then not shown to be this event, whose field would be lost with it (the fourteenth Codex review, must-fix 4: no route, then route A, then route B left
    a row with neither). A row that is not there has nothing to keep, and the event is a copy of nothing."""
    row = conn.execute("SELECT event_id, ekey, key_version, legacy_key, event_name, at, sequence, attrs, resource FROM telemetry_events WHERE source = ? AND session_id = ? AND ekey = ?", (source, session, key)).fetchone()
    if row is None:
        return True
    sets, kept = absorb(row, event.get("attrs") if isinstance(event.get("attrs"), dict) else {}, event.get("resource") if isinstance(event.get("resource"), dict) else {})
    if not kept:
        return False
    at_ns = exact_nanos_text(event.get("at_ns"))
    if at_ns is not None:
        conn.execute("UPDATE telemetry_events SET at_ns = ? WHERE event_id = ? AND at_ns IS NULL", (at_ns, row["event_id"]))
    if sets:
        conn.execute(f"UPDATE telemetry_events SET {', '.join(f'{name} = ?' for name in sets)} WHERE event_id = ?", (*sets.values(), row["event_id"]))
    return True


LEARN_SKIP = ("event.timestamp",)   # the time evidence of a row is its exact time (`learn_time`) and its own stamp (`retained_nanos`), never one a later delivery brings


def additions(held, attrs: dict, resource: dict) -> dict:
    """{column: JSON text} of the columns the stored row <held> would hold if it took in what another delivery of the record retained (`absorb`)."""
    return absorb(held, attrs, resource)[0]


def absorb(held, attrs: dict, resource: dict) -> tuple[dict, bool]:
    """({column: JSON text}, kept): the columns the stored row <held> (it is read for `event_name`, `at`, `sequence`, `attrs`, `resource`) would hold if it took in what another delivery of the
    record retained and it lacks (the attributes and the resource values it has no key for), and whether it then keeps everything the delivery says. The thirteenth Codex review, must-fix 2: two later
    deliveries that name two service instances, or two routes, were each the same request as a row that named neither, and both were thrown away; the row that takes in the first one's value is
    told from the second, which stays. A value the row holds stays as it is; nothing is added past TOTAL_CAP, to or from a set of attributes that was cut to its key list, or of a message past the
    message itself (`log.body`) and the stamp (`LEARN_SKIP`). A row whose key was made from its attributes (an event with neither a time nor a sequence number: `derive_key`) takes in what
    a copy says too, and is then marked with the key it was found by (`legacy_key`, as `found_by` for a row of this version's own, which says nothing of who wrote it, and as the plain key for a late row of the deployed writer's; the fifteenth round).
    The fourteenth Codex review, must-fix 4: where the row cannot take a value in, the delivery that said it was dropped as a copy and the value was lost (no route, then route A, then route B
    left one row with neither). <kept> is False then: the delivery says a field the row lacks and cannot keep, so it is not proved to be the row again and the caller keeps it as a row of its own.
    A delivery whose own attributes were cut to their key list says no value, and loses none."""
    out: dict = {}
    kept = True
    held_attrs = stored_map(held, "attrs")
    keys = held.keys()
    keyed_from_attrs = held["at"] is None and held["sequence"] is None
    skip = LEARN_SKIP + (("log.body",) if message_of(held)[0] == FREE_FORM else ())
    wanted = {} if attrs.get("truncated") else {name: value for name, value in attrs.items() if name not in skip}
    # A row keyed from its attributes (an event with neither a time nor a sequence number) takes in what a copy says as any other row does (the thirteenth Opus review, N1: of two late
    # copies of one untimed message the one with more attributes was removed and its attributes lost; the fourteenth Codex review, must-fix 4: no route, then route A, then route B). It is
    # then found by what it says (`keyed_from_text`), and marked as keyed from the text it held (`legacy_key`: its own key, the one it was found by until then).
    if held_attrs.get("truncated"):
        present = set(held_attrs.get("keys") or ()) if isinstance(held_attrs.get("keys"), list) else set()   # a row cut to its key list names what it had, and holds no value
        kept = all(name in present for name in wanted)
    else:
        added = {name: value for name, value in wanted.items() if name not in held_attrs}
        if added:
            text = jdump({**held_attrs, **added})
            if len(text) <= TOTAL_CAP:
                out["attrs"] = text
                if keyed_from_attrs and "ekey" in keys and ("legacy_key" not in keys or held["legacy_key"] is None):
                    # a late row (no key version) was written by the deployed writer, and its own key is the key that writer made: the plain value says so; a row of this version's own is found by its key
                    out["legacy_key"] = held["ekey"] if "key_version" in keys and held["key_version"] is None else found_by(held["ekey"])
            else:
                kept = False
    held_resource = stored_map(held, "resource")
    added = {name: value for name, value in resource.items() if name not in held_resource}
    if added:
        text = jdump({**held_resource, **added})
        if len(text) <= TOTAL_CAP:
            out["resource"] = text
        else:
            kept = False
    return out, kept


def row_additions(held, late) -> tuple[dict, bool]:
    """({column: text}, kept) for the stored row <held> and the row <late> that is that row again (a copy an older writer stored: its attributes and resource, as this version's rules keep them), and the
    exact time of the copy (the column or the stamp it still holds, `row_time`) when <held> has none: a row removed as a copy leaves its time with the row that stays, as an ingest does
    (`learn_time`), so the next copy that says another time is told from it (the fourteenth Codex review, must-fix 3: two late copies a nanosecond apart were each the migrated row, which
    had no time to object with, and both were removed). <kept> is False when the copy says a field the row cannot keep (`absorb`): it is then not removed."""
    out, kept = absorb(held, clean_attrs(stored_map(late, "attrs"))[0], clean_resource(stored_map(late, "resource"))[0])
    if "at_ns" in held.keys() and held["at_ns"] is None:
        stamp = row_time(late)
        if stamp is not None:
            out["at_ns"] = stamp
    return out, kept


FETCH = ("SELECT at_ns, at, event_name, attrs, resource, prompt_id, tool_use_id, session_digest, key_version, legacy_key, " + ", ".join(STABLE_FIELDS) + ", sequence FROM telemetry_events WHERE source = ? AND session_id = ? AND ekey = ?")


def historical_key(key: str, stable: str, event: dict) -> str | None:
    """The key the third tier of an earlier build gave <event> (the exact time hashed in), or None for an event with no exact time."""
    at_ns = exact_nanos_text(event.get("at_ns"))
    return beyond_first_key(key, stable, at_ns) if at_ns is not None else None


def seek(conn, source, session, key: str, event: dict):
    """(True, None) when the event is stored in a slot of the family of <key> (or under the key an earlier build gave it, `historical_key`); (False, the first free slot) when it is not
    (FAMILY_FULL when no slot is free). The slots are read in order and the walk stops at the first free one: a family is filled from its first slot on."""
    stable = stable_digest(event)
    for slot in family_keys(key, stable):
        held = conn.execute(FETCH, (source, session, slot)).fetchone()
        if held is None:
            old = historical_key(key, stable, event)   # a row an earlier build of this version stored in its third tier: the event may be that row again
            if old is not None:
                row = conn.execute(FETCH, (source, session, old)).fetchone()
                if row is not None and same_event(row, event) and learn_time(conn, source, session, old, event):
                    return True, None
            return False, slot
        if same_event(held, event) and learn_time(conn, source, session, slot, event):   # a row that cannot keep what the event adds is not shown to be it: the walk goes on to the next slot
            return True, None
    return False, FAMILY_FULL


def key_to_store(conn, source, session, ekey: str, event: dict, alternates=()):
    """The key <event> is stored under, or None when it is already stored (the same record, `same_event`, is in a slot of its family, or of the family of an <alternates> key: the
    key a row stored by another writer holds for the same event). An `Overflow` key when its family has no free slot: the record is kept under a key made of what it says."""
    found, slot = seek(conn, source, session, ekey, event)
    if found:
        return None
    for other in alternates:
        if other != ekey and seek(conn, source, session, other, event)[0]:
            return None
    if needs_content_lookup(event) and content_twin(conn, source, session, event):
        return None   # a `log` message or an event with no time: its key may be made of text masking changed, so the row is found by what it says
    if slot is not FAMILY_FULL and slot != ekey:   # it met another event under its key: a row no slot reaches may be this event (`claim_unreached`)
        at_ns = exact_nanos_text(event.get("at_ns"))
        if at_ns is not None and claim_unreached(conn, source, session, ekey, event, at_ns):
            return None
    if slot is FAMILY_FULL:   # every slot of the family holds another event: the record is kept under a key made of what it says, so a replay of it finds it
        spill = overflow_keys(ekey, event)
        for number, spilled in enumerate(spill):   # the key with the exact time, then the key without it (a row an upgrade placed there has no time of its own)
            row = conn.execute("SELECT * FROM telemetry_events WHERE source = ? AND session_id = ? AND ekey = ?", (source, session, spilled)).fetchone()
            if row is not None and (number == 0 or same_event(row, event)):
                if not number or learn_time(conn, source, session, spilled, event):
                    return None
        if overflow_twin(conn, source, session, event, set(family_keys(ekey, stable_digest(event)))):
            return None   # a row under a key of its own that says what the event says (the thirteenth Opus review, S1: the deployed writer masks an attribute the key hashes)
        return Overflow(spill[0])
    return slot


def overflow_twin(conn, source, session, event: dict, slots: set) -> bool:
    """Whether a row of the session that has the event's time and sequence number, and sits under none of <slots> (the keys of the family the event found full), is that event by what each
    retained (`same_event`): a row an upgrade placed under the overflow key of what the deployed writer stored, which holds a mark (`[masked:secret]`) where the event holds a number, or a
    row stored from a resend that said less or more of where it came from. The key only places a new row; it is not how a row is found. The row is told the event's exact time and what
    only the event says (`learn_time`)."""
    for row in twins(conn, source, session, event.get("at"), event.get("sequence")):
        if row["ekey"] not in slots and same_event(row, event) and learn_time(conn, source, session, row["ekey"], event):
            return True
    return False


class Overflow(str):
    """The key a record is stored under when every slot of its family holds another event (`overflow_key`): a marker so the insert counts it (`capture/otel_family_overflow`)."""


def overflow_key(key: str, event: dict, *, timed: bool = True) -> str:
    """The key of a record whose family is full: a digest of the key, the stable fields, the message, the attributes, the resource and (with <timed>) the exact time, so the same record
    arriving again is the row it made and two records a nanosecond apart (the twelfth Codex review: the last two of 34 were one) are two."""
    view = event_view(event)
    return view_overflow_key(key, stable_digest(event), view, view.exact if timed else None)


def view_overflow_key(key: str, stable: str, view: Retained, exact) -> str:
    basis = ["overflow", key, stable, list(view.message), jdump(view.attrs), jdump(view.resource), exact]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def overflow_keys(key: str, event: dict) -> list[str]:
    """The keys an event is looked for under when its family is full, the one it is stored under first: with its exact time, and without (a row the upgrade gave an overflow key has no
    time of its own unless its stamp says it: `overflow_key_of_row`)."""
    exact = exact_nanos_text(event.get("at_ns"))
    return [overflow_key(key, event), overflow_key(key, event, timed=False)] if exact is not None else [overflow_key(key, event)]


def overflow_key_of_row(row, key: str) -> str:
    """The overflow key of the record a stored row holds (`overflow_key` made from the row: what an upgrade or a repair gives a row for which no slot of <key> is free), so the same record
    arriving again, or an older writer storing it again, finds the row. The exact time is the row's own, or the one its stamp still says; a row with none is keyed without."""
    view = row_view(row)
    return view_overflow_key(key, stable_digest(row), view, view.exact or view.inferred)


TWIN_PAGE = 200   # the rows read at a time to look for the row an event is by what it says
TWIN_LIMIT = 50_000   # the most rows read in all: a family or a session past this is not a case an event can be looked for in, and the event is stored (a request is never lost to the look)


def needs_content_lookup(event: dict) -> bool:
    """Whether an event is found by what it says as well as by its key: a `log` message (the key holds a digest of its text, and masking changes the text) and an event with neither a
    sequence number nor a time (the key holds its attributes, and the writers mask them differently). Both are rare."""
    return event.get("name") == FREE_FORM or (event.get("at") is None and event.get("sequence") is None)


# Every column the table has, whatever level it is at: a store an interrupted upgrade left at level 7 has no `at_ns` yet (level 9 adds it), and level 8 looks for the twins of the rows an
# older writer stored since (the twelfth Codex review: "no such column: at_ns" stopped both remask modes). `row_view` reads a column that is not there as unknown.
TWIN = "SELECT * FROM telemetry_events WHERE source = ? AND session_id = ? AND at IS ? AND sequence IS ?"


def twins(conn, source, session, at, sequence, *, newest_first: bool = True, apart=None):
    """The rows of the session that share an event's moment and sequence number (both none, for an untimed event), a page at a time (`TWIN_PAGE`), newest first or oldest first, up to
    TWIN_LIMIT rows in all. <apart> is an event id left out. The fourteenth Codex review, should-fix 1: the read stopped at the newest 200, so after 234 migrated requests of one family a
    resend of request 33 was never compared with its row and was stored again."""
    last, seen = None, 0
    while seen < TWIN_LIMIT:
        sql, args = TWIN, [source, session, at, sequence]
        if apart is not None:
            sql, args = sql + " AND event_id <> ?", args + [apart]
        if last is not None:
            sql, args = sql + (" AND event_id < ?" if newest_first else " AND event_id > ?"), args + [last]
        page = conn.execute(sql + (" ORDER BY event_id DESC LIMIT ?" if newest_first else " ORDER BY event_id LIMIT ?"), (*args, TWIN_PAGE)).fetchall()
        yield from page
        if len(page) < TWIN_PAGE:
            return
        last, seen = page[-1]["event_id"], seen + len(page)


def keyed_from_text(row) -> bool:
    """Whether a stored row's key was made from the text it holds (the deployed writer's rows and the rows an upgrade re-keyed from them): a row of a late write (no key version), a migrated one
    (a legacy key) or one whose key is the key its columns give (`key_from_row`). A row this version stored from an event whose message masking changed was keyed from the unmasked message,
    which no stored text can show: it is not one of these, and what it says is not enough to say another event is it."""
    if row["key_version"] is None or row["legacy_key"] is not None:
        return True
    try:
        return key_from_row(row) == row["ekey"]
    except (ValueError, TypeError):
        return False


def content_twin(conn, source, session, event: dict) -> bool:
    """Whether a row of the session that has the event's time and sequence number (both none, for an untimed event) is that event by what each retained (`same_event`), among the rows keyed
    from the text they hold (`keyed_from_text`: the deployed writer's rows, which stored the masked text and nothing else): two messages with other secrets that mask to one text are two
    messages, and a row this version keyed from the first one's own words is not the second. The row is told the event's exact time, as a row reached by its key is."""
    for row in twins(conn, source, session, event.get("at"), event.get("sequence")):
        if keyed_from_text(row) and same_event(row, event) and learn_time(conn, source, session, row["ekey"], event):
            return True
    return False


class Overlaid:
    """A stored row as a dry run leaves it (`upgrade.rekey`): the columns it was given (`row_additions`) are read in place of the ones stored. Read like a `sqlite3.Row`."""

    def __init__(self, row, columns: dict):
        self.row, self.columns = row, columns

    def keys(self):
        return self.row.keys()

    def __getitem__(self, name):
        return self.columns[name] if name in self.columns else self.row[name]


def stored_overflow_twin(conn, row, removed=(), learned=None):
    """The row of the session that holds the record <row> is when <row> finds every slot of its family taken (an overflow row: its key is in no slot of the family of the key <row> would
    have): the deployed writer stored the record again after an overflow row of this version had it, and the two keys share nothing (the overflow key holds the exact time and the older
    writer's row has none). Found by what each retained, as a free-form message is (`stored_twin`)."""
    try:
        slots = set(family_keys(key_from_row(row), stable_digest(row)))
    except (ValueError, TypeError):
        return None
    return stored_twin(conn, row, removed, outside=slots, learned=learned)


def stored_twin(conn, row, removed=(), outside=None, learned=None):
    """The other stored row of the session that is the same event as <row> (a row read for the repair: `source`, `session_id`, `at`, `sequence` and what `same_stored_event` reads), or None.
    Only for a row that `needs_content_lookup` says is found that way: a `log` message (the deployed writer stored its text as the name) or an event with no time and no sequence.
    One of two rows that say the same survives, in a preview and in a write alike (the twelfth Codex review, must-fix 2: each of two late rows was the other's twin, so a preview
    counted two removals where a write removed one): a row still waiting for its key (no key version) that was stored after <row> is not a twin that removes it, and a row in <removed>
    (what the pass has removed already: a preview removes nothing, so it keeps the list) is no twin. With <outside> (the keys of the slots of the row's family: `stored_overflow_twin`)
    any row qualifies that is under none of them."""
    name = row["event_name"]
    if outside is None and not (name == FREE_FORM or not is_event_name(name) or (row["at"] is None and row["sequence"] is None)):
        return None
    for session in dict.fromkeys((row["session_id"], capture.display_id(row["session_id"]))):   # the whole id the deployed writer stored, and the display form this version stores
        for held in twins(conn, row["source"], session, row["at"], row["sequence"], newest_first=False, apart=row["id"]):
            if held["event_id"] in removed or (held["key_version"] is None and held["event_id"] > row["id"]) or (outside is not None and held["ekey"] in outside):
                continue
            if learned and held["event_id"] in learned:
                held = Overlaid(held, learned[held["event_id"]])   # as a dry run has left it
            if same_stored_event(held, row):
                return held
    return None


def claim_unreached(conn, source, session, ekey: str, event: dict, at_ns: str) -> bool:
    """A row the slots do not reach, that this event is: a row an earlier build's upgrade left under the key the deployed writer made, because the places of its key were taken
    (the upgrade now always finds a slot, `upgrade.tiers`). It must be a row of this event's own original key (`key_from_row` is <ekey>: the same session, name, sequence, time, prompt
    and call, so the moment alone, or another request's counters, never make a row this event's), with its stable fields and no time of its own that says otherwise: the row is told
    the event's exact time, as `learn_time` tells a row it reached. True when there is one."""
    family = set(family_keys(ekey, stable_digest(event)))
    for row in conn.execute("SELECT event_id, ekey, source, session_id, session_digest, key_version, legacy_key, event_name, at, at_ns, sequence, prompt_id, tool_use_id, attrs, resource, " + ", ".join(STABLE_FIELDS) +
                            " FROM telemetry_events WHERE source = ? AND session_id = ? AND at IS ? AND at_ns IS NULL AND key_version IS NOT NULL AND legacy_key IS NULL",
                            (source, session, event.get("at"))).fetchall():
        if row["ekey"] in family:
            continue   # a row of a slot the walk reached: it was compared there, and it is not this event
        try:
            if key_from_row(row) != ekey:
                continue
        except (ValueError, TypeError):
            continue
        if not same_event(row, event):
            continue   # the whole of what the row retained, not only its counters
        stored = row_time(row)
        if stored is not None and stored != at_ns:
            continue
        if learn_time(conn, source, session, row["ekey"], event):   # the row is told the event's time and what only the event says, when it can keep it
            return True
    return False


def retained_nanos(row) -> str | None:
    """The exact time a stored row's own attributes still say, for a row that has no `at_ns` (one the deployed writer stored): a record that had no `timeUnixNano` took its time
    from the ISO stamp in `event.timestamp`, and the row kept the stamp in its attributes. It is evidence only when the row's `at` is the time that stamp gives (the writer took it
    from there) and the stamp has digits below the microsecond: a stamp to the millisecond (Claude Code's own) says nothing of the nanoseconds of a record that had a time of its own,
    and a float of seconds tells two such records apart only from the seventh digit of a stamp on. The same time `normalize_logs` carries for the record when it arrives again."""
    attrs = stored_attrs(row)
    stamp = attrs.get("event.timestamp")
    if not isinstance(stamp, str) or row["at"] is None:
        return None
    found = ISO_TIME.match(stamp.strip())
    if not found or len(found.group(2) or "") < 7:
        return None
    from .outcomes import iso_epoch
    if iso_epoch(stamp) != row["at"]:
        return None
    return iso_nanos(stamp)


def row_time(row) -> str | None:
    """The exact time of a stored row, in whole nanoseconds as text: the column, else what the row's own attributes still say (`retained_nanos`), else None (a row stored before
    the exact time was kept, whose record carried a time of its own: its stable fields alone tell it from another event)."""
    value = row["at_ns"] if "at_ns" in row.keys() else None
    if value is not None:
        return str(value)
    return retained_nanos(row) if {"at", "attrs"} <= set(row.keys()) else None


def stored_map(row, name: str) -> dict:
    """The JSON map a stored row holds in the column <name> (`attrs`, `resource`), as a map ({} for text that is not one, and for a row read without the column)."""
    if name not in row.keys():
        return {}
    try:
        value = json.loads(row[name] or "{}")
    except (TypeError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


def stored_attrs(row) -> dict:
    """The attributes a stored row holds, as a map ({} for text that is not one)."""
    return stored_map(row, "attrs")


def message_of(row) -> tuple[str, str | None]:
    """(the event's name, the text of a free-form message or None) as a stored row says them. This version names such an event `log` and keeps the text, masked, in `log.body`;
    the deployed writer stored the text as the name. Both are read as what masking and `sanitize_event` make of the text, so the same line stored by either gives the same pair."""
    name = row["event_name"]
    if name == FREE_FORM:
        body = stored_attrs(row).get("log.body")
        return FREE_FORM, body if isinstance(body, str) else None
    if is_event_name(name):
        return name, None
    return FREE_FORM, sanitize_event({"name": name, "attrs": {}})["attrs"].get("log.body")


def same_stored_event(held, late) -> bool:
    """Whether two stored rows that share a key are one event: the row <late> an older writer stored after the upgrade is then the row <held> again and one of them is removed
    (`upgrade.repair_late_rows`). The rule an ingest applies to the same event arriving again (`same_event`), on what two stored rows retained (`same_retained`): a key is not proof,
    it keeps the time as a float of seconds and holds no counter and no text, so two requests that carry one sequence number share one. A difference anywhere, or a value that cannot be
    compared, is two events: nothing is removed that is not proved to be a copy."""
    return same_retained(row_view(held), row_view(late))


def legacy_key(row) -> str:
    """The key the deployed writer (Conn's main branch, `rstore/telemetry.py` `ekey_of`) made for the event a stored row holds: the same list as `derive_key` with one more
    element, the event's attributes as JSON text, so any change to how an attribute is masked made the same event a different key. <row> carries the columns the writer
    stored (`source`, `session_id`, `event_name`, `at`, `sequence`, `prompt_id`, `tool_use_id`, `attrs`); the writer made the key from the event's own values and stored
    the same ones, and the attributes it hashed are the text it stored. Only `upgrade.event_keys` uses it, to tell the writer's rows from this version's."""
    basis = [row["source"], row["session_id"], row["event_name"], row["sequence"], row["at"], row["prompt_id"], row["tool_use_id"], row["attrs"] or "{}"]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def is_legacy_key(row) -> bool:
    """Whether the key a stored row holds is the one the deployed writer made for it (`legacy_key`), which proves the row is that writer's and has not been rewritten since."""
    return row["ekey"] == legacy_key(row)


def deployed_line(event: dict) -> bool:
    """Whether an event of a spool line was written by the deployed receiver: it carries no key of this version's (`ekey`). Its attributes and its columns were masked by the deployed
    writer's rules (a mark in them, `[masked:secret]` for a counter, stands for what it replaced), and it holds the session id whole with no digest."""
    given = event.get("ekey")
    return not (isinstance(given, str) and EKEY_FORMAT.match(given))


def deployed_key_of(event: dict) -> str:
    """The key the deployed writer's reader makes for an event of a line its receiver wrote (`legacy_key` for a stored row; `ekey_of` of Conn's main branch): the row this version stores
    from such a line remembers it, as an upgraded row remembers the key it had, so that the row is told from this version's own (`row_view`: a mark in it is a wildcard), an exact
    reading of the same line by a writer that came back is the row (`upgrade`), and a retry of the request that this version's receiver wrote is found as the row of a migrated request
    is (the fourteenth Codex review, must-fix 1)."""
    attrs = event.get("attrs") if isinstance(event.get("attrs"), dict) else {}
    basis = [event.get("source"), event.get("session_id"), event.get("name"), event.get("sequence"), event.get("at"), event.get("prompt_id"), event.get("tool_use_id"), jdump(attrs or {})]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def key_from_row(row) -> str:
    """The key this version makes for the event a row holds, from the columns the row has (what a fresh export of the same event gets, `derive_key`). It is made from the
    row as the deployed writer stored it: the name it stored (the text of a free-form line), the attributes it stored."""
    attrs = json.loads(row["attrs"] or "{}")
    return derive_key({"source": row["source"], "session_id": row["session_id"], "name": row["event_name"], "sequence": row["sequence"], "at": row["at"],
                       "prompt_id": row["prompt_id"], "tool_use_id": row["tool_use_id"], "attrs": attrs if isinstance(attrs, dict) else {}})


def ekey_of(event: dict) -> str:
    """The key of an event as the spool holds it: the one the receiver made from the record before it was masked (`ekey`, which a line the first receiver wrote does not
    have; then the key is derived from the line itself, as that receiver derived it, so a line it wrote and its resend are one row)."""
    given = event.get("ekey")
    return given if isinstance(given, str) and EKEY_FORMAT.match(given) else derive_key(event)


def owner_of(event: dict) -> str | None:
    """The digest of the session an event belongs to, from the whole id: the one the receiver carried through the spool, or, for a line the first receiver wrote (which holds the
    id as the harness gave it), made from the line's id. None for an event with no session, or whose id is already a display form (no digest of it says which session it was)."""
    given = event.get("session_digest")
    if isinstance(given, str) and capture.DIGEST_FORMAT.match(given):
        return given
    session = event.get("session_id")
    if isinstance(session, str) and session and not capture.is_shown_form(session):
        return capture.owner_digest(session)
    return None


def masked_body_key(event: dict) -> str | None:
    """The key a producer's own `log` event has when its message and its attributes are the masked text: what the upgrade gave a row the deployed writer stored (it keyed the row from
    the body and the attributes the writer had masked and stored), where an ingest keys the event from the body as the producer wrote it, so a message that masking changes (an email
    address in it) misses its row. Made from the whole sanitized event (every attribute it holds, as `derive_key` reads them for an event with neither a sequence number nor a time):
    the key of a row whose attributes were more than the message is not the key of the message alone. None for an event that is not a `log` with a message. A row found under it is the
    event only when `same_event` says so (`key_to_store`): another event with the same masked text is another event."""
    attrs = event.get("attrs") if isinstance(event.get("attrs"), dict) else {}
    body = attrs.get("log.body")
    if event.get("name") != FREE_FORM or not isinstance(body, str):
        return None
    return derive_key({"source": event.get("source"), "session_id": event.get("session_id"), "name": FREE_FORM, "sequence": event.get("sequence"), "at": event.get("at"),
                       "prompt_id": event.get("prompt_id"), "tool_use_id": event.get("tool_use_id"), "attrs": attrs})


def insert_events(conn, events: list[dict], received_at: float, *, now: float | None = None) -> int:
    """One row per event. Each runs in a savepoint of its own: an event with a value SQLite cannot take is counted (`capture/otel_bad_event`) and skipped, and the
    events around it in the same batch are kept. A list or a map in a column becomes JSON text. The key is derived from the event as the spool holds it, then the event
    is sanitized with the current rules (`sanitize_event`) before it is bound: a line written under older rules and read after a `remask` is stored masked, and is the
    same row as the one an earlier read of it made. An event whose key a stored row holds is a repeat only when it is that event (`same_event`: what each retained says, `sameness`);
    when it is another event (a record a nanosecond away that the key's float time cannot tell apart, with other tokens, another model or another text) it is stored in the next free
    slot of the key's family (`key_to_store`). The key a producer's `log` message has once masked is looked for too (`masked_body_key`)."""
    count = 0
    scalar = capture.scalar
    for entry in events:
        try:
            with db.savepoint(conn, "otel_event"):
                ekey = ekey_of(entry)
                digest = owner_of(entry)
                remembered = deployed_key_of(entry) if deployed_line(entry) else None   # the key the deployed writer made for the line: the row says it was that writer's masking
                event = sanitize_event(entry)
                if digest is not None:
                    event["session_digest"] = digest   # from the whole id, before sanitizing made a display form of it: the comparison tells two owners that share a display form apart by it
                source, session = scalar(event.get("source") or "unknown"), scalar(event.get("session_id") or "")
                at_ns = exact_nanos_text(event.get("at_ns"))
                masked_key = masked_body_key(event)   # a `log` message that masking changes: the row the upgrade keyed from the masked body may be the event
                ekey = key_to_store(conn, source, session, ekey, event, (masked_key,) if masked_key is not None else ())
                if ekey is None:
                    continue
                if isinstance(ekey, Overflow):
                    db.bump(conn, "capture", "otel_family_overflow", now=now if now is not None else received_at)
                count += conn.execute(
                    "INSERT OR IGNORE INTO telemetry_events(source, session_id, event_name, at, received_at, sequence, prompt_id, model, input_tokens, output_tokens, "
                    "cache_read_tokens, cache_creation_tokens, cost_usd, duration_ms, tool_name, tool_use_id, success, decision, attrs, resource, masked, ekey, session_digest, at_ns, key_version, legacy_key) "
                    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                    (source, session, scalar(event.get("name") or ""), scalar(event.get("at")),
                     received_at, scalar(event.get("sequence")), scalar(event.get("prompt_id")), scalar(event.get("model")), scalar(event.get("input_tokens")),
                     scalar(event.get("output_tokens")), scalar(event.get("cache_read_tokens")), scalar(event.get("cache_creation_tokens")), scalar(event.get("cost_usd")),
                     scalar(event.get("duration_ms")), scalar(event.get("tool_name")), scalar(event.get("tool_use_id")), scalar(event.get("success")),
                     scalar(event.get("decision")), jdump(event.get("attrs") or {}), jdump(event.get("resource") or {}), jdump(event.get("masked") or {}),
                     ekey, digest, at_ns, schema.KEY_VERSION, remembered)).rowcount
        except capture.BAD_LINE_ERRORS:
            db.bump(conn, "capture", "otel_bad_event", now=now if now is not None else received_at)
    return count


def ingest_spool(conn, folder: Path, now: float, *, kind: str = "otel", max_lines: int = 5000) -> dict:
    """Take the complete lines the telemetry spool gained since its cursors into telemetry_events (capture.read_spool does the cursors)."""
    state = {"forgotten": None}   # read inside each file's write transaction (capture.read_spool), so a forget that has just committed is seen

    def handle(entry: dict) -> int:
        events = entry["events"]
        if not isinstance(events, list):
            raise ValueError("events")
        events = [e for e in events if isinstance(e, dict)]
        kept = [e for e in events if not (state["forgotten"] and state["forgotten"].covers(e))]
        if len(kept) < len(events):  # a line holds the events of one export, which may name several sessions: a forgotten one's are left out
            db.bump(conn, "capture", f"{kind}_forgotten", len(events) - len(kept), now)
        written = insert_events(conn, kept, float(entry.get("received_at") or now), now=now)
        dropped = entry.get("dropped") if isinstance(entry.get("dropped"), dict) else {}
        for dropped_name, number_dropped in dropped.items():
            if isinstance(number_dropped, int) and not isinstance(number_dropped, bool):
                db.bump(conn, "telemetry_dropped", clean_drop_label(dropped_name), number_dropped, now)
        return written

    stats = capture.read_spool(conn, folder, now, kind, handle, max_lines=max_lines, on_forgotten=lambda ids: state.update(forgotten=ids))
    return stats


SpoolWatcher = capture.SpoolWatcher
