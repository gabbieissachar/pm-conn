"""Open asks in the store (rstore/asks.py, asks_parity.py, marks.py): the derivation is the builder's own over the stored turns, a conversation is a chain of sessions,
the feed Conn reads, the marks both devices share, the parity job against the glance feed, and the daemon wiring.

Run from the repo root:
  python3 -m unittest discover -s setup/transcript-reader/store/tests -p 'test_asks.py'
"""

from __future__ import annotations

import json
import os
import time
import unittest
from pathlib import Path
from unittest import mock

import synth
from base import StoreCase
from lab import Lab
from rstore import asks, asks_parity, builder, config, daemon, forget, marks, schema
from rstore.db import connect as db_connect, transaction as db_transaction

bp = builder.bp
T0 = synth.T0
CLEAR = "<command-name>/clear</command-name>\n<command-message>clear</command-message>\n<command-args></command-args>"
ASKING = "I found two ways to do it. Which one do you want, A or B?"


def say_session(home: Path, n: int, records: list[dict]) -> str:
    sid = synth.sid(n)
    synth.write_jsonl(synth.claude_path(home, sid), records)
    return sid


def asking_session(base: float, question: str = ASKING, cwd: str = "/work/alpha") -> list[dict]:
    """One message of the captain's and a reply that asks something."""
    return [synth.c_user("Start on the change", base, cwd=cwd), synth.c_say(question, base + 5, cwd=cwd)]


def builder_record(path: Path, ids: list[str]) -> dict:
    """What the reader's builder says of the conversation, from the log itself: the glance record (build_prototype.conversation_summary) over the same functions."""
    exchanges = bp.parsed_log(path, None)["exchanges"]
    bp.mark_asks(exchanges)
    session = {"home": "h", "id": ids[-1], "ids": ids, "file": str(path), "where": "", "exchanges": exchanges}
    bp.mark_sheets([session])
    return bp.conversation_summary(session)[1]


class AsksCase(StoreCase):
    def bind(self, session_id: str, pane: str = "w1:p1", herdr: str = "demo", life: str = "1", at: float = T0) -> None:
        self.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES (?, ?, ?, ?, 'claude', 'pid_record', ?)",
                          (herdr, life, pane, session_id, at))

    def make(self, settings: config.Settings, clock) -> daemon.Daemon:
        """A daemon over a stand-in Herdr with no sessions: nothing real is asked of the machine's own Herdr, whose panes would otherwise be bound in the store."""
        lab = Lab(self.home)
        self.addCleanup(lab.close)
        d = daemon.Daemon(config.paths(self.root), settings, self.home, client=lab.client(), proc_start=lab.proc_start, alive=lab.alive, subscribe=False, clock=clock)
        self.addCleanup(d.conn.close)
        return d

    def glance_file(self, conversations: list[dict]) -> Path:
        path = self.root / "glance.json"
        path.write_text(json.dumps({"as_of": time.time() + 3600, "version": 1, "conversations": conversations}))
        return path

    def herdr_pane(self, session_id: str, pane: str = "w1:p1", herdr: str = "demo") -> None:
        """What Herdr's own report named the pane's session (the daemon keeps it in `panes.herdr_value`)."""
        self.conn.execute("INSERT OR IGNORE INTO herdr_lives(herdr_session, life, first_seen, last_seen) VALUES (?, '1', ?, ?)", (herdr, T0, T0))
        self.conn.execute("INSERT INTO panes(herdr_session, life, pane_id, herdr_value, first_seen, last_seen) VALUES (?, '1', ?, ?, ?, ?)", (herdr, pane, session_id, T0, T0))

    def derive(self, session_id: str, now: float | None = None) -> dict | None:
        asks.refresh(self.conn, [session_id], clock=lambda: now or T0 + 10_000, force=True)
        return self.conn.execute("SELECT * FROM ask_state WHERE conv_id = ?", (asks.head_of(self.conn, session_id),)).fetchone()


class TheDerivation(AsksCase):
    def test_an_open_ask_is_the_builders_own_answer_over_the_same_log(self):
        sid = say_session(self.home, 1, synth.claude_conversation())
        self.ing.scan()
        row = self.derive(sid)
        theirs = builder_record(synth.claude_path(self.home, sid), [sid])
        self.assertGreaterEqual(theirs["open_asks"], 1, "the fixture holds a reply that asks")
        self.assertEqual((row["open_asks"], row["ask_uid"], row["ask_at"], json.loads(row["ask_lines"]), json.loads(row["ask_tags"])),
                         (theirs["open_asks"], theirs["ask"]["uid"], theirs["ask"]["at"], theirs["ask"]["lines"], theirs["ask"]["tags"]))
        self.assertEqual((row["wake_at"], row["message_at"], row["last_at"]), (theirs["wake_at"], theirs["message_at"], theirs["last"]))

    def test_a_message_of_yours_after_the_ask_makes_it_quiet_and_the_view_lists_only_open_ones(self):
        sid = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.assertEqual(self.derive(sid)["open_asks"], 1)
        self.assertEqual([r["session_id"] for r in self.rows("SELECT session_id FROM v1_open_asks")], [sid])
        synth.append_jsonl(synth.claude_path(self.home, sid), [synth.c_user("B please", T0 + 60), synth.c_say("Doing B.", T0 + 65)])
        self.ing.scan()
        self.assertEqual(self.derive(sid)["open_asks"], 0)
        self.assertEqual(self.rows("SELECT * FROM v1_open_asks"), [])

    def test_the_same_basis_is_not_derived_twice_and_a_new_turn_is(self):
        sid = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        first = asks.refresh(self.conn, [sid], clock=lambda: T0 + 100)
        again = asks.refresh(self.conn, [sid], clock=lambda: T0 + 200)
        self.assertEqual((first["changed"], again["changed"]), (1, 0))
        self.assertEqual(self.one("SELECT derived_at FROM ask_state"), T0 + 100, "an unchanged conversation is left alone")
        synth.append_jsonl(synth.claude_path(self.home, sid), [synth.c_user("B please", T0 + 60), synth.c_say("Doing B.", T0 + 65)])
        self.ing.scan()
        self.assertEqual(asks.refresh(self.conn, [sid], clock=lambda: T0 + 300)["changed"], 1)

    def test_a_sub_agent_and_a_log_the_builder_does_not_read_have_no_conversation(self):
        sid = say_session(self.home, 1, asking_session(T0))
        pi = synth.sid(5)
        synth.write_jsonl(synth.pi_path(self.home, pi), synth.pi_conversation(pi))
        self.ing.scan()
        asks.refresh(self.conn, [sid, pi], clock=lambda: T0 + 100)
        self.assertEqual([r["conv_id"] for r in self.rows("SELECT conv_id FROM ask_state")], [sid])

    def test_the_feed_record_survives_a_codex_session(self):
        sid = synth.sid(2)
        synth.write_jsonl(synth.codex_path(self.home, sid), synth.codex_conversation(sid))
        self.ing.scan()
        asks.refresh(self.conn, [sid], clock=lambda: T0 + 100)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state WHERE conv_id = ?", sid), 1)


class TheChain(AsksCase):
    def test_a_session_that_opened_with_clear_continues_the_one_the_clear_left(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_say("Fresh.", T0 + 101)])
        self.ing.scan()
        self.assertEqual(asks.chain_of(self.conn, asks.head_of(self.conn, a)), [a, b])
        self.assertEqual(asks.head_of(self.conn, a), b)
        row = self.derive(a)
        self.assertEqual(row["conv_id"], b, "the conversation is named by its newest session")
        self.assertEqual(row["open_asks"], 1, "nothing of yours came after the ask, in either session: it is still open (the store's old rule looked at the newest session only)")
        self.assertEqual(json.loads(row["chain"]), [a, b])
        self.assertEqual(row["ask_session"], a, "the ask is in the older session's log: the scope of a request from the phone is judged by that session")
        self.assertEqual(self.rows("SELECT session_id, ask_session FROM v1_open_asks"), [{"session_id": b, "ask_session": a}])

    def test_a_message_in_the_new_session_quiets_the_old_ask(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_user("Fresh start", T0 + 101), synth.c_say("Ok.", T0 + 102)])
        self.ing.scan()
        self.assertEqual(self.derive(a)["open_asks"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 1, "one conversation, not one for each session")

    def test_a_session_that_only_quotes_the_clear_command_later_is_not_a_cleared_one(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user("Fresh start in the same folder", T0 + 100), synth.c_say("Ok.", T0 + 101),
                                       synth.c_user("Why does it print " + CLEAR + " at all?", T0 + 110), synth.c_say("Because.", T0 + 111)])
        self.ing.scan()
        self.assertIsNone(asks.clear_time(self.conn, b))
        self.assertEqual(asks.chain_of(self.conn, b), [b], "the builder's rule: the first message of a session has to be the command")
        c = say_session(self.home, 3, [synth.c_user(CLEAR, T0 + 200), synth.c_say("Fresh.", T0 + 201)])
        self.ing.scan()
        self.assertEqual(asks.clear_time(self.conn, c), T0 + 200)

    def test_a_clear_in_another_folder_is_not_a_chain(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100, cwd="/work/beta"), synth.c_say("Fresh.", T0 + 101, cwd="/work/beta")])
        self.ing.scan()
        self.assertEqual(asks.chain_of(self.conn, b), [b])

    def test_a_restart_in_the_same_pane_soon_after_continues_the_session(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user("Back again", T0 + 200), synth.c_say("Ready.", T0 + 201)])
        self.ing.scan()
        self.bind(a, at=T0)
        self.conn.execute("UPDATE bindings SET valid_to = ? WHERE session_id = ?", (T0 + 190, a))
        self.bind(b, at=T0 + 195)
        self.assertEqual(asks.chain_of(self.conn, b), [a, b])
        late = say_session(self.home, 3, [synth.c_user("Much later", T0 + 5000), synth.c_say("Ready.", T0 + 5001)])
        self.ing.scan()
        self.conn.execute("UPDATE bindings SET valid_to = ? WHERE session_id = ?", (T0 + 4990, b))
        self.bind(late, at=T0 + 4995)
        self.assertEqual(asks.chain_of(self.conn, late), [late], "past the restart window it is another conversation")

    def test_a_turn_a_later_session_repeats_is_counted_once(self):
        records = asking_session(T0)
        a = say_session(self.home, 1, records)
        copy = [dict(record) for record in records]
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), *copy])
        self.ing.scan()
        chain = [a, b]
        exchanges = asks.conversation_exchanges(self.conn, chain)
        uids = [e["uid"] for e in exchanges if e.get("uid")]
        self.assertEqual(len(uids), len(set(uids)))

    def test_an_ask_a_fork_copies_after_its_opening_summary_is_counted_once(self):
        summary = synth.c_user("This session is being continued from a previous conversation that ran out of context.", T0 + 5, isCompactSummary=True)
        ask = synth.c_say("Which one do you want, A or B?", T0 + 10)
        a = say_session(self.home, 1, [synth.c_user("Fix it", T0), summary, ask])
        b = say_session(self.home, 2, [summary, ask, synth.c_say("Should I merge it now?", T0 + 200)])
        self.ing.scan()
        exchanges = asks.conversation_exchanges(self.conn, [a, b])
        self.assertEqual([(e["_session"], e["reply"]) for e in exchanges if e.get("reply")],
                         [(a, "Which one do you want, A or B?"), (b, "Should I merge it now?")])

    def test_an_ask_a_fork_writes_in_the_turn_it_copied_is_counted(self):
        copied = [synth.c_user("Fix it", T0), synth.c_say("Which one do you want, A or B?", T0 + 10)]
        a = say_session(self.home, 1, copied)
        b = say_session(self.home, 2, [*copied, synth.c_say("Should I merge it now?", T0 + 200)])
        self.ing.scan()
        exchanges = asks.conversation_exchanges(self.conn, [a, b])
        self.assertEqual([(e["_session"], e["reply"]) for e in exchanges if e.get("verdict") == "needs-you"],
                         [(a, "Which one do you want, A or B?"), (b, "Should I merge it now?")])

    def test_the_copied_ask_is_counted_once_without_reading_the_parent_log(self):
        summary = synth.c_user("This session is being continued from a previous conversation that ran out of context.", T0 + 5, isCompactSummary=True)
        ask = synth.c_say("Which one do you want, A or B?", T0 + 10)
        a = say_session(self.home, 1, [synth.c_user("Fix it", T0), summary, ask])
        later = [record for n in range(50) for record in (synth.c_user(f"more {n}", T0 + 1000 + 2 * n), synth.c_say("Ok.", T0 + 1001 + 2 * n))]
        b = say_session(self.home, 2, [summary, ask, synth.c_say("Should I merge it now?", T0 + 200), *later])
        self.ing.scan()
        synth.claude_path(self.home, a).unlink()
        read = []
        whole = builder.bp.iter_jsonl

        def counted(path):
            for record in whole(path):
                read.append(path)
                yield record

        with mock.patch.object(builder.bp, "iter_jsonl", counted):
            exchanges = asks.conversation_exchanges(self.conn, [a, b])
        self.assertEqual([(e["_session"], e["reply"]) for e in exchanges if e.get("verdict") == "needs-you"],
                         [(a, "Which one do you want, A or B?"), (b, "Should I merge it now?")])
        self.assertLessEqual(len(read), 4, "the fork is read to the message after the turn it continued, and no further")


