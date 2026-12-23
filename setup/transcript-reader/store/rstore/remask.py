"""`reader_store.py remask`: the current masking rules applied again to what a store already holds.

The masking rules change (the review of the capture work added quoted values inside JSON text, token shapes and plain words after a secret name), and text
stored under the old rules stays as it was. This command reads each stored text once more and masks it with the rules of this checkout:

  tool_io          `args` and `result` (each parsed as JSON when it is one whole JSON object or array, so a quoted secret inside a string is found and a list under a
                   credential field is masked whole)
  hook_events      `payload` (prompt, final message); with `slim_hooks` the payload of a tool event (PreToolUse, PostToolUse, PostToolUseFailure, PermissionRequest) loses
                   a field only when `tool_io` holds everything the field says, under the same session and call id: `tool_input` when a matching row's `args` equal it,
                   `tool_response` (a failure's error text too) when a matching row's `result` equals it (both masked with the current rules first, then compared as written:
                   two JSON texts are equal when they have the same keys and values, so key order and spacing do not matter, but a number is compared as the text the document
                   gave, so `0.123456789012345671` and `0.123456789012345679` are two numbers and `1`, `1.0` and `1e0` are three, a number is not a boolean, and an object that
                   names a key twice keeps every one of its values), and the field's own length and cut mark (`tool_input_len`, `tool_input_cut`, ...) are the matching row's
                   (`args_len`, `args_cut`, ...): a field that states a length the row does not, or a cut the row does not share, is ambiguous and stays whole (`kept_differs_length`).
                   A field is also removed when the credential-path rule hid the call (the store keeps nothing of such a call, so a hook copy of it is removed, counted apart as
                   `dropped_hidden`). A field with no such copy (no row for the call, a row without that text, or a row whose text is not the same: the hook's `tool_response`
                   is often the tool's structured answer and `tool_io` holds only its text) is masked and kept, and the preview counts each case (`slim`: `kept_no_call`,
                   `kept_no_args`, `kept_no_result`, `kept_differs`, `kept_differs_length`, each with `_args` and `_result` where it applies)
  hook_events      also the text columns the hook copied from what it was handed (`tool_name`, `cwd`, `permission_mode`, `effort`, `source`, `memory_type`, `load_reason`); the
                   ids and `file_path` are how the row joins the log and are not changed
  telemetry_events `attrs` (a JSON string such as `tool_parameters` is parsed and masked as a value), `resource`, the text columns copied from attributes (`source`,
                   `session_id`, `model`, `tool_name`, `decision`, the ids; a JSON text in one is read as values) and `event_name` (text that is not an event name, a free-form
                   log body, becomes `log` and its masked text moves to the attribute `log.body`; the row's key does not change, so a replay of the same line is still this row)
  instruction_items `scope` (the memory type the first hook copied as it was handed) and `meta` (a rule file's globs, why it loaded, the file that included it) of the rows the hook
                   wrote (basis `hook`; the scope and metadata of the other bases are structure the reader built)
  counters         the keys of `telemetry_dropped` (the label of a dropped event is one of the harness's noise names or `sse_event:<kind>`; any other key's count moves to `other`)
  outcome_events   `text` and `detail`
  outcome_tasks    `status_text`: the task's latest status line, a second copy of what `outcome_events` holds
  blobs            `text` (instruction files and prompt blocks; emails stay)

The spool files (`hook-spool/`, `otel-spool/`) are not touched. A first version rewrote the closed days' files and then moved the reader's cursor in a second step; a
daemon tick between the two saw a new inode, read the file from byte 0 and stored every line a second time (the keys no longer hash the payload, so the old
rows did not match). The daemon deletes a closed day's file once it has read it all and an hour has passed (`capture.sweep_spools`, run by the hourly purge), so the
text in those files leaves the disk within about an hour of the daemon's restart on this code; rewriting them is not needed and was the only racy step.

It only ever masks more: masked text is not changed again (the rules are idempotent), a number is not touched, and a text that was cut keeps its cut. It cannot
restore: a token count that the old rules replaced with `[masked:secret]` is gone (the typed columns of `telemetry_events` still hold the four main counts).

Rows are changed in batches of 200 inside one write transaction each (read and write under the same lock, so a row the daemon is writing is not overwritten with a
stale copy). `dry_run` reads everything and writes nothing: it reports what would change. Nothing here deletes a row. At the end a write run checkpoints the WAL and
reads the answer (`db.checkpoint`), so the old text leaves the file (`secure_delete` is on) only when the report says `disk_cleanup: complete`; a reader that holds an
older snapshot makes it `pending` (the rows are committed, the old text can still be in the write-ahead log and in the file's own pages, and the command exits 3: run it again once the
reader is done). Only the rows this command changes are cleaned: a value it masked can still stand in clear in other rows that never held the name that made it a secret (a step in `tool_calls`, a turn's input).
The nightly snapshots already staged still hold the old text, as they do after a `forget`.
"""

