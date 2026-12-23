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
import threading
import time
from pathlib import Path

from . import capture, db, mask

# Events that say what the harness started (its hooks, plugins and servers registering, its settings resolving) and repeat dozens of times a session:
# counted by name (`telemetry_dropped/<name>`), never stored. The 70-odd of them at a Claude Code start carried about 120 KB of attributes.
NOISE_EVENTS = {"hook_registered", "plugin_loaded", "plugin_installed", "mcp_server_connection", "managed_settings_resolved", "hook_execution_start",
                "feedback_survey", "startup_phase", "websocket_connect", "websocket_request", "turn_ttft"}
KEEP_SSE_KINDS = {"response.completed"}  # Codex's stream events: the completed one carries the tokens, the rest are deltas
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


def event_name_of(record: dict, attrs: dict) -> str:
    name = attrs.get("event.name")
    if not isinstance(name, str) or not name:
        body = any_value(record.get("body"))
        name = body if isinstance(body, str) else ""
    for prefix in ("claude_code.", "codex."):
        if name.startswith(prefix):
            return name[len(prefix):]
    return name


def source_of(service: str, raw_name: str) -> str:
    if service in ("claude-code", "claude-code-desktop") or service.startswith("claude"):
        return "claude_code"
    if service.startswith("codex"):
        return "codex"
    return "codex" if raw_name.startswith("codex.") else "claude_code" if raw_name.startswith("claude_code.") else service or "unknown"


def normalize_logs(body: dict, *, attr_cap: int = ATTR_CAP, dropped: dict | None = None) -> list[dict]:
    """The log records of an OTLP/JSON export as flat, masked event dicts (what the spool holds and `telemetry_events` stores). Events in
    NOISE_EVENTS are left out and counted by name in <dropped>."""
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
                name = event_name_of(record, attrs)
                raw_name = str(attrs.get("event.name") or "")
                source = source_of(service, raw_name)
                drop = name if name in NOISE_EVENTS else (f"sse_event:{attrs.get('event.kind')}" if name == "sse_event" and attrs.get("event.kind") not in KEEP_SSE_KINDS else None)
                if drop:
                    if dropped is not None:
                        dropped[drop] = dropped.get(drop, 0) + 1
                    continue
                nanos = number(record.get("timeUnixNano")) or number(record.get("observedTimeUnixNano"))
                at = nanos / 1e9 if nanos else None
                if at is None and isinstance(attrs.get("event.timestamp"), str):
                    from .outcomes import iso_epoch
                    at = iso_epoch(attrs["event.timestamp"])
                extra = {k: v for k, v in attrs.items() if k not in DROP_ATTRS and not k.startswith("user.email")}
                masked, counts = mask.mask_json(extra)
                extra = {}
                for key, value in masked.items():
                    if isinstance(value, str) and len(value) > attr_cap:
                        value = mask.cap_text(value, attr_cap)[0]
                    extra[key] = value
                if len(jdump(extra)) > TOTAL_CAP:
                    extra = {"truncated": True, "keys": sorted(extra)[:40]}
                tool_input = attrs.get("tool_parameters")
                events.append({
                    "source": source, "name": name, "at": at, "session_id": str(first(attrs, SESSION_KEYS) or ""), "prompt_id": first(attrs, ("prompt.id", "prompt_id")),
                    "sequence": integer(attrs.get("event.sequence")), "model": first(attrs, ("model", "request_model")),
                    **{key: integer(first(attrs, names)) for key, names in TOKEN_KEYS.items()},
                    "cost_usd": number(first(attrs, ("cost_usd", "cost"))), "duration_ms": number(first(attrs, ("duration_ms", "duration"))),
                    "tool_name": first(attrs, ("tool_name", "tool", "tool.name")), "tool_use_id": first(attrs, ("tool_use_id", "call_id")),
                    "success": boolean(attrs.get("success")), "decision": first(attrs, ("decision",)),
                    "attrs": extra, "resource": {k: v for k, v in resource.items() if k not in DROP_ATTRS and k.startswith(("service.", "os.", "host.arch", "telemetry."))},
                    "masked": counts, "has_tool_parameters": tool_input is not None})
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

def ekey_of(event: dict) -> str:
    """A digest of what makes an event itself: a line read twice, or a harness that resends a batch, is one row."""
    basis = [event.get("source"), event.get("session_id"), event.get("name"), event.get("sequence"), event.get("at"), event.get("prompt_id"),
             event.get("tool_use_id"), jdump(event.get("attrs") or {})]
    return hashlib.sha1(jdump(basis).encode()).hexdigest()[:20]


def insert_events(conn, events: list[dict], received_at: float) -> int:
    count = 0
    for event in events:
        count += conn.execute(
            "INSERT OR IGNORE INTO telemetry_events(source, session_id, event_name, at, received_at, sequence, prompt_id, model, input_tokens, output_tokens, "
            "cache_read_tokens, cache_creation_tokens, cost_usd, duration_ms, tool_name, tool_use_id, success, decision, attrs, resource, masked, ekey) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (event.get("source") or "unknown", event.get("session_id") or "", event.get("name") or "", event.get("at"), received_at, event.get("sequence"),
             event.get("prompt_id"), event.get("model"), event.get("input_tokens"), event.get("output_tokens"), event.get("cache_read_tokens"),
             event.get("cache_creation_tokens"), event.get("cost_usd"), event.get("duration_ms"), event.get("tool_name"), event.get("tool_use_id"),
             event.get("success"), event.get("decision"), jdump(event.get("attrs") or {}), jdump(event.get("resource") or {}), jdump(event.get("masked") or {}),
             ekey_of(event))).rowcount
    return count


def ingest_spool(conn, folder: Path, now: float, *, kind: str = "otel", max_lines: int = 5000) -> dict:
    """Take the complete lines the telemetry spool gained since its cursors into telemetry_events (capture.read_spool does the cursors)."""
    def handle(entry: dict) -> int:
        events = entry["events"]
        if not isinstance(events, list):
            raise ValueError("events")
        written = insert_events(conn, [e for e in events if isinstance(e, dict)], float(entry.get("received_at") or now))
        for dropped_name, number_dropped in (entry.get("dropped") or {}).items():
            if isinstance(number_dropped, int):
                db.bump(conn, "telemetry_dropped", str(dropped_name)[:80], number_dropped, now)
        return written

    stats = capture.read_spool(conn, folder, now, kind, handle, max_lines=max_lines)
    return stats


SpoolWatcher = capture.SpoolWatcher
