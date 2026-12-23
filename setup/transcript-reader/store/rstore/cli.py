"""The command line of the store. `python3 setup/transcript-reader/store/reader_store.py <command>`; `--help` lists them.

Everything reads or writes only the store's own folder (CONN_READER_STORE_DIR, default ~/.config/conn-transcript-reader/store). Nothing
here touches the live reader's out/ folder, its port 8768, or any pane. Commands that would change the machine outside the store
(`launchd`, `key-command`) print and never run.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

from . import capture_install, remask, schema, telemetry, upgrade
from .backoff import StartBackoff
from . import asks, asks_parity, backup, config, coverage, daemon, db, disagree, forget as forget_mod, herdr, identity, ingest, known_answers, instructions, launchd, marks as marks_mod, outcomes, parity, retention, toolio, rusage, scorecard, search as search_mod, sendrec

STORE = Path(__file__).resolve().parent.parent
REQUIRED_LAB = ("test_a_killed_ingest_leaves_no_duplicate_or_missing_events", "test_deleted_log_leaves_the_session_marked_log_gone", "test_truncation_starts_a_new_generation_and_keeps_the_old_rows",
                "test_forget_removes_a_session_everywhere_and_it_is_never_taken_again", "test_clear_relinks_within_two_seconds")


def home_dir() -> Path:
    return Path(os.environ.get("CONN_READER_STORE_HOME") or Path.home())


CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")


def plain(text: str) -> str:
    """Stored text as it may go to a terminal: a log can hold escape sequences that drive one (another machine's log is not trusted, `machines.py`)."""
    return CONTROL.sub(" ", text)


def say(value) -> None:
    print(json.dumps(value, indent=2, sort_keys=True, default=str) if not isinstance(value, str) else value)


class Ctx:
    def __init__(self):
        self.where = config.paths()
        self._settings = None
        self._conn = None

    @property
    def settings(self):
        """The settings file, read when a command first asks. A value that is not allowed then fails inside the command: `main` says so in one line, and `run --wait` backs off."""
        if self._settings is None:
            self._settings = config.load_settings(self.where)
        return self._settings

    @property
    def conn(self):
        """The store, opened for a command that touches none of the rows a data upgrade rewrites: it never waits for the ingest lock and never fails for it (`db.connect`, `defer`).
        A command that holds the ingest lock applies the upgrade as it opens; `remask --go` uses `upgraded`."""
        if self._conn is None:
            self._conn = db.connect(self.where.db, upgrade="defer")
        return self._conn

    def close(self) -> None:
        """Close the connection this command opened, if it opened one."""
        if self._conn is not None:
            self._conn.close()
            self._conn = None

    @property
    def upgraded(self):
        """The store with every level applied: waits for the ingest lock when a data upgrade is pending and fails (`db.UpgradeBlocked`) while an ingest of an older version holds it."""
        if self._conn is None:
            self._conn = db.connect(self.where.db)
        return self._conn


# ----------------------------------------------------------------------------------------------------------------- commands

def cmd_init(ctx, args):
    ctx.conn
    if not ctx.where.settings.exists():
        config.save_settings(ctx.where, ctx.settings)
    say({"store": str(ctx.where.db), "settings": str(ctx.where.settings), "schema_version": 1})


def cmd_scan(ctx, args):
    with db.single_writer(ctx.where.lock):
        ing = ingest.Ingester(ctx.conn, ctx.settings, home_dir())
        with rusage.meter(ctx.conn, "ingest", "scan") as use:
            result = ing.scan()
        ing.heartbeat(result, status="stopped")
    say({"files": result.files, "changed": result.changed, "new": result.new, "replaced": result.replaced, "gone": result.gone, "skipped": result.skipped,
         "errors": len(result.errors), "cpu_s": round(use["user_s"] + use["sys_s"], 2), "wall_s": round(use["wall_s"], 2), "peak_rss_mb": round(use["maxrss_kb"] / 1024)})


def run_supervised(where, make_daemon, *, sleep=time.sleep, clock=time.time, say_line=lambda line: print(line, file=sys.stderr, flush=True)) -> int:
    """`run --wait`, what the LaunchAgent runs. It waits for the ingest lock instead of exiting when another ingest holds it (a hand-started one, the organizer's restore,
    the old daemon still finishing after a landing): an exit would make launchd start this again every 10 s for ever. And it backs off after starts that fail at once
    (`StartBackoff`), so a start that cannot work costs a try every 5 minutes at most, not one every 10 seconds."""
    backoff = StartBackoff(where.logs / "run-backoff.json", clock)
    wait = backoff.delay()
    if wait > 0:
        say_line(f"the last start failed at once: waiting {wait:.0f} s before trying again")
        sleep(wait)
    announced = False
    while True:
        try:
            with db.single_writer(where.lock):
                started, failed = clock(), True
                try:
                    code = make_daemon().run()
                    failed = False
                    return code
                finally:
                    backoff.ended(clock() - started, failed)
        except db.LockHeld:
            if not announced:
                say_line(f"another ingest holds {where.lock}: waiting for it")
                announced = True
            sleep(2.0)


def cmd_run(ctx, args):
    make = lambda: daemon.Daemon(ctx.where, ctx.settings, home_dir(), off_loop=True)
    if args.wait:
        return run_supervised(ctx.where, make)
    with db.single_writer(ctx.where.lock):
        return make().run()


def identity_read_of(heartbeat, now: float) -> dict:
    """What the heartbeat says about Herdr: `identity_read_age_s`, how long since a read of Herdr last got an answer (None: not yet in this run), and
    `herdr_read_busy_s`, how long the read that is running has been going (None: none is). The heartbeat says "ok, lag 0" for a daemon whose ingest is fine and
    whose pane identity stopped moving (the stall of 9 to 10 Nov); these two show it."""
    try:
        detail = json.loads(heartbeat["detail"] or "{}")
    except (TypeError, ValueError):
        detail = {}
    read_at = detail.get("identity_read_at")
    return {"identity_read_age_s": round(now - read_at, 1) if isinstance(read_at, (int, float)) else None, "herdr_read_busy_s": detail.get("herdr_read_busy_s")}


def cmd_status(ctx, args):
    conn = ctx.conn
    heartbeat = conn.execute("SELECT * FROM ingest_heartbeat").fetchone()
    now = time.time()
    counts = {t: conn.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in ("sessions", "turns", "events", "sources", "panes", "facts", "bindings", "identity_events", "links")}
    for table in ("outcome_tasks", "session_outcomes", "instruction_items", "blobs", "request_configs", "telemetry_events", "tool_io", "hook_events"):  # the capture options
        if conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (table,)).fetchone():
            counts[table] = conn.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]
    say({"store": str(ctx.where.db), "bytes": ctx.where.db.stat().st_size, "schema_version": conn.execute("PRAGMA user_version").fetchone()[0],
         "additive_level": schema.additive_level(conn),
         "heartbeat": ({"at": heartbeat["at"], "age_s": round(now - heartbeat["at"], 1), "status": heartbeat["status"], "pid": heartbeat["pid"], "lag_s": heartbeat["lag_s"],
                        **identity_read_of(heartbeat, now)} if heartbeat else None),
         "counts": counts,
         "sessions_by_harness": {r[0]: r[1] for r in conn.execute("SELECT harness, COUNT(*) FROM sessions GROUP BY harness")},
         "sessions_log_gone": conn.execute("SELECT COUNT(*) FROM sessions WHERE log_state = 'gone'").fetchone()[0],
         "counters": {f"{r['name']}/{r['key']}": r["count"] for r in conn.execute("SELECT * FROM counters ORDER BY name, key")},
         "live_bindings": conn.execute("SELECT COUNT(*) FROM bindings WHERE valid_to IS NULL").fetchone()[0],
         "backups": [dict(r) for r in conn.execute("SELECT snapshot, bytes, uploaded_at FROM backups ORDER BY at DESC LIMIT 3")]})


