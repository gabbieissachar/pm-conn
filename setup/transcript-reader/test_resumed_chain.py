"""Tests for a pane cleared with /clear and then started again on the session from before the clear (`claude --resume <that session>`): the
reader ends the pane's chain on the session that runs, so the page names it and Send is on.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_resumed_chain.py
The case it was written for: after /clear and a resume of the earlier session, the page said "No live Herdr pane runs this session" under a
divider naming the empty log /clear left. Herdr and the live Claude process both named the earlier session, no process ran the empty one, and
the chain (oldest start first) ended on the empty log, which no pane runs, so the page's pane lookup (the session on screen) found nothing.
Fixtures are invented logs and process records in scratch folders standing in for the home folder; nothing under the real ~/.claude* is read,
Herdr is faked by the pane history and the set of live panes (what pane_labels records), and no server runs.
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
from test_reader import CLEAR, T0, iso, log, prompt, reply  # noqa: E402
from test_resident import drop_caches  # noqa: E402

FOLDER = "-Users-someone-fm-homes-lab"
BEFORE = "5613120f-1111-4111-8111-111111111111"  # the session from before the clear: resumed, and the one Herdr and the process name
EMPTY = "2cac5cbc-2222-4222-8222-222222222222"  # the log /clear left behind: no process runs it
EARLIER = "3a3a3a3a-3333-4333-8333-333333333333"  # a session the pane ran before BEFORE
OTHER = "0f543461-7a66-41ae-9e44-940aa9106976"  # a session of another pane
PANE = {"herdr": "demo", "pane": "wBK:pR", "label": "leader", "life": "1", "status": "idle", "title": "t"}
ELSEWHERE = {**PANE, "pane": "w9:p9", "label": "elsewhere"}
CLEARED_AT = T0 + 300


def said(text, at, session):
    return [{**prompt(text, iso(at)), "sessionId": session}, {**reply("the reply to: " + text, at + 5), "sessionId": session}]


class ResumedChainTest(unittest.TestCase):
    """HOME is a scratch folder with the Claude config folders ~/.claude and ~/.claude-personal (each with a sessions folder for process records)."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name).resolve()
        self.sessions = self.home / ".claude" / "sessions"
        for folder in (".claude", ".claude-personal"):
            (self.home / folder / "sessions").mkdir(parents=True)
            (self.home / folder / "projects" / FOLDER).mkdir(parents=True)
        patches = [
            mock.patch.dict(os.environ, {"HOME": str(self.home), "CLAUDE_CONFIG_DIR": "", "CONN_READER_CLAUDE_HOMES": ""}),
            mock.patch.object(builder, "PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "DEFAULT_PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "CLAUDE_SESSIONS", self.sessions),
            mock.patch.object(builder, "DEFAULT_CLAUDE_SESSIONS", self.sessions),  # equal: every config folder's sessions folder is read, as it is for real
            mock.patch.object(builder, "ACCOUNT_MAP", self.home / ".config" / "conn" / "claude-accounts.json"),
            mock.patch.object(builder, "LOG_LIST_REUSE", 0.0),
            mock.patch.object(builder, "_OTHER_HOMES", {}),
            mock.patch.object(builder, "_LOG_INDEX", {}),
            mock.patch.object(builder, "_LISTINGS", {}),
            mock.patch.object(builder, "_PICKED", {}),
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
        self.dead = subprocess.Popen(["true"])
        self.dead.wait()  # a process id that no process holds

    # ------------------------------------------------------------------------------------------------------------- fixtures

    def put(self, name, records, written, config=".claude"):
        drop_caches()
        path = self.home / config / "projects" / FOLDER / f"{name}.jsonl"
        log(path, records, written)
        return path

    def before_log(self, config=".claude", written=CLEARED_AT + 5, tail=()):
        """The session from before the clear: two turns, the last at the clear. <tail> are records after them (a resume writes some with no time)."""
        return self.put(BEFORE, said("an earlier question", T0, BEFORE) + said("the plan so far", T0 + 100, BEFORE) + list(tail), written, config)

    def empty_log(self, name=EMPTY):
        """What /clear leaves: a log that holds the command and nothing else."""
        return self.put(name, [{**prompt(CLEAR, iso(CLEARED_AT)), "sessionId": name}], CLEARED_AT + 1)

    def process(self, session, pid=None, config=".claude", **fields):
        """The record a running Claude process keeps in its config folder's sessions folder (the test's own process stands for it)."""
        pid = os.getpid() if pid is None else pid
        (self.home / config / "sessions" / f"{pid}.json").write_text(json.dumps({"pid": pid, "sessionId": session, "kind": "interactive", **fields}))

    def resumed(self, session=BEFORE, config=".claude"):
        """`claude --resume <session>` in the pane: the process record names it; Herdr names it for a live pane."""
        self.process(session, config=config)
        return {session}

    def history(self, *sessions, pane=PANE):
        return {session: pane for session in sessions}

    def chain(self, path, history, live, limit=20):
        with mock.patch.dict(builder._PANE_HISTORY, history, clear=True), mock.patch.object(builder, "_LIVE_PANES", set(live)):
            return [member.stem for member in builder.session_chain(path, limit)]

    def page(self, path, history, live):
        """What the build makes of the conversation <path> is in: the thread (thread_session), and the pane lookup the page does (the live
        pane of the session on screen, or the one `pane_session` names), against the panes Herdr lists now (<live>, as the server's state does)."""
        with mock.patch.dict(builder._PANE_HISTORY, history, clear=True), mock.patch.object(builder, "_LIVE_PANES", set(live)):
            chain = builder.session_chain(path)
            loaded = {member: builder.parsed_log(member, None) for member in chain}
            session = builder.thread_session({"id": "main", "home": self.home}, chain, loaded, None)
            labels = {sid: {**history[sid], "live": sid in live} for sid in session["ids"] if sid in history}
            session["pane"] = builder.tab_pane(labels, session["ids"])
            owner = builder.pane_owner(labels, session["ids"])
            if owner:
                session["pane_session"] = owner
        session["send_on"] = (session.get("pane_session") or session["id"]) in live  # template.html: link.panes[paneKey(session)]
        return session

    # ------------------------------------------------------------------------------ the case it was written for

    def test_the_empty_log_the_clear_left_is_the_newest_when_nothing_says_the_earlier_session_runs(self):
        before, empty = self.before_log(), self.empty_log()
        history = self.history(BEFORE, EMPTY)
        page = self.page(before, history, live=set())
        self.assertEqual(page["ids"], [BEFORE, EMPTY], "what the reader always did")
        self.assertEqual(page["id"], EMPTY)
        self.assertFalse(page["send_on"])

    def test_the_page_binds_the_session_the_pane_runs_after_a_clear_and_a_resume_of_the_session_from_before(self):
        # Reproduces the report: the same fixture with nothing running leaves the empty log last (the test above); with the resumed process and
        # Herdr naming the earlier session, the chain ends on it and the page's own session id is the one Herdr's pane runs.
        before, empty = self.before_log(), self.empty_log()
        history, live = self.history(BEFORE, EMPTY), self.resumed()
        for start in (before, empty):
            self.assertEqual(self.chain(start, history, live), [EMPTY, BEFORE], f"from {start.stem[:8]}")
        page = self.page(empty, history, live)
        self.assertEqual((page["id"], page["ids"]), (BEFORE, [EMPTY, BEFORE]))
        self.assertTrue(page["send_on"], "Send is on: the pane Herdr lists runs the session on screen")
        self.assertTrue(page["pane"]["live"])
        self.assertNotIn("pane_session", page, "the tab's own session is the one the pane runs")
        self.assertEqual(page["file"], str(before))

    def test_the_divider_names_the_resumed_session_as_the_newest_and_the_turns_show_once(self):
        before, empty = self.before_log(), self.empty_log()
        page = self.page(empty, self.history(BEFORE, EMPTY), self.resumed())
        self.assertEqual([e["label"] for e in page["exchanges"] if e["source"] == "session" and e["label"].startswith("Session")],
                         [f"Session {EMPTY[:8]}, until Claude restarted; replies go to the newest", f"Session {BEFORE[:8]}, the newest in this pane"])
        self.assertEqual([e["input"] for e in page["exchanges"] if e["source"] not in ("session",) and e["input"] and "/clear" not in e["input"]],
                         ["an earlier question", "the plan so far"])

    def test_a_pane_that_ran_more_sessions_before_keeps_them_in_order_and_ends_on_the_resumed_one(self):
        earlier = self.put(EARLIER, said("long ago", T0 - 600, EARLIER), T0 - 400)
        before = self.before_log()
        empty = self.empty_log()
        history = self.history(EARLIER, BEFORE, EMPTY)
        live = self.resumed()
        self.assertEqual(self.chain(empty, history, live), [EARLIER, EMPTY, BEFORE])

    def test_the_server_lists_the_resumed_session_as_the_newest_of_the_conversation(self):
        # reader.rebuild_frozen lists the newest session of each listed session's chain: the one that runs, so its log is the one watched.
        before, empty = self.before_log(), self.empty_log()
        chain = [builder.find_session_file(sid) for sid in (EMPTY, BEFORE)]
        with mock.patch.dict(builder._PANE_HISTORY, self.history(BEFORE, EMPTY), clear=True), mock.patch.object(builder, "_LIVE_PANES", self.resumed()):
            self.assertEqual(builder.log_session_id(builder.session_chain(empty)[-1]), BEFORE)
            self.assertEqual(builder.session_chain(before), [empty, before])
        self.assertEqual(chain, [empty, before])

    # ------------------------------------------------------------------------- both proofs, in the same pane, or nothing moves

    def test_a_process_alone_or_herdr_alone_moves_nothing(self):
        before, empty = self.before_log(), self.empty_log()
        history = self.history(BEFORE, EMPTY)
        self.process(BEFORE)
        self.assertEqual(self.chain(empty, history, live=set()), [BEFORE, EMPTY], "a process, and Herdr names no live pane for the session")
        (self.home / ".claude" / "sessions" / f"{os.getpid()}.json").unlink()
        self.assertEqual(self.chain(empty, history, live={BEFORE}), [BEFORE, EMPTY], "Herdr names it, and no process holds it")

    def test_a_process_that_has_ended_says_nothing(self):
        before, empty = self.before_log(), self.empty_log()
        self.process(BEFORE, pid=self.dead.pid)
        self.assertEqual(self.chain(empty, self.history(BEFORE, EMPTY), live={BEFORE}), [BEFORE, EMPTY])

    def test_a_process_on_the_last_session_keeps_it_last(self):
        # The pane's own newest session runs (a /clear in the pane that Claude followed): nothing is reordered.
        before, empty = self.before_log(), self.empty_log()
        self.process(EMPTY)
        self.assertEqual(self.chain(empty, self.history(BEFORE, EMPTY), live={EMPTY}), [BEFORE, EMPTY])
        self.process(BEFORE, pid=os.getppid())  # and one on the earlier session beside it changes nothing
        with mock.patch.object(os, "kill", lambda pid, sig: None):
            self.assertEqual(self.chain(empty, self.history(BEFORE, EMPTY), live={BEFORE, EMPTY}), [BEFORE, EMPTY])

    def test_a_session_that_ran_in_another_pane_is_not_made_the_last(self):
        before, empty = self.before_log(), self.empty_log()
        history = {BEFORE: ELSEWHERE, EMPTY: PANE}
        # The folder still joins the two logs (a /clear's log is the nearest in the folder); the pane that ran the earlier session is not the last log's.
        self.assertEqual(self.chain(empty, history, self.resumed()), [BEFORE, EMPTY], "the order the logs began in")
        history = {BEFORE: PANE, EMPTY: PANE}
        self.process(OTHER)
        self.assertEqual(self.chain(empty, history, {OTHER}), [BEFORE, EMPTY], "another session runs somewhere")

    def test_a_clear_no_rebuild_saw_still_ends_on_the_resumed_session(self):
        before, empty = self.before_log(), self.empty_log()
        history, live = self.history(BEFORE), self.resumed()
        for start in (before, empty):
            self.assertEqual(self.chain(start, history, live), [EMPTY, BEFORE], f"from {start.stem[:8]}")
        page = self.page(empty, history, live)
        self.assertEqual(page["id"], BEFORE)
        self.assertTrue(page["send_on"])

    def test_an_empty_log_recorded_in_another_pane_keeps_the_order(self):
        before, empty = self.before_log(), self.empty_log()
        history = {BEFORE: PANE, EMPTY: ELSEWHERE}
        live = self.resumed()
        self.assertEqual(self.chain(empty, history, live), [BEFORE, EMPTY])
        self.assertFalse(self.page(empty, history, live)["send_on"])

    def test_a_chain_of_one_session_is_untouched(self):
        before = self.before_log()
        self.assertEqual(self.chain(before, self.history(BEFORE), self.resumed()), [BEFORE])

    # ---------------------------------------------------------------------- one session id in two Claude config folders

    def test_the_session_in_two_config_folders_is_read_from_the_copy_written_most_recently(self):
        # The pre-clear session sits in ~/.claude (as it was when /clear came) and in ~/.claude-personal (where it was resumed: the copy holds its turns
        # and what the resume wrote since, a record with no time, so it was written last and is longer).
        old = self.before_log(".claude", written=CLEARED_AT + 5)
        resumed = self.before_log(".claude-personal", written=CLEARED_AT + 400, tail=[{"type": "last-prompt", "sessionId": BEFORE, "lastPrompt": "the plan so far"}])
        empty = self.empty_log()
        self.assertNotEqual(old, resumed)
        self.assertEqual(builder.find_session_file(BEFORE), resumed)
        self.process(BEFORE, config=".claude-personal")
        history, live = self.history(BEFORE, EMPTY), {BEFORE}
        self.assertEqual(self.chain(empty, history, live), [EMPTY, BEFORE])
        page = self.page(empty, history, live)
        self.assertEqual(page["id"], BEFORE)
        self.assertEqual(page["file"], str(resumed), "the page reads the copy written last")
        self.assertTrue(page["send_on"])

    def test_a_copy_that_went_apart_is_the_one_written_last_whichever_folder_sorts_first(self):
        old = self.before_log(".claude", written=T0 + 900)
        diverged = self.put(BEFORE, said("a different first question", T0, BEFORE) + said("and its plan", T0 + 100, BEFORE), T0 + 1000, ".claude-personal")
        self.assertEqual(builder.find_session_file(BEFORE), diverged)
        os.utime(old, (T0 + 1100, T0 + 1100))
        drop_caches()
        builder._LOG_INDEX.clear()
        self.assertEqual(builder.find_session_file(BEFORE), old)
        empty = self.empty_log()
        self.process(BEFORE, config=".claude-personal")
        page = self.page(empty, self.history(BEFORE, EMPTY), {BEFORE})
        self.assertEqual(page["id"], BEFORE)
        self.assertEqual(page["file"], str(old), "the copy written last, in either folder")


if __name__ == "__main__":
    unittest.main()