class TheFeed(AsksCase):
    def test_a_live_pane_with_an_open_ask_is_one_entry_and_a_pane_that_closed_is_none(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.derive(a)
        self.assertEqual(asks.build_feed(self.conn, T0 + 100)["asks"], [], "no live pane runs it")
        self.bind(a)
        feed = asks.build_feed(self.conn, T0 + 100)
        self.assertEqual([(e["pane_id"], e["herdr"], e["session"], e["older"], e["lines"]) for e in feed["asks"]], [("w1:p1", "demo", a, False, ["I found two ways to do it. Which one do you want, A or B?"])])
        self.assertTrue(feed["asks"][0]["message"], "the asking turn's id, for the address Conn opens")
        self.assertEqual(feed["source"], "store")
        self.conn.execute("UPDATE bindings SET valid_to = ?", (T0 + 50,))
        self.assertEqual(asks.build_feed(self.conn, T0 + 100)["asks"], [])

    def test_an_ask_over_a_day_old_is_older_and_the_pane_of_any_session_of_the_chain_counts(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_say("Fresh.", T0 + 101)])
        self.ing.scan()
        self.bind(a)   # Herdr still names the earlier session of the pane
        self.derive(a)
        entry = asks.build_feed(self.conn, T0 + 2 * 86400)["asks"][0]
        self.assertEqual((entry["session"], entry["older"]), (b, True))

    def test_entries_are_newest_ask_first(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, asking_session(T0 + 500, question="Should I merge it now?", cwd="/work/beta"))
        self.ing.scan()
        for sid, pane in ((a, "w1:p1"), (b, "w1:p2")):
            self.derive(sid)
            self.bind(sid, pane=pane)
        self.assertEqual([e["session"] for e in asks.build_feed(self.conn, T0 + 1000)["asks"]], [b, a])

    def test_the_writer_writes_when_the_content_changes_and_at_least_every_refresh_and_never_a_partial_file(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.bind(a)
        self.derive(a)
        path = self.root / "open-asks.json"
        writer = asks.FeedWriter(path, refresh_s=5.0)
        self.assertTrue(writer.tick(self.conn, T0 + 100))
        first = json.loads(path.read_text())
        self.assertEqual(len(first["asks"]), 1)
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        self.assertFalse(writer.tick(self.conn, T0 + 101), "nothing changed, and not yet time")
        self.assertTrue(writer.tick(self.conn, T0 + 106), "five seconds: a reader can tell a live daemon by the clock")
        marks.apply(self.conn, {"kind": "ask_read", "key": "k", "state": "read", "at": T0 + 107, "device": "mac"}, T0 + 107)
        self.assertTrue(writer.tick(self.conn, T0 + 107), "a mark is a change")
        self.assertEqual(json.loads(path.read_text())["marks"][0]["key"], "k")
        self.assertEqual([n for n in os.listdir(self.root) if n.endswith(".partial")], [])


class TheMarks(AsksCase):
    def setUp(self):
        super().setUp()
        self.spool = self.root / "marks-spool"

    def mark(self, key="k1", state="read", at=None, device="mac"):
        return marks.write_spool(self.spool, "ask_read", key, state, at if at is not None else time.time(), device)

    def test_a_dropped_mark_is_applied_and_its_file_is_taken(self):
        path = self.mark("demo\x1fw1:p1\x1fturn-1", at=T0 + 5)
        result = marks.drain(self.conn, self.spool, T0 + 6)
        self.assertEqual(result, {"files": 1, "applied": 1, "rejected": 0})
        self.assertFalse(path.exists())
        self.assertEqual(self.rows("SELECT kind, mark_key, state, device FROM v1_marks"), [{"kind": "ask_read", "mark_key": "demo\x1fw1:p1\x1fturn-1", "state": "read", "device": "mac"}])

    def test_the_later_mark_wins_in_whatever_order_the_files_arrive(self):
        now = time.time()
        self.mark(state="unread", at=now - 5, device="phone")
        self.mark(state="read", at=now - 10, device="mac")   # older, taken second: it does not bring the read state back over the unread one
        marks.drain(self.conn, self.spool, now)
        self.assertEqual(self.rows("SELECT state, device FROM marks"), [{"state": "unread", "device": "phone"}])
        self.mark(state="read", at=now - 1)
        marks.drain(self.conn, self.spool, now)
        self.assertEqual(self.one("SELECT state FROM marks"), "read")

    def test_what_is_not_a_mark_is_moved_aside_and_counted_never_applied(self):
        self.spool.mkdir(mode=0o700)
        bad = {"not-json.json": "{", "wrong-kind.json": json.dumps({"v": 1, "kind": "other", "key": "k", "state": "read", "at": 1.0}),
               "no-key.json": json.dumps({"v": 1, "kind": "ask_read", "key": "", "state": "read", "at": 1.0}),
               "far-future.json": json.dumps({"v": 1, "kind": "ask_read", "key": "k", "state": "read", "at": time.time() + 10 * 86400}),
               "big.json": "x" * 5000, "state.json": json.dumps({"v": 1, "kind": "ask_read", "key": "k", "state": "maybe", "at": 1.0})}
        for name, text in bad.items():
            (self.spool / name).write_text(text)
        result = marks.drain(self.conn, self.spool, time.time())
        self.assertEqual((result["applied"], result["rejected"]), (0, len(bad)))
        self.assertEqual(sorted(os.listdir(self.spool / "rejected")), sorted(bad))
        self.assertEqual(self.one("SELECT COUNT(*) FROM marks"), 0)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'marks_rejected'"), len(bad))

    def test_old_marks_are_dropped_and_a_missing_spool_is_nothing(self):
        self.assertEqual(marks.drain(self.conn, self.root / "nowhere", T0), {"files": 0, "applied": 0, "rejected": 0})
        now = time.time()
        marks.apply(self.conn, {"kind": "ask_read", "key": "old", "state": "read", "at": now - 90 * 86400, "device": "mac"}, now)
        self.mark("new", at=now)
        marks.drain(self.conn, self.spool, now)
        self.assertEqual([r["mark_key"] for r in self.rows("SELECT mark_key FROM marks")], ["new"])

    def test_a_mark_is_in_the_feed_for_conn(self):
        now = time.time()
        self.mark("demo\x1fw1:p1\x1fturn-1", at=now)
        marks.drain(self.conn, self.spool, now)
        entry = asks.build_feed(self.conn, now)["marks"][0]
        self.assertEqual((entry["key"], entry["state"], entry["device"]), ("demo\x1fw1:p1\x1fturn-1", "read", "mac"))


class TheParity(AsksCase):
    def glance(self, conversations: list[dict], as_of: float | None = None) -> Path:
        as_of = time.time() + 3600 if as_of is None else as_of   # built after every log write of the test (the store's last_change is a real file time)
        path = self.root / "glance.json"
        path.write_text(json.dumps({"as_of": as_of, "version": 1, "conversations": conversations}))
        return path

    def test_agreeing_conversations_are_one_clean_run(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user("Fine", T0 + 10, cwd="/work/beta"), synth.c_say("Done.", T0 + 12, cwd="/work/beta")])
        self.ing.scan()
        path = self.glance([builder_record(synth.claude_path(self.home, sid), [sid]) for sid in (a, b)])
        run = asks_parity.run(self.conn, path, trigger="manual", clock=lambda: T0 + 2000)
        row = self.rows("SELECT * FROM ask_parity_runs WHERE run_id = ?", run)[0]
        self.assertEqual((row["conversations"], row["agree"], row["differ"], row["unexplained"]), (2, 2, 0, 0))
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches"), [])
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 2, "a conversation the builder lists is derived when the store has not yet")

    def test_a_difference_is_stored_with_both_values_and_the_cause(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a])
        record["ask"]["lines"] = ["Something the builder says that the store does not"]
        run = asks_parity.run(self.conn, self.glance([record]), clock=lambda: T0 + 2000)
        mismatch = self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ?", run)[0]
        self.assertEqual((mismatch["field"], mismatch["cause"], mismatch["status"]), ("ask_lines", "derivation", "unexplained"))
        self.assertIn("Something the builder says", mismatch["glance_value"])
        self.assertIn("two ways", mismatch["store_value"])
        self.assertEqual(self.rows("SELECT unexplained, differ FROM ask_parity_runs WHERE run_id = ?", run), [{"unexplained": 1, "differ": 1}])

    def test_adjudicating_a_difference_keeps_it_explained_when_it_is_seen_again(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a])
        record["open_asks"] = 3
        path = self.glance([record])
        first = asks_parity.run(self.conn, path, clock=lambda: T0 + 2000)
        mismatch_id = self.rows("SELECT mismatch_id FROM ask_parity_mismatches WHERE run_id = ?", first)[0]["mismatch_id"]
        self.assertTrue(asks_parity.explain(self.conn, mismatch_id, "the builder counted an ask the store folds"))
        second = asks_parity.run(self.conn, path, clock=lambda: T0 + 2300)
        self.assertEqual(self.rows("SELECT status, explanation FROM ask_parity_mismatches WHERE run_id = ?", second),
                         [{"status": "explained", "explanation": "the builder counted an ask the store folds"}])
        self.assertEqual(self.one("SELECT unexplained FROM ask_parity_runs WHERE run_id = ?", second), 0)
        self.assertEqual(asks_parity.report(self.conn, 3.0, now=T0 + 3000)["unexplained"], [])

    def test_a_chain_the_store_cannot_see_is_recorded_and_explained_while_the_asks_agree_and_unexplained_when_they_do_not(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, [synth.c_user("Fresh start", T0 + 100, cwd="/work/beta"), synth.c_say("Ok.", T0 + 101, cwd="/work/beta")])
        self.ing.scan()
        # The builder chained b after a (a handoff file, a bridge link: what the store cannot see) and its answer is the same: the ask a asked is quiet because b has a message of yours.
        chained = builder_record(synth.claude_path(self.home, b), [a, b])
        chained["open_asks"], chained["ask"] = 0, None
        run = asks_parity.run(self.conn, self.glance([chained]), clock=lambda: T0 + 2000)
        self.assertEqual(self.rows("SELECT field, cause, status FROM ask_parity_mismatches WHERE run_id = ?", run), [{"field": "ids", "cause": "chain_only", "status": "unexplained"}],
                         "the job never explains a difference itself: a chain that differs counts in the gate until a person has looked at it")
        self.assertEqual(self.one("SELECT unexplained FROM ask_parity_runs WHERE run_id = ?", run), 1)
        self.assertEqual(asks_parity.explain_where(self.conn, "a handoff file the store cannot see; the older ask is settled", conv=b, cause="chain_only"), 1)
        again = asks_parity.run(self.conn, self.glance([chained]), clock=lambda: T0 + 2100)
        self.assertEqual(self.one("SELECT unexplained FROM ask_parity_runs WHERE run_id = ?", again), 0, "the adjudication holds while both values are the same")
        # Another answer, from the builder's own chain: the store's shorter chain is the cause, and that is a defect to adjudicate.
        chained["open_asks"] = 1
        chained["ask"] = {"at": T0 + 5, "uid": "x" * 8, "lines": ["From the first session"], "tags": []}
        run = asks_parity.run(self.conn, self.glance([chained]), clock=lambda: T0 + 2300)
        found = {(m["field"], m["cause"], m["status"]) for m in self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ?", run)}
        self.assertIn(("ids", "chain", "unexplained"), found)
        self.assertIn(("open_asks", "derivation", "unexplained"), found, "the builder's chain here would still say no ask: the derivation is the cause")

    def test_a_conversation_whose_logs_moved_after_the_glance_is_skipped_not_compared(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a])
        record["open_asks"] = 9
        old = self.glance([record], as_of=1.0)
        run = asks_parity.run(self.conn, old, clock=lambda: T0 + 2000)
        row = self.rows("SELECT conversations, skipped, differ FROM ask_parity_runs WHERE run_id = ?", run)[0]
        self.assertEqual((row["conversations"], row["skipped"], row["differ"]), (0, 1, 0))

    def test_a_missing_or_unknown_feed_is_no_run(self):
        self.assertIsNone(asks_parity.run(self.conn, self.root / "none.json"))
        bad = self.root / "bad.json"
        bad.write_text(json.dumps({"version": 2, "conversations": []}))
        self.assertIsNone(asks_parity.run(self.conn, bad))


