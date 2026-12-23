#!/usr/bin/env python3
"""Read-only recovery identity verification for live Herdr agent panes.

This module deliberately deals only in client metadata.  It never reads
conversation text and it keeps the real session id in the private candidate
object rather than in the normal report representation.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Protocol

from claude_config_dirs import claude_config_dirs, pick_copy, pid_session_records, process_start_utc


SESSION_ID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
SUPPORTED_CLIENTS = {"claude", "codex"}
SAFE_STATUSES = {"idle", "done"}


def observed_at() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def normalize_cwd(value: object) -> str | None:
    if not isinstance(value, str) or not value.strip():
        return None
    try:
        return str(Path(value).expanduser().resolve())
    except OSError:
        return str(Path(value).expanduser())


def valid_session_id(value: object) -> bool:
    return isinstance(value, str) and bool(SESSION_ID_RE.fullmatch(value))


def redacted_id(value: object) -> str:
    if not isinstance(value, str) or len(value) < 8:
        return "[redacted]"
    return f"{value[:4]}...{value[-4:]}"


@dataclass(frozen=True)
class IdentityCandidate:
    client: str
    session_id: str
    evidence: tuple[str, ...]
    pid: int | None
    process_start: str | None
    cwd: str | None
    store_shape: str
    candidate_count: int
    observed_at: str
    # The Claude config folder the session lives in (its pid record or its log was found there); None for Codex.
    config_dir: str | None = None

    def report(self) -> dict[str, Any]:
        """Return the safe, console-facing form of a candidate."""
        return {
            "client": self.client,
            "evidence": list(self.evidence),
            "pid": "[redacted]" if self.pid is not None else None,
            "process_start": bool(self.process_start),
            "cwd": bool(self.cwd),
            "store_shape": self.store_shape,
            "candidate_count": self.candidate_count,
            "observed_at": self.observed_at,
        }


@dataclass(frozen=True)
class StoreRecord:
    client: str
    session_id: str
    cwd: str | None
    path: Path
    shape: str
    process_start: str | None = None
    config_dir: str | None = None


@dataclass(frozen=True)
class OpenHandle:
    path: Path
    owner_pid: int | None
    helper_owned: bool = False


class HandleAdapter(Protocol):
    def handles(self, pid: int) -> list[OpenHandle]: ...

    def process_start(self, pid: int) -> str | None: ...


def _json_objects(path: Path) -> Iterable[dict[str, Any]]:
    try:
        with path.open(errors="replace") as stream:
            for line in stream:
                try:
                    value = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if isinstance(value, dict):
                    yield value
    except OSError:
        return


LOG_HEAD_CACHE_VERSION = 1


class LogHeadCache:
    """What the first rows of each Claude log said (its session id and cwd), kept between runs by the log's path, size and modified time.

    A log's identity is in its first rows and only grows at the end, so a log whose size and time are what they were is not read
    again. The registry pass runs every five minutes; reading the head of every one of the 1,600 logs on this machine, again for each
    pane, took over an hour, and now only the logs that changed since the last run are read. The file holds paths, session ids and
    working folders, so it is private like the registry itself, and it is only an optimisation: a missing, damaged or unwritable cache
    means every head is read, as before."""

    def __init__(self, path: Path | None):
        self.path = path
        # home -> path of the log relative to the home -> [size, mtime_ns, session id from the rows or None, cwd or None]
        self._entries: dict[str, dict[str, list[Any]]] = {}
        self._dirty = False
        self.hits = 0
        self.reads = 0
        if path is not None:
            self._load()

    @staticmethod
    def _valid(entry: object) -> bool:
        return (
            isinstance(entry, list) and len(entry) == 4
            and isinstance(entry[0], int) and isinstance(entry[1], int)
            and (entry[2] is None or isinstance(entry[2], str)) and (entry[3] is None or isinstance(entry[3], str))
        )

    def _load(self) -> None:
        try:
            data = json.loads(self.path.read_text())  # type: ignore[union-attr]
        except (OSError, ValueError):
            return
        if not isinstance(data, dict) or data.get("version") != LOG_HEAD_CACHE_VERSION or not isinstance(data.get("homes"), dict):
            return
        for home, items in data["homes"].items():
            if isinstance(home, str) and isinstance(items, dict):
                self._entries[home] = {key: value for key, value in items.items() if isinstance(key, str) and self._valid(value)}

    def get(self, home: str, relative: str, size: int, mtime_ns: int) -> tuple[str | None, str | None] | None:
        entry = self._entries.get(home, {}).get(relative)
        if entry and entry[0] == size and entry[1] == mtime_ns:
            self.hits += 1
            return entry[2], entry[3]
        return None

    def put(self, home: str, relative: str, size: int, mtime_ns: int, session_id: str | None, cwd: str | None) -> None:
        self.reads += 1
        self._entries.setdefault(home, {})[relative] = [size, mtime_ns, session_id, cwd]
        self._dirty = True

    def keep_only(self, home: str, relatives: set[str]) -> None:
        """Forget the logs of this home that are no longer there."""
        entries = self._entries.get(home, {})
        gone = [key for key in entries if key not in relatives]
        for key in gone:
            del entries[key]
        if gone:
            self._dirty = True

    def save(self) -> None:
        if self.path is None or not self._dirty:
            return
        temporary = self.path.with_name(f".{self.path.name}.{os.getpid()}.tmp")
        try:
            descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(descriptor, "w") as handle:
                json.dump({"version": LOG_HEAD_CACHE_VERSION, "homes": self._entries}, handle, separators=(",", ":"))
                handle.flush()
                os.fsync(handle.fileno())
            temporary.replace(self.path)
            self.path.chmod(0o600)
            self._dirty = False
        except OSError:
            try:
                temporary.unlink()
            except OSError:
                pass


def _log_files(projects: Path) -> Iterable[tuple[Path, int, int]]:
    """Every `*.jsonl` file below `projects` with its size and modified time, from one directory listing each (no folder link is followed)."""
    stack = [projects]
    while stack:
        folder = stack.pop()
        try:
            listing = os.scandir(folder)
        except OSError:
            continue
        with listing:
            for entry in listing:
                try:
                    if entry.is_dir(follow_symlinks=False):
                        stack.append(Path(entry.path))
                    elif entry.name.endswith(".jsonl") and entry.is_file():
                        info = entry.stat()
                        yield Path(entry.path), info.st_size, info.st_mtime_ns
                except OSError:
                    continue


def _log_head(path: Path) -> tuple[str | None, str | None]:
    """The session id and cwd the first rows of a log carry. Claude may put a queue or other event first, so only structural fields are
    inspected until both are found."""
    session_cwd: str | None = None
    session_id: str | None = None
    for row in _json_objects(path):
        row_id = row.get("sessionId") or row.get("session_id")
        row_cwd = row.get("cwd")
        if isinstance(row_id, str) and valid_session_id(row_id):
            session_id = row_id
        if isinstance(row_cwd, str) and row_cwd:
            session_cwd = normalize_cwd(row_cwd)
        if session_id and session_cwd:
            break
    return session_id, session_cwd


def _picked_record(records: list[StoreRecord]) -> StoreRecord:
    """The record of the copy the reader store reads, of one session's records (one per config folder that holds a log, in folder order)."""
    if len(records) == 1:
        return records[0]
    picked = pick_copy([record.path for record in records])
    return next((record for record in records if record.path == picked), records[0])