from __future__ import annotations

import contextlib
import json
import time

from . import capture, db, hooks, mask, telemetry, upgrade
from .backing import SLIM_FIELDS, canonical as _canonical, mask_value, retained as _retained, same_content as _same_content, states_the_same as _states_the_same  # noqa: F401

BATCH = 200
TOOL_EVENTS = ("PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest")
TABLES = ("tool_io", "hook_events", "telemetry_events", "outcome_events", "outcome_tasks", "blobs", "instruction_items", "counters")


def _merge(old_json: str | None, counts: dict) -> str:
    merged = json.loads(old_json or "{}")
    for kind, number in counts.items():
        merged[kind] = merged.get(kind, 0) + number
    return json.dumps(merged, separators=(",", ":"), sort_keys=True)


def _json_object(text: str | None):
    try:
        value = json.loads(text or "{}")
    except ValueError:
        return None
    return value if isinstance(value, dict) else None


# ------------------------------------------------------------------------------------------------------------------------------------ rows

def row_tool_io(row, slim: bool, conn=None, stats=None):
    """(changes as column -> value, counts) for one tool_io row."""
    changes: dict = {}
    counts: dict = {}
    for column, how in (("args", "jsonish"), ("result", "result")):
        new, found = mask_value(row[column], how=how)
        if found and new != row[column]:   # a text that only reads differently (JSON written compactly) is not a change: nothing was masked
            changes[column] = new
            for kind, number in found.items():
                counts[kind] = counts.get(kind, 0) + number
    return changes, counts


def row_hook(row, slim: bool, conn=None, stats=None):
    """The text columns and the payload masked. With <slim>, the payload of a tool event loses the fields whose content `tool_io` holds under the same session and call
    (`_retained`); a field with no such copy (no row for the call, a row without that text, a different text) is masked and kept, and counted in the table's `slim` report."""
    changes, counts = _columns(row, hooks.DISPLAY_COLUMNS)
    payload_changes, found = _row_hook_payload(row, slim, conn, stats)
    changes.update(payload_changes)
    for kind, number in found.items():
        counts[kind] = counts.get(kind, 0) + number
    return changes, counts


def _columns(row, columns, cap=None) -> tuple[dict, dict]:
    """(the typed text columns of <row> that masking changes, as column -> new text; the counts). A column changes only when masking found something in it."""
    changes: dict = {}
    counts: dict = {}
    for column in columns:
        value = row[column]
        if isinstance(value, str) and value:
            found: dict = {}
            new = capture.clean_value(value, found, cap)
            if found and new != value:
                changes[column] = new
                for kind, number in found.items():
                    counts[kind] = counts.get(kind, 0) + number
    return changes, counts


