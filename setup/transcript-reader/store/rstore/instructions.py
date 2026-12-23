"""Capture option 2: which version of an instruction an agent was following (README, "Capture: more per agent turn").

Without this a session's text cannot say which CLAUDE.md, AGENTS.md, skill list or system prompt the agent had, so an eval cannot tell a run under
one wording from a run under another. Two bases, kept apart in `instruction_items.basis`:

  as_given  what the session's own log says the model was given. Exact, and retroactive for every session whose log is still there.
              Claude Code 2.1.334 writes it: `attachment/instructions` (every CLAUDE.md it loaded, with path, kind and whole content),
              `attachment/prompt_snapshot` (the system prompt), `attachment/skill_listing` (the skill list, one digest per skill),
              `attachment/mcp_instructions_delta`, `api-request-shape` (the whole system prompt and every tool definition, keyed by `shapeHash`) and
              `api-request` (model, effort, max tokens, thinking, betas). Codex writes `session_meta.base_instructions`, `world_state` (AGENTS.md text,
              collaboration, model and permission instructions) and `turn_context` (model, effort, approval and sandbox policy). Read in the ingest pass
              that already parses every record, so it costs a string comparison per record.
  disk      the instruction files that could be loaded, as they were on disk the first time the store saw the session: the global and project
              CLAUDE.md / AGENTS.md chain, rules, and the skill folders (path, hash, size). Every harness. Only for a session seen *fresh*
              (`instruction_fresh_seconds`, default 900): the file now is not the file then, so a session first seen late gets no disk rows
              (counted: `capture/instruction_disk_late`) and `session_age_s` says how fresh the others were.

Every distinct text is kept once in `blobs`, addressed by the SHA-256 of its original bytes (`hash`), so the exact wording can be read later
(`reader_store.py instructions text <hash>`, or `v1_instruction_text`). Secrets are masked in the stored text (`masked` says so; the hash stays that of
the original); email addresses are kept, they are the wording being compared. A text over `instruction_blob_cap` characters is cut (`truncated`).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import time
from dataclasses import dataclass, field
from pathlib import Path

from . import adapters, capture, db, mask

bp = adapters.bp
DEFAULT_BLOB_CAP = 200_000
MAX_DISK_FILES = 300
MAX_CHAIN = 12


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8", errors="replace")).hexdigest()


def jdump(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


@dataclass
class Item:
    """One piece of what a session was given: a file, a prompt block, a listing."""

    kind: str
    path: str
    text: str
    scope: str = ""
    offset: int | None = None
    at: float | None = None
    meta: dict = field(default_factory=dict)


@dataclass
class Shape:
    """The model request's fixed part: system blocks and tool definitions, keyed by the harness's own `shapeHash`."""

    shape_hash: str
    system: list
    tools: list
    offset: int | None = None
    at: float | None = None


@dataclass
class Config:
    """The request settings in force: model, effort, token limit, thinking, betas. A row is stored when they change."""

    at: float | None
    offset: int | None
    model: str | None = None
    effort: str | None = None
    shape_hash: str | None = None
    query_source: str = ""
    version: str | None = None
    params: dict = field(default_factory=dict)


def config_signature(config: Config) -> tuple:
    """What makes two request settings the same one."""
    return (config.shape_hash, config.model, config.effort, jdump(config.params))


def file_kind(path: str) -> str:
    name = os.path.basename(path)
    lowered = path.replace("\\", "/")
    if name == "SKILL.md":
        return "skill"
    if "/rules/" in lowered:
        return "rules"
    if name.upper().startswith("AGENTS"):
        return "agents_md"
    if name.upper().startswith("CLAUDE"):
        return "claude_md"
    return "instruction_file"


# --------------------------------------------------------------------------------------------------------------------- as given

INTERESTING_CLAUDE = re.compile(
    rb'"type":\s*"(?:api-request-shape|api-request|instructions|prompt_snapshot|skill_listing|mcp_instructions_delta|model)"')
INTERESTING_CODEX = re.compile(rb'"type":\s*"(?:session_meta|world_state|turn_context)"')
CLAUDE_ATTACHMENTS = {"instructions", "prompt_snapshot", "skill_listing", "mcp_instructions_delta", "model"}


def claude_items(record: dict, offset: int) -> list:
    kind = record.get("type")
    at = bp.iso_to_epoch(record.get("timestamp"))
    if kind == "attachment":
        attachment = record.get("attachment") if isinstance(record.get("attachment"), dict) else {}
        sub = attachment.get("type")
        if sub not in CLAUDE_ATTACHMENTS:
            return []
        if sub == "instructions":
            return [Item(file_kind(str(f.get("path") or "")), str(f.get("path") or ""), f["content"], str(f.get("type") or ""), offset, at)
                    for f in attachment.get("files") or [] if isinstance(f, dict) and isinstance(f.get("content"), str)]
        if sub == "prompt_snapshot":
            blocks = attachment.get("systemPrompt")
            return [Item("system_prompt", f"prompt_snapshot#{i}", block, "", offset, at) for i, block in enumerate(blocks if isinstance(blocks, list) else [])
                    if isinstance(block, str) and block.strip()]
        if sub == "skill_listing" and isinstance(attachment.get("content"), str):
            return [Item("skill_listing", "skill_listing", attachment["content"], "", offset, at,
                         {"count": attachment.get("skillCount"), "initial": attachment.get("isInitial"), "digests": dict(zip(attachment.get("names") or [], attachment.get("digests") or []))})]
        if sub == "mcp_instructions_delta":
            names, blocks = attachment.get("addedNames") or [], attachment.get("addedBlocks") or []
            return [Item("mcp_instructions", str(name), block, "", offset, at) for name, block in zip(names, blocks) if isinstance(block, str)]
        if sub == "model" and isinstance(attachment.get("text"), str):
            return [Item("model_identity", "model", attachment["text"], "", offset, at)]
        return []
    if kind == "api-request-shape" and isinstance(record.get("shape"), dict) and isinstance(record.get("shapeHash"), str):
        shape = record["shape"]
        system = [b.get("text") for b in shape.get("system") or [] if isinstance(b, dict) and isinstance(b.get("text"), str)]
        tools = [t for t in shape.get("tools") or [] if isinstance(t, dict) and isinstance(t.get("name"), str)]
        return [Shape(record["shapeHash"], system, tools, offset, at)]
    if kind == "api-request" and isinstance(record.get("params"), dict):
        params = record["params"]
        effort = (params.get("output_config") or {}).get("effort") if isinstance(params.get("output_config"), dict) else None
        thinking = params.get("thinking") if isinstance(params.get("thinking"), dict) else {}
        extra = {"max_tokens": params.get("max_tokens"), "thinking": thinking.get("type"), "betas": params.get("betas") if isinstance(params.get("betas"), list) else []}
        return [Config(at, offset, params.get("model"), effort, record.get("shapeHash"), str(record.get("querySource") or ""), record.get("version"), extra)]
    return []


def codex_items(record: dict, offset: int) -> list:
    top = record.get("type")
    payload = record.get("payload") if isinstance(record.get("payload"), dict) else {}
    at = bp.iso_to_epoch(record.get("timestamp") or payload.get("timestamp"))
    if top == "session_meta":
        base = payload.get("base_instructions")
        text = base.get("text") if isinstance(base, dict) else base if isinstance(base, str) else None
        return [Item("base_instructions", "session_meta", text, "", offset, at)] if isinstance(text, str) and text.strip() else []
    if top == "world_state":
        state = payload.get("state") if isinstance(payload.get("state"), dict) else {}
        items = []
        agents = state.get("agents_md")
        if isinstance(agents, dict) and isinstance(agents.get("text"), str) and agents["text"].strip():
            items.append(Item("agents_md", str(agents.get("directory") or ""), agents["text"], "project", offset, at))
        for key in ("collaboration_mode", "model", "permissions"):
            part = state.get(key)
            if isinstance(part, dict) and isinstance(part.get("instructions"), str) and part["instructions"].strip():
                items.append(Item("developer_instructions", key, part["instructions"], "", offset, at))
        return items
    if top == "turn_context":
        sandbox = payload.get("sandbox_policy") if isinstance(payload.get("sandbox_policy"), dict) else {}
        extra = {"approval_policy": payload.get("approval_policy"), "sandbox": sandbox.get("type"), "summary": payload.get("summary"),
                 "approvals_reviewer": payload.get("approvals_reviewer")}
        return [Config(at, offset, payload.get("model") if isinstance(payload.get("model"), str) else None, payload.get("effort"), None, "", None, extra)]
    return []


def extract(harness: str, record: dict, offset: int) -> list:
    """The instruction items of one log record (empty for nearly every record: one `type` comparison)."""
    kind = record.get("type")
    if harness == "claude":
        if kind in ("attachment", "api-request-shape", "api-request"):
            return claude_items(record, offset)
    elif harness == "codex":
        if kind in ("session_meta", "world_state", "turn_context"):
            return codex_items(record, offset)
    return []


def interesting_lines(path: Path, harness: str, start: int = 0):
    """(offset, record) of the lines of a log that can hold an instruction item, found by a byte search so a log costs a scan, not a parse. For
    the backfill of logs the ingest read before this existed."""
    pattern = INTERESTING_CLAUDE if harness == "claude" else INTERESTING_CODEX if harness == "codex" else None
    if pattern is None:
        return
    offset = start
    with open(path, "rb") as handle:
        handle.seek(start)
        for raw, length, complete in adapters.raw_lines(handle):
            here, offset = offset, offset + length
            if raw is None or not complete or not pattern.search(raw[:4000]):
                continue
            try:
                record = adapters.parse_line(raw.decode("utf-8"))
            except ValueError:
                continue
            if isinstance(record, dict):
                yield here, record


# --------------------------------------------------------------------------------------------------------------------- the store

class Blobs:
    """Content-addressed texts. The hash is of the original bytes; the stored text has its secrets masked and is cut when very long."""

    def __init__(self, conn, cap: int = DEFAULT_BLOB_CAP):
        self.conn, self.cap = conn, cap

    def put(self, text: str, kind: str, now: float, *, full_hash: str | None = None) -> str:
        # No memory of the hashes already stored: the store is asked each time (a primary-key lookup). A memory here outlived a rolled-back ingest and a `forget`,
        # and then every later item with that text had a hash and no blob.
        digest = full_hash or sha256_text(text)
        if self.conn.execute("SELECT 1 FROM blobs WHERE hash = ?", (digest,)).fetchone() is None:
            masked, counts = mask.mask_text(text, emails=False, containers=kind != "tool_definition")   # a tool definition is a JSON schema: its `password` property is a description
            stored, _, cut = mask.cap_text(masked, self.cap)
            self.conn.execute("INSERT OR IGNORE INTO blobs(hash, size, kind, text, masked, truncated, first_seen) VALUES (?, ?, ?, ?, ?, ?, ?)",
                              (digest, len(text.encode("utf-8", errors="replace")), kind, stored, int(bool(counts)), int(cut), now))
        return digest


class Recorder:
    """Writes items, shapes and request settings, inside the caller's transaction."""

    def __init__(self, conn, cap: int = DEFAULT_BLOB_CAP):
        self.conn = conn
        self.blobs = Blobs(conn, cap)

    def store(self, session_id: str, source_id: int, items: list, now: float) -> int:
        count = 0
        for item in items:
            if isinstance(item, Item):
                digest = self.blobs.put(item.text, item.kind, now)
                count += self.conn.execute(
                    "INSERT INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s, offset, source_id, meta) "
                    "VALUES (?, 'as_given', ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?) "
                    "ON CONFLICT(session_id, basis, kind, path, hash) DO UPDATE SET scope = excluded.scope, observed_at = excluded.observed_at, offset = excluded.offset, "
                    "source_id = excluded.source_id, meta = excluded.meta "
                    "WHERE (SELECT machine FROM sources WHERE source_id = excluded.source_id) = '' AND (SELECT machine FROM sources WHERE source_id = instruction_items.source_id) != ''",
                    (session_id, item.kind, item.path, item.scope, digest, len(item.text.encode("utf-8", errors="replace")), item.at or now, item.offset, source_id,
                     jdump(item.meta))).rowcount
            elif isinstance(item, Shape):
                self.store_shape(source_id, item, now)
                count += 1
            elif isinstance(item, Config):
                count += self.store_config(session_id, source_id, item, now)
        return count

    def store_again(self, session_id: str, source_id: int, harness: str, path: str, upto: int, now: float) -> None:
        """Record what the log at <path> says in its first <upto> bytes, when some of it may be filed under another source of the session. An item or a shape becomes
        this source's by the rules of `store`. A request setting is added when no row that is shown records it (the same setting at the same time): the changes are
        found by following this log alone, not the newest row of the store, which another copy of the log may have written."""
        last: dict[str, tuple] = {}   # the setting in force at this point of this log, by query source
        for offset, record in interesting_lines(Path(path), harness):
            if offset >= upto:
                break
            try:
                items = extract(harness, record, offset)
            except Exception:  # noqa: BLE001 - as in the sweep: a record the capture source cannot read is counted, and the others are read
                db.bump(self.conn, "unknown_record", f"capture:instructions_extract:{harness}", now=now)
                continue
            for item in items:
                if not isinstance(item, Config):
                    self.store(session_id, source_id, [item], now)
                    continue
                signature = config_signature(item)
                if last.get(item.query_source) == signature:
                    continue
                last[item.query_source] = signature
                if not self.conn.execute(
                        "SELECT 1 FROM request_configs c WHERE session_id = ? AND query_source = ? AND at IS ? AND shape_hash IS ? AND model IS ? AND effort IS ? AND params = ? "
                        "AND NOT EXISTS (SELECT 1 FROM sources src WHERE src.source_id = c.source_id AND src.machine != '' AND COALESCE(c.offset >= src.left_offset, 1))",
                        (session_id, item.query_source, item.at, *signature)).fetchone():
                    self.insert_config(session_id, source_id, item, now)

    def store_shape(self, source_id: int, shape: Shape, now: float) -> None:
        local = self.conn.execute("SELECT 1 FROM sources WHERE source_id = ? AND machine = ''", (source_id,)).fetchone()
        if not local and self.conn.execute("SELECT 1 FROM request_shapes WHERE shape_hash = ?", (shape.shape_hash,)).fetchone():
            return
        system = [self.blobs.put(block, "system_prompt", now) for block in shape.system]
        tools = []
        for tool in shape.tools:
            digest = self.blobs.put(jdump({k: tool.get(k) for k in ("name", "description", "input_schema")}), "tool_definition", now)
            tools.append([tool["name"], digest])
        self.conn.execute("INSERT INTO request_shapes(shape_hash, system_hashes, tools, tool_count, first_seen) VALUES (?, ?, ?, ?, ?) "
                          "ON CONFLICT(shape_hash) DO UPDATE SET system_hashes = excluded.system_hashes, tools = excluded.tools, tool_count = excluded.tool_count",
                          (shape.shape_hash, jdump(system), jdump(tools), len(tools), now))

    def store_config(self, session_id: str, source_id: int, config: Config, now: float) -> int:
        signature = config_signature(config)
        # The last setting of this session and query source is read from the store each time, not remembered: a memory outlived a rolled-back ingest and then
        # dropped the next change of setting. Only settings of the same machine count, and for this machine also those read of its file before the source moved on.
        row = self.conn.execute(
            "SELECT shape_hash, model, effort, params FROM request_configs c WHERE session_id = ? AND query_source = ? AND NOT EXISTS "
            "(SELECT 1 FROM sources theirs, sources mine WHERE theirs.source_id = c.source_id AND mine.source_id = ? AND theirs.machine != mine.machine "
            "AND NOT (mine.machine = '' AND COALESCE(c.offset < theirs.left_offset, 0))) "
            "ORDER BY at DESC, offset DESC LIMIT 1", (session_id, config.query_source, source_id)).fetchone()
        if row is not None and (row[0], row[1], row[2], row[3]) == signature:
            return 0
        self.insert_config(session_id, source_id, config, now)
        return 1

    def insert_config(self, session_id: str, source_id: int, config: Config, now: float) -> None:
        self.conn.execute(
            "INSERT OR IGNORE INTO request_configs(session_id, source_id, offset, at, shape_hash, model, effort, query_source, version, params) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (session_id, source_id, config.offset, config.at or now, config.shape_hash, config.model, config.effort, config.query_source, config.version, jdump(config.params)))


def mark_done(conn, kind: str, source_id: int, now: float) -> None:
    capture.mark_read(conn, kind, source_id, now)


def backfill_source(conn, recorder: Recorder, source: dict, now: float) -> int | None:
    """Read one still-present log from its start for instruction items (the ingest read it before this existed, or only from a later cursor). The whole read is one
    transaction with the completion mark: a log that cannot be read leaves nothing of the pass behind, is counted (`capture_error/instructions_backfill:OSError`), is not
    marked done, and returns None, so a later pass reads it again. Otherwise the number of items stored."""
    count = 0
    try:
        with db.transaction(conn):
            batch = []
            for offset, record in interesting_lines(Path(source["path"]), source["harness"]):
                batch.extend(extract(source["harness"], record, offset))
                if len(batch) >= 200:
                    count += recorder.store(source["session_id"], source["source_id"], batch, now)
                    batch = []
            count += recorder.store(source["session_id"], source["source_id"], batch, now)
            mark_done(conn, "instructions", source["source_id"], now)
    except OSError:
        with db.transaction(conn):
            db.bump(conn, "capture_error", "instructions_backfill:OSError", now=now)
            capture.note_failed(conn, "instructions", source["source_id"], now)   # tried again, after the logs that have not been tried
        return None
    return count


def backfill(conn, settings, *, limit: int | None = None, budget_s: float | None = None, clock=time.time) -> dict:
    """Backfill sources that have not been done, newest first, until <limit> sources or <budget_s> seconds. `sources` counts the logs read; a log that could not be read
    is in `failed`, stays not done and is tried again by a later pass, after the logs that have not been tried."""
    recorder = Recorder(conn, settings.instruction_blob_cap)
    started = time.perf_counter()
    done = failed = items = 0
    rows = conn.execute(capture.pending_sources_sql("instructions", "'claude', 'codex'"), (limit or 100000,)).fetchall()
    for row in rows:
        got = backfill_source(conn, recorder, dict(row), clock())
        if got is None:
            failed += 1
        else:
            items += got
            done += 1
        if budget_s is not None and time.perf_counter() - started >= budget_s:
            break
    remaining = conn.execute("SELECT COUNT(*) FROM sources s WHERE s.state = 'active' AND s.harness IN ('claude', 'codex') AND NOT EXISTS "
                             "(SELECT 1 FROM capture_progress p WHERE p.kind = 'instructions' AND p.source_id = s.source_id)").fetchone()[0] if done or failed else None
    return {"sources": done, "failed": failed, "items": items, "remaining": remaining}


# ------------------------------------------------------------------------------------------------------------------------- disk

@dataclass
class Candidate:
    path: str
    kind: str
    scope: str


def _listdir(path: str) -> list[str]:
    try:
        return sorted(os.listdir(path))
    except OSError:
        return []


def candidates(harness: str, home: str, cwd: str | None) -> list[Candidate]:
    """The instruction files a session of <harness> (config folder <home>, working folder <cwd>) could load, in the order a reader would look."""
    found: list[Candidate] = []
    seen: set[str] = set()

    def add(path: str, kind: str, scope: str) -> None:
        if len(found) >= MAX_DISK_FILES or not os.path.isfile(path):
            return
        real = os.path.realpath(path)
        if real in seen:
            return
        seen.add(real)
        found.append(Candidate(path, kind, scope))

    def skills(base: str, scope: str) -> None:
        for name in _listdir(base):
            add(os.path.join(base, name, "SKILL.md"), "skill", scope)

    def rules(base: str, scope: str) -> None:
        for name in _listdir(base):
            if name.endswith(".md"):
                add(os.path.join(base, name), "rules", scope)

    if home:
        if harness == "claude":
            add(os.path.join(home, "CLAUDE.md"), "claude_md", "user")
            rules(os.path.join(home, "rules"), "user")
            skills(os.path.join(home, "skills"), "user")
        elif harness == "codex":
            add(os.path.join(home, "AGENTS.override.md"), "agents_md", "user")
            add(os.path.join(home, "AGENTS.md"), "agents_md", "user")
            skills(os.path.join(home, "skills"), "user")
        elif harness == "copilot":
            add(os.path.join(home, "copilot-instructions.md"), "instruction_file", "user")
        elif harness == "pi":
            add(os.path.join(home, "agent", "AGENTS.md"), "agents_md", "user")
            add(os.path.join(home, "agent", "CLAUDE.md"), "claude_md", "user")
    folder = cwd
    for _ in range(MAX_CHAIN):
        if not folder or folder in ("/", ""):
            break
        if harness == "claude":
            add(os.path.join(folder, "CLAUDE.md"), "claude_md", "project")
            add(os.path.join(folder, ".claude", "CLAUDE.md"), "claude_md", "project")
            add(os.path.join(folder, "CLAUDE.local.md"), "claude_md", "local")
            add(os.path.join(folder, "AGENTS.md"), "agents_md", "project")
            rules(os.path.join(folder, ".claude", "rules"), "project")
            skills(os.path.join(folder, ".claude", "skills"), "project")
            skills(os.path.join(folder, ".agents", "skills"), "project")
        elif harness == "codex":
            add(os.path.join(folder, "AGENTS.override.md"), "agents_md", "project")
            add(os.path.join(folder, "AGENTS.md"), "agents_md", "project")
            skills(os.path.join(folder, ".agents", "skills"), "project")
        elif harness == "copilot":
            add(os.path.join(folder, ".github", "copilot-instructions.md"), "instruction_file", "project")
            add(os.path.join(folder, "AGENTS.md"), "agents_md", "project")
        elif harness == "pi":
            add(os.path.join(folder, "AGENTS.md"), "agents_md", "project")
            add(os.path.join(folder, "CLAUDE.md"), "claude_md", "project")
        parent = os.path.dirname(folder)
        if parent == folder:
            break
        folder = parent
    return found


class DiskScan:
    """The disk basis: hash the files a new session could load. Hashes are cached by (path, modification time, size), so the next session in the same
    folder costs a stat per file."""

    def __init__(self, conn, settings, clock=time.time):
        self.conn, self.settings, self.clock = conn, settings, clock
        self.hashes: dict[str, tuple] = {}
        self.blobs = Blobs(conn, settings.instruction_blob_cap)

    def fingerprint(self, path: str):
        try:
            info = os.stat(path)
        except OSError:
            return None
        key = (info.st_mtime_ns, info.st_size)
        cached = self.hashes.get(path)
        if cached and cached[0] == key:
            return cached[1], cached[2], None
        try:
            with open(path, "rb") as handle:
                data = handle.read(8_000_000)
        except OSError:
            return None
        text = data.decode("utf-8", errors="replace")
        digest = hashlib.sha256(data).hexdigest()
        self.hashes[path] = (key, digest, len(data))
        if len(self.hashes) > 4000:
            self.hashes.clear()
        return digest, len(data), text

    def record(self, session_id: str, harness: str, home: str, cwd: str | None, first_at: float | None, now: float) -> int:
        """Rows for a session the store sees for the first time. Nothing for a session first seen late. Inside the caller's transaction."""
        fresh = self.settings.instruction_fresh_seconds
        if first_at is None or now - first_at > fresh:
            db.bump(self.conn, "capture", "instruction_disk_late", now=now)
            return 0
        count = 0
        for candidate in candidates(harness, home, cwd):
            found = self.fingerprint(candidate.path)
            if found is None:
                continue
            digest, size, text = found
            if size <= self.settings.instruction_blob_cap * 2:
                if text is None and self.conn.execute("SELECT 1 FROM blobs WHERE hash = ?", (digest,)).fetchone() is None:
                    try:
                        text = Path(candidate.path).read_bytes().decode("utf-8", errors="replace")
                    except OSError:
                        text = None
                if text is not None:
                    self.blobs.put(text, candidate.kind, now, full_hash=digest)
            count += self.conn.execute(
                "INSERT OR IGNORE INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, session_age_s, offset, source_id, meta) "
                "VALUES (?, 'disk', ?, ?, ?, ?, ?, ?, ?, NULL, NULL, '{}')",
                (session_id, candidate.kind, candidate.path, candidate.scope, digest, size, now, max(0.0, now - first_at))).rowcount
        return count