class ForgetAndLevels(AsksCase):
    def test_the_levels_are_additive_and_in_their_numbers(self):
        self.assertEqual(schema.additive_level(self.conn), 15)
        tables = {r["name"] for r in self.rows("SELECT name FROM sqlite_master WHERE type = 'table'")}
        self.assertTrue({"ask_state", "ask_chain", "turn_lines", "ask_parity_runs", "ask_parity_mismatches", "marks"} <= tables)
        views = {r["name"] for r in self.rows("SELECT name FROM sqlite_master WHERE type = 'view'")}
        self.assertTrue({"v1_open_asks", "v1_marks"} <= views)

    def test_forgetting_a_session_takes_its_conversation_and_its_lines_and_the_other_session_is_derived_again_without_it(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_say("Fresh.", T0 + 101)])
        self.ing.scan()
        self.derive(a)
        self.conn.execute("INSERT OR REPLACE INTO turn_lines(source_id, idx, session_id, lines) VALUES (1, 999, ?, '{}')", (a,))
        self.assertEqual(self.one("SELECT open_asks FROM ask_state"), 1)
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_chain"), 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM turn_lines WHERE session_id = ?", a), 0)
        self.derive(b)
        self.assertEqual(self.one("SELECT open_asks FROM ask_state"), 0, "the ask of the forgotten session is gone with it")
        self.assertNotIn(ASKING[:20], json.dumps(self.rows("SELECT * FROM ask_state")))

    def test_the_parity_jobs_stored_values_of_a_conversation_go_with_a_session_of_its_chain_and_a_forgotten_session_is_never_compared_again(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_say("Fresh.", T0 + 101)])
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a, b])   # the builder's own record of the chain (the log that holds the ask), then a line it does not share
        record["ask"]["lines"] = ["Lines the builder says"]
        glance = self.root / "glance.json"
        glance.write_text(json.dumps({"as_of": time.time() + 3600, "version": 1, "conversations": [record]}))
        run = asks_parity.run(self.conn, glance, clock=lambda: T0 + 2000)
        self.assertTrue(self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ? AND field = 'ask_lines'", run), "the difference was stored, with both texts")
        forget.forget(self.conn, a, vacuum=False)   # a is in the chain, not the head: the conversation is b
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches"), [], "no stored text of a conversation that held the forgotten session")
        again = asks_parity.run(self.conn, glance, clock=lambda: T0 + 2300)
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ?", again), [])
        self.assertEqual(self.rows("SELECT conversations, skipped FROM ask_parity_runs WHERE run_id = ?", again), [{"conversations": 0, "skipped": 1}])


class TheFeedAfterAForget(AsksCase):
    def test_the_forget_command_writes_the_feed_again_so_no_line_of_the_session_stays_in_the_file(self):
        import contextlib
        import io
        from rstore import cli
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.bind(a)
        self.derive(a)
        feed = self.root / "open-asks.json"
        asks.FeedWriter(feed).tick(self.conn, T0 + 100)
        self.assertIn("two ways to do it", feed.read_text())
        self.conn.close()
        old = os.environ.get("CONN_READER_STORE_DIR")
        os.environ["CONN_READER_STORE_DIR"] = str(self.root)
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(cli.main(["forget", a, "--note", "test"]), 0)
        finally:
            if old is None:
                os.environ.pop("CONN_READER_STORE_DIR", None)
            else:
                os.environ["CONN_READER_STORE_DIR"] = old
        self.assertNotIn("two ways to do it", feed.read_text(), "the file Conn reads no longer holds the forgotten session's ask")
        self.assertEqual(json.loads(feed.read_text())["asks"], [])
        self.conn = db_connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)   # the case's own cleanup closes the connection it made, which this one replaced