def cmd_search(ctx, args):
    for hit in search_mod.search(ctx.conn, " ".join(args.query), args.limit, scope=args.scope):
        when = time.strftime("%Y-%m-%d", time.gmtime(hit["last_at"])) if hit["last_at"] else "-"
        head = f"{hit['session_id']}  {hit['machine']:<6} {hit['harness']:<7} {hit['scope']:<13} {when}  {Path(hit['cwd'] or '').name or '-'}  {hit['title'] or ''}"
        print(f"{plain(head).replace(chr(10), ' ')}\n    {plain(hit['snippet'])}")


def cmd_forget(ctx, args):
    """Remove a session everywhere, or (`--finish`) only retry the disk cleanup of an earlier forget. Exit 3 when the rows are gone but the old text is still in the
    write-ahead log or the file because a reader holds an older snapshot: nothing needs undoing, run `forget --finish` once that reader is done.
    The two modes are exclusive and both work on a store that is there: the arguments and the store's existence are checked before anything is opened or created (a
    cleanup-only run in an empty folder reported `complete`, made a 446,464-byte database and changed the folder's mode; `forget SESSION --finish` reported `complete` and
    forgot nothing)."""
    if args.finish and args.session:
        raise ValueError("forget takes a session id or --finish, not both: --finish only retries the disk cleanup of an earlier forget and forgets nothing (nothing was changed)")
    if not args.finish and not args.session:
        raise ValueError("forget needs a session id (or --finish)")
    if not ctx.where.db.exists():
        raise ValueError(f"no store at {ctx.where.db}: there is nothing to forget or to clean up (nothing was created)")
    with db.single_writer(ctx.where.lock):
        if args.finish:
            report = forget_mod.finish_cleanup(ctx.conn, tries=args.checkpoint_tries, wait_ms=args.checkpoint_wait_ms)
        else:
            report = forget_mod.forget(ctx.conn, args.session, note=args.note, checkpoint_tries=args.checkpoint_tries, checkpoint_wait_ms=args.checkpoint_wait_ms)
            if ctx.where.open_asks.exists():   # the daemon is stopped while a forget runs (it holds the ingest lock): the feed file Conn reads is written again from the rows that are left, so no line of the forgotten session stays in it
                asks.FeedWriter(ctx.where.open_asks).tick(ctx.conn, time.time())
    say(report)
    if report.get("older_snapshots"):
        print("\nThese earlier snapshots were taken before the session was forgotten and may still hold it. Move them aside (never rm):", file=sys.stderr)
        for name in report["older_snapshots"]:
            print(f"  {ctx.where.staging / name}", file=sys.stderr)
    if report["disk_cleanup"] == "pending":
        cp = report["checkpoint"]
        print(f"The rows are removed and committed. Disk cleanup is PENDING: a reader still holds an older snapshot of the store, so the old text can still be in the write-ahead log "
              f"({cp['wal_bytes']} bytes) and in the database file's own pages (checkpoint busy after {cp['tries']} tries, vacuum {'done' if report['vacuumed'] else 'not done'}). Nothing needs undoing: "
              f"run `forget --finish` again once that reader has finished (it changes no row). Exit code 3.", file=sys.stderr)
        return 3
    return 0


def cmd_parity(ctx, args):
    run = parity.run(ctx.conn, trigger=args.trigger, session_ids=args.session or None, limit=args.limit)
    row = ctx.conn.execute("SELECT * FROM parity_runs WHERE run_id = ?", (run,)).fetchone()
    say({k: row[k] for k in row.keys()})
    for m in ctx.conn.execute("SELECT * FROM parity_mismatches WHERE run_id = ? LIMIT 20", (run,)):
        print(f"  {m['session_id'][:8]} {m['turn_uid']} {m['field']}: store={m['store_value'][:80]!r} builder={m['builder_value'][:80]!r}")
    return 1 if row["unexplained"] else 0


