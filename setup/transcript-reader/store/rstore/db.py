"""Opening the store: owner-only files, WAL, one writer, explicit transactions."""

from __future__ import annotations

import contextlib
import fcntl
import os
import sqlite3
import time
from pathlib import Path

from . import config, schema


# How long a writable open that must apply a data upgrade waits for the ingest lock before it gives up (`UpgradeBlocked`). A new-code ingest that is applying the upgrade
# itself holds the lock for the second or two it takes, and an open that waited for it finds nothing left to do.
UPGRADE_WAIT_S = 10.0


class LockHeld(RuntimeError):
    """Another process holds the ingest lock."""


class UpgradeBlocked(RuntimeError):
    """A writable open of a store that still needs a data upgrade (`schema.pending_data_levels`) that could not take the ingest lock: another ingest holds it, and an ingest running
    older code writes rows in the older form for as long as it lives, rows no upgrade running beside it can see. Nothing was changed."""


def connect(db_path: Path, *, create: bool = True, readonly: bool = False, upgrade_wait: float | None = None, upgrade: str = "wait") -> sqlite3.Connection:
    """The store at <db_path>, created (owner-only, at the current schema) when it is missing and <create> is set.

    A read-only connection (<readonly>) never creates anything: a missing store raises FileNotFoundError before any folder is touched.

    A writable open applies the additive levels the store lacks. A level that rewrites the rows already stored (`schema.pending_data_levels`) is applied only while this process
    holds the ingest lock (`single_writer`; the process that already holds it, an ingest, applies it as it opens): the ingest process of an older version holds that lock for
    its whole life, so a store it is still writing to is never upgraded under it. An open that cannot get the lock waits up to <upgrade_wait> seconds (default `UPGRADE_WAIT_S`) for
    the holder to finish, then raises `UpgradeBlocked`; a store another process has upgraded in the meantime needs nothing and opens. With <upgrade> `defer` (a command that
    touches none of the rows the upgrade rewrites: the Send recorder, `status`, `search`) an open that cannot get the lock at once never waits and never fails: it applies the
    levels below the first data level and leaves the rest to the ingest (`apply_additive`), so a Send is not held up for the second an ingest of the older version needs to restart.

    The connection is in autocommit mode: a caller opens a transaction with `transaction(conn)`, so a half-done unit of work is never
    committed by accident. WAL lets a reader (a CLI, a diff job, later the API) read while the ingest writes.
    """
    db_path = Path(db_path)
    exists = db_path.exists()
    if not exists and (not create or readonly):   # a read-only open of a store that is not there is an error: it creates no file and changes no folder's mode
        raise FileNotFoundError(f"no store at {db_path}")
    if not exists:
        config.private_folder(db_path.parent)
        fd = os.open(db_path, os.O_WRONLY | os.O_CREAT, 0o600)  # owner-only from the first byte, whatever the umask
        os.close(fd)
    if readonly:   # a read-only open changes nothing, not even the file's mode (a dry run of `remask` on a 0400 copy left it 0600)
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, isolation_level=None, timeout=30, check_same_thread=False)
    else:
        os.chmod(db_path, 0o600)
        conn = sqlite3.connect(db_path, isolation_level=None, timeout=30, check_same_thread=False)  # one thread at a time: a process hands its connection over, never shares it
    try:
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA busy_timeout = 30000")
        if not readonly:
            conn.execute("PRAGMA journal_mode = WAL")
            conn.execute("PRAGMA synchronous = FULL")  # the store may hold the only copy of a session: a commit is on disk
            conn.execute("PRAGMA secure_delete = ON")  # `forget` removes the text from the file (it rebuilds the search index and vacuums)
            if schema.version_of(conn) == 0 and not conn.execute("SELECT name FROM sqlite_master WHERE name = 'meta'").fetchone():
                schema.create(conn)
                conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('created_at', ?)", (str(time.time()),))
            else:
                schema.migrate(conn)
                schema.ensure_fts_settings(conn)
            apply_additive(conn, db_path, UPGRADE_WAIT_S if upgrade_wait is None else upgrade_wait, defer=upgrade == "defer")
            for suffix in ("-wal", "-shm"):
                side = Path(str(db_path) + suffix)
                if side.exists():
                    os.chmod(side, 0o600)
        else:
            found = schema.version_of(conn)
            if found > schema.SCHEMA_VERSION:
                raise RuntimeError(f"the store is schema version {found}; this code knows {schema.SCHEMA_VERSION}")
    except BaseException:
        conn.close()   # a store that cannot be opened (newer than this code, a failed upgrade) leaves no connection behind
        raise
    return conn