class TheReviewOfTheBranch(AsksCase):
    """What the contrarian review of the branch found (data/reader-s2b-asks-review/report.md), each with its test."""

    # ---- M1: a forget of a session that only the builder's chain names
    def test_m1_a_forget_takes_the_parity_rows_whose_builder_chain_names_the_session_though_the_stores_chain_does_not(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, [synth.c_user("Fresh start", T0 + 100, cwd="/work/beta"), synth.c_say("Ok.", T0 + 101, cwd="/work/beta")])
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a, b])   # the builder chained b after a (a handoff file the store cannot see), and the ask it shows is a's
        self.assertEqual(asks.chain_of(self.conn, b), [b], "the store's chain does not hold a")
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        kept = self.rows("SELECT field, store_value, glance_value, builder_chain FROM ask_parity_mismatches WHERE run_id = ?", run)
        self.assertTrue(any("two ways to do it" in (r["glance_value"] or "") for r in kept), "the builder's ask text was stored with the difference")
        self.assertTrue(all(json.loads(r["builder_chain"]) == [a, b] for r in kept), "and the builder's chain with every row")
        forget.forget(self.conn, a, vacuum=False)
        left = self.rows("SELECT * FROM ask_parity_mismatches WHERE store_value LIKE ? OR glance_value LIKE ? OR builder_chain LIKE ? OR conv_id = ?", "%two ways%", f"%{a}%", f"%{a}%", a)
        self.assertEqual(left, [], "nothing of the forgotten session's ask text or id stays in the parity job's rows")
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches"), [])

    def test_m1_the_text_of_a_difference_that_names_the_session_in_the_store_value_goes_too(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.derive(a)
        record = builder_record(synth.claude_path(self.home, a), [a])
        record["ask"]["lines"] = ["The builder says another line"]
        asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        self.assertTrue(self.rows("SELECT * FROM ask_parity_mismatches WHERE store_value LIKE '%two ways%'"), "the store's own text is in a row")
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches WHERE store_value LIKE '%two ways%' OR glance_value LIKE '%builder says%'"), [])

    # ---- S1: the final rows, both ways, keyed by pane, with Herdr's own report
    def test_s1_the_rows_conn_would_show_are_compared_both_ways_by_pane(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        self.ing.scan()
        self.bind(a)
        self.herdr_pane(a)
        self.derive(a)
        record = builder_record(synth.claude_path(self.home, a), [a])
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        row = self.rows("SELECT panes, panes_agree, unexplained FROM ask_parity_runs WHERE run_id = ?", run)[0]
        self.assertEqual((row["panes"], row["panes_agree"], row["unexplained"]), (1, 1, 0))

    def test_s1_a_pane_the_store_binds_differently_from_herdrs_report_is_a_missing_row_and_an_extra_one(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        self.ing.scan()
        self.bind(a, pane="w1:p1")
        self.herdr_pane(a, pane="w1:p2")   # Herdr says the session runs in p2; the store's identity says p1
        self.derive(a)
        record = builder_record(synth.claude_path(self.home, a), [a])
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        found = {(r["field"], r["cause"], r["pane"]) for r in self.rows("SELECT field, cause, pane FROM ask_parity_mismatches WHERE run_id = ?", run)}
        self.assertEqual(found, {("feed_missing", "feed", "demo|w1:p2"), ("extra", "pane", "demo|w1:p1")})
        self.assertEqual(self.one("SELECT unexplained FROM ask_parity_runs WHERE run_id = ?", run), 2)

    def test_s1_a_store_row_for_a_conversation_the_builder_does_not_list_is_extra_and_not_listed(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, asking_session(T0 + 30, question="Should I merge it?", cwd="/work/beta"))
        self.ing.scan()
        for sid, pane in ((a, "w1:p1"), (b, "w1:p2")):
            self.bind(sid, pane=pane)
            self.herdr_pane(sid, pane=pane)
            self.derive(sid)
        listed = builder_record(synth.claude_path(self.home, a), [a])
        run = asks_parity.run(self.conn, self.glance_file([listed]), clock=lambda: T0 + 2000)
        self.assertEqual([(r["field"], r["cause"], r["conv_id"]) for r in self.rows("SELECT field, cause, conv_id FROM ask_parity_mismatches WHERE run_id = ?", run)], [("extra", "not_listed", b)])

    def test_s1_explaining_needs_a_name_and_holds_only_for_the_values_it_was_made_on(self):
        with self.assertRaises(ValueError):
            asks_parity.explain_where(self.conn, "everything is fine")
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        record = builder_record(synth.claude_path(self.home, a), [a])
        record["ask"]["lines"] = ["First line"]
        path = self.glance_file([record])
        run = asks_parity.run(self.conn, path, clock=lambda: T0 + 2000)
        self.assertEqual(asks_parity.explain_where(self.conn, "looked at it", conv=a), 1)
        record["ask"]["lines"] = ["A different line the builder says now"]
        again = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2300)
        self.assertEqual(self.rows("SELECT status FROM ask_parity_mismatches WHERE run_id = ?", again), [{"status": "unexplained"}], "another value is another difference")

    # ---- S3: the feed's cost follows the live panes, and the table is kept to what is wanted
    def test_s3_old_open_asks_no_live_pane_reaches_are_not_read_for_the_feed_and_are_pruned(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.bind(a)
        self.derive(a)
        for n in range(300):
            self.conn.execute("INSERT INTO ask_state(conv_id, chain, open_asks, ask_at, ask_lines, basis, derived_at, last_at) VALUES (?, ?, 1, ?, '[\"old\"]', 'x', ?, ?)",
                              (f"old-{n}", json.dumps([f"old-{n}"]), T0 - 90 * 86400, T0, T0 - 90 * 86400))
            self.conn.execute("INSERT INTO ask_chain(conv_id, session_id, pos) VALUES (?, ?, 0)", (f"old-{n}", f"old-{n}"))
        feed = asks.build_feed(self.conn, T0 + 100)
        self.assertEqual([e["session"] for e in feed["asks"]], [a], "stale rows do not reach the feed")
        plan = " ".join(str(r[3]) for r in self.conn.execute("EXPLAIN QUERY PLAN " + asks.LIVE_CONVERSATIONS))
        self.assertNotIn("ask_state_open", plan, "the query starts from the live panes, not from every open ask")
        self.assertNotIn("SCAN c", plan, "and does not read every row of ask_chain")
        self.assertIn("ask_chain_session", plan)
        removed = asks.prune(self.conn, T0 + 10, window_days=30)
        self.assertEqual(removed["conversations"], 300)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 1, "the live pane's conversation stays")
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_chain WHERE conv_id LIKE 'old-%'"), 0)

    def test_n1_parity_runs_past_their_keep_go_with_their_differences(self):
        self.conn.execute("INSERT INTO ask_parity_runs(run_id, at, trigger) VALUES (1, ?, 'timer')", (T0 - 40 * 86400,))
        self.conn.execute("INSERT INTO ask_parity_runs(run_id, at, trigger) VALUES (2, ?, 'timer')", (T0,))
        self.conn.execute("INSERT INTO ask_parity_mismatches(run_id, conv_id, field) VALUES (1, 'a', 'ids'), (2, 'b', 'ids')")
        self.assertEqual(asks.prune(self.conn, T0 + 10, 30)["parity_runs"], 1)
        self.assertEqual([r["conv_id"] for r in self.rows("SELECT conv_id FROM ask_parity_mismatches")], ["b"])

    # ---- S6: one conversation that fails does not stop or drop the others
    def test_s6_a_conversation_that_fails_is_counted_and_the_rest_of_the_call_goes_on(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, asking_session(T0 + 5, question="Should I merge it?", cwd="/work/beta"))
        self.ing.scan()
        real = asks.derive

        def derive(conn, chain):
            if chain[-1] == a:
                raise RuntimeError("the rules cannot read this one")
            return real(conn, chain)
        asks.derive = derive
        try:
            result = asks.refresh(self.conn, sorted([a, b]), clock=lambda: T0 + 100)
        finally:
            asks.derive = real
        self.assertEqual(result["errors"], [(a, "RuntimeError")])
        self.assertEqual([r["conv_id"] for r in self.rows("SELECT conv_id FROM ask_state")], [b], "the other conversation was derived")
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'asks_derive:RuntimeError'"), 1)

    def test_s6_the_daemon_tries_a_failed_conversation_again_and_the_others_are_not_dropped(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, asking_session(T0 + 5, question="Should I merge it?", cwd="/work/beta"))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 10]
        d = self.make(settings, lambda: clock[0])
        real = asks.derive
        broken = {"on": True}

        def derive(conn, chain):
            if broken["on"] and chain[-1] == a:
                raise RuntimeError("boom")
            return real(conn, chain)
        asks.derive = derive
        try:
            stats = d.tick()
            self.assertEqual([sid for sid, _ in stats["asks"]["errors"]], [a])
            self.assertEqual([r[0] for r in d.conn.execute("SELECT conv_id FROM ask_state")], [b])
            self.assertIn(a, d.ask_retry)
            broken["on"] = False
            clock[0] += 5
            d.tick()
            self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0], 1, "not yet: a retry waits its ten seconds")
            clock[0] += 10
            d.tick()
        finally:
            asks.derive = real
        self.assertEqual(sorted(r[0] for r in d.conn.execute("SELECT conv_id FROM ask_state")), sorted([a, b]), "retried, with no change to its log")
        self.assertNotIn(a, d.ask_retry)

    # ---- S7: the stamp names the code that is loaded, and the daemon's restart stamp covers it
    def test_s7_the_rules_stamp_is_made_of_the_loaded_code_and_not_of_the_files_on_disk(self):
        real = Path.read_bytes

        def refuse(self):
            raise AssertionError("the stamp must not read files")
        Path.read_bytes = refuse
        try:
            first = asks.rules_stamp()
            self.assertEqual(first, asks.rules_stamp())
        finally:
            Path.read_bytes = real

    def test_s7_the_daemons_restart_stamp_covers_the_typed_overlay_and_the_answer_sheet_parser(self):
        import shutil
        import tempfile
        folder = Path(tempfile.mkdtemp(prefix="proto-"))
        for name in ("build_prototype.py", "tool_steps.py", "typed_asks.py", "typed_lines.py", "build_questionnaire.py"):
            shutil.copy(builder.PROTOTYPE / name, folder / name)
        original = daemon.builder.PROTOTYPE
        daemon.builder.PROTOTYPE = folder
        try:
            before = daemon.code_stamp()
            for name in ("build_questionnaire.py", "typed_asks.py", "typed_lines.py"):
                with open(folder / name, "a") as handle:
                    handle.write("\n# a landing that touches only this file\n")
                after = daemon.code_stamp()
                self.assertNotEqual(before, after, name)
                before = after
        finally:
            daemon.builder.PROTOTYPE = original

    # ---- S5: what an older build's forget left behind
    def test_s5_a_daemon_start_removes_the_ask_rows_of_a_session_an_older_forget_took(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, [synth.c_user("Fresh", T0 + 100, cwd="/work/beta"), synth.c_say("Ok.", T0 + 101, cwd="/work/beta")])
        self.ing.scan()
        self.derive(a)
        record = builder_record(synth.claude_path(self.home, a), [a, b])
        record["ask"]["lines"] = ["The builder's line"]
        asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        self.conn.execute("INSERT OR REPLACE INTO turn_lines(source_id, idx, session_id, lines) VALUES (1, 998, ?, '{}')", (a,))
        # an older build's forget: the session, its turns and its tombstone, and nothing of the tables it did not know
        self.conn.execute("DELETE FROM turns WHERE session_id = ?", (a,))
        self.conn.execute("DELETE FROM sessions WHERE session_id = ?", (a,))
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES (?, ?)", (a, T0 + 3000))
        self.assertTrue(self.rows("SELECT * FROM ask_state"))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=1e9, sweep_seconds=1e9, asks_enabled=True, asks_sweep_ms_per_tick=0.0)
        d = self.make(settings, lambda: T0 + 4000)
        d.start()
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state WHERE conv_id = ?", (a,)).fetchone()[0], 0)
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_chain WHERE session_id = ?", (a,)).fetchone()[0], 0)
        self.assertEqual([r[0] for r in d.conn.execute("SELECT conv_id FROM ask_state")], [b], "the conversation of the other session, which the parity job derived, stays")
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM turn_lines WHERE session_id = ?", (a,)).fetchone()[0], 0)
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_parity_mismatches").fetchone()[0], 0, "the parity job's rows go too, the builder's text with them")

    def test_s5_the_node_api_may_read_the_derived_asks_only_while_the_stamp_names_the_running_code(self):
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=1e9, sweep_seconds=1e9, asks_enabled=True, asks_serve=True, asks_sweep_ms_per_tick=0.0)
        d = self.make(settings, lambda: T0)
        d.start()
        stamp = lambda key: d.conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        self.assertEqual(stamp("asks_stamp")[0], stamp("daemon_code_stamp")[0])
        d.conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('daemon_code_stamp', 'an older build wrote this at its start')")   # a rollback: older code does not know asks_stamp
        self.assertNotEqual(stamp("asks_stamp")[0], stamp("daemon_code_stamp")[0])

    # ---- S2: nothing runs on landing; the setting turns it on and off without a restart
    def test_s2_with_the_default_settings_the_daemon_derives_nothing_writes_no_feed_and_keeps_no_state(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        d = self.make(config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001), lambda: T0 + 10)
        self.assertFalse(config.Settings().asks_enabled)
        stats = d.tick()
        self.assertEqual(stats["files"], 1, "the ingest still runs")
        self.assertFalse(any(key.startswith("asks") for key in stats))
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0], 0)
        self.assertFalse((self.root / "open-asks.json").exists())
        self.assertEqual(d.ask_dirty, set(), "nothing is queued for work that does not run")
        self.assertIsNone(d.conn.execute("SELECT value FROM meta WHERE key = 'asks_stamp'").fetchone())

    def test_s2_the_setting_is_followed_within_a_reconcile_period_and_turning_it_off_takes_the_feed_away(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        where = config.paths(self.root)
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0, reconcile_seconds=60.0)
        clock = [T0 + 10]
        d = self.make(settings, lambda: clock[0])
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (a, T0))
        d.tick()
        self.assertFalse((self.root / "open-asks.json").exists())
        on = config.Settings(**{**{k: getattr(settings, k) for k in ("firstmate_homes", "capture_backfill_ms_per_tick", "hot_scan_seconds", "sweep_seconds", "asks_min_interval_s", "asks_sweep_ms_per_tick", "reconcile_seconds")}, "asks_enabled": True})
        config.save_settings(where, on)
        clock[0] += 61
        stats = d.tick()
        self.assertEqual(stats.get("asks_settings"), {"enabled": True})
        clock[0] += 1
        d.tick()
        self.assertEqual([e["pane_id"] for e in json.loads((self.root / "open-asks.json").read_text())["asks"]], ["w1:p1"])
        self.assertIsNone(d.conn.execute("SELECT value FROM meta WHERE key = 'asks_stamp'").fetchone(), "derived and fed, but not served: the Node API keeps its old rule until asks_serve is on")
        config.save_settings(where, config.Settings(**{**on.__dict__, "asks_serve": True}))
        clock[0] += 61
        self.assertEqual(d.tick().get("asks_settings"), {"enabled": True})
        self.assertEqual(d.conn.execute("SELECT value FROM meta WHERE key = 'asks_stamp'").fetchone()[0], d.stamp, "asks_serve names the derived rows to the Node API")
        config.save_settings(where, config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0, reconcile_seconds=60.0))
        clock[0] += 61
        self.assertEqual(d.tick().get("asks_settings"), {"enabled": False})
        self.assertFalse((self.root / "open-asks.json").exists(), "a feed nobody refreshes would hold ask lines for no one")
        self.assertIsNone(d.conn.execute("SELECT value FROM meta WHERE key = 'asks_stamp'").fetchone())

    def test_s2_a_busy_conversation_is_derived_at_most_every_interval_and_the_first_change_at_once(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=5.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 10]
        d = self.make(settings, lambda: clock[0])
        self.assertIn("asks", d.tick(), "the first change is derived at once")
        synth.append_jsonl(synth.claude_path(self.home, a), [synth.c_user("one", T0 + 50), synth.c_say("two?", T0 + 51)])
        clock[0] += 1
        self.assertNotIn("asks", d.tick(), "a second change within the interval waits")
        self.assertIn(a, d.ask_dirty)
        clock[0] += 5
        stats = d.tick()
        self.assertIn("asks", stats)
        self.assertEqual(d.ask_dirty, set())

    # ---- S8: the typed overlay reads what the builder reads
    def test_s8_the_typed_context_is_the_builders_the_fleet_home_its_parent_the_ids_and_the_extra_homes(self):
        import tempfile
        main = Path(tempfile.mkdtemp(prefix="fm-main-"))
        mate = Path(tempfile.mkdtemp(prefix="fm-mate-"))
        (main / "data").mkdir()
        (main / "data" / "secondmates.md").write_text(f"- leader-x - a leader (home: {mate}; scope: x)\n")
        a = say_session(self.home, 1, [synth.c_user("Go", T0, cwd=str(mate / "sub")), synth.c_say("Which one?", T0 + 5, cwd=str(mate / "sub"))])
        b = say_session(self.home, 2, [synth.c_user("Go", T0, cwd=str(main)), synth.c_say("Which one?", T0 + 5, cwd=str(main))])
        c = say_session(self.home, 3, [synth.c_user("Go", T0, cwd="/somewhere/else"), synth.c_say("Which one?", T0 + 5, cwd="/somewhere/else")])
        self.ing.scan()
        asks.configure(typed=True, main_home=str(main))
        self.addCleanup(asks.configure)
        old = os.environ.get("CONN_READER_TYPED_HOMES")
        os.environ["CONN_READER_TYPED_HOMES"] = "/lab/extra"
        self.addCleanup(lambda: os.environ.pop("CONN_READER_TYPED_HOMES", None) if old is None else os.environ.__setitem__("CONN_READER_TYPED_HOMES", old))
        for sid, homes, home_id in ((a, [mate, main, Path("/lab/extra")], "leader-x"), (b, [main, Path("/lab/extra")], "main"), (c, [main, Path("/lab/extra")], "main")):
            ctx = asks.typed_context(self.conn, [sid])
            self.assertEqual(([str(h) for h in ctx.homes], ctx.home_id, ctx.chain_ids), ([str(h) for h in homes], home_id, {sid}))
            self.assertTrue(ctx.settings.render)

    def test_s8_the_flag_and_the_prose_off_homes_come_from_the_stores_settings_and_are_part_of_the_stamp(self):
        before = asks.rules_stamp()
        asks.configure(typed=True)
        self.addCleanup(asks.configure)
        on = asks.rules_stamp()
        asks.configure(typed=True, prose_off={"main"})
        self.assertEqual(len({before, on, asks.rules_stamp()}), 3)
        self.assertEqual(asks.typed_settings().prose_off, frozenset({"main"}))

    def test_s8_a_home_in_prose_off_silences_its_prose_only_asks_as_the_builder_does(self):
        import tempfile
        main = Path(tempfile.mkdtemp(prefix="fm-main-"))
        a = say_session(self.home, 1, [synth.c_user("Go", T0, cwd=str(main)), synth.c_say(ASKING, T0 + 5, cwd=str(main))])
        self.ing.scan()
        asks.configure(typed=False, main_home=str(main))
        self.addCleanup(asks.configure)
        self.assertEqual(self.derive(a)["open_asks"], 1)
        asks.configure(typed=True, prose_off={"main"}, main_home=str(main))
        quiet = self.derive(a)
        self.assertEqual(quiet["open_asks"], 0, "the home whose records are typed only does not count a prose ask")
        import typed_asks
        exchanges = bp.parsed_log(synth.claude_path(self.home, a), None)["exchanges"]
        bp.mark_asks(exchanges)
        typed_asks.annotate_exchanges(exchanges, typed_asks.Context([main], [a], "main", settings_=typed_asks.Settings(True, frozenset({"main"}))))
        self.assertEqual(sum(1 for e in exchanges if e.get("verdict") == "needs-you" and e.get("ask_state") == "open"), 0, "and the builder says the same")


