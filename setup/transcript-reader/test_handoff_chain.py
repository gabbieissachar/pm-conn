"""Tests for a session started in a pane from a handoff file the pane's earlier session wrote: the reader keeps the earlier conversation
in the pane's tab, however long the gap and under whichever Claude config folder (account) each side ran.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_handoff_chain.py
The case it was written for: a session writes a handoff file and ends; some 20 minutes later Claude is started again in the same Herdr
pane, under another account's config folder, and given the file's path. The 10 minutes a restart may take to still be one conversation
(RESTART_WINDOW) had passed, and the tab showed only the new session. Fixtures are invented logs in scratch folders standing in for
the home folder (HOME is pointed at one); nothing under the real ~/.claude* is read, and Herdr is faked by the pane history.
"""

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
from reader import builder  # noqa: E402
from test_reader import CLEAR, T0, iso, log, prompt, reply, tool_use  # noqa: E402
from test_resident import drop_caches  # noqa: E402

FOLDER = "-Users-someone-work-learning"  # the project folder both accounts keep this pane's logs in
HANDOFF = "/Users/someone/fm-homes/lab/data/handoffs/2026-11-21-plan-r3.md"
OTHER = "/Users/someone/fm-homes/lab/data/handoffs/2026-11-21-other-r1.md"
BODY = ("# Handoff: plan, r3\n\nPurpose of the restart: clear a long context. Direction is unchanged.\n\n"
        + "".join(f"- Decision {n}: keep the chapter order and the naming rules as agreed.\n" for n in range(1, 15)))
PANE = {"herdr": "demo", "pane": "w1:p1", "label": "teach", "life": "1"}
GAP = 22 * 60  # seconds from the old session's last write to the new session's first record, past RESTART_WINDOW


def meta(text, at):
    return {"type": "user", "isMeta": True, "timestamp": iso(at), "message": {"role": "user", "content": text}}


def opening(text, at, files=()):
    """What a session starts with once Claude is up: the /model command it was run with, the typed prompt <text>, and a Read of each file."""
    records = [meta("<local-command-caveat>The command below was run directly in Claude Code.</local-command-caveat>", at),
               prompt("<command-name>/model</command-name>\n<command-message>model</command-message>\n<command-args></command-args>", iso(at)),
               prompt("<local-command-stdout>Set model to Opus</local-command-stdout>", iso(at)),
               prompt(text, iso(at + 20))]
    records += [tool_use("Read", {"file_path": name}, at + 22 + n) for n, name in enumerate(files)]
    return records + [reply("Read it. Ready to go on.", at + 40)]