def _row_hook_payload(row, slim: bool, conn=None, stats=None):
    payload = _json_object(row["payload"])
    if payload is None:
        return {}, {}
    if slim and row["event"] in TOOL_EVENTS and payload:
        report = stats.setdefault("slim", {"fields_dropped": 0, "dropped_same": 0, "dropped_hidden": 0, "rows_emptied": 0, "rows_kept": 0, "kept_no_call": 0, "kept_no_args": 0,
                                           "kept_no_result": 0, "kept_differs": 0, "kept_differs_args": 0, "kept_differs_result": 0, "kept_differs_length": 0,
                                           "kept_differs_length_args": 0, "kept_differs_length_result": 0}) if stats is not None else {}
        kept = dict(payload)
        for column, keys in SLIM_FIELDS.values():
            if not any(key in kept for key in keys):
                continue
            value = kept.get(keys[0])
            missing, _ = _retained(conn, row, column, value if isinstance(value, str) else (mask.dumps(value) if value is not None else None), payload, keys)
            if missing in (None, "hidden"):
                for key in keys:
                    kept.pop(key, None)
                report["fields_dropped"] = report.get("fields_dropped", 0) + 1
                name = "dropped_hidden" if missing == "hidden" else "dropped_same"
                report[name] = report.get(name, 0) + 1
            else:
                report["kept_" + missing] = report.get("kept_" + missing, 0) + 1
                if missing in ("differs", "differs_length"):
                    report[f"kept_{missing}_{column}"] = report.get(f"kept_{missing}_{column}", 0) + 1
        if kept:
            report["rows_kept"] = report.get("rows_kept", 0) + 1
        else:
            report["rows_emptied"] = report.get("rows_emptied", 0) + 1
        masked, found = mask.mask_json(kept)
        return ({"payload": capture_dumps(masked)} if masked != payload else {}), found
    masked, found = mask.mask_json(payload)
    return ({"payload": capture_dumps(masked)} if masked != payload else {}), found


def capture_dumps(value) -> str:
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


# The typed text columns of `telemetry_events` that are copies of an attribute or of a resource value: the receiver masks all of them now (`telemetry.TEXT_COLUMNS`), and an
# older one did not.
TELEMETRY_TEXT_COLUMNS = telemetry.TEXT_COLUMNS


def row_telemetry(row, slim: bool, conn=None, stats=None):
    """The attributes, the resource, the typed text columns copied from attributes, and the event name (text that is not a name becomes `log`, with the masked text kept
    in the attribute `log.body`)."""
    changes: dict = {}
    counts: dict = {}

    def count(found: dict) -> None:
        for kind, number in found.items():
            counts[kind] = counts.get(kind, 0) + number

    attrs = _json_object(row["attrs"])
    work = dict(attrs) if attrs is not None else None
    name = row["event_name"]
    if not telemetry.is_event_name(name):
        changes["event_name"] = telemetry.FREE_FORM
        if work is not None and name:
            work.setdefault("log.body", name)
    if work is not None:
        masked, found = mask.mask_attrs(work)
        count(found)
        # `mask_attrs` writes a `tool_parameters` string back sorted and compact, so `masked != attrs` is true for a string that only reads differently: a change is
        # a text that masking found something in (the other row functions count the same way), or the text a name left
        if (found and masked != attrs) or "event_name" in changes and work != attrs:
            changes["attrs"] = capture_dumps(masked)
    column_changes, column_counts = _columns(row, TELEMETRY_TEXT_COLUMNS, telemetry.COLUMN_CAP)
    changes.update(column_changes)
    count(column_counts)
    resource = _json_object(row["resource"])
    if resource:
        masked, found = mask.mask_attrs(resource)
        if found and masked != resource:
            changes["resource"] = capture_dumps(masked)
            count(found)
    return changes, counts


def row_outcome(row, slim: bool, conn=None, stats=None):
    changes: dict = {}
    counts: dict = {}
    text, found = mask_value(row["text"])
    if found and text != row["text"]:
        changes["text"] = text
        counts.update(found)
    detail = _json_object(row["detail"])
    if detail:
        masked, found = mask.mask_json(detail)
        if masked != detail:
            changes["detail"] = capture_dumps(masked)
            for kind, number in found.items():
                counts[kind] = counts.get(kind, 0) + number
    return changes, counts


def row_task(row, slim: bool, conn=None, stats=None):
    """The task's latest status line, kept a second time in `outcome_tasks.status_text` (the poll also keeps every line in `outcome_events`)."""
    text, found = mask_value(row["status_text"])
    return ({"status_text": text} if found and text != row["status_text"] else {}), found


def row_blob(row, slim: bool, conn=None, stats=None):
    if not row["text"]:
        return {}, {}
    text, found = mask.mask_text(row["text"], emails=False, containers=row["kind"] != "tool_definition")
    return ({"text": text} if found and text != row["text"] else {}), found