class TheRecheck(AsksCase):
    """What the re-check of the fixes found (data/reader-s2b-asks-recheck/report.md): the parity rows and forget, and the pane comparison."""

    def three_cleared(self):
        """a asks; b and c each open with /clear in the same folder, so the store's chain is [a, b, c] (or [a, b] before c)."""
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_user(CLEAR, T0 + 100), synth.c_say("Fresh.", T0 + 101)])
        self.ing.scan()
        return a, b

    def add_c(self, a, b):
        c = say_session(self.home, 3, [synth.c_user(CLEAR, T0 + 200), synth.c_say("Fresh again.", T0 + 201)])
        self.ing.scan()
        asks.refresh(self.conn, [c], clock=lambda: T0 + 5000)
        self.assertEqual(json.loads(self.one("SELECT chain FROM ask_state WHERE conv_id = ?", c)), [a, b, c], "the store's head moved to the new session")
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state WHERE conv_id = ?", b), 0, "and the old head's rows went")
        return c

    def nothing_names(self, session_id: str, text: str = "two ways") -> list:
        return self.rows("SELECT * FROM ask_parity_mismatches WHERE store_value LIKE ? OR glance_value LIKE ? OR store_value LIKE ? OR glance_value LIKE ? OR builder_chain LIKE ? OR store_chain LIKE ? OR conv_id = ?",
                         f"%{text}%", f"%{text}%", f"%{session_id}%", f"%{session_id}%", f"%{session_id}%", f"%{session_id}%", session_id)

    # ---- M1b: the store's chain as it was when the row was written
    def test_m1b_a_forget_takes_the_rows_of_a_session_only_the_stores_chain_held_after_the_head_moved(self):
        a, b = self.three_cleared()
        record = builder_record(synth.claude_path(self.home, b), [b])   # the builder's chain is the shorter one: it shows no ask
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        rows = self.rows("SELECT field, store_value, store_chain FROM ask_parity_mismatches WHERE run_id = ?", run)
        self.assertTrue(any(r["field"] == "ask_lines" and "two ways" in r["store_value"] for r in rows), "the store's text of a's ask is in a row")
        self.assertTrue(all(json.loads(r["store_chain"]) == [a, b] for r in rows), "and the store's chain with it")
        self.add_c(a, b)
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.nothing_names(a), [], "the head moved, ask_chain no longer says: the stored chain finds the rows")

    def test_m1b_an_extra_pane_row_goes_too_after_the_head_moves(self):
        a, b = self.three_cleared()
        self.bind(b)
        self.herdr_pane(b)
        asks.refresh(self.conn, [b], clock=lambda: T0 + 1000, force=True)
        run = asks_parity.run(self.conn, self.glance_file([]), clock=lambda: T0 + 2000)   # the builder lists nothing: the store's row is extra
        extra = self.rows("SELECT field, cause, store_value FROM ask_parity_mismatches WHERE run_id = ?", run)
        self.assertEqual([(r["field"], r["cause"]) for r in extra], [("extra", "not_listed")])
        self.assertIn("two ways", extra[0]["store_value"])
        self.add_c(a, b)
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.nothing_names(a), [])

    def test_m1b_a_conversation_that_was_pruned_leaves_nothing_behind_either(self):
        a, b = self.three_cleared()
        record = builder_record(synth.claude_path(self.home, b), [b])
        asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        self.assertEqual(asks.prune(self.conn, T0 + 100 * 86400, window_days=30)["conversations"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_chain"), 0)
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.nothing_names(a), [])

    # ---- M2: the pane comparison never writes a forgotten session back
    def test_m2_the_pane_comparison_after_a_forget_stores_nothing_of_the_forgotten_session(self):
        a, b = self.three_cleared()
        self.bind(b)
        self.herdr_pane(b)
        record = builder_record(synth.claude_path(self.home, a), [a, b])   # the glance keeps listing the conversation, with a's ask, until the log is gone
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches"), [])
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ?", run), [], "no feed_missing row with the forgotten ask text")
        self.assertEqual(self.nothing_names(a), [])
        row = self.rows("SELECT panes, skipped FROM ask_parity_runs WHERE run_id = ?", run)[0]
        self.assertEqual((row["panes"], row["skipped"] >= 1), (0, True), "the pane is skipped and counted")

    def test_m2_a_pane_whose_store_chain_holds_a_forgotten_session_is_skipped_too(self):
        a, b = self.three_cleared()
        self.bind(b)
        self.herdr_pane(b)
        asks.refresh(self.conn, [b], clock=lambda: T0 + 1000, force=True)   # the store shows a's ask on the pane through the chain [a, b]
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES (?, ?)", (a, T0 + 1500))   # forgotten, as another process left it, with the conversation row not yet cleaned
        run = asks_parity.run(self.conn, self.glance_file([]), clock=lambda: T0 + 2000)
        self.assertEqual(self.rows("SELECT * FROM ask_parity_mismatches WHERE run_id = ?", run), [], "the extra row that would carry the forgotten text is not written")

    # ---- S-b: a start's clean-up does not delete a difference the soak exists to find
    def test_sb_the_start_up_clean_up_keeps_an_unexplained_pane_difference_for_a_session_the_store_does_not_hold(self):
        unknown = synth.sid(9)   # the builder lists it and Herdr runs it; the store never ingested its log
        self.herdr_pane(unknown, pane="w1:p9")
        record = {"id": unknown, "ids": [unknown], "home": "h", "where": "", "last": T0, "wake_at": None, "message_at": None, "open_asks": 1,
                  "ask": {"at": T0 + 5, "uid": "turn-abcdef", "lines": ["Which one?"], "tags": []}}
        run = asks_parity.run(self.conn, self.glance_file([record]), clock=lambda: T0 + 2000)
        self.assertEqual([(r["field"], r["status"]) for r in self.rows("SELECT field, status FROM ask_parity_mismatches WHERE run_id = ?", run)], [("feed_missing", "unexplained")])
        asks.reconcile(self.conn)
        self.assertEqual(len(asks_parity.report(self.conn, 3.0, now=T0 + 3000)["unexplained"]), 1, "still there for a person to adjudicate")

    # ---- N-f: an adjudication of a chain difference follows the sessions that differ
    def test_nf_an_adjudicated_chain_difference_holds_while_the_same_sessions_differ_though_the_conversation_goes_on(self):
        a = say_session(self.home, 1, asking_session(T0, cwd="/work/alpha"))
        b = say_session(self.home, 2, [synth.c_user("Fresh start", T0 + 100, cwd="/work/beta"), synth.c_say("Ok.", T0 + 101, cwd="/work/beta")])
        self.ing.scan()
        first = builder_record(synth.claude_path(self.home, b), [a, b])
        first["open_asks"], first["ask"] = 0, None
        asks_parity.run(self.conn, self.glance_file([first]), clock=lambda: T0 + 2000)
        self.assertEqual(asks_parity.explain_where(self.conn, "a handoff file", conv=b, cause="chain_only"), 1)
        c = say_session(self.home, 3, [synth.c_user(CLEAR, T0 + 200, cwd="/work/beta"), synth.c_say("Fresh again.", T0 + 201, cwd="/work/beta")])
        self.ing.scan()
        second = builder_record(synth.claude_path(self.home, c), [a, b, c])
        second["open_asks"], second["ask"] = 0, None
        again = asks_parity.run(self.conn, self.glance_file([second]), clock=lambda: T0 + 2300)
        self.assertEqual(self.rows("SELECT field, cause, status FROM ask_parity_mismatches WHERE run_id = ?", again), [{"field": "ids", "cause": "chain_only", "status": "explained"}],
                         "the same session (a) is what differs, in a conversation with a new head")
        third = builder_record(synth.claude_path(self.home, c), [say_session(self.home, 4, asking_session(T0 + 300, cwd="/work/gamma")), b, c])   # another session differs
        third["open_asks"], third["ask"] = 0, None
        later = asks_parity.run(self.conn, self.glance_file([third]), clock=lambda: T0 + 2600)
        self.assertEqual(self.one("SELECT unexplained FROM ask_parity_runs WHERE run_id = ?", later), 1)

    # ---- N-a, N-b, N-e
    def test_na_a_call_that_fails_as_a_whole_is_tried_again_too(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 10]
        d = self.make(settings, lambda: clock[0])
        real = asks.refresh
        asks.refresh = lambda *args, **kwargs: (_ for _ in ()).throw(RuntimeError("the whole call"))
        try:
            d.tick()
        finally:
            asks.refresh = real
        self.assertIn(a, d.ask_retry)
        clock[0] += 12
        d.tick()
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0], 1)
        self.assertNotIn(a, d.ask_retry)

    def test_nb_a_hand_run_derives_with_the_stores_typed_settings(self):
        import contextlib
        import io
        from rstore import cli
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        where = config.paths(self.root)
        config.save_settings(where, config.Settings(typed_prose_off=["main"], typed_asks=True))
        self.conn.close()
        old = os.environ.get("CONN_READER_STORE_DIR")
        os.environ["CONN_READER_STORE_DIR"] = str(self.root)
        self.addCleanup(asks.configure)
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(cli.main(["asks", "refresh", "--session", a]), 0)
        finally:
            if old is None:
                os.environ.pop("CONN_READER_STORE_DIR", None)
            else:
                os.environ["CONN_READER_STORE_DIR"] = old
        self.assertEqual((asks.typed_settings().render, asks.typed_settings().prose_off), (True, frozenset({"main"})))
        self.conn = db_connect(where.db)
        self.addCleanup(self.conn.close)   # the case's own cleanup closes the connection it made, which this one replaced

    def test_ne_a_feed_left_by_an_earlier_on_period_is_removed_when_a_daemon_starts_with_the_asks_off(self):
        left = self.root / "open-asks.json"
        left.write_text('{"asks": [{"lines": ["an old ask"]}]}')
        partial = self.root / ".open-asks.json.123.partial"
        partial.write_text("{}")
        self.conn.close()
        self.make(config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=1e9, sweep_seconds=1e9), lambda: T0)
        self.assertFalse(left.exists() or partial.exists())