class ClaudeStore:
    """The sessions of every Claude config folder (see claude_config_dirs), or of the one folder `home` names.

    A pane may run under any account's config folder and Herdr does not say which, so the default store looks in all of
    them: its records say which folder each session is in. A session id held by two folders (an account switch copies a log
    into another account's folder) belongs to the copy the reader store reads (`pick_copy`: the longer, else the one written
    last, and the first folder on a tie), so a switched session is read where it holds the most.

    `cache_path` names a `LogHeadCache` file, so a log is read only when its size or time changed since the last run. `frozen` lists the logs
    once and keeps that listing, for a run that looks many panes up (a log made after the listing is found by the next run)."""

    def __init__(self, home: Path | None = None, *, cache_path: Path | None = None, frozen: bool = False):
        self._home = home.expanduser() if home is not None else None
        self._cache = LogHeadCache(cache_path) if cache_path is not None else None
        self._frozen = frozen
        self._memo: list[StoreRecord] | None = None

    @property
    def cache(self) -> LogHeadCache | None:
        return self._cache

    def save_cache(self) -> None:
        if self._cache is not None:
            self._cache.save()

    @property
    def homes(self) -> list[Path]:
        return [self._home] if self._home is not None else claude_config_dirs()

    @property
    def home(self) -> Path:
        return self._home if self._home is not None else (self.homes or [Path.home() / ".claude"])[0]

    @property
    def sessions_dir(self) -> Path:
        return self.home / "sessions"

    @property
    def projects_dir(self) -> Path:
        return self.home / "projects"

    def records(self) -> list[StoreRecord]:
        if self._frozen and self._memo is not None:
            return list(self._memo)
        copies: dict[str, list[StoreRecord]] = {}
        for home in self.homes:
            for record in self._home_records(home):
                copies.setdefault(record.session_id, []).append(record)
        listing = [_picked_record(records) for records in copies.values()]
        if self._frozen:
            self._memo = listing
        return list(listing)

    def _home_records(self, home: Path) -> list[StoreRecord]:
        found: dict[str, StoreRecord] = {}
        projects_dir = home / "projects"
        if not projects_dir.exists():
            return []
        if self._cache is not None:
            files = list(_log_files(projects_dir))
            seen: set[str] = set()
            for path, size, mtime_ns in files:
                candidate_id = path.stem
                if not valid_session_id(candidate_id):
                    continue
                relative = os.path.relpath(path, home)
                seen.add(relative)
                head = self._cache.get(str(home), relative, size, mtime_ns)
                if head is None:
                    head = _log_head(path)
                    self._cache.put(str(home), relative, size, mtime_ns, head[0], head[1])
                session_id = head[0] or candidate_id
                if session_id != candidate_id or not valid_session_id(session_id):
                    continue
                found[session_id] = StoreRecord("claude", session_id, head[1], path, "project_jsonl", None, str(home))
            self._cache.keep_only(str(home), seen)
            return list(found.values())
        for path in projects_dir.rglob("*.jsonl"):
            candidate_id = path.stem
            if not valid_session_id(candidate_id):
                continue
            session_id, session_cwd = _log_head(path)
            session_id = session_id or candidate_id
            if session_id != candidate_id or not valid_session_id(session_id):
                continue
            found[session_id] = StoreRecord("claude", session_id, session_cwd, path, "project_jsonl", None, str(home))
        return list(found.values())

    def find(self, session_id: object) -> StoreRecord | None:
        if not valid_session_id(session_id):
            return None
        for record in self.records():
            if record.session_id == session_id:
                return record
        return None

    def pid_records(self, pid: int) -> list[tuple[Path, dict[str, Any]]]:
        """(config folder, pid record) for each folder with a record that describes this live process."""
        if self._home is None:
            return pid_session_records(pid)
        try:
            value = json.loads((self._home / "sessions" / f"{pid}.json").read_text())
        except (OSError, json.JSONDecodeError):
            return []
        return [(self._home, value)] if isinstance(value, dict) else []

    def pid_record(self, pid: int) -> dict[str, Any] | None:
        records = self.pid_records(pid)
        return records[0][1] if records else None