def cmd_parity_report(ctx, args):
    for r in ctx.conn.execute("SELECT * FROM parity_runs ORDER BY at DESC LIMIT ?", (args.limit,)):
        print(f"{time.strftime('%Y-%m-%d %H:%M', time.gmtime(r['at']))}Z {r['trigger']:<8} sessions={r['sessions']} turns={r['turns']} mismatches={r['mismatches']} unexplained={r['unexplained']} skipped={r['skipped']} cpu={r['cpu_s']:.1f}s")


def cmd_asks(ctx, args):
    """Open asks (S2b): derive, show the feed, and the parity job against the reader's glance feed. Derived rows are written, so it needs the store at level 12 or more."""
    conn = ctx.upgraded
    asks.configure(typed=ctx.settings.typed_asks, prose_off=ctx.settings.typed_prose_off if ctx.settings.typed_prose_off else None, main_home=ctx.settings.typed_main_home)   # the daemon's own typed settings, so a hand run derives what the daemon does
    if args.action == "refresh":
        if args.session:
            result = asks.refresh(conn, args.session, force=args.force)
        else:
            sweeper = asks.Sweeper(conn, args.days or ctx.settings.asks_window_days)
            while not sweeper.done:
                sweeper.step(30.0)
            result = {"conversations": sweeper.total, "derived": sweeper.derived}
        say(result)
    elif args.action == "show":
        for row in conn.execute("SELECT conv_id, open_asks, ask_at, ask_lines, ask_tags FROM ask_state WHERE open_asks > 0 ORDER BY ask_at DESC LIMIT ?", (args.limit,)):
            print(f"{row['conv_id'][:8]} open={row['open_asks']} {asks.iso(row['ask_at'])} {' | '.join(json.loads(row['ask_lines']))[:100]}")
    elif args.action == "feed":
        say(asks.build_feed(conn, time.time()))
    elif args.action == "parity":
        glance = Path(args.glance or ctx.settings.glance_file or "").expanduser() if (args.glance or ctx.settings.glance_file) else None
        if glance is None:
            raise ValueError("no glance feed named: --glance PATH, or settings glance_file")
        run = asks_parity.run(conn, glance, trigger=args.trigger)
        if run is None:
            raise ValueError(f"{glance} is not a glance feed (missing, unreadable, or not version 1)")
        row = conn.execute("SELECT * FROM ask_parity_runs WHERE run_id = ?", (run,)).fetchone()
        say({k: row[k] for k in row.keys()})
        for m in conn.execute("SELECT * FROM ask_parity_mismatches WHERE run_id = ? AND status = 'unexplained' LIMIT 20", (run,)):
            print(f"  #{m['mismatch_id']} {m['conv_id'][:8]} {m['field']} ({m['cause']}): store={str(m['store_value'])[:80]!r} glance={str(m['glance_value'])[:80]!r}")
        return 1 if row["unexplained"] else 0
    elif args.action == "explain":
        if not args.because:
            raise ValueError("explain needs --because TEXT: an adjudication carries its reason")
        if args.target:
            if not asks_parity.explain(conn, int(args.target), args.because):
                raise ValueError("no such difference")
        else:
            say({"explained": asks_parity.explain_where(conn, args.because, conv=args.conv, cause=args.cause, pane=args.pane)})
    elif args.action == "report":
        say(asks_parity.report(conn, args.days or 3.0))
    return 0


def cmd_marks(ctx, args):
    """Marks (S2b): list what the store holds, or drop one into the spool for the daemon (what a client does)."""
    if args.action == "set":
        if not args.key or args.state not in marks_mod.STATES:
            raise ValueError("set needs a KEY and --state read|unread")
        say(str(marks_mod.write_spool(ctx.where.marks_spool, "ask_read", args.key, args.state, device=args.device)))
    else:
        for row in ctx.conn.execute("SELECT kind, mark_key, state, at, device FROM v1_marks ORDER BY at DESC LIMIT ?", (args.limit,)):
            print(f"{asks.iso(row['at'])} {row['state']:<6} {row['device'] or '-':<6} {row['mark_key'].replace(chr(31), '|')[:100]}")
    return 0


def cmd_backup(ctx, args):
    result = backup.stage(ctx.conn, ctx.where, ctx.settings)
    say(result)
    if args.upload:
        say(backup.upload(ctx.conn, ctx.where, ctx.settings, Path(result["path"])))
    older = backup.older_than(ctx.where, ctx.settings.keep_snapshots)
    if older:
        print(f"{len(older)} staged snapshots are older than the newest {ctx.settings.keep_snapshots}; move them aside when you want the space (never rm).", file=sys.stderr)


def cmd_backup_verify(ctx, args):
    target = Path(args.file) if args.file else max(ctx.where.staging.glob("reader-store-*.sqlite.*"), key=lambda p: p.name)
    scratch = Path(args.scratch) if args.scratch else ctx.where.root / "restore-check" / time.strftime("%Y%m%dT%H%M%S")
    say(backup.verify(target, ctx.settings, scratch))


def cmd_key_command(ctx, args):
    print("LIVE WRITE - this creates the backup key in your login keychain. Run it yourself, once, and type a long random passphrase when asked.")
    print("Keep a copy in your password manager: a lost key means the backups cannot be read.\n")
    print("  " + backup.init_key_command(ctx.settings))
    print("\nIf age is installed instead: age-keygen -o <file>, put the public key in settings.json as age_recipient, and keep the private key in the keychain.")


def cmd_nightly(ctx, args):
    """The nightly job: the diff job, the builder-map sample, a staged encrypted backup, and the upload step (which stops until Drive is set up)."""
    out: dict = {}
    run = parity.run(ctx.conn, trigger="nightly")
    row = ctx.conn.execute("SELECT * FROM parity_runs WHERE run_id = ?", (run,)).fetchone()
    out["parity"] = {k: row[k] for k in ("sessions", "turns", "mismatches", "unexplained", "skipped", "cpu_s")}
    try:
        out["disagreements"] = disagree.sample(ctx.conn, disagree.builder_map(), note="nightly")
    except Exception as error:  # the builder reads Herdr; a failure there must not stop the backup
        out["disagreements"] = {"error": type(error).__name__}
    try:
        staged = backup.stage(ctx.conn, ctx.where, ctx.settings)
        out["backup"] = {k: staged[k] for k in ("snapshot", "bytes", "tool")}
        out["upload"] = backup.upload(ctx.conn, ctx.where, ctx.settings, Path(staged["path"]))
    except backup.BackupError as error:
        out["backup"] = {"error": str(error)}
    say(out)
    return 0