class TheTypedLines(AsksCase):
    def test_the_ingest_keeps_what_the_typed_ask_code_read_and_a_replaced_window_replaces_it(self):
        ack = {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "call-ack", "content": "WAKE_ACK: nothing-new through=4\n"}]},
               "timestamp": synth.iso(T0 + 12), "cwd": "/work/alpha", "sessionId": "x", "uuid": synth.uid("u", 99)}
        records = [synth.c_user("go", T0), synth.c_tool("Bash", {"command": "bin/fm-wake-drain.sh --ack-through 4"}, T0 + 10, "call-ack"), ack,
                   synth.c_say("Nothing new.", T0 + 14)]
        sid = say_session(self.home, 1, records)
        self.ing.scan()
        stored = self.rows("SELECT idx, lines FROM turn_lines WHERE session_id = ?", sid)
        self.assertTrue(stored, "a turn whose tool output printed the wake marker has typed lines")
        self.assertEqual(json.loads(stored[0]["lines"]).get("ack"), {"verdict": "nothing-new", "through": 4})
        synth.append_jsonl(synth.claude_path(self.home, sid), [synth.c_user("again", T0 + 100), synth.c_say("Sure.", T0 + 101)])
        self.ing.scan()
        again = self.rows("SELECT idx, lines FROM turn_lines WHERE session_id = ?", sid)
        self.assertEqual(len({r["idx"] for r in again}), len(again), "one row for a turn, whatever the window re-derived")