def lock_path_of(db_path: Path) -> Path:
    """The ingest lock of the store at <db_path>: `config.Paths.lock`, beside the database."""
    return Path(db_path).parent / config.LOCK_NAME


def apply_additive(conn: sqlite3.Connection, db_path: Path, wait: float, *, sleep=time.sleep, clock=time.monotonic, defer: bool = False) -> list[int]:
    """`schema.ensure_additive`, with the ingest lock held when a level that rewrites stored rows is still to be applied (see `connect`). Returns the levels applied. With <defer>
    an open that cannot take the lock at once applies only the levels below the first such level (the levels apply in order, and the store records one number)."""
    if not schema.pending_data_levels(conn) or holds_ingest_lock(lock_path_of(db_path)):
        return schema.ensure_additive(conn)
    lock = lock_path_of(db_path)
    deadline = clock() + max(float(wait), 0.0)
    while True:
        try:
            with single_writer(lock):
                return schema.ensure_additive(conn)
        except LockHeld:
            pending = schema.pending_data_levels(conn)
            if not pending:   # the holder (an ingest of this version, opening) applied it while this open waited
                return schema.ensure_additive(conn)
            if defer:
                return schema.ensure_additive(conn, below=min(pending))
            if clock() >= deadline:
                raise UpgradeBlocked(
                    f"the store needs a data upgrade (levels {', '.join(str(n) for n in schema.pending_data_levels(conn))}) and {holder_of(lock)} holds {lock}: an ingest running older "
                    f"code keeps writing rows in the older form until it stops, and the upgrade cannot see them. Nothing was changed. Let the ingest restart on this code (it applies "
                    f"the upgrade as it opens), or stop it, and run this again.") from None
            sleep(0.2)


@contextlib.contextmanager
def transaction(conn: sqlite3.Connection):
    """One unit of work, all or nothing. A kill in the middle leaves the store as it was before the unit began."""
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield conn
    except BaseException:
        conn.execute("ROLLBACK")
        raise
    else:
        conn.execute("COMMIT")


@contextlib.contextmanager
def savepoint(conn: sqlite3.Connection, name: str):
    """A part of a unit of work that may fail without taking the rest with it: the capture sources run in one inside the file's transaction, so a
    bug in an optional source is counted and never leaves a log un-ingested. Call inside `transaction`."""
    conn.execute(f"SAVEPOINT {name}")
    try:
        yield conn
    except BaseException:
        conn.execute(f"ROLLBACK TO {name}")
        conn.execute(f"RELEASE {name}")
        raise
    else:
        conn.execute(f"RELEASE {name}")


_HELD: dict[str, int] = {}   # the lock files this process holds through `single_writer`, by real path (a second open of a file this process holds would be refused: flock is per descriptor)


def holds_ingest_lock(lock_path: Path) -> bool:
    """Whether this process holds the ingest lock at <lock_path> (it is inside `single_writer` for it)."""
    return _HELD.get(os.path.realpath(lock_path), 0) > 0


def holder_of(lock_path: Path) -> str:
    """Who holds the lock at <lock_path>, as far as the file says: `the ingest process <pid>`, or `another ingest process`."""
    try:
        text = Path(lock_path).read_text(encoding="utf-8").strip()
    except OSError:
        text = ""
    return f"the ingest process {text}" if text.isdigit() else "another ingest process"