class CodexStore:
    def __init__(self, home: Path | None = None, *, frozen: bool = False):
        self.home = (home or Path(os.environ.get("CODEX_HOME", str(Path.home() / ".codex")))).expanduser()
        self._frozen = frozen
        self._memo: list[StoreRecord] | None = None

    @property
    def index_path(self) -> Path:
        return self.home / "session_index.jsonl"

    @property
    def sessions_dir(self) -> Path:
        return self.home / "sessions"

    def records(self) -> list[StoreRecord]:
        if self._frozen and self._memo is not None:
            return list(self._memo)
        listing = self._read_records()
        if self._frozen:
            self._memo = listing
        return list(listing)

    def _read_records(self) -> list[StoreRecord]:
        found: dict[str, StoreRecord] = {}
        if self.index_path.exists():
            for row in _json_objects(self.index_path):
                session_id = row.get("id") or row.get("session_id")
                if valid_session_id(session_id):
                    found[session_id] = StoreRecord("codex", session_id, normalize_cwd(row.get("cwd")), self.index_path, "session_index")
        if self.sessions_dir.exists():
            for path in self.sessions_dir.rglob("rollout-*.jsonl"):
                for row in _json_objects(path):
                    if row.get("type") != "session_meta" or not isinstance(row.get("payload"), dict):
                        continue
                    payload = row["payload"]
                    session_id = payload.get("session_id") or payload.get("id")
                    if valid_session_id(session_id):
                        found[session_id] = StoreRecord("codex", session_id, normalize_cwd(payload.get("cwd")), path, "rollout_session_meta")
                    break
        return list(found.values())

    def find(self, session_id: object) -> StoreRecord | None:
        if not valid_session_id(session_id):
            return None
        for record in self.records():
            if record.session_id == session_id:
                return record
        return None