class TheTypedOverlay(AsksCase):
    """The overlay is computed once, in this derivation: with its flag on the store says what the builder says over the same log (a wake-up turn that Firstmate's own
    marker calls "nothing new" is folded and its restated ask stops counting), and with it off the folds are not applied."""

    def records(self) -> list[dict]:
        ack_result = {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "call-ack", "content": "WAKE_ACK: nothing-new through=4\n"}]},
                      "timestamp": synth.iso(T0 + 52), "cwd": "/work/alpha", "sessionId": "x", "uuid": synth.uid("u", 98)}
        return [synth.c_user("Start on the change", T0), synth.c_say(ASKING, T0 + 5),
                synth.c_wake(T0 + 50), synth.c_tool("Bash", {"command": "bin/fm-wake-drain.sh --ack-through 4"}, T0 + 51, "call-ack"), ack_result,
                synth.c_say("Still waiting on you: " + ASKING, T0 + 54),
                synth.c_wake(T0 + 100, task="task-two"), synth.c_say("Noted.", T0 + 102)]

    def with_flag(self, value: str | None):
        old = os.environ.get("CONN_READER_TYPED_ASKS")
        if value is None:
            os.environ.pop("CONN_READER_TYPED_ASKS", None)
        else:
            os.environ["CONN_READER_TYPED_ASKS"] = value
        self.addCleanup(lambda: os.environ.pop("CONN_READER_TYPED_ASKS", None) if old is None else os.environ.__setitem__("CONN_READER_TYPED_ASKS", old))

    def builders_answer(self, sid: str) -> dict:
        exchanges = bp.parsed_log(synth.claude_path(self.home, sid), None)["exchanges"]
        bp.mark_asks(exchanges)
        import typed_asks
        typed_asks.annotate_exchanges(exchanges, typed_asks.Context([], [sid], None))
        session = {"home": "h", "id": sid, "ids": [sid], "file": "", "where": "", "exchanges": exchanges}
        bp.mark_sheets([session])
        return bp.conversation_summary(session)[1]

    def test_the_wake_marker_folds_a_restated_ask_with_the_flag_on_and_not_with_it_off(self):
        sid = say_session(self.home, 1, self.records())
        self.ing.scan()
        self.with_flag(None)
        off = self.derive(sid)
        self.assertEqual(off["open_asks"], self.builders_answer(sid)["open_asks"])
        self.with_flag("1")
        on = self.derive(sid)
        theirs = self.builders_answer(sid)
        self.assertEqual((on["open_asks"], on["ask_uid"], json.loads(on["ask_lines"])), (theirs["open_asks"], theirs["ask"]["uid"], theirs["ask"]["lines"]), "the store says what the builder says over the same log")
        self.assertLess(on["open_asks"], off["open_asks"], "the restated ask no longer counts once the marker has folded the turn")

    def test_the_flag_is_part_of_what_a_derivation_stands_on(self):
        sid = say_session(self.home, 1, self.records())
        self.ing.scan()
        self.with_flag(None)
        asks.refresh(self.conn, [sid], clock=lambda: T0 + 1000)
        self.assertEqual(asks.refresh(self.conn, [sid], clock=lambda: T0 + 1001)["changed"], 0)
        self.with_flag("1")
        self.assertEqual(asks.refresh(self.conn, [sid], clock=lambda: T0 + 1002)["changed"], 1, "the same turns under the other flag are derived again")


class TheAsksVersion(AsksCase):
    """`meta.asks_version` counts every change of what `v1_open_asks` says, inside the transaction that makes it: the Node API's stream watches it, because the derivation commits
    after the ingest it follows and shows in no session's counters (the third check of the branch, MF2)."""

    def version(self) -> int:
        row = self.conn.execute("SELECT value FROM meta WHERE key = 'asks_version'").fetchone()
        return int(row[0]) if row else 0

    def test_a_derivation_that_changes_what_the_asks_say_moves_it_and_one_that_does_not_leaves_it(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        self.assertEqual(self.version(), 0, "nothing derived yet")
        self.derive(a)
        opened = self.version()
        self.assertGreater(opened, 0, "the ask is new")
        self.derive(a)   # forced, over the same turns: the same answer
        self.assertEqual(self.version(), opened, "the same answer is no change")
        synth.append_jsonl(synth.claude_path(self.home, a), [synth.c_user("B please", T0 + 60), synth.c_say("Doing B.", T0 + 65)])
        self.ing.scan()
        self.derive(a)
        self.assertGreater(self.version(), opened, "the ask is answered: it goes")
        self.assertEqual(self.one("SELECT open_asks FROM ask_state"), 0)

    def test_the_number_and_the_rows_commit_together(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.ing.scan()
        record = asks.derive(self.conn, [a])
        try:
            with db_transaction(self.conn):
                asks.store_conversation(self.conn, record, "basis", T0 + 10)
                self.assertEqual((self.version(), self.one("SELECT open_asks FROM ask_state")), (1, 1), "inside the transaction: the rows and the number")
                raise RuntimeError("rolled back")
        except RuntimeError:
            pass
        self.assertEqual((self.version(), self.one("SELECT COUNT(*) FROM ask_state")), (0, 0), "a transaction that does not commit leaves neither")
        with db_transaction(self.conn):
            asks.store_conversation(self.conn, record, "basis", T0 + 10)
        self.assertEqual((self.version(), self.one("SELECT COUNT(*) FROM ask_state")), (1, 1))

    def test_a_forget_a_prune_and_a_reconcile_that_take_conversations_away_move_it(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, asking_session(T0 + 10, cwd="/work/beta"))
        c = say_session(self.home, 3, asking_session(T0 + 20, cwd="/work/gamma"))
        self.ing.scan()
        for sid in (a, b, c):
            self.derive(sid)
        start = self.version()
        forget.forget(self.conn, a, vacuum=False)
        after_forget = self.version()
        self.assertGreater(after_forget, start, "a forget removes a conversation")
        self.assertEqual(asks.prune(self.conn, T0 + 5, window_days=30)["conversations"], 0)
        self.assertEqual(self.version(), after_forget, "a prune that removes nothing is no change")
        self.assertEqual(asks.prune(self.conn, T0 + 100 * 86400, window_days=30)["conversations"], 2)
        after_prune = self.version()
        self.assertGreater(after_prune, after_forget)
        self.derive(b)
        self.conn.execute("DELETE FROM sessions WHERE session_id = ?", (b,))   # a conversation whose newest session no longer exists
        derived = self.version()
        self.assertEqual(asks.reconcile(self.conn)["conversations"], 1)
        self.assertGreater(self.version(), derived)
        self.assertEqual(asks.reconcile(self.conn)["conversations"], 0)

    def test_a_forget_that_touches_no_conversation_leaves_it(self):
        a = say_session(self.home, 1, [synth.c_user("Say hello", T0), synth.c_say("Hello.", T0 + 5)])
        self.ing.scan()
        before = self.version()
        forget.forget(self.conn, a, vacuum=False)
        self.assertEqual(self.version(), before)


class TheServeSwitch(AsksCase):
    """The Node API (the lite pages and the phone) moves to the derived asks with its own setting, `asks_serve`, and not at the first derivation: the pages would otherwise change
    three days before the parity job has a number (the third check of the branch, SF1). Conn's feed does not wait for it."""

    SETTINGS = dict(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0, reconcile_seconds=60.0)

    def stamp(self, d):
        row = d.conn.execute("SELECT value FROM meta WHERE key = 'asks_stamp'").fetchone()
        return row[0] if row else None

    def test_it_is_off_by_default_and_with_the_asks_on_the_feed_is_written_and_the_api_is_not_moved(self):
        self.assertFalse(config.Settings().asks_serve)
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        d = self.make(config.Settings(**self.SETTINGS, asks_enabled=True), lambda: T0 + 10)
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (a, T0))
        d.start()
        d.tick()
        self.assertEqual([e["pane_id"] for e in json.loads((self.root / "open-asks.json").read_text())["asks"]], ["w1:p1"], "Conn's feed does not wait for it")
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM v1_open_asks").fetchone()[0], 1, "the rows are kept current")
        self.assertIsNone(self.stamp(d), "and the Node API is not told to read them")

    def test_serving_needs_the_asks_to_be_derived_too_and_follows_the_setting_both_ways_without_a_restart(self):
        self.conn.close()
        where = config.paths(self.root)
        clock = [T0 + 10]
        d = self.make(config.Settings(**self.SETTINGS, asks_serve=True), lambda: clock[0])   # serve on, asks off: nothing is derived, so nothing is served
        d.start()
        d.tick()
        self.assertIsNone(self.stamp(d))
        for enabled, serve, expected in ((True, True, d.stamp), (True, False, None), (False, True, None), (True, True, d.stamp)):
            config.save_settings(where, config.Settings(**self.SETTINGS, asks_enabled=enabled, asks_serve=serve))
            clock[0] += 61
            d.tick()
            self.assertEqual(self.stamp(d), expected, f"asks_enabled={enabled} asks_serve={serve}")

    def test_a_start_with_both_on_writes_the_stamp_and_a_start_with_serve_off_removes_a_stamp_left_behind(self):
        self.conn.close()
        d = self.make(config.Settings(**self.SETTINGS, asks_enabled=True, asks_serve=True), lambda: T0)
        d.start()
        self.assertEqual(self.stamp(d), d.stamp)
        d.conn.close()
        d = self.make(config.Settings(**self.SETTINGS, asks_enabled=True), lambda: T0)   # the next start, with serving off
        d.start()
        self.assertIsNone(self.stamp(d))


class TheTickBudget(AsksCase):
    """A start with the asks on binds every live pane's conversation at once (77 of them on a copy of the live store: 3.7 s in one call, which held S1-close's quarter-second loop):
    one tick's derivations are budgeted, the first is always done, and the rest wait in `ask_dirty` for the next tick (the third check of the branch, N4)."""

    def sessions(self, count: int) -> list[str]:
        made = [say_session(self.home, n, asking_session(T0 + n, question=f"Which of option {n} do you want?", cwd=f"/work/w{n}")) for n in range(1, count + 1)]
        self.ing.scan()
        return made

    def test_a_refresh_with_a_budget_derives_the_first_and_names_what_it_did_not_get_to(self):
        made = self.sessions(4)
        clock = [T0 + 100.0]

        def tick() -> float:   # every look at the clock costs a quarter second
            clock[0] += 0.25
            return clock[0]
        result = asks.refresh(self.conn, made, clock=tick, budget_s=0.5)
        self.assertEqual((result["conversations"], result["left"]), (2, made[2:]), "the first, then one more before the budget showed as spent")
        self.assertEqual(asks.refresh(self.conn, made, clock=tick, budget_s=0.0)["left"], made[1:], "a budget of nothing still derives the first")
        self.assertEqual(asks.refresh(self.conn, made, clock=tick)["left"], [], "no budget: all of them")
        self.assertEqual(self.one("SELECT COUNT(*) FROM ask_state"), 4)

    def test_a_start_with_many_bound_panes_derives_a_few_each_tick_and_all_in_the_end(self):
        made = self.sessions(5)
        for n, sid in enumerate(made):
            self.bind(sid, pane=f"w1:p{n}")
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 100.0]
        d = self.make(settings, lambda: clock[0])
        budget, asks.TICK_BUDGET_S = asks.TICK_BUDGET_S, 0.0
        self.addCleanup(setattr, asks, "TICK_BUDGET_S", budget)
        counts = []
        for _ in range(6):
            clock[0] += 1
            stats = d.tick()
            counts.append(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0])
        self.assertEqual(counts[:5], [1, 2, 3, 4, 5], "one conversation each tick, the rest left for the next")
        self.assertEqual(stats["asks"]["left"] if "asks" in stats else [], [], "nothing is left at the end")
        self.assertEqual(len(json.loads((self.root / "open-asks.json").read_text())["asks"]), 5)
        self.assertEqual(d.ask_dirty, set())