def cmd_record_send(ctx, args):
    check_id = sendrec.record(ctx.conn, trigger="send", herdr_session=args.herdr_session, pane_id=args.pane, session_id=args.session, check_result=args.result,
                              check_session=args.check_session)
    row = ctx.conn.execute("SELECT * FROM send_agreement WHERE check_id = ?", (check_id,)).fetchone()
    say({k: row[k] for k in row.keys()})


def cmd_audit(ctx, args):
    ident = identity.Identity(ctx.conn, herdr.HerdrClient(), home_dir())
    say(sendrec.audit(ctx.conn, ident.client, ident))


def cmd_reconcile(ctx, args):
    ident = identity.Identity(ctx.conn, herdr.HerdrClient(), home_dir())
    with db.single_writer(ctx.where.lock):
        say(ident.reconcile())


def cmd_disagree(ctx, args):
    if args.action == "sample":
        say(disagree.sample(ctx.conn, disagree.builder_map(), note="manual"))
    elif args.action == "list":
        for r in ctx.conn.execute("SELECT * FROM disagreements ORDER BY row_id"):
            print(f"#{r['row_id']:<4} {r['status']:<14} {r['kind']:<13} {r['herdr_session']}/{r['pane_id']} store={str(r['store_session'])[:8]}({r['store_source']}) builder={str(r['builder_session'])[:17]} samples={r['samples']}" + ("" if r["closed_at"] is None else " (agree again)"))
        say(disagree.summary(ctx.conn))
    elif args.action == "adjudicate":
        disagree.adjudicate(ctx.conn, int(args.row), args.verdict, args.note)
        say("ok")


def cmd_coverage(ctx, args):
    if args.action == "mark":
        coverage.mark(ctx.conn, args.row, args.status, args.note or "")
        return
    rows = coverage.evaluate(ctx.conn)
    text = coverage.render(rows)
    if args.write:
        ctx.where.reports.mkdir(parents=True, exist_ok=True)
        (ctx.where.reports / "coverage.md").write_text(text, encoding="utf-8")
    print(text)


def cmd_scorecard(ctx, args):
    answers = Path(args.known_answers).read_text(encoding="utf-8") if args.known_answers else None
    text = scorecard.render(ctx.conn, answers_text=answers)
    if args.write:
        config.private_folder(ctx.where.reports)
        (ctx.where.reports / "scorecard.md").write_text(text, encoding="utf-8")
    print(text)


def cmd_known_answers(ctx, args):
    if args.action == "draft":
        queries = [line.strip() for line in Path(args.file).read_text(encoding="utf-8").splitlines() if line.strip() and not line.startswith("#")]
        print(known_answers.candidates_table(ctx.conn, queries))
        return
    results = known_answers.check(ctx.conn, known_answers.parse(Path(args.file).read_text(encoding="utf-8")), args.top)
    for r in results:
        print(f"{r['n']:>2} {r['status']:<9} {r['query']!r} expected={r['expected'] or '-'} position={r['position']} results={r['results']}")
    return 1 if any(r["status"] == "fail" for r in results) else 0


def cmd_outcomes(ctx, args):
    """Capture option 1: read Firstmate's records once (`poll`), or show what the store holds about a session or a task (`show`)."""
    conn = ctx.conn
    if args.action == "poll":
        with db.single_writer(ctx.where.lock):
            ing = outcomes.Outcomes(conn, ctx.settings, home_dir())
            with rusage.meter(conn, "outcomes", "poll") as use:
                result = {}
                for _ in range(int(args.rounds)):
                    result = ing.poll()
            say({**result, "cpu_s": round(use["user_s"] + use["sys_s"], 2), "wall_s": round(use["wall_s"], 2)})
        return
    if not args.target:
        raise ValueError("show needs a session id or a task id")
    rows = [dict(r) for r in conn.execute("SELECT * FROM v1_session_outcomes WHERE session_id = ? OR task_id = ? ORDER BY is_primary DESC", (args.target, args.target))]
    say({"links": rows, "tasks": [dict(r) for r in conn.execute("SELECT * FROM v1_task_outcomes WHERE task_id = ?", (args.target,))],
         "events": [dict(r) for r in conn.execute("SELECT kind, at, key, substr(text, 1, 160) AS text FROM v1_outcome_events WHERE task_id = ? OR session_id = ? ORDER BY at LIMIT 40", (args.target, args.target))]})


def cmd_instructions(ctx, args):
    """Capture option 2: what a session was given (`show`), the text behind a hash (`text`), or read the logs the ingest passed before this existed (`backfill`)."""
    conn = ctx.conn
    if args.action == "backfill":
        with db.single_writer(ctx.where.lock):
            with rusage.meter(conn, "instructions", "backfill") as use:
                result = instructions.backfill(conn, ctx.settings, limit=int(args.limit) if args.limit else None)
            say({**result, "cpu_s": round(use["user_s"] + use["sys_s"], 2), "wall_s": round(use["wall_s"], 2)})
        return
    if not args.target:
        raise ValueError(f"{args.action} needs a session id or a hash")
    if args.action == "text":
        row = conn.execute("SELECT text FROM v1_instruction_text WHERE hash = ? OR hash LIKE ? || '%' LIMIT 1", (args.target, args.target)).fetchone()
        if row is None:
            raise KeyError(f"no text with hash {args.target}")
        sys.stdout.write(plain(row[0]) if row[0].endswith("\n") else plain(row[0]) + "\n")
        return
    say({"items": [dict(r) for r in conn.execute("SELECT basis, kind, scope, path, substr(hash, 1, 12) AS hash, size, session_age_s FROM v1_instruction_items WHERE session_id = ? ORDER BY basis, kind, path", (args.target,))],
         "requests": [dict(r) for r in conn.execute("SELECT at, query_source, model, effort, version, substr(shape_hash, 1, 12) AS shape, tool_count FROM v1_request_configs WHERE session_id = ? ORDER BY at", (args.target,))]})