class NativeHandleAdapter:
    """Small macOS/Linux adapter.  Tests can inject a deterministic adapter."""

    def handles(self, pid: int) -> list[OpenHandle]:
        if sys.platform.startswith("linux"):
            fd_root = Path(f"/proc/{pid}/fd")
            handles: list[OpenHandle] = []
            try:
                for fd in fd_root.iterdir():
                    try:
                        target = Path(os.readlink(fd))
                    except OSError:
                        continue
                    if target.is_absolute() and target.exists():
                        handles.append(OpenHandle(target, pid))
            except OSError:
                pass
            return handles
        if sys.platform == "darwin":
            try:
                result = subprocess.run(["lsof", "-Fn", "-p", str(pid)], capture_output=True, text=True, check=False, timeout=5)
            except (OSError, subprocess.TimeoutExpired):
                return []
            return [OpenHandle(Path(line[1:]), pid) for line in result.stdout.splitlines() if line.startswith("n") and line[1:]]
        return []

    def process_start(self, pid: int) -> str | None:
        if sys.platform.startswith("linux"):
            try:
                fields = Path(f"/proc/{pid}/stat").read_text().split()
                return fields[21] if len(fields) > 21 else None
            except OSError:
                return None
        # Claude writes this start marker in a pid record in UTC, so it is read in UTC here whatever this machine's zone is.
        return process_start_utc(pid)


_shared: dict[str, Any] | None = None


@contextmanager
def shared_stores(cache_path: Path | None = None):
    """For one verification run, every pane is verified against one listing of the stores, read once. A run over dozens of panes listed
    every Claude log again for each lookup, about 560 listings and 261 of 286 seconds, and now lists them once, from the log-head cache
    when there is one (`cache_path`). A store passed to `verify_pane` still wins. Yields the stores."""
    global _shared
    previous = _shared
    claude = ClaudeStore(cache_path=cache_path, frozen=True)
    _shared = {"claude": claude, "codex": CodexStore(frozen=True)}
    try:
        yield _shared
    finally:
        _shared = previous
        claude.save_cache()


def _store(client: str, stores: dict[str, Any] | None = None) -> Any:
    if stores and client in stores:
        return stores[client]
    if _shared and client in _shared:
        return _shared[client]
    return ClaudeStore() if client == "claude" else CodexStore()


def _pane_cwd(pane: dict[str, Any]) -> str | None:
    return normalize_cwd(pane.get("foreground_cwd") or pane.get("cwd"))