class TheDaemon(AsksCase):
    def test_a_tick_derives_what_a_scan_changed_applies_the_marks_and_writes_the_feed(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 10]
        d = self.make(settings, lambda: clock[0])
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (a, T0))
        marks.write_spool(self.root / "marks-spool", "ask_read", "demo\x1fw1:p1\x1fx", "read", time.time())
        stats = d.tick()
        self.assertEqual(stats["asks"]["conversations"], 1)
        self.assertEqual(stats["marks"]["applied"], 1)
        self.assertTrue(stats.get("asks_feed"))
        feed = json.loads((self.root / "open-asks.json").read_text())
        self.assertEqual([e["pane_id"] for e in feed["asks"]], ["w1:p1"])
        self.assertEqual(len(feed["marks"]), 1)
        self.assertIsNotNone(feed["heartbeat_at"], "the ingest heartbeat the scan wrote: how Conn tells a live daemon from a stopped one")
        # The ask is answered: the next tick takes the feed's entry away.
        synth.append_jsonl(synth.claude_path(self.home, a), [synth.c_user("B please", T0 + 60), synth.c_say("Doing B.", T0 + 65)])
        clock[0] += 10
        d.tick()
        self.assertEqual(json.loads((self.root / "open-asks.json").read_text())["asks"], [])

    def test_a_binding_that_comes_after_the_ingest_joins_the_restart_to_its_conversation(self):
        a = say_session(self.home, 1, asking_session(T0))
        b = say_session(self.home, 2, [synth.c_wake(T0 + 200), synth.c_say("Ready.", T0 + 201)])   # started again by a wake-up: nothing of the person's, so the old ask is still open
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        clock = [T0 + 300]
        d = self.make(settings, lambda: clock[0])
        d.tick()   # the logs are ingested and derived; no pane is bound yet, so b is a conversation of its own
        self.assertEqual(json.loads(d.conn.execute("SELECT chain FROM ask_state WHERE conv_id = ?", (b,)).fetchone()[0]), [b])
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from, valid_to) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?, ?)", (a, T0, T0 + 190))
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (b, T0 + 195))
        clock[0] += 1
        d.tick()   # the new binding is noticed: the conversation is derived again with its chain, and the old ask is on the pane
        self.assertEqual(json.loads(d.conn.execute("SELECT chain FROM ask_state WHERE conv_id = ?", (b,)).fetchone()[0]), [a, b])
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0], 1)
        self.assertEqual([e["pane_id"] for e in json.loads((self.root / "open-asks.json").read_text())["asks"]], ["w1:p1"])

    def test_the_sweep_brings_every_conversation_of_the_window_up_to_date_after_a_start(self):
        say_session(self.home, 1, asking_session(T0))
        say_session(self.home, 2, asking_session(T0 + 10, cwd="/work/beta"))
        self.ing.scan()
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=1e9, sweep_seconds=1e9, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=1000.0, asks_window_days=36500)
        d = self.make(settings, lambda: T0 + 100)
        self.assertEqual(d.asks_sweeper.total, 2)
        d.tick()
        self.assertTrue(d.asks_sweeper.done)
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_state").fetchone()[0], 2)

    def test_a_failure_of_the_asks_work_is_counted_and_never_stops_the_tick(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0)
        d = self.make(settings, lambda: T0 + 10)
        original = asks.refresh
        asks.refresh = lambda *args, **kwargs: (_ for _ in ()).throw(RuntimeError("boom"))
        try:
            stats = d.tick()
        finally:
            asks.refresh = original
        self.assertEqual(stats["asks"], {"error": "RuntimeError"})
        self.assertEqual(d.conn.execute("SELECT count FROM counters WHERE name = 'capture_error' AND key = 'asks:RuntimeError'").fetchone()[0], 1)
        self.assertIn("files", stats, "the scan still ran")

    def test_the_parity_job_runs_on_its_timer_when_a_glance_file_is_named(self):
        a = say_session(self.home, 1, asking_session(T0))
        self.conn.close()
        glance = self.root / "glance.json"
        glance.write_text(json.dumps({"as_of": time.time() + 3600, "version": 1, "conversations": [builder_record(synth.claude_path(self.home, a), [a])]}))
        settings = config.Settings(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.001, sweep_seconds=0.001, asks_enabled=True, asks_min_interval_s=0.0, asks_sweep_ms_per_tick=0.0, glance_file=str(glance), ask_parity_seconds=10.0)
        clock = [T0 + 2000]
        d = self.make(settings, lambda: clock[0])
        self.assertIn("ask_parity_run", d.tick())
        clock[0] += 5
        self.assertNotIn("ask_parity_run", d.tick(), "not before its period")
        clock[0] += 10
        self.assertIn("ask_parity_run", d.tick())
        self.assertEqual(d.conn.execute("SELECT COUNT(*) FROM ask_parity_runs WHERE unexplained = 0").fetchone()[0], 2)


class TheTailTurn(AsksCase):
    """The common shape of an ask on the daemon's own cadence (a hot pass every quarter second, a sweep every 30): the person's message is ingested by one pass and the
    agent's reply, which ends with a question, by a later one. The reply rewrites the turn the message opened, and SQLite gives a rewritten row the id it had when it was the newest
    row of its table, so a basis made of turn ids alone does not move (the third check of the branch, MF1). Every ingest here after the first is a hot pass: the sessions a hot pass
    names reach the derivation through `result.sessions` (the line the rebase onto S1-close resolved), which no test on `sweep_seconds = 0.001` drives."""

    SETTINGS = dict(firstmate_homes=[], capture_backfill_ms_per_tick=0.0, hot_scan_seconds=0.25, sweep_seconds=30.0, asks_enabled=True, asks_sweep_ms_per_tick=0.0)

    def feed(self) -> list[dict]:
        return json.loads((self.root / "open-asks.json").read_text())["asks"]

    def started(self):
        """A daemon on the defaults over one quiet session on one pane, ticked once (the first scan is a sweep): nothing is open. Returns (daemon, clock, session id, the log's
        path, the sweeps that ran after this one)."""
        a = say_session(self.home, 1, [synth.c_user("Start on the change", T0), synth.c_say("Done, it is in.", T0 + 5)])
        self.conn.close()
        clock = [T0 + 10]
        d = self.make(config.Settings(**self.SETTINGS), lambda: clock[0])
        d.conn.execute("INSERT INTO bindings(herdr_session, life, pane_id, session_id, harness, source, valid_from) VALUES ('demo', '1', 'w1:p1', ?, 'claude', 'pid_record', ?)", (a, T0))
        d.tick()
        self.assertEqual(self.feed(), [], "nothing is open")
        sweeps: list[float] = []
        real = d.ing.scan
        d.ing.scan = lambda *args, **kwargs: (sweeps.append(clock[0]), real(*args, **kwargs))[1]
        return d, clock, a, synth.claude_path(self.home, a), sweeps

    def tail(self, d, session_id: str):
        return d.conn.execute("SELECT turn_id, verdict FROM turns WHERE session_id = ? ORDER BY idx DESC LIMIT 1", (session_id,)).fetchone()

    def test_a_question_that_ends_the_turn_the_person_opened_reaches_the_feed(self):
        d, clock, a, path, sweeps = self.started()
        synth.append_jsonl(path, [synth.c_user("Now do the next part", T0 + 12)])
        clock[0] = T0 + 13
        self.assertEqual(d.tick().get("asks", {}).get("conversations"), 1, "a hot pass ingests the person's message: a new turn, derived")
        synth.append_jsonl(path, [synth.c_say("The next part is ready. Should I ship it now?", T0 + 14)])
        clock[0] = T0 + 15
        self.assertEqual(d.tick().get("asks", {}).get("conversations"), 1, "a later hot pass ingests the reply: the same turn, rewritten; its conversation is derived")
        self.assertEqual(self.tail(d, a)["verdict"], "needs-you", "the store's own turn says it needs the person")
        clock[0] = T0 + 17
        d.tick()
        self.assertEqual([e["pane_id"] for e in self.feed()], ["w1:p1"], "the ask is in the feed, with no other session writing in between")
        self.assertEqual(sweeps, [], "none of the passes after the first was a sweep")

    def test_the_rewritten_turn_does_keep_its_row_id_which_is_why_the_basis_looks_at_more_than_the_ids(self):
        d, clock, a, path, _ = self.started()
        synth.append_jsonl(path, [synth.c_user("Now do the next part", T0 + 12)])
        clock[0] = T0 + 13
        d.tick()
        before = self.tail(d, a)["turn_id"]
        basis = d.conn.execute("SELECT basis FROM ask_state").fetchone()[0]
        synth.append_jsonl(path, [synth.c_say("Ready. Should I ship it now?", T0 + 14)])
        clock[0] = T0 + 15
        d.tick()
        self.assertEqual(before, self.tail(d, a)["turn_id"], "SQLite gives the rewritten tail turn its old id back (the premise of the finding)")
        self.assertNotEqual(d.conn.execute("SELECT basis FROM ask_state").fetchone()[0], basis, "and the derivation's basis moved all the same")

    def test_a_pass_that_changes_nothing_does_not_derive_again(self):
        d, clock, a, path, _ = self.started()
        synth.append_jsonl(path, [synth.c_user("Now do the next part", T0 + 12)])
        clock[0] = T0 + 13
        d.tick()
        for _ in range(3):
            clock[0] += 2
            self.assertNotIn("asks", d.tick(), "a hot pass over a log that did not move names no conversation")
        self.assertEqual(asks.refresh(d.conn, [a], clock=lambda: clock[0])["changed"], 0, "and a derivation of an unchanged chain is a basis match")
        self.assertEqual(d.conn.execute("SELECT derived_at FROM ask_state").fetchone()[0], T0 + 13, "the row was not written again")

if __name__ == "__main__":
    unittest.main()