def cmd_capture_install(ctx, args):
    """The settings changes capture options 3 and 5 need in the owner's own harness files. `show` only reads. `apply` and `undo` write, and need `--go`,
    which is typed only after the owner has said `go` (README, "Live writes")."""
    port = args.port or ctx.settings.otel_port or capture_install.DEFAULT_PORT
    script = Path(args.script) if args.script else STORE / "hooks" / "capture_hook.py"
    homes = [Path(h).expanduser() for h in args.claude_home] or None
    kw = {"port": port, "script": script, "claude_homes": homes, "tool_details": not args.no_tool_details}
    if args.action == "undo":
        changes = capture_install.undo_plan(home_dir(), **kw)
    else:
        changes = capture_install.plan(home_dir(), telemetry=not args.hooks_only, hooks=not args.telemetry_only, **kw)
    now_digest = capture_install.digest(changes)
    if args.go and args.expect is None:
        print(f"not applied: --go needs --expect <digest>, the approval digest that `{'undo' if args.action == 'undo' else 'show'}` printed, so that what is written is what was shown", file=sys.stderr)
        return 2
    if args.go and args.expect != now_digest:
        print(f"not applied: the files are not as they were when the digest {args.expect} was shown (now {now_digest}). Run `{args.action if args.action == 'undo' else 'show'}` again "
              f"and check what it prints.", file=sys.stderr)
        return 2
    print(capture_install.show(changes))
    if args.action == "show":
        print(f"The store follows its own setting for the port, within a minute: `reader_store.py settings --set otel_port={port}` (the store folder, not a harness file).\n"
              f"Nothing was written. Approval digest: {now_digest}\n"
              f"`capture-install apply --go --expect {now_digest}` writes the above (a dated copy of each file first); `capture-install undo --go` takes it out.")
        return 0
    if not args.go:
        print(f"not applied: this writes to your harness settings; add --go --expect {now_digest} once the owner has typed go", file=sys.stderr)
        return 2
    say(capture_install.apply(changes))
    return 0


def cmd_remask(ctx, args):
    """The current masking rules applied again to what the store already holds (rstore/remask.py; the spool files are left to the daemon's sweep). Without `--go` it
    reads everything, writes nothing and says what would change; with `--go` (typed only after the owner has said go, on a live store) it writes in batches."""
    tables = tuple(t.strip() for t in args.tables.split(",") if t.strip()) if args.tables else remask.TABLES
    if not ctx.where.db.exists():   # before anything is opened: remask works on a store that is there, and a dry run in particular creates and changes nothing
        raise ValueError(f"no store at {ctx.where.db}: there is nothing to re-mask (nothing was created)")
    migration = None
    if args.go:   # what the first writable open is about to do to the rows (a data upgrade this version has not applied yet), counted before it does it, so the report can say so
        peek = db.connect(ctx.where.db, readonly=True)
        try:
            migration = upgrade.preview(peek) or None
        finally:
            peek.close()
    conn = ctx.upgraded if args.go else db.connect(ctx.where.db, readonly=True)  # a dry run does not even open the store for writing
    try:
        if migration:   # the open applied the upgrade: report what its own transactions did (a row stored after the count and before the open is in them, and not in the count)
            migration = upgrade.applied(conn, migration)
        report = remask.run(conn, ctx.where, tables=tables, slim_hooks=args.slim_hooks, dry_run=not args.go, checkpoint_tries=args.checkpoint_tries,
                            checkpoint_wait_ms=args.checkpoint_wait_ms, migration=migration)
    finally:
        if not args.go:
            conn.close()
    say(report)
    if not args.go:
        print("dry run: nothing was written; add --go once the owner has typed go to write what is listed above", file=sys.stderr)
        if report.get("migration"):
            print("this store has not had its data upgrade yet: the first writable open by this version applies it (levels "
                  + ", ".join(str(n) for n in report["migration"]["levels"]) + "), apart from the rows above: see `migration` for what it will change; `changed` is what `--go` will then "
                  "report as `rows_changed`.", file=sys.stderr)
        return 0
    if report["disk_cleanup"] == "pending":
        cp = report["checkpoint"]
        print(f"rows changed and committed: {report['rows_changed']}. Disk cleanup is PENDING: a reader still holds an older snapshot of the store, so the old text can still be in the "
              f"write-ahead log ({cp['wal_bytes']} bytes) and in the database file's own pages until the checkpoint completes (it was busy after {cp['tries']} tries). Nothing is lost and "
              f"nothing needs undoing: run this command again once that reader has finished (it changes no rows and retries the checkpoint). A value that `remask` masked can also still "
              f"stand in clear in other rows that never held the name that made it a secret. Exit code 3.", file=sys.stderr)
        return 3
    print(f"rows changed and committed: {report['rows_changed']}; disk cleanup complete (write-ahead log {report['checkpoint']['wal_bytes']} bytes).", file=sys.stderr)
    return 0


def cmd_toolio(ctx, args):
    """Capture option 4: the whole tool arguments and results. `show <session>` lists a session's calls; `backfill` reads logs from before this existed."""
    conn = ctx.conn
    if args.action == "backfill":
        with db.single_writer(ctx.where.lock):
            with rusage.meter(conn, "toolio", "backfill") as use:
                result = toolio.backfill(conn, ctx.settings, limit=int(args.limit) if args.limit else None)
            say({**result, "cpu_s": round(use["user_s"] + use["sys_s"], 2), "wall_s": round(use["wall_s"], 2)})
        return
    if not args.target:
        raise ValueError("show needs a session id")
    for row in conn.execute("SELECT tool_name, call_at, args_len, args_cut, result_len, result_cut, is_error, hidden, substr(args, 1, 100) AS args, substr(result, 1, 100) AS result "
                            "FROM v1_tool_io WHERE session_id = ? ORDER BY COALESCE(call_at, result_at) LIMIT ?", (args.target, args.limit or 40)):
        print(json.dumps(dict(row), ensure_ascii=False))