def _process_start(process: dict[str, Any]) -> str | None:
    for key in ("process_start", "processStart", "start_marker", "startMarker", "procStart", "proc_start", "start_time", "startTime"):
        value = process.get(key)
        if isinstance(value, (str, int, float)) and str(value):
            return str(value)
    return None


def _processes(pane: dict[str, Any]) -> list[dict[str, Any]]:
    value = pane.get("foreground_processes") or pane.get("processes") or []
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def _is_foreground_process(process: dict[str, Any]) -> bool:
    for key in ("foreground", "is_foreground", "current", "is_current"):
        if process.get(key) is True:
            return True
    return False


def _selected_client_process(pane: dict[str, Any]) -> dict[str, Any] | None:
    """Select exactly one current process for the pane's detected client."""
    client = pane.get("agent")
    if client not in SUPPORTED_CLIENTS:
        return None
    matches = [
        process
        for process in _processes(pane)
        if _argv(process) and Path(_argv(process)[0]).name == client and isinstance(process.get("pid"), int)
    ]
    explicit_pid = pane.get("foreground_pid")
    if isinstance(explicit_pid, int):
        matches = [process for process in matches if process.get("pid") == explicit_pid]
    else:
        flagged = [process for process in matches if _is_foreground_process(process)]
        if flagged:
            matches = flagged
    return matches[0] if len(matches) == 1 else None


def _argv(process: dict[str, Any]) -> list[str]:
    value = process.get("argv")
    if isinstance(value, list):
        return [str(item) for item in value]
    command = process.get("cmdline")
    if isinstance(command, str):
        # Process metadata is expected to provide argv.  shlex is only a
        # compatibility fallback for older Herdr versions.
        try:
            import shlex
            return shlex.split(command)
        except ValueError:
            return []
    return []


def _argv_session(client: str, argv: list[str]) -> str | None:
    if not argv or Path(argv[0]).name != client:
        return None
    for index, value in enumerate(argv[1:], 1):
        if client == "codex" and value == "resume" and index + 1 < len(argv):
            return argv[index + 1] if valid_session_id(argv[index + 1]) else None
        if client == "claude" and value in {"--resume", "resume", "--session-id"} and index + 1 < len(argv):
            return argv[index + 1] if valid_session_id(argv[index + 1]) else None
        if client == "claude" and value.startswith(("--resume=", "--session-id=")):
            candidate = value.split("=", 1)[1]
            return candidate if valid_session_id(candidate) else None
    return None


def _native_candidate(pane: dict[str, Any], stores: dict[str, Any] | None, stamp: str) -> IdentityCandidate | None:
    native = pane.get("agent_session")
    client = pane.get("agent")
    if client not in SUPPORTED_CLIENTS or not isinstance(native, dict):
        return None
    if native.get("agent") != client or _selected_client_process(pane) is None:
        return None
    session_id = native.get("value")
    source = native.get("source")
    if not valid_session_id(session_id):
        return None
    record = _store(client, stores).find(session_id)
    cwd = _pane_cwd(pane)
    if not record or not record.cwd or not cwd or record.cwd != cwd:
        return None
    evidence = "native_claude" if client == "claude" else "native_codex"
    return IdentityCandidate(client, session_id, (evidence, "store_header"), _foreground_pid(pane), _foreground_marker(pane), cwd, record.shape, 1, stamp, record.config_dir)


def _foreground_pid(pane: dict[str, Any]) -> int | None:
    process = _selected_client_process(pane)
    pid = process.get("pid") if process else None
    return pid if isinstance(pid, int) and pid > 0 else None


def _foreground_marker(pane: dict[str, Any]) -> str | None:
    process = _selected_client_process(pane)
    if process:
        marker = _process_start(process)
        if marker:
            return marker
    return pane.get("process_start") if isinstance(pane.get("process_start"), str) else None