def row_instruction_item(row, slim: bool, conn=None, stats=None):
    """The scope and the metadata of an instruction item the HOOK wrote. The first hook version copied the event's memory type into `scope` as it was handed, and stored the globs
    (a rule file's, and the file that included it, and why it loaded) as the line had them, unmasked, beside the masked copy in the event row. The other bases' scope is a kind
    the reader derived (User, Project ...) and their metadata is structure the reader built from the log (a count, the digests of a skill listing keyed by skill name: a skill called
    `token-review` is a name, not a credential): both are left as they are."""
    if row["basis"] != "hook":
        return {}, {}
    changes, counts = _columns(row, ("scope",))
    meta = _json_object(row["meta"])
    if meta:
        masked, found = mask.mask_json(meta)
        if found and masked != meta:
            changes["meta"] = capture_dumps(masked)
            for kind, number in found.items():
                counts[kind] = counts.get(kind, 0) + number
    return changes, counts


# table, key column, columns read, the function, the column that counts what was masked (None: no count column)
PLAN = {
    "tool_io": ("io_id", "args, result, masked", row_tool_io, "masked"),
    "hook_events": ("hook_id", "event, session_id, tool_use_id, payload, masked, " + ", ".join(hooks.DISPLAY_COLUMNS), row_hook, "masked"),
    "telemetry_events": ("event_id", "event_name, " + ", ".join(TELEMETRY_TEXT_COLUMNS) + ", resource, attrs, masked", row_telemetry, "masked"),
    "outcome_events": ("event_id", "text, detail", row_outcome, None),
    "outcome_tasks": ("rowid", "status_text", row_task, None),
    "blobs": ("hash", "kind, text", row_blob, None),
    "instruction_items": ("item_id", "basis, scope, meta", row_instruction_item, None),
}


@contextlib.contextmanager
def batch(conn, dry_run: bool):
    """One batch of rows under one transaction: the write lock for a write run (read and write under the same lock), a plain read for a dry run."""
    if not dry_run:
        with db.transaction(conn):
            yield
        return
    conn.execute("BEGIN")
    try:
        yield
    finally:
        conn.execute("ROLLBACK")


def remask_counters(conn, *, dry_run: bool) -> dict:
    """The `telemetry_dropped` counters: a key that is not one of the harness's noise names or `sse_event:<kind>` (an older receiver counted `sse_event:` plus any text an
    attribute held) moves its count to `other`, and the key goes. The numbers stay."""
    stats = {"rows": 0, "changed": 0, "masked": {}}
    with batch(conn, dry_run):
        rows = conn.execute("SELECT key, count FROM counters WHERE name = 'telemetry_dropped'").fetchall()
        moved = 0
        for row in rows:
            stats["rows"] += 1
            label = telemetry.clean_drop_label(row["key"])
            if label == row["key"]:
                continue
            stats["changed"] += 1
            moved += row["count"]
            if not dry_run:
                conn.execute("DELETE FROM counters WHERE name = 'telemetry_dropped' AND key = ?", (row["key"],))
                db.bump(conn, "telemetry_dropped", label, row["count"])
        if moved:
            stats["masked"]["label"] = stats["changed"]
    return stats


def remask_table(conn, table: str, *, slim: bool, dry_run: bool, migration_pending: bool = False, skip_ids=None) -> dict:
    """<migration_pending> (a preview of a store that still lacks a data level): a telemetry row whose only change is its `session_id` is not counted as changed. The first writable
    open of the store rewrites that column (level 8, `upgrade.digest_rows`), so the write run finds nothing in it: such rows are counted apart, `migration_rewrites`, and the preview's
    `changed` is the number the write run reports. <skip_ids> (a preview): the rows the repair of the late rows would remove before the write masks anything (`upgrade.repair_late_rows`):
    they are not read, as the write run does not find them."""
    if table == "counters":
        return remask_counters(conn, dry_run=dry_run)
    key, columns, function, count_column = PLAN[table]
    stats = {"rows": 0, "changed": 0, "masked": {}}
    last = -1 if table != "blobs" else ""
    while True:
        with batch(conn, dry_run):
            rows = conn.execute(f"SELECT {key} AS k, {columns} FROM {table} WHERE {key} > ? ORDER BY {key} LIMIT ?", (last, BATCH)).fetchall()
            for row in rows:
                if skip_ids and row["k"] in skip_ids:
                    continue
                stats["rows"] += 1
                changes, found = function(row, slim, conn, stats)
                if not changes:
                    continue
                if migration_pending and table == "telemetry_events" and set(changes) == {"session_id"}:
                    stats["migration_rewrites"] = stats.get("migration_rewrites", 0) + 1
                    continue
                stats["changed"] += 1
                for kind, number in found.items():
                    stats["masked"][kind] = stats["masked"].get(kind, 0) + number
                if dry_run:
                    continue
                sets = dict(changes)
                if count_column and found:
                    sets[count_column] = _merge(row[count_column], found)
                if table == "blobs" and found:
                    sets["masked"] = 1
                names = ", ".join(f"{name} = ?" for name in sets)
                conn.execute(f"UPDATE {table} SET {names} WHERE {key} = ?", (*sets.values(), row["k"]))
        if not rows:
            return stats
        last = rows[-1]["k"]


