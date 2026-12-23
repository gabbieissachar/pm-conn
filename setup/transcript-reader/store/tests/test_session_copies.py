"""One session id logged in several config folders is one session (copies.py).

The case: a Claude session ran under `~/.claude-personal-2` until that account hit its limit; its log and its `subagents` folder were copied into `~/.claude-personal` and the
session was resumed there. The store read the two files as two sources, each ingested in full: two sets of events, turns, search rows and tool rows for one session, the session's
`home` still the first account's, and the session read from whichever copy was ingested last. Every log here is made-up text under a made-up home folder.
"""

from __future__ import annotations

import importlib.util
import json
import os
import shutil
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

import synth  # noqa: E402
from base import StoreCase, dump  # noqa: E402
from rstore import config, db, forget, ingest, search  # noqa: E402

try:
    from rstore import copies  # noqa: E402
except ImportError:   # the code before this rule: the tests then fail on what they check, not on an import
    import types
    copies = types.SimpleNamespace(place=None)
from test_instructions import full_log, request  # noqa: E402

T0 = synth.T0
SID = synth.sid(1)
SUB = "agent-5e5510ffffffffff1"
OLD, NEW = ".claude-personal-2", ".claude-personal"
PROJECT = "-work-alpha"
CWD = "/work/alpha"
PER_SOURCE = ("events", "turns", "search", "tool_calls", "tool_io", "request_configs", "instruction_items", "turn_lines")