def cmd_retention(ctx, args):
    """How long each harness keeps its own logs, and the age of the oldest one on disk. `--write` keeps the answer in the store."""
    result = retention.report(home_dir())
    if args.write:
        with db.transaction(ctx.conn):
            ctx.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('retention_report', ?)", (json.dumps(result),))
    say(result)


def cmd_rusage(ctx, args):
    say(rusage.report(ctx.conn))


def cmd_gaps(ctx, args):
    """The stretches when no ingest daemon ran (the exit gate's first row: none over five minutes in seven days, outside a landing; a restart after a reboot
    within 60 s). Reads the daemon's own CPU windows and its crash records; changes nothing."""
    now = time.time()
    since = parse_when(args.since) if args.since else now - 7 * 86400.0
    report = rusage.gaps(ctx.conn, since, args.min_seconds, now)
    shown = lambda at: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(at))
    for item in report["gaps"]:
        print(f"{shown(item['from'])} to {shown(item['to'])}  {item['seconds']:>9.1f} s  {item['cause']}")
    print(f"{report['gap_count']} gaps of over {args.min_seconds:g} s since {shown(since)}; down {report['down_seconds']:.0f} s; up {report['up_share'] * 100:.1f}% "
          f"of the time between the first window ({report['windows']} windows) and the last")


def parse_when(text: str) -> float:
    """An instant, given as epoch seconds or as ISO 8601 with a zone (`2026-11-22T13:56:00Z`, `2026-11-22T13:56+00:00`). A time with no zone is refused:
    the scorecard counts from it, and a guess about the local zone would move the line by hours."""
    from datetime import datetime
    text = str(text).strip()
    try:
        return float(text)
    except ValueError:
        pass
    try:
        when = datetime.fromisoformat(text[:-1] + "+00:00" if text.endswith(("Z", "z")) else text)
    except ValueError:
        raise ValueError(f"cannot read {text!r} as a time: use epoch seconds or ISO 8601 with a zone, such as 2026-11-22T13:56:00Z") from None
    if when.tzinfo is None:
        raise ValueError(f"{text!r} names no time zone: add Z or an offset, such as 2026-11-22T13:56:00Z")
    return when.timestamp()


def cmd_soak_start(ctx, args):
    """The soak's clock. With no option it starts now (what it always did). `--at` starts it at a named instant; `--identity-from` is the instant checks 2 and 3 count from
    (it defaults to the soak's start, so setting it is only needed when the identity checks start from another time than the cost checks). Either option alone changes only its own
    row. The scorecard reads these rows (scorecard.py); they are the only thing this command writes."""
    rows: dict[str, float] = {}
    if args.at is not None or args.identity_from is None:
        rows["soak_started_at"] = parse_when(args.at) if args.at is not None else time.time()
    if args.identity_from is not None:
        rows["identity_counts_from"] = parse_when(args.identity_from)
    with db.transaction(ctx.conn):
        for key, value in rows.items():
            ctx.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES (?, ?)", (key, str(value)))
    say({key: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(value)) for key, value in rows.items()})


def cmd_terminal_ids(ctx, args):
    """Is Herdr's `terminal_id` unique? The check that decides whether it may become the binding key (plan S1, Identity). Two panes
    that share a terminal_id while both are open would make it unusable as a key; one that reappears in a later life is only history."""
    conn = ctx.conn
    shared = [r[0] for r in conn.execute("SELECT terminal_id FROM panes WHERE terminal_id IS NOT NULL GROUP BY terminal_id HAVING COUNT(*) > 1")]
    overlapping = set()
    for terminal in shared:
        panes = [dict(r) for r in conn.execute("SELECT * FROM panes WHERE terminal_id = ?", (terminal,))]
        for i, a in enumerate(panes):
            for b in panes[i + 1:]:
                if a["first_seen"] <= (b["closed_at"] or 1e18) and b["first_seen"] <= (a["closed_at"] or 1e18):
                    overlapping.add(terminal)
    say({"panes_with_terminal_id": conn.execute("SELECT COUNT(*) FROM panes WHERE terminal_id IS NOT NULL").fetchone()[0],
         "terminal_ids_shared_by_several_panes": len(shared), "shared_by_panes_open_at_the_same_time": len(overlapping)})


def lab_ok_names(text: str, returncode: int) -> set[str]:
    """The tests that passed, read from `unittest -v` output. A test's header line is `name (module.Class.name) ... `, and its verdict follows it
    on that line, but stray output (a warning from a garbage-collected connection) can land between the two, so a test counts as passed when its
    header is there, it is not in a FAIL or ERROR block and not skipped, and the whole run succeeded."""
    if returncode != 0:
        return set()
    ran = set(re.findall(r"^(test_\w+) \([^)]*\) \.\.\.", text, re.M))
    bad = set(re.findall(r"^(?:FAIL|ERROR): (test_\w+)", text, re.M))
    skipped = set(re.findall(r"^(test_\w+) \([^)]*\) \.\.\. .*skipped", text, re.M))
    return ran - bad - skipped