def _candidate_from_argv(pane: dict[str, Any], process: dict[str, Any], stores: dict[str, Any] | None, stamp: str) -> IdentityCandidate | None:
    client = pane.get("agent")
    selected = _selected_client_process(pane)
    if selected is None or process is not selected:
        return None
    session_id = _argv_session(client, _argv(process)) if client in SUPPORTED_CLIENTS else None
    if not session_id:
        return None
    record = _store(client, stores).find(session_id)
    cwd = _pane_cwd(pane)
    if not record or not record.cwd or not cwd or record.cwd != cwd:
        return None
    return IdentityCandidate(client, session_id, ("argv_exact", "store_header"), process.get("pid") if isinstance(process.get("pid"), int) else None, _process_start(process), cwd, record.shape, 1, stamp, record.config_dir)


def _candidate_from_handle(pane: dict[str, Any], stores: dict[str, Any] | None, adapter: HandleAdapter, stamp: str) -> IdentityCandidate | None:
    client = pane.get("agent")
    pid = _foreground_pid(pane)
    cwd = _pane_cwd(pane)
    if client not in SUPPORTED_CLIENTS or pid is None or cwd is None:
        return None
    all_handles = adapter.handles(pid)
    if any(handle.helper_owned or handle.owner_pid not in {None, pid} for handle in all_handles):
        return None
    handles = all_handles
    matches: list[StoreRecord] = []
    for record in _store(client, stores).records():
        matching_handles = [handle for handle in handles if handle.path == record.path]
        if len(matching_handles) == 1:
            matches.append(record)
    if len(matches) != 1 or not matches[0].cwd or matches[0].cwd != cwd:
        return None
    record = matches[0]
    return IdentityCandidate(client, record.session_id, ("open_handle", "store_header"), pid, _foreground_marker(pane) or adapter.process_start(pid), cwd, record.shape, 1, stamp, record.config_dir)


def _candidates_from_pid_record(pane: dict[str, Any], stores: dict[str, Any] | None, adapter: HandleAdapter, stamp: str) -> list[IdentityCandidate]:
    """One candidate for each Claude config folder that holds a pid record for this very process (the same pid, cwd and
    start marker) and the session log it names. A pane under a second account's folder has its record there."""
    if pane.get("agent") != "claude":
        return []
    pid = _foreground_pid(pane)
    cwd = _pane_cwd(pane)
    if pid is None or cwd is None:
        return []
    store = _store("claude", stores)
    found: list[IdentityCandidate] = []
    for home, record in store.pid_records(pid):
        if not valid_session_id(record.get("sessionId")):
            continue
        record_cwd = normalize_cwd(record.get("cwd"))
        marker = record.get("procStart") or record.get("startedAt")
        current_marker = _foreground_marker(pane) or adapter.process_start(pid)
        if not record_cwd or record_cwd != cwd or not marker or not current_marker or str(marker) != str(current_marker):
            continue
        session = store.find(record["sessionId"])
        if not session or session.cwd != cwd:
            continue
        # The folder the pid record sits in is the process's own, so it also settles a session id that two folders hold.
        found.append(IdentityCandidate("claude", record["sessionId"], ("pid_record", "process_start", "store_header"), pid, str(current_marker), cwd, session.shape, 1, stamp, str(home)))
    return found


# The registry's `restore_source` of a verified record, and the status that verification gave it.
_SOURCE_STATUS = {
    "verifier_native": "native_verified",
    "verifier_argv": "argv_verified",
    "verifier_handle": "handle_verified",
    "verifier_pid_record": "pid_record_verified",
}


