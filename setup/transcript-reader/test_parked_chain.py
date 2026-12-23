"""Tests for a conversation Claude moved into a background session: the reader keeps the parked session's tab and follows it to the
background session, joined with a divider, with the copy the background log starts with shown once.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_parked_chain.py
The case it was written for: the tab of a Herdr pane showed a conversation frozen at the moment it was parked. Claude Code keeps the
interactive process in the pane (Herdr still names the parked session) and goes on in a background process: another session, whose log
starts with a copy of the parked log from its last compaction on, and that runs in no pane. Claude writes the move down in the parked log
(a `continued-in` record) and in the two processes' records (parkedJobId, and kind "bg" with jobId and sessionId). Fixtures are invented
logs and process records in scratch folders standing in for the home folder; nothing under the real ~/.claude* is read.
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reader import builder  # noqa: E402
from test_reader import T0, iso, log, prompt, reply  # noqa: E402
from test_resident import drop_caches  # noqa: E402

FOLDER = "-Users-someone-fm-homes-lab"
OLD = "9a5430a5-f30f-446d-a7cd-5c8f03183f33"  # the parked session
NEW = "5c3ed1ca-b819-4feb-8cb3-d448191e9244"  # the background session
OTHER = "0f543461-7a66-41ae-9e44-940aa9106976"  # a session of the same folder that nothing says anything about
LATER = "11111111-2222-4333-8444-555555555555"  # a third session, for a conversation moved twice
PANE = {"herdr": "demo", "pane": "wBK:pR", "label": "leader", "life": "1", "status": "idle", "title": "t"}
JOB = "5c3ed1ca"


def said(text, at, uid, session, extra=None):
    """One turn: a typed prompt and the reply to it, each with the record id Claude writes (the prompt's is the turn's id)."""
    return [{**prompt(text, iso(at)), "uuid": uid, "sessionId": session, **(extra or {})},
            {**reply("the reply to: " + text, at + 5), "uuid": uid + "-reply", "sessionId": session, **(extra or {})}]


def marker(session, target, at, **extra):
    return {"type": "continued-in", "timestamp": iso(at), "sessionId": session, "continuedInSessionId": target, **extra}


class ParkedChainTest(unittest.TestCase):
    """HOME is a scratch folder with one Claude config folder and a sessions folder for the process records."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.sessions = self.home / ".claude" / "sessions"
        self.sessions.mkdir(parents=True)
        patches = [
            mock.patch.dict(os.environ, {"HOME": str(self.home), "CLAUDE_CONFIG_DIR": "", "CONN_READER_CLAUDE_HOMES": ""}),
            mock.patch.object(builder, "PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "DEFAULT_PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "CLAUDE_SESSIONS", self.sessions),  # read alone, as a test's folder is
            mock.patch.object(builder, "_OTHER_HOMES", {}),
            mock.patch.object(builder, "_LOG_INDEX", {}),
            mock.patch.object(builder, "_LISTINGS", {}),
            mock.patch.object(builder, "_CODEX_INDEX", None),
            mock.patch.object(builder, "_COPILOT_INDEX", None),
            mock.patch.object(builder, "CODEX_SESSIONS", self.home / ".codex" / "sessions"),
            mock.patch.object(builder, "COPILOT_HOME", self.home / ".copilot"),
        ]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        drop_caches()
        self.addCleanup(drop_caches)
        (self.home / ".claude" / "projects" / FOLDER).mkdir(parents=True)
        self.dead = subprocess.Popen(["true"])
        self.dead.wait()  # a process id that no process holds

    # ------------------------------------------------------------------------------------------------------------- fixtures

    def put(self, name, records, fresh=True):
        if fresh:
            drop_caches()
        path = self.home / ".claude" / "projects" / FOLDER / f"{name}.jsonl"
        log(path, records, max(builder.iso_to_epoch(r["timestamp"]) for r in records if isinstance(r.get("timestamp"), str)))
        return path

    def parked_log(self, name=OLD, target=NEW, with_marker=True, fresh=True):
        """The parked session: an old turn, then the two turns the background session copies, and (with <with_marker>) Claude's record."""
        records = (said("an earlier question", T0, "turn-e1-0001", name) + said("the plan so far", T0 + 100, "turn-a1-0001", name) + said("the open item", T0 + 200, "turn-b1-0001", name)
                   + ([marker(name, target, T0 + 300)] if with_marker else []))
        return self.put(name, records, fresh)

    def background_log(self, name=NEW, copied=True, fresh=True, extra_turns=True):
        """The background session: its first records, the copy of the parked turns (the same record ids), then turns of its own."""
        bg = {"sessionKind": "bg"}
        records = [{"type": "ai-title", "sessionId": name, "aiTitle": "t"}]
        if copied:
            records += said("the plan so far", T0 + 100, "turn-a1-0001", name, bg) + said("the open item", T0 + 200, "turn-b1-0001", name, bg)
        if extra_turns:
            records += said("a question to the background session", T0 + 400, "turn-c1-0001", name, bg) + said("and a second one", T0 + 500, "turn-d1-0001", name, bg)
        return self.put(name, records, fresh)

    def process(self, pid, session, **fields):
        """The record a running Claude process keeps in the sessions folder."""
        (self.sessions / f"{pid}.json").write_text(json.dumps({"pid": pid, "sessionId": session, "kind": "interactive", **fields}))

    def park(self, parked=OLD, background=NEW, job=JOB):
        """The two process records Claude keeps while both processes run (the test's process and its parent stand for them)."""
        self.process(os.getpid(), parked, parkedJobId=job)
        self.process(os.getppid(), background, kind="bg", jobId=job)

    def chain(self, path, limit=20, history=None):
        history = {OLD: PANE} if history is None else history
        with mock.patch.dict(builder._PANE_HISTORY, history, clear=True):
            return [member.stem for member in builder.session_chain(path, limit)]

    def tab(self, chain):
        """The turns the page shows for the chain, as thread_session reads them."""
        with mock.patch.dict(builder._PANE_HISTORY, {OLD: PANE}, clear=True):
            loaded = {member: builder.parsed_log(member, None) for member in chain}
            return builder.chain_exchanges(chain, loaded)

    # --------------------------------------------------------------------------------------------- the case it was written for

    def test_the_log_naming_the_background_session_joins_it_to_the_tab(self):
        old, new = self.parked_log(), self.background_log()
        self.assertEqual(self.chain(old), [OLD, NEW])
        self.assertEqual(builder.continued_in(old), NEW)
        self.assertIsNone(builder.continued_in(new))

    def test_the_two_process_records_name_each_other_and_join_it_from_either_side(self):
        old, new = self.parked_log(with_marker=False), self.background_log()
        self.park()
        self.assertEqual(self.chain(old), [OLD, NEW], "from the parked session")
        self.assertEqual(self.chain(new), [OLD, NEW], "from the background session: the parked process names its job")
        self.assertEqual(builder.parked_records(), {OLD: NEW})

    def test_a_parked_session_with_both_proofs_that_agree_is_joined_once(self):
        old, new = self.parked_log(), self.background_log()
        self.park()
        self.assertEqual(self.chain(new), [OLD, NEW])
        self.assertEqual(self.chain(old), [OLD, NEW])

    def test_the_turns_the_background_log_copies_are_shown_once_and_the_new_ones_follow(self):
        old, new = self.parked_log(), self.background_log()
        exchanges = self.tab([old, new])
        turns = [e for e in exchanges if e["source"] != "session"]
        self.assertEqual([e["uid"] for e in turns], ["turn-e1-0001", "turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-d1-0001"], "every turn once, oldest first")
        self.assertEqual(len({e["uid"] for e in turns}), len(turns))
        self.assertEqual([e["label"] for e in exchanges if e["source"] == "session"],
                         [f"Session {OLD[:8]}, moved to a background session",
                          f"Session {NEW[:8]}, the background session it moved into, the newest in this pane"])
        self.assertEqual({e["uid"] for e in turns if e.get("from_session")}, {"turn-e1-0001", "turn-a1-0001", "turn-b1-0001"}, "the parked session's turns are marked as an earlier session's")
        self.assertEqual([e["uid"] for e in turns if not e.get("from_session")], ["turn-c1-0001", "turn-d1-0001"])

    def test_the_summary_line_the_background_log_copies_is_shown_once(self):
        def summarised(name, extra=None):
            return [{**prompt("This session is being continued from a previous conversation that ran out of context.", iso(T0 + 90)),
                     "uuid": "summary-0001", "sessionId": name, "isCompactSummary": True, **(extra or {})}]

        old = self.put(OLD, said("an earlier question", T0, "turn-e1-0001", OLD) + summarised(OLD) + said("the plan so far", T0 + 100, "turn-a1-0001", OLD)
                       + [marker(OLD, NEW, T0 + 300)])
        new = self.put(NEW, summarised(NEW, {"sessionKind": "bg"}) + said("the plan so far", T0 + 100, "turn-a1-0001", NEW, {"sessionKind": "bg"})
                       + said("a question to the background session", T0 + 400, "turn-c1-0001", NEW, {"sessionKind": "bg"}))
        self.assertEqual([e["uid"] for e in self.tab([old, new]) if e["kind"] == "compacted"], ["summary-0001"])

    def moved_in_the_middle_of_a_turn(self, own):
        """A turn that a summary landed in, moved to a background session: its log opens on the summary and the copy of what the turn had written, then <own>."""
        def wrote(text, at, uid, name):
            return {**reply(text, at), "uuid": uid, "sessionId": name}

        def from_the_summary(name):
            return [{**prompt("This session is being continued from a previous conversation that ran out of context.", iso(T0 + 90)),
                     "uuid": "summary-0001", "sessionId": name, "isCompactSummary": True},
                    wrote("parent words one", T0 + 100, "said-a1-0001", name), wrote("parent words two", T0 + 110, "said-a1-0002", name)]

        old = self.put(OLD, [{**prompt("the long job", iso(T0)), "uuid": "turn-a1-0001", "sessionId": OLD}, *from_the_summary(OLD), marker(OLD, NEW, T0 + 300)])
        new = self.put(NEW, from_the_summary(NEW) + [wrote(text, at, uid, NEW) for text, at, uid in own]
                       + said("a question to the background session", T0 + 400, "turn-c1-0001", NEW))
        return [e for e in self.tab([old, new]) if e["source"] != "session"], [e for e in self.tab([old, new]) if e["label"].startswith("Session")]

    def test_the_replies_a_background_log_copies_after_its_opening_summary_are_shown_once(self):
        turns, _ = self.moved_in_the_middle_of_a_turn([])
        self.assertEqual([(e["label"], e["reply"]) for e in turns],
                         [("You", "parent words one\n\nparent words two"), ("You", "the reply to: a question to the background session")])

    def test_what_the_background_session_adds_to_the_turn_it_was_moved_in_is_shown_without_the_copy(self):
        turns, dividers = self.moved_in_the_middle_of_a_turn([("own words", T0 + 350, "said-b1-0001")])
        self.assertEqual([(e["label"], e["reply"]) for e in turns],
                         [("You", "parent words one\n\nparent words two"), ("Continued after a summary", "own words"),
                          ("You", "the reply to: a question to the background session")])
        self.assertEqual(turns[1]["uid"], "said-b1-0001")
        self.assertEqual(dividers[1]["at"], T0 + 350, "the background session is dated by what it wrote itself")

    def test_the_cut_reads_an_unchanged_parent_once_and_the_fork_only_to_its_next_message(self):
        self.moved_in_the_middle_of_a_turn([("own words", T0 + 350, "said-b1-0001")])
        old, new = (self.home / ".claude" / "projects" / FOLDER / f"{name}.jsonl" for name in (OLD, NEW))
        with new.open("a", encoding="utf-8") as handle:
            for n in range(50):
                handle.writelines(json.dumps(record) + "\n" for record in said("more", T0 + 1000 + n, f"turn-m{n:02d}-0001", NEW))
        drop_caches()
        loaded = [{member: builder.parsed_log(member, None) for member in (old, new)} for _ in range(2)]
        read = {old: 0, new: 0}
        whole = builder.iter_jsonl

        def counted(path):
            for record in whole(path):
                read[path] += 1
                yield record

        with mock.patch.object(builder, "iter_jsonl", counted):
            first = builder.chain_exchanges([old, new], loaded[0])
            parent_reads = read[old]
            again = builder.chain_exchanges([old, new], loaded[1])
        self.assertEqual([e["reply"] for e in first if e["source"] == "continued"], ["own words"])
        self.assertEqual(first, again)
        self.assertEqual(read[old], parent_reads, "the parent did not change: it is not read again")
        self.assertLessEqual(read[new], 2 * 5, "the summary, two copies, its own words and the message after them, for each build")

    def test_a_message_queued_in_the_turn_a_fork_continues_keeps_the_late_result_and_the_answer_below(self):
        summary = {**prompt("This session is being continued from a previous conversation that ran out of context.", iso(T0)), "uuid": "summary-0001"}
        copied = {**reply("parent words", T0 + 10), "uuid": "said-a1-0001"}
        call = {**reply("", T0 + 350), "uuid": "said-b1-0001"}
        call["message"] = {"role": "assistant", "content": [{"type": "tool_use", "id": "call-1", "name": "Bash", "input": {"command": "ls"}}]}
        queued = {"type": "attachment", "uuid": "queued-b1-0001", "timestamp": iso(T0 + 351), "attachment": {"type": "queued_command", "prompt": "and the docs"}}
        result = {**prompt("", iso(T0 + 352)), "uuid": "result-b1-0001"}
        result["message"] = {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "call-1", "content": "it broke", "is_error": True}]}
        old = self.put(OLD, [summary, copied, marker(OLD, NEW, T0 + 300)])
        new = self.put(NEW, [summary, copied, call, queued, result, {**reply("both done", T0 + 360), "uuid": "said-b1-0002"}] + said("next", T0 + 400, "turn-c1-0001", NEW))
        [continued] = [e for e in self.tab([old, new]) if e["source"] == "continued" and e["uid"] == "said-b1-0001"]
        [alone] = [e for e in builder.session_exchanges([summary, call, queued, result, {**reply("both done", T0 + 360), "uuid": "said-b1-0002"}]) if e["source"] == "continued"]
        self.assertTrue(continued["answered_below"])
        self.assertIn("it broke", json.dumps(continued["steps"]))
        self.assertEqual(continued, alone)

    def test_a_fork_whose_parent_opens_on_the_same_summary_keeps_its_own_words(self):
        def opened(name, *wrote):
            return [{**prompt("This session is being continued from a previous conversation that ran out of context.", iso(T0)), "uuid": "summary-0001", "sessionId": name},
                    *({**reply(text, at), "uuid": uid, "sessionId": name} for text, at, uid in wrote)]

        shared = ("parent words", T0 + 10, "said-a1-0001")
        old = self.put(OLD, opened(OLD, shared) + [marker(OLD, NEW, T0 + 300)])
        new = self.put(NEW, opened(NEW, shared, ("own words", T0 + 350, "said-b1-0001")))
        self.assertEqual([e["reply"] for e in self.tab([old, new]) if e["source"] != "session"], ["parent words", "own words"])

    def moved_in_an_ordinary_turn(self, own, asked="turn-a1-0001"):
        """The parked log holds a message and one reply to it; the background log copies both, then holds <own>. The turns shown, and the last divider."""
        copied = lambda name: said("the long job", T0, asked, name)
        old = self.put(OLD, copied(OLD) + [marker(OLD, NEW, T0 + 300)])
        new = self.put(NEW, copied(NEW) + own)
        exchanges = self.tab([old, new])
        return [e for e in exchanges if e["source"] != "session"], [e for e in exchanges if e["label"].startswith("Session")][-1]

    def test_what_the_background_session_writes_after_a_move_in_an_ordinary_turn_is_shown(self):
        own = {**reply("own words", T0 + 350), "uuid": "said-b1-0001"}
        turns, divider = self.moved_in_an_ordinary_turn([own] + said("next", T0 + 400, "turn-c1-0001", NEW))
        self.assertEqual([(e["label"], e["reply"], bool(e.get("from_session"))) for e in turns],
                         [("You", "the reply to: the long job", True), ("Continued in the background session", "own words", False), ("You", "the reply to: next", False)])
        self.assertEqual((turns[1]["uid"], divider["at"]), ("said-b1-0001", T0 + 350))

    def test_a_message_queued_after_the_move_keeps_its_own_reply_and_place(self):
        own = {**reply("own words", T0 + 350), "uuid": "said-b1-0001"}
        queued = {"type": "attachment", "uuid": "queued-b1-0001", "timestamp": iso(T0 + 351), "attachment": {"type": "queued_command", "prompt": "and the docs"}}
        turns, _ = self.moved_in_an_ordinary_turn([own, queued, {**reply("docs done", T0 + 360), "uuid": "said-b1-0002"}])
        self.assertEqual([(e["input"], e["reply"]) for e in turns], [("the long job", "the reply to: the long job"), ("", "own words"), ("and the docs", "docs done")])
        turns, _ = self.moved_in_an_ordinary_turn([queued, {**reply("docs done", T0 + 360), "uuid": "said-b1-0002"}])
        self.assertEqual([(e["input"], e["reply"]) for e in turns], [("the long job", "the reply to: the long job"), ("and the docs", "docs done")])

    def test_a_summary_after_the_move_does_not_hide_what_the_background_session_wrote(self):
        summary = {**prompt("This session is being continued from a previous conversation that ran out of context.", iso(T0 + 355)), "uuid": "summary-0001"}
        turns, _ = self.moved_in_an_ordinary_turn([summary, {**reply("own words", T0 + 360), "uuid": "said-b1-0001"}])
        self.assertEqual([e["reply"] for e in turns], ["the reply to: the long job", "own words"])

    def test_a_turn_moved_twice_shows_what_each_session_wrote_once(self):
        first = said("the long job", T0, "turn-a1-0001", OLD)
        second = first + [{**reply("second words", T0 + 350), "uuid": "said-b1-0001"}]
        third = second + [{**reply("third words", T0 + 450), "uuid": "said-c1-0001"}]
        chain = [self.put(OLD, first + [marker(OLD, NEW, T0 + 300)]), self.put(NEW, second + [marker(NEW, LATER, T0 + 400)]), self.put(LATER, third)]
        self.assertEqual([e["reply"] for e in self.tab(chain) if e["source"] != "session"], ["the reply to: the long job", "second words", "third words"])

    def test_the_divider_is_dated_by_the_first_turn_the_background_session_gave_not_by_the_copy_it_opens_with(self):
        old, new = self.parked_log(), self.background_log()
        dividers = [e for e in self.tab([old, new]) if e["source"] == "session"]
        self.assertEqual(dividers[0]["at"], builder.iso_to_epoch(iso(T0)), "the parked session's own first record")
        self.assertEqual(dividers[1]["at"], builder.iso_to_epoch(iso(T0 + 400)), "its copy starts at T0 + 100")
        self.assertEqual(builder.first_time(builder.head_records(new)), builder.iso_to_epoch(iso(T0 + 100)))

    def test_a_background_log_that_does_not_copy_loses_nothing(self):
        old, new = self.parked_log(), self.background_log(copied=False)
        turns = [e["uid"] for e in self.tab([old, new]) if e["source"] != "session"]
        self.assertEqual(turns, ["turn-e1-0001", "turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-d1-0001"])

    def test_the_background_session_keeps_updating_in_the_tab_as_its_log_grows(self):
        old, new = self.parked_log(), self.background_log()
        self.assertEqual([e["uid"] for e in self.tab(self.chain_paths(old)) if e["source"] != "session"], ["turn-e1-0001", "turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-d1-0001"])
        with new.open("a", encoding="utf-8") as handle:
            for record in said("a third question while it works", T0 + 600, "turn-f1-0001", NEW, {"sessionKind": "bg"}):
                handle.write(json.dumps(record) + "\n")
        os.utime(new, (T0 + 610, T0 + 610))
        builder._LOG_INDEX.clear()  # the list of every log is reused for a second
        turns = [e["uid"] for e in self.tab(self.chain_paths(old)) if e["source"] != "session"]
        self.assertEqual(turns, ["turn-e1-0001", "turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-d1-0001", "turn-f1-0001"])
        self.assertEqual(self.chain(old), [OLD, NEW], "the same link while the log grows")

    def chain_paths(self, path):
        with mock.patch.dict(builder._PANE_HISTORY, {OLD: PANE}, clear=True):
            return builder.session_chain(path)

    # ----------------------------------------------------------------------------------------- the records decide, nothing else

    def test_a_session_in_the_same_pane_and_folder_that_nothing_names_is_not_joined(self):
        old, new = self.parked_log(), self.background_log()
        other = self.put(OTHER, said("something else entirely", T0 + 3 * 3600, "turn-o1-0001", OTHER))
        self.assertEqual(self.chain(other, history={OLD: PANE, OTHER: PANE}), [OTHER])
        self.assertEqual(self.chain(old, history={OLD: PANE, OTHER: PANE}), [OLD, NEW], "and it does not take the place of the one that is named")

    def test_a_background_process_no_parked_process_names_joins_nothing(self):
        old, new = self.parked_log(with_marker=False), self.background_log()
        self.process(os.getppid(), NEW, kind="bg", jobId=JOB)
        self.assertEqual(self.chain(new), [NEW], "a background session alone")
        self.process(os.getpid(), OLD, parkedJobId="another-job")
        self.assertEqual(self.chain(new), [NEW], "a parked process that names another job")
        self.assertEqual(self.chain(old), [OLD])

    def test_the_parked_process_names_the_session_the_job_belongs_to(self):
        # Two parked sessions, two jobs: each is joined to its own background session and never to the other's.
        old, new = self.parked_log(with_marker=False), self.background_log()
        other = self.put(OTHER, said("something else entirely", T0 + 3 * 3600, "turn-o1-0001", OTHER))
        later = self.background_log(LATER)
        self.process(os.getpid(), OLD, parkedJobId=JOB)
        self.process(os.getppid(), NEW, kind="bg", jobId=JOB)
        self.process(os.getpid() + 100000, OTHER, parkedJobId="job2")  # not running: says nothing
        self.process(os.getppid() + 100000, LATER, kind="bg", jobId="job2")
        self.assertEqual(self.chain(old), [OLD, NEW])
        self.assertEqual(self.chain(other, history={OTHER: PANE}), [OTHER])
        self.assertEqual(self.chain(later), [LATER])

    def test_a_record_whose_process_is_gone_says_nothing(self):
        old, new = self.parked_log(with_marker=False), self.background_log()
        self.process(self.dead.pid, OLD, parkedJobId=JOB)
        self.process(os.getppid(), NEW, kind="bg", jobId=JOB)
        self.assertEqual(builder.parked_records(), {})
        self.assertEqual(self.chain(old), [OLD])
        self.park()
        self.process(self.dead.pid, NEW, kind="bg", jobId=JOB)
        (self.sessions / f"{os.getppid()}.json").unlink()
        self.assertEqual(self.chain(old), [OLD])

    def test_a_session_an_interactive_process_holds_in_the_foreground_again_is_not_followed_into_the_background(self):
        # The pane's Claude was started on the parked session again (Herdr resumes the session it remembers): the log still says it moved, but the
        # conversation is in that session's own log now, and its newest turns must stay at the end of the tab.
        old, new = self.parked_log(), self.background_log()
        self.process(os.getpid(), OLD)  # interactive, parkedJobId absent: not parked
        self.assertEqual(builder.process_moves()[1], {OLD})
        self.assertEqual(self.chain(old), [OLD], "the move the log names is behind it")
        self.assertEqual(self.chain(new), [NEW])
        self.process(os.getppid(), NEW, kind="bg", jobId=JOB)
        self.assertEqual(self.chain(old), [OLD], "a background process that no parked process names changes nothing")

    def test_a_foreground_process_of_another_session_or_one_that_has_ended_changes_nothing(self):
        old, new = self.parked_log(), self.background_log()
        self.process(os.getpid(), OTHER)
        self.assertEqual(self.chain(old), [OLD, NEW], "another session in the foreground")
        (self.sessions / f"{os.getpid()}.json").unlink()
        self.process(self.dead.pid, OLD)
        self.assertEqual(builder.process_moves()[1], set(), "the process is gone")
        self.assertEqual(self.chain(old), [OLD, NEW])

    def test_a_parked_process_is_not_in_the_foreground_and_a_foreground_one_beside_it_stops_the_join(self):
        old, new = self.parked_log(), self.background_log()
        self.park()
        self.assertEqual(builder.process_moves(), ({OLD: NEW}, set()), "parked, and the background session's process, which is not interactive")
        self.assertEqual(self.chain(old), [OLD, NEW])
        self.process(os.getpid() + 3, OLD)
        with mock.patch.object(os, "kill", lambda pid, sig: None):
            self.assertEqual(builder.process_moves()[1], {OLD})
            self.assertEqual(self.chain(old), [OLD], "two processes on one session, one of them not parked: nothing is joined")

    def test_the_background_session_in_the_foreground_is_still_where_the_parked_one_moved(self):
        old, new = self.parked_log(), self.background_log()
        self.process(os.getpid(), NEW)  # someone brought the background session to the front
        self.assertEqual(self.chain(old), [OLD, NEW])

    def test_a_job_two_processes_claim_is_left_out(self):
        old, new = self.parked_log(with_marker=False), self.background_log()
        self.put(LATER, said("x", T0 + 450, "turn-x1-0001", LATER))
        self.park()
        self.process(os.getpid() + 1, LATER, kind="bg", jobId=JOB)
        with mock.patch.object(os, "kill", lambda pid, sig: None):  # every pid counts as running here
            builder._FROZEN_PARKED.clear()
            self.assertEqual(builder.parked_records(), {}, "two background sessions for one job: nothing is guessed")
        (self.sessions / f"{os.getpid() + 1}.json").unlink()
        self.process(os.getpid() + 2, "22222222-3333-4444-8555-666666666666", parkedJobId=JOB)
        with mock.patch.object(os, "kill", lambda pid, sig: None):
            self.assertEqual(builder.parked_records(), {}, "two parked sessions for one job")

    def test_two_answers_that_differ_join_neither(self):
        # The log says NEW; the running processes say another background session.
        old, new = self.parked_log(), self.background_log()
        later = self.background_log(LATER)
        self.park(background=LATER)
        self.assertEqual(self.chain(old), [OLD])
        self.assertEqual(self.chain(later), [LATER], "a parked log that names another session is not its parent")

    def test_a_record_naming_a_session_with_no_log_joins_nothing(self):
        old = self.parked_log(target="99999999-aaaa-4bbb-8ccc-dddddddddddd")
        self.assertEqual(self.chain(old), [OLD])

    def test_a_record_that_is_not_the_logs_own_or_not_an_id_is_ignored(self):
        old = self.put(OLD, said("a", T0, "turn-a1-0001", OLD) + [marker(LATER, NEW, T0 + 300)])
        self.background_log()
        self.assertIsNone(builder.continued_in(old), "a copy of another session's record")
        old = self.put(OLD, said("a", T0, "turn-a1-0001", OLD) + [marker(OLD, "not-an-id", T0 + 300)])
        self.assertIsNone(builder.continued_in(old))
        old = self.put(OLD, said("a", T0, "turn-a1-0001", OLD) + [{"type": "assistant", "timestamp": iso(T0 + 50), "message": {"content": [{"type": "text", "text": "continued-in"}]}}])
        self.assertIsNone(builder.continued_in(old), "the word in a reply is not the record")

    def test_the_record_is_read_again_when_the_log_changes(self):
        old, new = self.parked_log(with_marker=False), self.background_log()
        self.assertEqual(self.chain(old), [OLD])
        with old.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(marker(OLD, NEW, T0 + 300)) + "\n")
        os.utime(old, (T0 + 301, T0 + 301))
        builder._LOG_INDEX.clear()
        self.assertEqual(self.chain(old), [OLD, NEW])

    # --------------------------------------------------------------------------------------------- longer chains and other links

    def test_a_long_chain_still_reaches_the_background_session(self):
        # The pane's chain is full when asked for the parked session (counted back from it); the move is followed past the limit.
        earlier = self.put("earlier", said("before", T0 - 400, "turn-z1-0001", "earlier") + [{"type": "assistant", "timestamp": iso(T0 - 100), "message": {"content": [{"type": "text", "text": "done"}]}}])
        old, new = self.parked_log(), self.background_log()
        history = {"earlier": PANE, OLD: PANE}
        self.assertEqual(self.chain(old, limit=3, history=history), ["earlier", OLD, NEW])
        self.assertEqual(self.chain(old, limit=2, history=history), [OLD, NEW], "the oldest gives way, the asked-for session and its background session stay")

    def test_a_conversation_moved_twice_is_followed_to_the_end(self):
        old = self.parked_log()
        second = self.put(NEW, said("the plan so far", T0 + 100, "turn-a1-0001", NEW, {"sessionKind": "bg"}) + said("the open item", T0 + 200, "turn-b1-0001", NEW, {"sessionKind": "bg"})
                          + said("a question to the background session", T0 + 400, "turn-c1-0001", NEW, {"sessionKind": "bg"}) + [marker(NEW, LATER, T0 + 450)])
        third = self.put(LATER, said("the open item", T0 + 200, "turn-b1-0001", LATER, {"sessionKind": "bg"}) + said("a question to the background session", T0 + 400, "turn-c1-0001", LATER, {"sessionKind": "bg"})
                         + said("a question in the last one", T0 + 500, "turn-g1-0001", LATER, {"sessionKind": "bg"}))
        self.assertEqual(self.chain(old), [OLD, NEW, LATER])
        turns = [e["uid"] for e in self.tab(self.chain_paths(old)) if e["source"] != "session"]
        self.assertEqual(turns, ["turn-e1-0001", "turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-g1-0001"], "each turn once across the three logs")

    def test_a_clear_or_restart_chain_is_unchanged_and_shows_what_it_always_showed(self):
        # The same record id in two sessions that are not joined by a move stays in both: only the move's copy is cut.
        first = self.put("first", said("the plan so far", T0, "turn-a1-0001", "first") + [reply("done", T0 + 50)])
        second = self.put("second", said("the plan so far", T0 + 20, "turn-a1-0001", "second") + [reply("done too", T0 + 60)])
        with mock.patch.dict(builder._PANE_HISTORY, {"first": PANE, "second": PANE}, clear=True):
            loaded = {member: builder.parsed_log(member, None) for member in (first, second)}
            exchanges = builder.chain_exchanges([first, second], loaded)
        self.assertEqual([e["uid"] for e in exchanges if e["source"] != "session"], ["turn-a1-0001", "turn-a1-0001"])
        self.assertEqual([e["label"] for e in exchanges if e["source"] == "session"],
                         ["Session first, until Claude restarted; replies go to the newest", "Session second, the newest in this pane"])

    def test_the_window_for_a_restart_in_the_pane_is_unchanged(self):
        first = self.put("first", said("a question", T0, "turn-a1-0001", "first") + [reply("done", T0 + 50)])
        second = self.put("second", said("another", T0 + 50 + 120, "turn-b1-0001", "second") + [reply("ok", T0 + 190)])
        third = self.put("third", said("a much later one", T0 + 50 + 3 * 3600, "turn-c1-0001", "third") + [reply("ok", T0 + 3 * 3600 + 100)])
        history = {name: PANE for name in ("first", "second", "third")}
        self.assertEqual(self.chain(second, history=history), ["first", "second"], "2 minutes joins")
        self.assertEqual(self.chain(third, history=history), ["third"], "hours do not")

    # ------------------------------------------------------------------------------------------------- tabs, panes and threads

    def test_the_tab_keeps_the_pane_of_the_session_it_moved_from_and_only_then(self):
        old, new = self.parked_log(), self.background_log()
        labels = {OLD: {**PANE, "live": True}}
        self.assertEqual(builder.tab_pane(labels, [OLD, NEW]), {**PANE, "live": True}, "Herdr still names the parked session")
        self.assertEqual(builder.tab_pane({**labels, NEW: {**PANE, "pane": "w1:p2", "live": True}}, [OLD, NEW])["pane"], "w1:p2", "the newest session's own pane wins")
        self.put(OTHER, said("something else entirely", T0 + 3 * 3600, "turn-o1-0001", OTHER))
        self.assertIsNone(builder.tab_pane({OTHER: {**PANE, "live": True}}, [OTHER, NEW]), "a session that did not move into it lends no pane")
        self.assertEqual(builder.tab_pane(labels, [OLD])["pane"], "wBK:pR")
        self.assertIsNone(builder.tab_pane({}, [OLD, NEW]))

    def test_the_build_names_the_session_whose_pane_the_tab_keeps_so_the_page_sends_to_that_pane(self):
        old, new = self.parked_log(), self.background_log()
        labels = {OLD: {**PANE, "live": True}}
        self.assertEqual(builder.pane_owner(labels, [OLD, NEW]), OLD, "the page looks the live pane up, and sends, by this id")
        self.assertIsNone(builder.pane_owner({**labels, NEW: {**PANE, "live": True}}, [OLD, NEW]), "the newest session's own pane: nothing to name")
        self.assertIsNone(builder.pane_owner(labels, [OLD]))
        self.assertIsNone(builder.pane_owner({}, [OLD, NEW]))
        self.put(OTHER, said("something else entirely", T0 + 3 * 3600, "turn-o1-0001", OTHER))
        self.assertIsNone(builder.pane_owner({OTHER: {**PANE, "live": True}}, [OTHER, NEW]), "a session that did not move into it lends no pane")
        self.assertIsNone(builder.pane_owner(labels, []))

    def test_the_two_listings_of_one_conversation_are_one_tab_whichever_comes_first(self):
        old, new = self.parked_log(), self.background_log()
        both = (self.chain_paths(old), self.chain_paths(new))
        self.assertEqual(both[0], [old, new])
        with mock.patch.dict(builder._PANE_HISTORY, {OLD: PANE}, clear=True):
            for order in ([([new], 0), (both[0], 1)], [(both[0], 0), ([new], 1)]):
                threads = [({"id": "main"}, chain) for chain, _ in order]
                kept, held = builder.current_threads(threads)
                self.assertEqual([list(chain) for _, chain in kept], [[old, new]], order)
        # equal lengths: the first stays, as before
        kept, _ = builder.current_threads([({"id": "main"}, [old, new]), ({"id": "main"}, [old, new])])
        self.assertEqual(len(kept), 1)

    def test_the_conversation_is_listed_by_its_newest_session_so_the_server_watches_the_background_log(self):
        # reader.rebuild_frozen lists the newest session of each listed session's chain: here the background one.
        old, new = self.parked_log(), self.background_log()
        self.assertEqual(builder.log_session_id(self.chain_paths(old)[-1]), NEW)

    def test_a_background_session_with_no_parked_session_to_name_it_reads_alone_with_the_copy_its_own_log_holds(self):
        old, new = self.parked_log(), self.background_log()
        chain = self.chain_paths(new)
        self.assertEqual([m.stem for m in chain], [NEW], "the log that names it is not asked, and no process says: nothing is joined")
        self.assertEqual([e["uid"] for e in self.tab(chain) if e["source"] != "session"], ["turn-a1-0001", "turn-b1-0001", "turn-c1-0001", "turn-d1-0001"])


if __name__ == "__main__":
    unittest.main()