def cmd_lab_run(ctx, args):
    """Run the lab tests (crash, file-change, identity with the fake Herdr, backup with a fake keychain) and keep the result for the scorecard."""
    import tempfile
    lab_out = Path(tempfile.mkdtemp(prefix="rstore-lab-")) / "lab.json"
    done = subprocess.run([sys.executable, "-m", "unittest", "discover", "-v", "-s", str(STORE / "tests"), "-p", "test_*.py"], capture_output=True, text=True,
                          cwd=str(STORE.parent.parent.parent), env={**os.environ, "RSTORE_LAB_OUT": str(lab_out)})
    text = done.stderr + done.stdout
    ran = re.search(r"Ran (\d+) tests?", text)
    failures = re.search(r"failures=(\d+)", text)
    errors = re.search(r"errors=(\d+)", text)
    ok_names = lab_ok_names(text, done.returncode)
    present = [name for name in REQUIRED_LAB if name in ok_names]
    result = {"at": time.time(), "tests": int(ran.group(1)) if ran else 0, "failures": int(failures.group(1)) if failures else 0, "errors": int(errors.group(1)) if errors else 0,
              "returncode": done.returncode, "required_present": present, "required_ok": len(present) == len(REQUIRED_LAB)}
    with db.transaction(ctx.conn):
        ctx.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('lab_run', ?)", (json.dumps(result),))
        if lab_out.exists():  # the lab's own measurement of /clear to relink (tests/test_crash.py)
            relink = json.loads(lab_out.read_text(encoding="utf-8")).get("clear_relink_s")
            if relink is not None:
                ctx.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('clear_relink_s', ?)", (str(relink),))
                result["clear_relink_s"] = relink
    say(result)
    return done.returncode


def cmd_launchd(ctx, args):
    print(launchd.describe(ctx.where.root))


def cmd_settings(ctx, args):
    settings = config.load_settings(ctx.where, validated=False)  # a file the store refuses is shown, and repaired by --set; a save is validated
    if args.set:
        key, _, value = args.set.partition("=")
        if key in config.RETIRED:
            raise ValueError(f"{key} no longer exists: it is now {config.RETIRED[key]} (nothing was changed)")
        if key in config.Settings.__dataclass_fields__ and key != "extra":
            try:
                parsed = json.loads(value)
            except json.JSONDecodeError:
                parsed = value
            setattr(settings, key, parsed)
        else:
            settings.extra[key] = json.loads(value)
        config.save_settings(ctx.where, settings)
    say({name: getattr(settings, name) for name in config.Settings.__dataclass_fields__ if name != "extra"} | settings.extra)