class HandoffChainTest(unittest.TestCase):
    """HOME is a scratch folder with two Claude config folders under it, one per account, each with the pane's project folder."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        patches = [
            mock.patch.dict(os.environ, {"HOME": str(self.home), "CLAUDE_CONFIG_DIR": "", "CONN_READER_CLAUDE_HOMES": ""}),
            mock.patch.object(builder, "PROJECTS", self.home / ".claude" / "projects"),
            mock.patch.object(builder, "DEFAULT_PROJECTS", self.home / ".claude" / "projects"),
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
        for account in (".claude", ".claude-acct-a", ".claude-acct-b"):
            (self.home / account / "projects" / FOLDER).mkdir(parents=True)
        self.old_end = T0 + 330
        self.start = self.old_end + GAP

    def put(self, account, name, records, fresh=True):
        """A log of <account>'s with <records>, last written when its last record was. With <fresh>, what the reader learned of logs
        before is dropped, as a build from nothing has it (a rewritten log of the same name and time is not told apart by its size)."""
        if fresh:
            drop_caches()
        path = self.home / account / "projects" / FOLDER / f"{name}.jsonl"
        log(path, records, max(builder.iso_to_epoch(record["timestamp"]) for record in records if isinstance(record.get("timestamp"), str)))
        return path

    def old_session(self, name="old", target=HANDOFF, body=BODY, tool="Write", fresh=True):
        """A session of the first account that wrote a handoff file near its end."""
        used = {"file_path": target, "content": body} if tool == "Write" else {"file_path": target, "old_string": "a", "new_string": "b"}
        return self.put(".claude-acct-a", name,
                        [prompt("let us plan module 4", iso(T0)), reply("here is the plan", T0 + 100), tool_use(tool, used, T0 + 300),
                         reply("The handoff is saved.", T0 + 310), reply("Done.", self.old_end)], fresh)

    def new_session(self, text=HANDOFF, files=(), name="new", start=None, account=".claude-acct-b", fresh=True):
        """A session of the second account that starts with <text> as its first prompt, GAP seconds after the old one ended."""
        began = self.start if start is None else start
        return self.put(account, name, opening(text, began, files) + [prompt("a later question", iso(began + 900)), reply("a later answer", began + 905)], fresh)

    def chain(self, path, history=None):
        history = {"old": PANE, "new": PANE} if history is None else history
        with mock.patch.dict(builder._PANE_HISTORY, history, clear=True):
            return [member.stem for member in builder.session_chain(path)]

    # ------------------------------------------------------------------ the case it was written for

    def test_a_session_started_in_the_pane_from_a_handoff_the_old_one_wrote_keeps_the_earlier_conversation(self):
        old, new = self.old_session(), self.new_session()
        self.assertEqual(builder.cleared_at(builder.head_records(new)), None)
        self.assertGreater(self.start - self.old_end, builder.RESTART_WINDOW, "the case is one the 10 minute window does not cover")
        self.assertEqual(self.chain(new), ["old", "new"])
        self.assertEqual(self.chain(old), ["old", "new"], "the same conversation read from the older session")
        self.assertIn("-acct-a", str(old))
        self.assertIn("-acct-b", str(new))

    def test_it_holds_however_long_the_gap(self):
        self.old_session()
        for gap in (3 * 3600, 5 * 86400):
            with self.subTest(gap=gap):
                self.start = self.old_end + gap
                self.assertEqual(self.chain(self.new_session()), ["old", "new"])

    def test_the_new_session_reading_the_file_in_its_first_turn_is_enough(self):
        # Typed "continue from the latest handoff"; Claude found the file and read it.
        self.old_session()
        self.assertEqual(self.chain(self.new_session("continue from the latest handoff", files=[HANDOFF])), ["old", "new"])

    def test_the_path_may_come_in_the_ways_it_is_typed(self):
        self.old_session()
        for text in (f"Read `{HANDOFF}` and carry on", f"Please read {HANDOFF}.", f'"{HANDOFF}" is the plan', f"({HANDOFF})",
                     f"first read this:\n\n{HANDOFF}\n\nthen ask me"):
            with self.subTest(text=text):
                self.assertEqual(self.chain(self.new_session(text)), ["old", "new"])

    def test_a_path_written_from_the_home_folder_is_the_same_file(self):
        # ~/... is the home folder's path: here the scratch home stands for it (HOME), as the old session wrote it.
        written = f"{self.home}/fm-homes/lab/data/handoffs/2026-11-21-plan-r3.md"
        self.old_session(target=written)
        self.assertEqual(self.chain(self.new_session("read ~/fm-homes/lab/data/handoffs/2026-11-21-plan-r3.md")), ["old", "new"])
        self.assertEqual(self.chain(self.new_session("read ~/fm-homes/lab/data/handoffs/2026-11-21-plan-r4.md")), ["new"], "another file")
        self.assertEqual(self.chain(self.new_session("read ~/elsewhere/../fm-homes/lab/data/handoffs/./2026-11-21-plan-r3.md")), ["old", "new"],
                         "the same file by another route")

    def test_the_handoff_pasted_in_is_the_same_link(self):
        self.old_session()
        self.assertEqual(self.chain(self.new_session("Here is the handoff.\n\n" + BODY + "\nPlease continue.")), ["old", "new"])
        # A paste with the lines wrapped and the spaces changed is the same text.
        wrapped = " ".join(BODY.split()).replace(". ", ".\n  ")
        self.assertEqual(self.chain(self.new_session(wrapped)), ["old", "new"])

    def test_a_handoff_the_old_session_changed_with_an_edit_counts_and_the_nearest_writer_is_the_one(self):
        # Written by an earlier session and edited by the one before the restart: the last session to write it is the old one.
        self.put(".claude-acct-a", "first-writer", [prompt("start", iso(T0 - 5000)), tool_use("Write", {"file_path": HANDOFF, "content": BODY}, T0 - 4900),
                                                    reply("saved", T0 - 4800)])
        self.old_session(tool="Edit")
        self.new_session()
        history = {"first-writer": PANE, "old": PANE, "new": PANE}
        self.assertEqual(self.chain(self.home / ".claude-acct-b" / "projects" / FOLDER / "new.jsonl", history), ["old", "new"])

    def test_the_earlier_sessions_of_the_pane_come_with_the_old_one(self):
        # old was itself started by a /clear from before: the whole chain of the pane is under the newest.
        before = self.put(".claude-acct-a", "before", [prompt("the first part", iso(T0 - 600)), reply("ok", T0 - 90)])
        old = self.put(".claude-acct-a", "old", [prompt(CLEAR, iso(T0 - 89)), prompt("the second part", iso(T0 - 80)),
                                                tool_use("Write", {"file_path": HANDOFF, "content": BODY}, T0 + 300), reply("Done.", self.old_end)])
        self.new_session()
        self.assertEqual(self.chain(old, {"before": PANE, "old": PANE, "new": PANE}), ["before", "old", "new"])

    def test_a_session_in_between_that_the_pane_ran_does_not_hide_the_link(self):
        # Another session in the pane, started from the same file, with no log left that joins it to either (it was a mistake and is
        # kept short): the new session still comes from the old one, the writer of the file it names.
        self.old_session()
        self.put(".claude-acct-b", "mistake", opening(HANDOFF, self.old_end + 300, [HANDOFF]))
        self.new_session()
        history = {"old": PANE, "mistake": PANE, "new": PANE}
        self.assertEqual(self.chain(self.home / ".claude-acct-b" / "projects" / FOLDER / "new.jsonl", history)[-2:], ["old", "new"])

    # ------------------------------------------------------------------ what it does not chain

    def test_another_pane_that_names_the_same_file_is_not_joined(self):
        self.old_session()
        new = self.new_session()
        for other in ({**PANE, "pane": "w1:p2"}, {**PANE, "label": "elsewhere", "pane": ""}, {**PANE, "herdr": "work"}, {**PANE, "life": "2"}):
            with self.subTest(pane=other):
                self.assertEqual(self.chain(new, {"old": PANE, "new": other}), ["new"])
        self.assertEqual(self.chain(new, {"old": PANE}), ["new"], "a session never seen in a pane has no pane to share")
        self.assertEqual(self.chain(new, {}), ["new"], "no pane history, no join")

    def test_a_session_that_reads_the_file_later_in_its_conversation_is_not_joined(self):
        # Started on other work in the pane, long after; it looks at the old handoff in its second turn, not as how it began.
        self.old_session()
        records = (opening("fix the failing check in the grader", self.start)
                   + [prompt(f"also compare with {HANDOFF}", iso(self.start + 300)), tool_use("Read", {"file_path": HANDOFF}, self.start + 310)])
        later = self.put(".claude-acct-b", "new", records)
        self.assertEqual(self.chain(later), ["new"])
        # Nor does a Read, in its first turn, of a handoff the old session did not write.
        self.assertEqual(self.chain(self.new_session("fix the failing check in the grader", files=[OTHER])), ["new"])

    def test_a_file_the_old_session_only_read_is_not_a_handoff_it_wrote(self):
        self.put(".claude-acct-a", "old", [prompt("read the plan", iso(T0)), tool_use("Read", {"file_path": HANDOFF}, T0 + 50), reply("Done.", self.old_end)])
        self.assertEqual(self.chain(self.new_session()), ["new"])

    def test_a_file_written_after_the_new_session_began_is_not_what_it_started_from(self):
        self.put(".claude-acct-a", "old", [prompt("plan", iso(T0)), tool_use("Write", {"file_path": HANDOFF, "content": BODY}, self.start + 600),
                                           reply("Done.", self.start + 700)])
        self.assertEqual(self.chain(self.new_session()), ["new"])

    def test_a_file_that_is_not_a_handoff_is_not_a_link(self):
        # Sessions of one pane on one project edit and read the same code and notes all the time.
        code = "/Users/someone/work/learning/grader.py"
        notes = "/Users/someone/work/learning/NOTES.md"
        handoff_service = "/Users/someone/work/handoff-service/README.md"
        for name in (code, notes, handoff_service):
            with self.subTest(file=name):
                self.old_session(target=name)
                self.assertEqual(self.chain(self.new_session(f"carry on with {name}", files=[name])), ["new"])

    def test_a_handoff_the_new_session_does_not_name_is_not_a_link(self):
        self.old_session()
        self.assertEqual(self.chain(self.new_session(f"read {OTHER}", files=[OTHER])), ["new"])
        self.assertEqual(self.chain(self.new_session("let us start something new and unrelated")), ["new"])
        # A paste of some other text, or of a short piece of the handoff, is no paste of it.
        self.assertEqual(self.chain(self.new_session("a long note of my own. " * 40)), ["new"])
        self.assertEqual(self.chain(self.new_session(BODY[:120])), ["new"])
        self.assertEqual(self.chain(self.new_session(BODY[:150] + " something else entirely. " * 30)), ["new"], "the start of it, in a long prompt of other things")

    def test_a_session_begun_with_clear_goes_by_its_clear_alone(self):
        self.old_session()
        new = self.put(".claude-acct-b", "new", [prompt(CLEAR, iso(self.start)), prompt(HANDOFF, iso(self.start + 20)),
                                                 tool_use("Read", {"file_path": HANDOFF}, self.start + 22)])
        self.assertEqual(self.chain(new), ["new"], "a clear names the log it left, and this one left none")

    def test_a_session_that_began_before_the_old_one_is_not_after_it(self):
        # The pane's newer session wrote the file, and an older session names it: nothing runs backwards.
        early = self.put(".claude-acct-b", "early", opening(HANDOFF, T0 - 4000, [HANDOFF]))
        self.old_session(fresh=False)
        self.assertEqual(self.chain(early, {"old": PANE, "early": PANE}), ["early"])

    def test_the_window_for_a_restart_with_no_handoff_is_what_it_was(self):
        # Claude started again in the pane 2 minutes after the old session, with no file: joined. 22 minutes after: not.
        self.put(".claude-acct-a", "old", [prompt("the brief", iso(T0)), reply("working", self.old_end)])
        soon = self.put(".claude-acct-b", "new", opening("the brief again", self.old_end + 120))
        self.assertEqual(self.chain(soon), ["old", "new"])
        late = self.put(".claude-acct-b", "new", opening("the brief again", self.start))
        self.assertEqual(self.chain(late), ["new"])

    def test_the_same_handoff_named_by_two_sessions_of_the_pane_joins_each_to_the_writer_and_the_writer_to_the_first(self):
        old = self.old_session()
        first = self.put(".claude-acct-b", "first", opening(HANDOFF, self.start))
        second = self.put(".claude-acct-b", "second", opening(HANDOFF, self.start + 5 * 86400))
        history = {"old": PANE, "first": PANE, "second": PANE}
        self.assertEqual(self.chain(first, history), ["old", "first"])
        self.assertEqual(self.chain(second, history), ["old", "second"])
        self.assertEqual(self.chain(old, history), ["old", "first"], "the writer goes on to the session that took the file first")

    def test_what_one_look_at_a_log_found_is_not_kept_when_the_log_changes(self):
        # A log is looked at as it was written then: the handoff written after a first look is found by the next.
        old = self.put(".claude-acct-a", "old", [prompt("plan", iso(T0)), reply("working", self.old_end)])
        new = self.new_session(fresh=False)
        self.assertEqual(self.chain(new), ["new"])
        self.old_session(fresh=False)
        builder._LOG_INDEX.clear()  # the list of every log is reused for a second (LOG_LIST_REUSE), and holds the old log's old size until then
        self.assertEqual(self.chain(new), ["old", "new"])
        self.assertEqual(self.chain(old), ["old", "new"])

    def test_a_chain_made_this_way_is_the_same_inside_chains_frozen(self):
        old, new = self.old_session(), self.new_session()
        history = {"old": PANE, "new": PANE}
        with mock.patch.dict(builder._PANE_HISTORY, history, clear=True):
            with builder.chains_frozen():
                self.assertEqual([m.stem for m in builder.session_chain(new)], ["old", "new"])
                self.assertEqual([m.stem for m in builder.session_chain(old)], ["old", "new"])
            with builder.chains_frozen(quick=True):
                self.assertEqual([m.stem for m in builder.session_chain(new)], ["old", "new"])


if __name__ == "__main__":
    unittest.main()