def registered_identity_result(pane: dict[str, Any], record: object, *, stores: dict[str, Any] | None = None, adapter: HandleAdapter | None = None, stamp: str | None = None) -> dict[str, Any] | None:
    """The result `verify_pane` gave this pane when its record was written, when nothing has changed since: the same client process
    (pid and start), in the same folder, that still reports the very session the record names (Herdr's own report, its command line or
    its pid record), whose log is still there for that folder. No handle is listed and no log is read beyond the one listing of the whole
    run (from the log-head cache while a log is unchanged), so a pass over panes that are already identified takes seconds. None when
    any of that differs (a /clear, a restart, a moved pane, a record that was not verified): the pane is then verified in full."""
    client = pane.get("agent")
    if client not in SUPPORTED_CLIENTS or pane.get("agent_status") not in SAFE_STATUSES or not isinstance(record, dict):
        return None
    if record.get("restore_policy") != "verified" or record.get("client") != client or record.get("status") not in (None, "active", "restorable"):
        return None
    session_id = record.get("session_id")
    status = _SOURCE_STATUS.get(str(record.get("restore_source")))
    if not valid_session_id(session_id) or status is None:
        return None
    process = _selected_client_process(pane)
    cwd = _pane_cwd(pane)
    if process is None or not cwd or normalize_cwd(record.get("cwd")) != cwd:
        return None
    pid = process.get("pid")
    if not isinstance(pid, int):
        return None
    stamp = stamp or observed_at()
    adapter = adapter or NativeHandleAdapter()
    declared = _process_start(process)
    live = adapter.process_start(pid)
    if declared and live and str(declared) != str(live):
        return None  # the pid now belongs to another process
    marker = declared or live
    if not marker or record.get("process_pid") != pid or str(record.get("process_start") or "") != str(marker):
        return None
    # Every independent source that names a session must name the registered one, as `verify_pane` would find (a conflict is ambiguous there).
    agreed = False
    native = pane.get("agent_session")
    if isinstance(native, dict):
        if native.get("agent") != client or native.get("value") != session_id:
            return None  # Herdr reports another session now: that needs the full check
        agreed = True
    named_by_argv = _argv_session(client, _argv(process))
    if named_by_argv:
        if named_by_argv != session_id:
            return None
        agreed = True
    if client == "claude":
        for _home, entry in _store("claude", stores).pid_records(pid):
            started = entry.get("procStart") or entry.get("startedAt")
            if not valid_session_id(entry.get("sessionId")) or normalize_cwd(entry.get("cwd")) != cwd or not started or str(started) != str(marker):
                continue  # not this process's record (the full check ignores it too)
            if entry["sessionId"] != session_id:
                return None
            agreed = True
    if not agreed:
        return None
    stored = _store(client, stores).find(session_id)
    if not stored or not stored.cwd or stored.cwd != cwd:
        return None
    evidence = tuple(item for item in (record.get("evidence") or []) if isinstance(item, str)) or ("registry",)
    config_dir = record.get("config_dir") if isinstance(record.get("config_dir"), str) else None
    candidate = IdentityCandidate(client, session_id, evidence, pid, str(marker), cwd, stored.shape, 1, stamp, config_dir or stored.config_dir)
    # The Firstmate home the record holds, for the registry to keep when it cannot read the running process's own (it decides when it can).
    return {"status": status, "client": client, "candidate_count": 1, "exact_count": 1, "evidence": sorted(evidence), "candidate": candidate, "observed_at": stamp, "hint": "verified", "registered": True, "registered_fm_home": record.get("fm_home") if isinstance(record.get("fm_home"), str) else None}