# -------------------------------------------------------------------------------------------------------------------- parser

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="reader_store.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    def add(name, fn, help_text):
        p = sub.add_parser(name, help=help_text)
        p.set_defaults(fn=fn)
        return p

    add("init", cmd_init, "create the store and a default settings.json")
    add("scan", cmd_scan, "one ingest pass over every log, with its CPU cost")
    p = add("run", cmd_run, "the long-running ingest")
    p.add_argument("--wait", action="store_true", help="what the LaunchAgent runs: wait for the ingest lock instead of exiting when another ingest holds it, and back off after starts that fail at once")
    add("status", cmd_status, "heartbeat, counts, counters, backups")
    p = add("search", cmd_search, "search every session")
    p.add_argument("query", nargs="+")
    p.add_argument("--limit", type=int, default=10)
    p.add_argument("--scope")
    p = add("forget", cmd_forget, "remove a session (and its sub-agents) everywhere, and never take it again; --finish retries a pending disk cleanup")
    p.add_argument("session", nargs="?")
    p.add_argument("--note")
    p.add_argument("--finish", action="store_true", help="only retry the disk cleanup (checkpoint and vacuum) of an earlier forget; changes no row")
    p.add_argument("--checkpoint-tries", type=int, default=3, help="tries at the final checkpoint before the cleanup is reported pending (default 3)")
    p.add_argument("--checkpoint-wait-ms", type=int, default=2000, help="how long each try waits for a reader to finish (default 2000)")
    p = add("parity", cmd_parity, "compare the store's turns with the builder's, now")
    p.add_argument("--trigger", default="manual")
    p.add_argument("--session", action="append")
    p.add_argument("--limit", type=int)
    p = add("parity-report", cmd_parity_report, "recent parity runs")
    p.add_argument("--limit", type=int, default=10)
    p = add("backup", cmd_backup, "snapshot, encrypt and stage a backup")
    p.add_argument("--upload", action="store_true", help="then run the upload step (stops until Drive is set up)")
    p = add("backup-verify", cmd_backup_verify, "decrypt a staged backup into a scratch folder and check it")
    p.add_argument("--file")
    p.add_argument("--scratch")
    add("key-command", cmd_key_command, "print the command that creates the backup key (a live write: not run)")
    add("nightly", cmd_nightly, "the nightly job: diff job, builder sample, staged backup, upload step")
    p = add("record-send", cmd_record_send, "record one Send's store binding beside its send check (what the Send hook calls)")
    p.add_argument("--herdr-session", required=True)
    p.add_argument("--pane", required=True)
    p.add_argument("--session", required=True)
    p.add_argument("--result", required=True)
    p.add_argument("--check-session")
    add("audit", cmd_audit, "record the send check beside the store's binding for every live pane")
    add("reconcile", cmd_reconcile, "read the whole Herdr inventory into the store, once")
    p = add("disagree", cmd_disagree, "builder-versus-store pane mapping: sample, list, adjudicate")
    p.add_argument("action", choices=("sample", "list", "adjudicate"))
    p.add_argument("row", nargs="?")
    p.add_argument("verdict", nargs="?", choices=("store-right", "builder-right", "both-wrong"))
    p.add_argument("--note")
    p = add("coverage", cmd_coverage, "the event coverage checklist")
    p.add_argument("action", choices=("show", "mark"), nargs="?", default="show")
    p.add_argument("--row")
    p.add_argument("--status", choices=("staged-in-lab", "waived"))
    p.add_argument("--note")
    p.add_argument("--write", action="store_true")
    p = add("scorecard", cmd_scorecard, "render the exit scorecard from the store")
    p.add_argument("--known-answers")
    p.add_argument("--write", action="store_true")
    p = add("known-answers", cmd_known_answers, "draft a known-answer table from queries, or check a filled one")
    p.add_argument("action", choices=("draft", "check"))
    p.add_argument("file")
    p.add_argument("--top", type=int, default=5)
    p = add("asks", cmd_asks, "open asks: derive them from the stored turns (refresh), list them (show), print the feed (feed), or compare with the reader's glance feed (parity, explain, report)")
    p.add_argument("action", choices=("refresh", "show", "feed", "parity", "explain", "report"))
    p.add_argument("target", nargs="?", help="explain: the difference's id")
    p.add_argument("--session", action="append", default=[], help="refresh: derive the conversation this session is in (default: every conversation of the window)")
    p.add_argument("--force", action="store_true", help="refresh: derive even when the basis has not changed")
    p.add_argument("--days", type=float, help="refresh: the window in days (default asks_window_days); report: days to look back (default 3)")
    p.add_argument("--glance", help="parity: the glance feed to compare with (default: settings glance_file)")
    p.add_argument("--trigger", default="manual")
    p.add_argument("--because", help="explain: why the difference is not a defect")
    p.add_argument("--conv", help="explain, with no id: every unexplained difference of the newest run for this conversation")
    p.add_argument("--cause", help="explain, with no id: every unexplained difference of the newest run with this cause (chain_only, chain, pane, ...)")
    p.add_argument("--pane", help="explain, with no id: every unexplained difference of the newest run for this pane (herdr session|pane id)")
    p.add_argument("--limit", type=int, default=20)
    p = add("marks", cmd_marks, "marks (S2b): list them, or drop one into the spool for the daemon")
    p.add_argument("action", choices=("list", "set"))
    p.add_argument("key", nargs="?")
    p.add_argument("--state", default="read")
    p.add_argument("--device", default="mac")
    p.add_argument("--limit", type=int, default=20)
    p = add("outcomes", cmd_outcomes, "capture option 1: read Firstmate's records for outcome labels (poll), or show what the store holds (show)")
    p.add_argument("action", choices=("poll", "show"))
    p.add_argument("target", nargs="?")
    p.add_argument("--rounds", default="1", help="poll this many times (links are made in chunks of outcome_link_chunk sessions)")
    p = add("instructions", cmd_instructions, "capture option 2: the instructions a session was given (show), the text behind a hash (text), or backfill older logs")
    p.add_argument("action", choices=("show", "text", "backfill"))
    p.add_argument("target", nargs="?")
    p.add_argument("--limit", help="backfill at most this many logs")
    p = add("capture-install", cmd_capture_install, "the harness settings changes for telemetry and hooks: show (reads only), apply or undo (--go)")
    p.add_argument("action", choices=("show", "apply", "undo"))
    p.add_argument("--telemetry-only", action="store_true")
    p.add_argument("--hooks-only", action="store_true")
    p.add_argument("--port", type=int)
    p.add_argument("--script", help="the hook script to run (default: hooks/capture_hook.py in this checkout; run from the checkout the daemon runs)")
    p.add_argument("--claude-home", action="append", default=[], help="a Claude config folder to change (default: every ~/.claude* folder)")
    p.add_argument("--no-tool-details", action="store_true", help="leave OTEL_LOG_TOOL_DETAILS out")
    p.add_argument("--go", action="store_true", help="write (apply, undo): only after the owner has typed go")
    p.add_argument("--expect", help="with --go: the approval digest that show (or the undo preview) printed; the write is refused if the files are not as they were then")
    p = add("remask", cmd_remask, "apply the current masking to what the store already holds (dry run unless --go)")
    p.add_argument("--tables", help="comma list of: " + ", ".join(remask.TABLES) + " (default: all)")
    p.add_argument("--slim-hooks", action="store_true", help="also drop the fields of hook tool events whose text tool_io holds under the same session and call (a field with no such copy is masked and kept)")
    p.add_argument("--go", action="store_true", help="write: only after the owner has typed go (a dry run is the default)")
    p.add_argument("--checkpoint-tries", type=int, default=3, help="with --go: how many times to try the final WAL checkpoint while a reader holds an older snapshot (default 3)")
    p.add_argument("--checkpoint-wait-ms", type=int, default=2000, help="with --go: how long each checkpoint try waits for that reader, in milliseconds (default 2000)")
    p = add("toolio", cmd_toolio, "capture option 4: a session's tool arguments and results (show), or backfill older logs")
    p.add_argument("action", choices=("show", "backfill"))
    p.add_argument("target", nargs="?")
    p.add_argument("--limit", type=int, help="show: at most this many calls; backfill: at most this many logs")
    p = add("retention", cmd_retention, "how long each harness keeps its own session logs, and the oldest one still on disk")
    p.add_argument("--write", action="store_true", help="keep the answer in the store (meta.retention_report)")
    add("rusage", cmd_rusage, "CPU, memory and lag numbers")
    p = add("gaps", cmd_gaps, "the stretches when no ingest daemon ran, from its CPU windows (default: the last 7 days, gaps of 5 minutes or more)")
    p.add_argument("--since", help="epoch seconds or ISO 8601 with a zone (default: 7 days ago)")
    p.add_argument("--min-seconds", type=float, default=300.0)
    p = add("soak-start", cmd_soak_start, "note that the soak starts now, or at --at; --identity-from sets where checks 2 and 3 start counting")
    p.add_argument("--at", help="the soak's start: epoch seconds or ISO 8601 with a zone (default: now)")
    p.add_argument("--identity-from", help="checks 2 and 3 count rows from this instant on (default: the soak's start); only this row changes when it is the only option")
    add("terminal-ids", cmd_terminal_ids, "is Herdr's terminal_id unique across the panes seen?")
    add("lab-run", cmd_lab_run, "run the lab tests and keep the result for the scorecard")
    add("launchd", cmd_launchd, "print the LaunchAgents and the exact install commands (a live write: not run)")
    p = add("settings", cmd_settings, "show or set a setting (settings.json)")
    p.add_argument("--set", help='key=value, e.g. drive_folder=/path or scope_policy=everything')
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    ctx = Ctx()
    try:
        return int(args.fn(ctx, args) or 0)
    except (backup.BackupError, RuntimeError, ValueError, KeyError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    finally:
        ctx.close()