def before_ingest():
    """The ingest as it was before this rule (`a24ac13`), from tests/fixtures/before_session_copies/ (byte for byte but for one setting the store no longer has, in `policy_stamp`: its value was always the empty list here), loaded as a submodule of the package so that its relative imports
    resolve (the way test_upgrade_keys loads the deployed writers): what a daemon rolled back to the code before this change does to a store this code wrote."""
    module_name = "rstore._before_session_copies_ingest"
    if module_name in sys.modules:
        return sys.modules[module_name]
    spec = importlib.util.spec_from_file_location(module_name, HERE / "fixtures" / "before_session_copies" / "ingest.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[module_name] = module
    spec.loader.exec_module(module)
    return module


def conversation(base: float, turns: int, tag: str) -> list[dict]:
    """Records of <turns> exchanges, each with a request, a tool call and its result."""
    records, at = [], base
    for n in range(turns):
        records.append(synth.c_user(f"{tag} question {n}: how does the store read copy {n}?", at, cwd=CWD))
        records.append(request(at + 1, "shape-1"))
        records.append(synth.c_tool("Bash", {"command": f"echo {tag} {n}", "description": f"say {tag} {n}"}, at + 2, f"{tag}-call-{n}", cwd=CWD, text=f"Working on {tag} {n}."))
        records.append(synth.c_result(f"{tag}-call-{n}", f"{tag} {n}\n", at + 3, cwd=CWD))
        records.append(synth.c_say(f"{tag} answer {n}: done.", at + 4, cwd=CWD))
        at += 60
    return records


def first_part() -> list[dict]:
    """What the session's log holds when the first account stops: the instructions it was given, its request settings and four exchanges."""
    return full_log(cwd=CWD, at=T0) + conversation(T0 + 100, 4, "alpha")


class Copies(StoreCase):
    def log(self, folder: str, name: str = SID) -> Path:
        return synth.claude_path(self.home, name, PROJECT, folder)

    def sub(self, folder: str) -> Path:
        return self.home / folder / "projects" / PROJECT / SID / "subagents" / f"{SUB}.jsonl"

    def touch(self, path: Path, seconds: float) -> None:
        os.utime(path, (T0 + seconds, T0 + seconds))

    def copy(self, source: Path, folder: str, seconds: float) -> Path:
        target = self.log(folder, source.stem)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
        self.touch(target, seconds)
        return target

    def old_copy(self, seconds: float = 100) -> Path:
        """The session's log under the first account, ingested."""
        path = self.log(OLD)
        synth.write_jsonl(path, first_part())
        self.touch(path, seconds)
        self.ing.scan()
        return path

    def session(self, sid: str = SID) -> dict:
        return dict(self.conn.execute("SELECT * FROM sessions WHERE session_id = ?", (sid,)).fetchone())

    def source_rows(self, sid: str = SID) -> list[dict]:
        return self.rows("SELECT source_id, home, path, CASE WHEN state = 'skipped' AND skip_reason = 'copy' THEN 'copy' ELSE state END AS state, cursor_offset, generation "
                         "FROM sources WHERE session_id = ? ORDER BY source_id", sid)

    def holding(self, sid: str = SID) -> list[dict]:
        """The sources of the session that hold rows (not copies, not replaced generations)."""
        return [r for r in self.source_rows(sid) if r["state"] in ("active", "log_gone")]

    def copy_rows(self, sid: str = SID) -> list[dict]:
        return [r for r in self.source_rows(sid) if r["state"] == "copy"]

    def counts(self, source_id: int) -> dict:
        return {table: self.one(f"SELECT COUNT(*) FROM {table} WHERE source_id = ?", source_id) for table in PER_SOURCE}

    def totals(self, sid: str = SID) -> dict:
        return {table: self.one(f"SELECT COUNT(*) FROM {table} WHERE session_id = ?", sid) for table in ("events", "turns", "tool_io", "request_configs", "instruction_items")}

    def shown(self, sid: str = SID) -> dict:
        """What the store shows of a session and what holds it: the session row, the turns a page reads, the search rows, each source and its rows."""
        session = self.session(sid)
        return {"session": {key: session[key] for key in ("current_source_id", "home", "scope", "turn_count", "event_count", "log_state", "last_at", "title")},
                "turns": self.rows("SELECT idx, input FROM v1_turns WHERE session_id = ? ORDER BY idx", sid),
                "search": self.one("SELECT COUNT(*) FROM search WHERE session_id = ?", sid),
                "sources": [(r["source_id"], r["path"], r["state"]) for r in self.source_rows(sid)],
                "rows": {r["source_id"]: self.counts(r["source_id"]) for r in self.source_rows(sid)}}

    def older_sweeps(self, sweeps: int = 3) -> list[tuple[int, int]]:
        """The ingest as it was before this rule (a daemon rolled back, or a checkout of another branch in the folder the daemon runs from) sweeps the store: for each sweep the
        number of files it ingested and the number of rows it changed."""
        older = before_ingest().Ingester(self.conn, self.settings, self.home)
        done = []
        for _ in range(sweeps):
            before = self.conn.total_changes
            done.append((older.scan().changed, self.conn.total_changes - before))
        return done

    def both_in_full(self, equal: bool = False):
        """A store built before this rule (the live one): the first account's log and the second account's copy of it, grown, each ingested in full under its own source."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        tail = [] if equal else conversation(T0 + 300, 2, "bravo")
        synth.append_jsonl(new, tail)
        self.touch(new, 300)
        place = copies.place
        copies.place = lambda *args, **kwargs: ("own", None)   # what the code before this rule did: no copy is recognised at ingest ...
        self.ing.reconcile_copies = lambda result=None: 0       # ... and no sweep repairs two sources of one session
        try:
            self.ing.scan()   # the old copy was ingested already; the new one is read as a source of its own
        finally:
            copies.place = place
            del self.ing.reconcile_copies
        self.conn.execute("UPDATE sessions SET home = ? WHERE session_id = ?", (str(self.home / OLD), SID))   # the code before this rule never changed a session's home
        return old, new, tail

    def alone(self, records: list[dict], folder: str = NEW) -> dict:
        """What one ingest of a single log of the session holds: the totals a session must have however many copies of it there are."""
        home = synth.make_home()
        synth.write_jsonl(synth.claude_path(home, SID, PROJECT, folder), records)
        conn = db.connect(config.paths(Path(__import__("tempfile").mkdtemp(prefix="rstore-db-"))).db)
        self.addCleanup(conn.close)
        ingest.Ingester(conn, self.settings, home).scan()
        return {table: conn.execute(f"SELECT COUNT(*) FROM {table} WHERE session_id = ?", (SID,)).fetchone()[0] for table in ("events", "turns", "tool_io", "request_configs", "instruction_items")}


class PrefixCopy(Copies):
    """Today's case: the second copy is the first, and then some."""

    def test_a_copy_that_grew_is_one_set_of_rows_and_only_its_tail_is_read(self):
        old = self.old_copy()
        before = self.one("SELECT MAX(event_id) FROM events")
        new = self.copy(old, NEW, 200)
        tail = conversation(T0 + 300, 2, "bravo")
        synth.append_jsonl(new, tail)
        self.touch(new, 300)
        self.ing.scan()
        held = self.holding()
        self.assertEqual([r["path"] for r in held], [str(new)], "the rows follow the log to the new path")
        self.assertEqual([r["path"] for r in self.copy_rows()], [str(old)], "the old file is a copy row")
        self.assertEqual(self.counts(self.copy_rows()[0]["source_id"]), {table: 0 for table in PER_SOURCE}, "a copy holds no row")
        self.assertEqual(self.totals(), self.alone(first_part() + tail))
        self.assertEqual(self.one("SELECT COUNT(*) FROM search WHERE session_id = ?", SID), self.one("SELECT COUNT(*) FROM turns WHERE session_id = ?", SID))
        read = self.one("SELECT COUNT(*) FROM events WHERE event_id > ?", before)
        self.assertLess(read, 2 * len(tail), "only the bytes past the old cursor were read, not the whole copy again")
        self.assertGreater(read, 0)

    def test_the_session_follows_the_copy_that_is_written_now(self):
        old = self.old_copy()
        self.assertEqual((self.session()["home"], self.session()["scope"]), (str(self.home / OLD), "personal-2"))
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        session = self.session()
        self.assertEqual((session["home"], session["scope"], session["current_source_id"]), (str(self.home / NEW), "personal", self.holding()[0]["source_id"]))
        self.assertEqual(session["turn_count"], self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID))
        self.assertEqual(session["log_state"], "present")
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_sessions WHERE session_id = ?", SID), 1)

    def test_a_copy_is_a_skipped_source_so_that_an_older_ingest_leaves_it_alone(self):
        """The ingest before this rule leaves a skipped source alone until its file changes; it would read anything else that is not `active` on every sweep (the rollback tests)."""
        old = self.old_copy()
        self.copy(old, NEW, 200)
        self.ing.scan()
        self.assertEqual(self.rows("SELECT state, skip_reason FROM sources WHERE path = ? ORDER BY generation", str(old)), [{"state": "skipped", "skip_reason": "copy"}])

    def test_a_copy_before_it_grew_is_not_read_at_all(self):
        old = self.old_copy()
        before = self.one("SELECT MAX(event_id) FROM events")
        self.copy(old, NEW, 200)
        result = self.ing.scan()
        self.assertEqual(self.one("SELECT MAX(event_id) FROM events"), before, "no record was taken again")
        self.assertEqual(result.new, 0)
        self.assertEqual(self.session()["home"], str(self.home / NEW), "the newer of two equal copies is the one that is written now")
        self.assertEqual(len(self.holding()), 1)
        self.assertEqual(len(self.copy_rows()), 1)

    def test_an_equal_copy_with_an_older_time_is_the_one_that_is_not_written(self):
        old = self.old_copy(seconds=100)
        self.copy(old, NEW, 50)   # cp -p of a file made before it
        self.ing.scan()
        self.assertEqual(self.session()["home"], str(self.home / OLD))
        self.assertEqual([r["path"] for r in self.copy_rows()], [str(self.log(NEW))])

    def test_a_copy_nothing_changed_costs_nothing_on_the_next_sweeps(self):
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        total = self.conn.total_changes
        for _ in range(3):
            result = self.ing.scan()
            self.assertEqual((result.changed, result.skipped), (0, 0))
        self.assertEqual(self.conn.total_changes, total)

    def test_the_same_end_state_whichever_order_the_two_files_are_found_in(self):
        """A store built from nothing over both files (the newer is read first) holds what the incremental one does."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 2, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        conn, ing = self.fresh()
        ing.scan()
        self.assertEqual(dump(conn)[SID], dump(self.conn)[SID])
        rows = [r for r in conn.execute("SELECT CASE WHEN state = 'skipped' AND skip_reason = 'copy' THEN 'copy' ELSE state END AS kind FROM sources WHERE session_id = ? ORDER BY kind", (SID,))]
        self.assertEqual([r[0] for r in rows], ["active", "copy"])
        self.assertEqual(conn.execute("SELECT home FROM sessions WHERE session_id = ?", (SID,)).fetchone()[0], str(self.home / NEW))

    def test_sub_agent_logs_follow_the_same_rule(self):
        old, new = self.sub(OLD), self.sub(NEW)
        synth.write_jsonl(old, synth.claude_conversation(T0 + 50, 2, cwd=CWD))
        self.touch(old, 100)
        self.ing.scan()
        new.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(old, new)
        synth.append_jsonl(new, synth.claude_conversation(T0 + 500, 1, cwd=CWD)[5:])
        self.touch(new, 300)
        self.ing.scan()
        held = self.holding(SUB)
        self.assertEqual([r["path"] for r in held], [str(new)])
        self.assertEqual([r["path"] for r in self.copy_rows(SUB)], [str(old)])
        self.assertEqual(self.session(SUB)["home"], str(self.home / NEW))
        self.assertEqual(self.session(SUB)["kind"], "subagent")
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE session_id = ?", SUB), self.one("SELECT event_count FROM sessions WHERE session_id = ?", SUB))


class TheOldCopyIsWrittenAgain(Copies):
    def two_copies(self):
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        return old, new

    def test_the_old_copy_copied_over_by_the_new_one_takes_the_rows_back(self):
        old, new = self.two_copies()
        shutil.copyfile(new, old)   # the session goes back to the first account: its folder is brought up to date first
        self.touch(old, 400)
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(old)])
        self.assertEqual([r["path"] for r in self.copy_rows()], [str(new)])
        self.assertEqual(self.session()["home"], str(self.home / OLD))
        self.assertEqual(self.totals(), self.alone(first_part() + conversation(T0 + 300, 1, "bravo")))

    def test_the_old_copy_written_past_a_new_copy_that_stood_still_is_the_one_that_holds_the_rows(self):
        old = self.old_copy()
        new = self.copy(old, NEW, 200)   # equal and newer: the rows follow it
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(new)])
        synth.append_jsonl(old, conversation(T0 + 300, 1, "charlie"))   # resumed under the first account again, nothing copied
        self.touch(old, 400)
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(old)])
        self.assertEqual(self.session()["home"], str(self.home / OLD))
        self.assertEqual(self.totals(), self.alone(first_part() + conversation(T0 + 300, 1, "charlie")))

    def test_two_copies_that_diverge_each_keep_their_rows_and_the_session_reads_the_one_written_last(self):
        old, new = self.two_copies()
        branch = conversation(T0 + 600, 1, "charlie")
        synth.append_jsonl(old, branch)
        self.touch(old, 400)
        self.ing.scan()
        held = {r["path"]: r for r in self.holding()}
        self.assertEqual(set(held), {str(old), str(new)}, "each copy has a tail the other lacks: neither is dropped")
        session = self.session()
        self.assertEqual((session["current_source_id"], session["home"]), (held[str(old)]["source_id"], str(self.home / OLD)))
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID), self.counts(held[str(old)]["source_id"])["turns"])
        self.assertIn("charlie question 0", self.one("SELECT input FROM v1_turns WHERE session_id = ? ORDER BY idx DESC LIMIT 1", SID))
        # the other copy is written: the session follows it, and does not go back and forth with the order the files are read in
        synth.append_jsonl(new, conversation(T0 + 700, 1, "delta"))
        self.touch(new, 500)
        self.ing.scan()
        self.assertEqual((self.session()["current_source_id"], self.session()["home"]), (held[str(new)]["source_id"], str(self.home / NEW)))
        self.assertIn("delta question 0", self.one("SELECT input FROM v1_turns WHERE session_id = ? ORDER BY idx DESC LIMIT 1", SID))
        synth.append_jsonl(old, conversation(T0 + 800, 1, "echo"))   # and an older file written at its own time moves nothing it should not
        self.touch(old, 450)
        self.ing.scan()
        self.assertEqual(self.session()["home"], str(self.home / NEW), "the copy written at 500 is still the newest")

    def test_diverged_copies_are_each_read_on_from_where_they_were(self):
        old, new = self.two_copies()
        synth.append_jsonl(old, conversation(T0 + 600, 1, "charlie"))
        self.touch(old, 400)
        self.ing.scan()
        before = self.one("SELECT MAX(event_id) FROM events")
        branch = conversation(T0 + 900, 1, "delta")
        synth.append_jsonl(new, branch)
        self.touch(new, 500)
        self.ing.scan()
        self.assertLess(self.one("SELECT COUNT(*) FROM events WHERE event_id > ?", before), 2 * len(branch), "a grown copy is read from its own cursor")
        self.assertEqual(len(self.holding()), 2)


class FilesThatGoAway(Copies):
    def two_copies(self):
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        return old, new

    def test_the_old_copy_deleted_changes_nothing_the_session_shows(self):
        old, new = self.two_copies()
        shown = (self.session()["home"], self.session()["turn_count"], self.session()["log_state"], self.totals())
        old.rename(old.with_suffix(".moved"))
        self.ing.scan()
        self.assertEqual((self.session()["home"], self.session()["turn_count"], self.session()["log_state"], self.totals()), shown)

    def test_the_new_copy_deleted_leaves_the_session_gone_and_its_rows_the_store_s_only_copy(self):
        old, new = self.two_copies()
        totals = self.totals()
        new.rename(new.with_suffix(".moved"))
        self.ing.scan()
        session = self.session()
        self.assertEqual((session["log_state"], session["home"]), ("gone", str(self.home / NEW)))
        self.assertEqual(self.totals(), totals)
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID), session["turn_count"])
        self.assertEqual([r["state"] for r in self.source_rows() if r["path"] == str(old)], ["copy"], "the older copy still on disk holds nothing the store lacks")

    def test_the_log_that_comes_back_in_a_third_folder_is_followed_by_the_rows_of_the_one_that_went(self):
        old, new = self.two_copies()
        new.rename(new.with_suffix(".moved"))
        self.ing.scan()
        third = self.log(".claude-other")
        third.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(new.with_suffix(".moved"), third)
        synth.append_jsonl(third, conversation(T0 + 900, 1, "delta"))
        self.touch(third, 600)
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(third)])
        self.assertEqual((self.session()["home"], self.session()["log_state"]), (str(self.home / ".claude-other"), "present"))
        self.assertEqual(self.totals(), self.alone(first_part() + conversation(T0 + 300, 1, "bravo") + conversation(T0 + 900, 1, "delta")))

    def test_forgetting_the_session_takes_every_copy_and_the_next_sweep_reads_none(self):
        old, new = self.two_copies()
        forget.forget(self.conn, SID)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources WHERE session_id = ?", SID), 0)
        self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE session_id = ?", SID), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM sources WHERE session_id = ? AND state != 'skipped'", SID), 0)


class LogsThatAreNotCopies(Copies):
    def test_two_unrelated_logs_with_one_id_keep_their_own_rows_and_none_is_folded(self):
        """The same sub-agent id under two parent sessions, with different contents (found in the live store): nothing proves them one log."""
        one = self.home / OLD / "projects" / PROJECT / SID / "subagents" / f"{SUB}.jsonl"
        two = self.home / OLD / "projects" / PROJECT / synth.sid(2) / "subagents" / f"{SUB}.jsonl"
        synth.write_jsonl(one, synth.claude_conversation(T0 + 50, 2, cwd=CWD))
        synth.write_jsonl(two, synth.claude_conversation(T0 + 5000, 3, cwd=CWD))
        self.touch(one, 100)
        self.touch(two, 200)
        self.ing.scan()
        self.assertEqual(len(self.holding(SUB)), 2)
        self.assertEqual(self.copy_rows(SUB), [])
        self.assertEqual(self.session(SUB)["current_source_id"], next(r["source_id"] for r in self.holding(SUB) if r["path"] == str(two)), "the one written last")


class StoreThatHoldsBothCopies(Copies):
    """A store built before this rule (the live one): each copy was ingested in full under its own source."""

    def test_the_sweep_after_the_upgrade_folds_the_older_copy_into_the_longer_one(self):
        old, new, tail = self.both_in_full()
        self.assertEqual(len(self.holding()), 2, "the starting point: both copies hold their rows")
        self.assertEqual(self.session()["home"], str(self.home / OLD), "and the session says the first account, as the live store does")
        self.assertGreater(self.totals()["events"], self.alone(first_part() + tail)["events"])
        folded = self.ing.reconcile_copies()
        self.assertEqual(folded, 1)
        self.assertEqual([r["path"] for r in self.holding()], [str(new)])
        self.assertEqual([r["path"] for r in self.copy_rows()], [str(old)])
        self.assertEqual(self.totals(), self.alone(first_part() + tail))
        self.assertEqual((self.session()["home"], self.session()["scope"]), (str(self.home / NEW), "personal"))
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_tool_io WHERE session_id = ?", SID), self.one("SELECT COUNT(DISTINCT tool_use_id) FROM v1_tool_io WHERE session_id = ?", SID))
        self.assertEqual(self.one("SELECT COUNT(*) FROM search WHERE session_id = ?", SID), self.session()["turn_count"])
        kinds = {r["kind"] for r in self.rows("SELECT kind FROM file_events WHERE kind LIKE 'copy_%'")}
        self.assertEqual(kinds, {"copy_folded"})

    def test_the_repaired_store_is_the_store_the_new_code_builds(self):
        _, _, _ = self.both_in_full()
        self.ing.scan()   # the sweep: the repair runs in it
        conn, ing = self.fresh()
        ing.scan()
        self.assertEqual(dump(self.conn)[SID], dump(conn)[SID])
        self.assertEqual(sorted(r["state"] for r in self.source_rows()), ["active", "copy"])

    def test_the_repair_is_done_once_and_costs_nothing_after(self):
        self.both_in_full()
        self.ing.scan()
        total = self.conn.total_changes
        for _ in range(3):
            self.ing.scan()
        self.assertEqual(self.conn.total_changes, total)
        self.assertEqual(self.ing.reconcile_copies(), 0)

    def test_what_only_the_older_copy_held_is_kept_when_the_longer_one_lacks_it(self):
        """Instruction items are one row for each (session, kind, path, hash): the second ingest stored only what the first had not, so the older source holds rows the longer one lacks."""
        old, new, tail = self.both_in_full()
        by_source = self.rows("SELECT source_id, COUNT(*) AS n FROM instruction_items WHERE session_id = ? GROUP BY source_id", SID)
        self.assertEqual(len(by_source), 1, "the starting point: the items are all under the first source")
        total = sum(r["n"] for r in by_source)
        self.ing.reconcile_copies()
        self.assertEqual(self.one("SELECT COUNT(*) FROM instruction_items WHERE session_id = ?", SID), total)
        self.assertEqual({r["source_id"] for r in self.rows("SELECT DISTINCT source_id FROM instruction_items WHERE session_id = ?", SID)}, {self.holding()[0]["source_id"]})

    def test_two_equal_copies_fold_into_the_one_the_session_is_read_from(self):
        old, new, _ = self.both_in_full(equal=True)
        self.assertEqual(len(self.holding()), 2)
        current = self.session()["current_source_id"]
        self.ing.reconcile_copies()
        self.assertEqual([r["source_id"] for r in self.holding()], [current])

    def test_a_store_whose_two_logs_cannot_be_shown_to_be_one_is_left_alone(self):
        one = self.log(OLD)
        two = self.log(NEW)
        synth.write_jsonl(one, first_part())
        synth.write_jsonl(two, [synth.c_owner(), *conversation(T0 + 9000, 3, "zulu")])
        self.touch(one, 100)
        self.touch(two, 200)
        self.ing.scan()
        before = self.totals()
        self.assertEqual(self.ing.reconcile_copies(), 0)
        self.assertEqual(len(self.holding()), 2)
        self.assertEqual(self.totals(), before)

    def test_a_session_whose_logs_are_not_copies_keeps_the_source_it_is_read_from_when_the_sweep_looks(self):
        one = self.home / OLD / "projects" / PROJECT / SID / "subagents" / f"{SUB}.jsonl"
        two = self.home / OLD / "projects" / PROJECT / synth.sid(2) / "subagents" / f"{SUB}.jsonl"
        synth.write_jsonl(one, synth.claude_conversation(T0 + 50, 2, cwd=CWD))
        synth.write_jsonl(two, synth.claude_conversation(T0 + 5000, 3, cwd=CWD))
        self.touch(one, 100)
        self.touch(two, 200)
        self.ing.scan()
        older = next(r["source_id"] for r in self.holding(SUB) if r["path"] == str(one))
        self.conn.execute("UPDATE sessions SET current_source_id = ? WHERE session_id = ?", (older, SUB))
        self.ing.copies_seen.clear()
        self.assertEqual(self.ing.reconcile_copies(), 0)
        self.assertEqual(self.session(SUB)["current_source_id"], older, "the repair changes the sessions it folds, not the ones it only looks at")

    def test_a_longer_copy_that_is_gone_leaves_nothing_to_compare_the_older_one_with_and_both_keep_their_rows(self):
        old, new, tail = self.both_in_full()
        new.rename(new.with_suffix(".moved"))
        self.ing.scan()   # the new copy goes log_gone; the older copy is a prefix of it, which its stored hashes can still say only when the file is there
        gone = [r for r in self.source_rows() if r["state"] == "log_gone"]
        self.assertEqual(len(gone), 1)
        # nothing to compare the older source with once the longer file is gone: both keep their rows (the store never drops what it cannot prove it holds elsewhere)
        self.assertEqual(len(self.holding()), 2)


class AnOlderWriterComesBack(Copies):
    """The daemon runs from a checkout and restarts when its code changes: it can be rolled back to the ingest as it was before this rule (the fixture), and come forward again."""

    def followed(self):
        """A copy that grew, followed by the rows: the new path holds them, the old path is a copy."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 2, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        return old, new

    def test_the_ingest_before_this_rule_leaves_a_followed_copy_alone(self):
        old, new = self.followed()
        shown = self.shown()
        self.assertEqual(self.older_sweeps(), [(0, 0)] * 3, "no file is ingested and no row is written, sweep after sweep")
        self.assertEqual(self.shown(), shown, "the session is still read from the source that holds its rows, the pages show the same turns")
        total = self.conn.total_changes
        for _ in range(3):
            self.assertEqual(self.ing.scan().changed, 0)
        self.assertEqual(self.conn.total_changes, total, "and this code finds nothing to repair when it comes back")

    def test_the_ingest_before_this_rule_leaves_a_folded_store_alone(self):
        self.both_in_full()
        self.ing.scan()   # the repair
        self.assertEqual(len(self.copy_rows()), 1)
        shown = self.shown()
        self.assertEqual(self.older_sweeps(), [(0, 0)] * 3)
        self.assertEqual(self.shown(), shown)
        self.assertEqual(self.ing.scan().changed, 0)
        self.assertEqual(self.shown(), shown)

    def test_a_log_that_grows_under_the_ingest_before_this_rule_is_read_on_by_this_code_afterwards(self):
        old, new = self.followed()
        synth.append_jsonl(new, conversation(T0 + 600, 1, "charlie"))
        self.touch(new, 400)
        self.assertEqual(self.older_sweeps(1)[0][0], 1, "the grown log is ingested, as it always was")
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(new)])
        self.assertEqual(self.totals(), self.alone(first_part() + conversation(T0 + 300, 2, "bravo") + conversation(T0 + 600, 1, "charlie")))
        self.assertEqual(self.session()["turn_count"], self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID))

    def test_a_copy_file_the_ingest_before_this_rule_read_in_full_is_folded_back_when_this_code_comes_back(self):
        """The old copy is brought up to date by copying the new one over it. The ingest before this rule takes a skipped file that changed as a log of its own, and two sources hold
        every row of the session; this code folds one into the other, and the session is read from the one that is written now."""
        old, new = self.followed()
        shutil.copyfile(new, old)
        self.touch(old, 500)
        self.assertEqual(self.older_sweeps(1)[0][0], 1)
        self.assertEqual(len(self.holding()), 2, "the starting point: the older ingest holds both")
        self.ing.scan()
        self.assertEqual([r["path"] for r in self.holding()], [str(old)])
        self.assertEqual([r["path"] for r in self.copy_rows()], [str(new)])
        self.assertEqual((self.session()["home"], self.session()["current_source_id"]), (str(self.home / OLD), self.holding()[0]["source_id"]))
        self.assertEqual(self.totals(), self.alone(first_part() + conversation(T0 + 300, 2, "bravo")))

    def test_a_session_whose_current_source_holds_no_rows_is_pointed_at_the_one_that_does_when_a_process_starts(self):
        old, new = self.followed()
        holder = self.holding()[0]["source_id"]
        self.conn.execute("UPDATE sessions SET current_source_id = ?, turn_count = 0, event_count = 0 WHERE session_id = ?", (self.copy_rows()[0]["source_id"], SID))
        self.assertEqual(self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID), 0, "the starting point: the pages read the source that holds nothing")
        started = ingest.Ingester(self.conn, self.settings, self.home)   # a process that starts: its first sweep looks at every session
        started.scan()
        self.assertEqual(self.session()["current_source_id"], holder)
        self.assertEqual(self.session()["turn_count"], self.one("SELECT COUNT(*) FROM v1_turns WHERE session_id = ?", SID))
        self.assertGreater(self.session()["turn_count"], 0)