# -------------------------------------------------------------------------------------------------------------------------------------- run

def run(conn, where, *, tables=TABLES, slim_hooks: bool = False, dry_run: bool = True, now: float | None = None, checkpoint_tries: int = 3,
        checkpoint_wait_ms: int = 2000, migration: dict | None = None) -> dict:
    """Apply the current masking to <tables>; a dry run (the default) writes nothing and says what would change. <where> is kept for the callers' sake: the spool
    files are not touched (see the module docstring).
    A write run reports two separate things. The row changes are committed batch by batch, and `rows_changed` says how many. The disk cleanup is the WAL checkpoint
    that moves the new pages into the file and truncates the log, so the old text is gone from the files: `disk_cleanup` is `complete` or `pending` (a reader holds an older
    snapshot, so the write-ahead log still holds the old text), with the checkpoint's own answer under `checkpoint`. A run that changes no rows still retries the checkpoint,
    so running the command again once the reader has finished completes a pending cleanup.
    A store that has not had its data upgrade yet (`upgrade.preview`) is upgraded by the first writable open, before any row here is read: a dry run reports what that open will
    do under `migration` (`pending: true`) and leaves the rows it will rewrite out of `changed`; a write run reports what the upgrade's own transactions recorded (`upgrade.applied`,
    given as <migration>: a row an older writer stored between the count and the open is in those figures and not in the count), so the two runs reconcile: the dry run's `changed`
    is the write run's `rows_changed`, and `migration` is the rest. `late_rows_repaired` and `late_rows` say the same of the rows an older writer stored after the upgrade (`upgrade.
    repair_late_rows`): the digests given, and per table the rows re-keyed, kept apart and removed, predicted by a dry run and done by a write run."""
    now = time.time() if now is None else now
    report: dict = {"dry_run": dry_run, "slim_hooks": slim_hooks, "tables": {}}
    pending = upgrade.preview(conn) if dry_run else {}
    if pending:
        report["migration"] = {"pending": True, **pending}
    elif migration:
        report["migration"] = {"applied": True, **migration}
    skip: dict = {}
    if dry_run:   # what the repair of the rows an older writer stored since the upgrade would do (a store that has not had its levels has none: `migration` says what the open will do)
        late = upgrade.repair_late_rows(conn, dry_run=True)
        skip = late.pop("removed_ids", {})
    else:
        with db.transaction(conn):   # rows the deployed writer stored after the upgrade first: the masking below then reads them as it reads any row
            late = upgrade.repair_late_rows(conn)
    report["late_rows_repaired"] = late["repaired"]
    if late.get("late_rows"):
        report["late_rows"] = late["late_rows"]   # per table: re-keyed, kept apart, removed (a late copy proved to be a row that is there, a row of a forgotten session)
    for table in tables:
        if table not in PLAN and table != "counters":
            raise ValueError(f"unknown table {table!r}: one of {', '.join(TABLES)}")
        if conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)).fetchone():
            report["tables"][table] = remask_table(conn, table, slim=slim_hooks, dry_run=dry_run, migration_pending=bool(pending), skip_ids=skip.get(table))
    if not dry_run:
        changed = sum(t["changed"] for t in report["tables"].values())
        with db.transaction(conn):
            db.bump(conn, "capture", "remask_rows", changed, now=now)
        report["rows_changed"] = changed
        report["checkpoint"] = db.checkpoint(conn, tries=checkpoint_tries, wait_ms=checkpoint_wait_ms)
        report["disk_cleanup"] = "complete" if report["checkpoint"]["complete"] else "pending"
    return report