@contextlib.contextmanager
def single_writer(lock_path: Path):
    """The ingest process holds this for its whole life: two ingests on one store would interleave cursors. Fails at once when held (`LockHeld`)."""
    config.private_folder(Path(lock_path).parent)
    fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
    key = os.path.realpath(lock_path)
    held = False
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise LockHeld(f"another ingest holds {lock_path}") from None
        held = True
        _HELD[key] = _HELD.get(key, 0) + 1
        os.ftruncate(fd, 0)
        os.write(fd, f"{os.getpid()}\n".encode())
        yield
    finally:
        if held:
            _HELD[key] -= 1
            try:
                os.ftruncate(fd, 0)   # the file names its holder only while there is one: the live restart loop waits for the process named in it, and a brief take (an upgrade applied by a CLI) must not keep it waiting
            except OSError:
                pass
        os.close(fd)  # closing the descriptor releases the lock


def wal_bytes(conn: sqlite3.Connection) -> int | None:
    """The size of the write-ahead log file of <conn>'s main database (None when it has no file or the size cannot be read)."""
    for row in conn.execute("PRAGMA database_list"):
        if row[1] == "main" and row[2]:
            try:
                return os.stat(str(row[2]) + "-wal").st_size
            except FileNotFoundError:
                return 0
            except OSError:
                return None
    return None


def checkpoint(conn: sqlite3.Connection, *, tries: int = 3, wait_ms: int = 2000, pause: float = 0.25, sleep=time.sleep) -> dict:
    """`PRAGMA wal_checkpoint(TRUNCATE)`, with its answer read: the checkpoint reports `busy` when a reader still holds an older snapshot of the file, and then the
    write-ahead log keeps the pages (text that was overwritten or deleted stays readable in it). Each try waits up to <wait_ms> for the reader to finish; up to <tries>
    tries, <pause> seconds apart. Returns `complete`, the last answer (`busy`, `wal_frames`, `checkpointed_frames`), `wal_bytes` after it and `tries` made. Never raises
    for a busy file."""
    result: dict = {"complete": False, "busy": 1, "wal_frames": None, "checkpointed_frames": None, "tries": 0}
    previous = conn.execute("PRAGMA busy_timeout").fetchone()[0]
    conn.execute(f"PRAGMA busy_timeout = {max(int(wait_ms), 0)}")
    try:
        for attempt in range(1, max(int(tries), 1) + 1):
            result["tries"] = attempt
            try:
                busy, frames, done = conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
            except sqlite3.OperationalError:   # locked by a writer or a reader: the same answer as busy
                busy, frames, done = 1, None, None
            result.update(busy=int(busy), wal_frames=frames, checkpointed_frames=done)
            if not busy:
                result["complete"] = True
                break
            if attempt < tries:
                sleep(pause)
    finally:
        conn.execute(f"PRAGMA busy_timeout = {int(previous)}")
    result["wal_bytes"] = wal_bytes(conn)
    return result


def bump(conn: sqlite3.Connection, name: str, key: str, by: int = 1, now: float | None = None) -> None:
    """Add to a counter (skip and unknown-record counters). Call inside the transaction that did the thing counted."""
    conn.execute(
        "INSERT INTO counters(name, key, count, updated_at) VALUES (?, ?, ?, ?) "
        "ON CONFLICT(name, key) DO UPDATE SET count = count + excluded.count, updated_at = excluded.updated_at",
        (name, key, by, now if now is not None else time.time()),
    )


def bump_meta(conn: sqlite3.Connection, key: str) -> None:
    """Count one change in a `meta` row (the first change makes it 1): a reader that cannot afford to look at a table's rows looks at this one row instead, as the Node API's stream
    does for the open asks. Call inside the transaction that made the change, so a reader that sees the new number sees the change."""
    conn.execute("INSERT INTO meta(key, value) VALUES (?, '1') ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + 1", (key,))


def file_event(conn: sqlite3.Connection, kind: str, source_id: int | None, detail: dict | None = None, now: float | None = None) -> None:
    import json

    conn.execute(
        "INSERT INTO file_events(at, source_id, kind, detail) VALUES (?, ?, ?, ?)",
        (now if now is not None else time.time(), source_id, kind, json.dumps(detail or {}, sort_keys=True)),
    )
    bump(conn, "file_event", kind, now=now)