class ALogThatMovesOrIsRewrittenWhileItIsRead(Copies):
    def test_a_log_moved_to_the_other_folder_is_not_marked_gone(self):
        """`mv` between the folders: the old path is gone in the same sweep that finds the new one, and the source that follows the log to its new path is not the log that went."""
        old = self.old_copy()
        new = self.log(NEW)
        new.parent.mkdir(parents=True, exist_ok=True)
        old.rename(new)
        self.ing.scan()
        self.assertEqual(self.session()["log_state"], "present")
        self.assertEqual([(r["path"], r["state"]) for r in self.source_rows()], [(str(new), "active")])
        self.assertEqual(self.rows("SELECT kind FROM file_events WHERE kind = 'gone'"), [])
        self.assertEqual(self.session()["home"], str(self.home / NEW))

    def test_a_log_moved_and_written_in_the_same_sweep_is_not_marked_gone(self):
        old = self.old_copy()
        new = self.log(NEW)
        new.parent.mkdir(parents=True, exist_ok=True)
        old.rename(new)
        tail = conversation(T0 + 300, 1, "bravo")
        synth.append_jsonl(new, tail)
        self.touch(new, 300)
        result = self.ing.scan()
        self.assertEqual((self.session()["log_state"], result.gone), ("present", 0))
        self.assertEqual([(r["path"], r["state"]) for r in self.source_rows()], [(str(new), "active")])
        self.assertEqual(self.totals(), self.alone(first_part() + tail))

    def test_a_log_that_is_really_gone_is_still_marked_gone(self):
        old = self.old_copy()
        old.rename(old.with_suffix(".moved"))
        result = self.ing.scan()
        self.assertEqual((self.session()["log_state"], result.gone), ("gone", 1))

    def test_a_file_rewritten_between_the_two_reads_of_an_adopt_is_read_as_a_log_of_its_own(self):
        """`place` finds the file extends the log the rows came from; before the read, another writer replaces it with a different log of the same id. The rows of the first log stay
        with the first log, and the new log is read from its start as a source of its own (a source that held two logs' events and the second one's turns lost the first's)."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        owner = self.holding()[0]["source_id"]
        placed = copies.place

        def place_then_rewrite(conn, harness, session_id, path, stat, machine=""):
            found = placed(conn, harness, session_id, path, stat, machine)
            if found[0] == "adopt":
                synth.write_jsonl(Path(path), [synth.c_owner(), *conversation(T0 + 9000, 6, "zulu")])
            return found

        copies.place = place_then_rewrite
        try:
            self.ing.scan()
        finally:
            copies.place = placed
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE source_id = ? AND text LIKE '%zulu%'", owner), 0, "no event of the second log in the first log's source")
        self.assertEqual(self.one("SELECT COUNT(*) FROM turns WHERE source_id = ? AND input LIKE '%alpha question%'", owner), 4, "the first log's turns are where they were")
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE source_id = ? AND text LIKE '%alpha%'", owner), self.one("SELECT COUNT(*) FROM events WHERE source_id = ? AND text LIKE '%alpha%' AND offset < ?",
                                                                                                                              owner, self.holding()[0]["cursor_offset"]))
        self.assertEqual(self.rows("SELECT kind FROM file_events WHERE source_id = ? AND kind IN ('replaced', 'truncated')", owner), [], "nothing says the first log was replaced: it was not")
        held = {r["path"]: r for r in self.holding()}
        self.assertEqual(set(held), {str(old), str(new)})
        self.assertEqual(self.one("SELECT COUNT(*) FROM turns WHERE source_id = ? AND input LIKE '%zulu question%'", held[str(new)]["source_id"]), 6)
        for _ in range(2):   # and the sweeps after it find nothing more to do wrong
            self.ing.scan()
        self.assertEqual(self.one("SELECT COUNT(*) FROM turns WHERE source_id = ? AND input LIKE '%alpha question%'", owner), 4)
        self.assertEqual(self.one("SELECT COUNT(*) FROM events WHERE source_id = ? AND text LIKE '%zulu%'", owner), 0)


class WhatMustNeverBeCalledACopy(Copies):
    """The checks that keep a diverged or unrelated file from being taken for a copy, which would leave rows nobody holds: each of these fails if the check it names is weakened."""

    def held(self, word: str) -> int:
        return self.one("SELECT COUNT(*) FROM turns t JOIN sources s ON s.source_id = t.source_id WHERE t.session_id = ? AND s.state IN ('active', 'log_gone') AND t.input LIKE ?", SID, f"%{word}%")

    def test_a_shorter_copy_that_diverged_is_not_called_a_copy(self):
        """The first account's file is written again, by less than the second account's file grew: it is shorter than the owner and not its prefix (same_start looks at the end of
        the shorter file, not only at the heads)."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 4, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        synth.append_jsonl(old, conversation(T0 + 600, 1, "kilo"))
        self.touch(old, 400)
        self.assertLess(old.stat().st_size, new.stat().st_size)
        self.ing.scan()
        self.assertEqual(self.held("kilo question"), 1, "the shorter branch's turn is held by a source that has rows")

    def test_a_shorter_file_that_is_not_a_prefix_of_a_gone_log_is_read(self):
        """The longer log is gone, a shorter file of the same id appears that is not what the store read of it: nothing proves it a copy (relation checks what the store read)."""
        one = self.log(OLD)
        synth.write_jsonl(one, first_part() + conversation(T0 + 300, 4, "bravo"))
        self.touch(one, 100)
        self.ing.scan()
        one.rename(one.with_suffix(".moved"))
        self.ing.scan()
        two = self.log(NEW)
        synth.write_jsonl(two, first_part() + conversation(T0 + 600, 1, "kilo"))
        self.touch(two, 300)
        self.ing.scan()
        self.assertEqual(self.held("kilo question"), 1)

    def test_two_equal_length_copies_that_diverged_are_not_folded(self):
        """A store holding two copies in full that diverged by the same number of bytes: equal cursors, equal heads, different tails (covers compares the tails too)."""
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        synth.append_jsonl(old, conversation(T0 + 300, 1, "delta"))   # the same length as "bravo"
        self.touch(new, 300)
        self.touch(old, 250)
        self.assertEqual(old.stat().st_size, new.stat().st_size)
        place = copies.place
        copies.place = lambda *args, **kwargs: ("own", None)
        self.ing.reconcile_copies = lambda result=None: 0
        try:
            self.ing.scan()
        finally:
            copies.place = place
            del self.ing.reconcile_copies
        self.assertEqual(len(self.holding()), 2)
        self.ing.copies_seen.clear()
        self.assertEqual(self.ing.reconcile_copies(), 0)
        self.assertEqual((self.held("bravo question"), self.held("delta question")), (1, 1))

    def test_a_file_longer_than_its_owner_is_not_adopted_when_it_is_not_what_the_store_read(self):
        """The log grew on disk after it was read (not yet ingested) and a longer file has the same start and the same end as the log is now, but differs inside what the store read:
        the rows may not follow it (relation checks that the file starts with what was read, before it says adopt)."""
        old = self.old_copy()
        cursor = self.holding()[0]["cursor_offset"]
        self.assertGreater(cursor, 4096 + 256 + 100, "the change below is neither in the head nor in the end the two files are compared by")
        synth.append_jsonl(old, conversation(T0 + 300, 1, "bravo"))   # the log has grown: not ingested yet
        self.touch(old, 300)
        data = bytearray(old.read_bytes())
        data[cursor - 100] = (data[cursor - 100] + 1) % 256
        other = self.log(NEW)
        other.parent.mkdir(parents=True, exist_ok=True)
        other.write_bytes(bytes(data))
        self.touch(other, 400)
        self.assertEqual(other.stat().st_size, old.stat().st_size)
        self.assertEqual(copies.place(self.conn, "claude", SID, str(other), os.stat(other)), ("own", None), "as long as the log, newer, and not the log the store read")
        synth.append_jsonl(other, conversation(T0 + 600, 1, "kilo"))
        self.touch(other, 400)
        self.assertGreater(other.stat().st_size, old.stat().st_size)
        self.assertEqual(copies.place(self.conn, "claude", SID, str(other), os.stat(other)), ("own", None), "longer than the log")

    def test_a_file_is_not_called_a_copy_of_a_log_whose_file_is_no_longer_what_the_store_read(self):
        """The file at the owner's path was replaced by another log of the same id, longer, and its ingest has not happened (it failed this sweep): a shorter file that starts like the
        new log is a copy of nothing the store holds, and is read (relation and fold check that the owner's file still holds what the owner's rows came from)."""
        old = self.old_copy()
        zulu = [synth.c_owner(), *conversation(T0 + 9000, 8, "zulu")]
        synth.write_jsonl(old, zulu)
        self.touch(old, 150)
        prefix = self.log(NEW)
        synth.write_jsonl(prefix, zulu[:6])
        self.touch(prefix, 200)
        self.assertLess(prefix.stat().st_size, old.stat().st_size)
        self.assertEqual(copies.place(self.conn, "claude", SID, str(prefix), os.stat(prefix)), ("own", None))

    def test_a_file_is_not_called_a_copy_of_a_log_whose_start_was_rewritten_in_place(self):
        """The same, when only the start of the owner's file changed (its length and its end did not): the check looks at the head the store hashed as well as at the end."""
        old = self.old_copy()
        data = bytearray(old.read_bytes())
        data[20] = (data[20] + 1) % 256
        old.write_bytes(bytes(data))
        self.touch(old, 150)
        cut = data.rindex(b"\n", 0, len(data) // 2) + 1
        prefix = self.log(NEW)
        prefix.parent.mkdir(parents=True, exist_ok=True)
        prefix.write_bytes(bytes(data[:cut]))
        self.touch(prefix, 200)
        self.assertLess(prefix.stat().st_size, old.stat().st_size)
        self.assertEqual(copies.place(self.conn, "claude", SID, str(prefix), os.stat(prefix)), ("own", None))

    def test_two_sources_are_not_folded_when_the_longer_ones_file_is_no_longer_what_it_read(self):
        old, new, tail = self.both_in_full()
        synth.write_jsonl(new, first_part() + conversation(T0 + 800, 2, "other"))   # the longer source's file now has the same start and another end
        self.touch(new, 700)
        self.assertEqual(self.ing.reconcile_copies(), 0)
        self.assertEqual(len(self.holding()), 2, "nothing is dropped from a source whose file cannot show it holds what was dropped")


class Readers(Copies):
    def test_the_python_search_reads_the_session_s_current_source_only(self):
        old = self.old_copy()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        synth.append_jsonl(old, conversation(T0 + 600, 1, "xylophone"))   # a branch of the older copy, which is not the one that is read
        self.touch(old, 250)
        self.ing.scan()
        self.assertEqual(self.session()["home"], str(self.home / NEW))
        self.assertEqual(search.search(self.conn, "xylophone"), [], "the branch the session is not read from is archive, as a replaced generation's rows are")
        self.assertEqual([hit["session_id"] for hit in search.search(self.conn, "bravo question")], [SID])

    def test_the_head_of_a_session_is_read_from_one_source(self):
        """asks.clear_time reads the first HEAD_RECORDS records of a session: with two sources holding the same records it read each of them twice and saw half as far."""
        from rstore import asks
        opening = [synth.c_owner()] + [synth.c_user(f"meta note {n}", T0 + n, cwd=CWD, isMeta=True) for n in range(1, 46)]
        opening.append(synth.c_user("<command-name>/clear</command-name>\n<command-message>clear</command-message>", T0 + 60, cwd=CWD))
        old = self.log(OLD)
        synth.write_jsonl(old, opening + conversation(T0 + 100, 1, "alpha"))
        self.touch(old, 100)
        self.ing.scan()
        new = self.copy(old, NEW, 200)
        synth.append_jsonl(new, conversation(T0 + 300, 1, "bravo"))
        self.touch(new, 300)
        self.ing.scan()
        synth.append_jsonl(old, conversation(T0 + 600, 1, "charlie"))   # the two copies diverge: both keep their rows
        self.touch(old, 250)
        self.ing.scan()
        self.assertEqual(len(self.holding()), 2)
        self.assertIsNotNone(asks.clear_time(self.conn, SID), "the /clear that opened the session is within its first 80 records")


if __name__ == "__main__":
    unittest.main()