def verify_pane(pane: dict[str, Any], *, stores: dict[str, Any] | None = None, adapter: HandleAdapter | None = None, stamp: str | None = None) -> dict[str, Any]:
    """Verify one pane and return a private result suitable for apply/report."""
    stamp = stamp or observed_at()
    client = pane.get("agent")
    base: dict[str, Any] = {"status": "unresolved", "client": client, "candidate_count": 0, "exact_count": 0, "evidence": [], "candidate": None, "observed_at": stamp}
    if client not in SUPPORTED_CLIENTS or pane.get("agent_status") not in SAFE_STATUSES:
        base["hint"] = "supported agent must be idle or done"
        return base
    selected_process = _selected_client_process(pane)
    if selected_process is None:
        client_processes = [
            process for process in _processes(pane)
            if _argv(process) and Path(_argv(process)[0]).name == client
        ]
        base["status"] = "candidate_ambiguous" if client_processes else "unresolved"
        base["candidate_count"] = len(client_processes)
        base["hint"] = "foreground client process is not uniquely identified"
        return base
    if not _pane_cwd(pane):
        base["hint"] = "pane cwd and current foreground process are required"
        return base
    adapter = adapter or NativeHandleAdapter()
    candidates: dict[str, IdentityCandidate] = {}
    native = pane.get("agent_session")
    if isinstance(native, dict) and native.get("agent") != client:
        base["evidence"] = ["native_conflict"]
        base["hint"] = "native agent report conflicts with the pane client"
        return base
    native_id = native.get("value") if isinstance(native, dict) else None
    native_record = _store(client, stores).find(native_id) if client in SUPPORTED_CLIENTS and valid_session_id(native_id) else None
    for candidate in (
        _native_candidate(pane, stores, stamp),
        _candidate_from_argv(pane, selected_process, stores, stamp),
        _candidate_from_handle(pane, stores, adapter, stamp),
        *_candidates_from_pid_record(pane, stores, adapter, stamp),
    ):
        if candidate:
            current_marker = adapter.process_start(candidate.pid) if candidate.pid is not None else None
            if current_marker and candidate.process_start and str(current_marker) != str(candidate.process_start):
                continue
            if current_marker and not candidate.process_start:
                candidate = IdentityCandidate(
                    candidate.client,
                    candidate.session_id,
                    candidate.evidence,
                    candidate.pid,
                    str(current_marker),
                    candidate.cwd,
                    candidate.store_shape,
                    candidate.candidate_count,
                    candidate.observed_at,
                    candidate.config_dir,
                )
            previous = candidates.get(candidate.session_id)
            if previous:
                candidates[candidate.session_id] = IdentityCandidate(candidate.client, candidate.session_id, tuple(sorted(set(previous.evidence + candidate.evidence))), candidate.pid, candidate.process_start, candidate.cwd, candidate.store_shape, 1, stamp, candidate.config_dir or previous.config_dir)
            else:
                candidates[candidate.session_id] = candidate
    cwd = _pane_cwd(pane)
    store = _store(client, stores)
    cwd_candidates = {record.session_id for record in store.records() if record.cwd and record.cwd == cwd}
    exact_ids = set(candidates)
    ids = exact_ids | cwd_candidates
    native_conflict = bool(native_record and native_record.session_id not in exact_ids)
    base["candidate_count"] = len(ids)
    base["exact_count"] = len(exact_ids)
    base["evidence"] = sorted({evidence for candidate in candidates.values() for evidence in candidate.evidence} | ({"cwd_candidate"} if cwd_candidates else set()))
    if len(exact_ids) == 1 and not native_conflict:
        candidate = next(iter(candidates.values()))
        source = next((evidence for evidence in ("native_claude", "native_codex", "argv_exact", "open_handle", "pid_record") if evidence in candidate.evidence), None)
        if source:
            base["status"] = {"native_claude": "native_verified", "native_codex": "native_verified", "argv_exact": "argv_verified", "open_handle": "handle_verified", "pid_record": "pid_record_verified"}[source]
            base["candidate"] = candidate
            base["hint"] = "verified"
            return base
    base["status"] = "candidate_ambiguous" if len(exact_ids) > 1 or native_conflict or (not exact_ids and len(cwd_candidates) > 1) else "unresolved"
    if native_conflict or len(exact_ids) > 1:
        base["hint"] = "independent identity evidence conflicts; confirm manually"
    elif not exact_ids and len(cwd_candidates) > 1:
        base["hint"] = "multiple client sessions share this cwd without exact evidence; confirm manually"
    else:
        base["hint"] = "no independent store, process, or native identity agreed"
    return base


def result_report(result: dict[str, Any]) -> dict[str, Any]:
    candidate = result.get("candidate")
    safe = dict(result)
    safe.pop("candidate", None)
    if isinstance(candidate, IdentityCandidate):
        safe["candidate"] = candidate.report()
    return safe
