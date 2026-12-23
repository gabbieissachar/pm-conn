"""Tests for build_cache.py: the conversations a worker keeps between builds, and the page it writes from them.

Run from the repo root: python3 -m unittest setup/transcript-reader/test_cache.py
The page a build from kept conversations makes must be, byte for byte, the page build_prototype.build + write_page make from nothing,
after anything that can change one conversation, a file it names, or what the page says about all of them; and what did not change
must not be built again. Fixtures are synthetic (test_sync's lab).
"""

import argparse
import json
import os
import random
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "prototype"))
import build_cache  # noqa: E402
import build_questionnaire  # noqa: E402
import tool_steps  # noqa: E402
import test_resident  # noqa: E402
from test_resident import drop_caches  # noqa: E402
from test_sync import A, M, W, Lab, append_log, say, user, write_log  # noqa: E402
from test_sync import T0 as LAB_T0, iso as lab_iso  # noqa: E402
from test_reader import CLEAR  # noqa: E402
from reader import builder  # noqa: E402


def plain_task_files(folder):
    """build_prototype.task_files as it was before the cheaper walk (os.walk, and Path.resolve and is_file for every file): what the walk is held to."""
    roots = builder.mention_roots()
    base = folder.resolve()
    found = []
    for top, folders, names in os.walk(folder):
        depth = len(Path(top).relative_to(folder).parts)
        folders[:] = sorted(name for name in folders if not name.startswith(".") and name not in builder.TASK_SKIP) if depth < builder.MAX_TASK_DEPTH else []
        for name in names:
            if name.startswith("."):
                continue
            suffix = Path(name).suffix.lower()
            kind, limit = ("", builder.MAX_DOCUMENT_BYTES) if suffix == ".md" else ("html", builder.MAX_HTML_BYTES) if suffix in (".html", ".htm") \
                else ("image", builder.MAX_IMAGE_BYTES) if builder.IMAGE_SUFFIX.fullmatch(suffix) else (None, 0)
            if kind is None:
                continue
            try:
                real = (Path(top) / name).resolve()
                if real.is_file() and real.is_relative_to(base) and any(real.is_relative_to(root) for root in roots) and real.stat().st_size <= limit:
                    found.append((depth, str(real), real, kind))
            except (OSError, RuntimeError):
                continue
    found.sort(key=lambda item: (item[0], item[1]))
    return [(path, kind) for _, _, path, kind in found[:builder.MAX_TASK_FILES]], max(0, len(found) - builder.MAX_TASK_FILES)


class TaskWalk(unittest.TestCase):
    """build_prototype.task_files lists what the walk it replaced listed, on a folder with every kind of entry in it; and what it asks of
    the file system is what a recording keeps (a DirEntry's stat is not seen by it, so the walk asks by path)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.folder = self.root / "data" / "task"
        self.outside = self.root / "outside"
        self.outside.mkdir()
        (self.outside / "other.md").write_text("outside", encoding="utf-8")
        self.sizes = mock.patch.multiple(builder, MAX_DOCUMENT_BYTES=50, MAX_HTML_BYTES=50, MAX_IMAGE_BYTES=50)
        self.sizes.start()
        self.addCleanup(self.sizes.stop)

    def write(self, name, text="x"):
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path

    def fill(self):
        """Every kind of entry a task folder can hold, and the ones it must leave out."""
        for name in ("a.md", "B.MD", "c.txt", "d.html", "e.HTM", "f.png", "g.JPEG", "h.svg", "i.webp", "j.gif", "no-suffix", "trailing.", "é ü.md", "two.dots.md",
                     "sub/one.md", "sub/two.png", "sub/deeper/three.md", "sub/deeper/still/four.html", ".hidden.md", ".hidden/x.md", "node_modules/x.md",
                     "sub/node_modules/y.md", "sub/.hid/z.md", "empty.md"):
            self.write(name)
        for name, text in (("big.md", "b" * 200), ("big.html", "b" * 200), ("big.png", "b" * 200), ("limit.md", "l" * 50), ("over.md", "l" * 51)):
            self.write(name, text)
        for number in range(13):  # a chain of folders deeper than MAX_TASK_DEPTH
            self.write("/".join([f"d{n}" for n in range(number + 1)]) + "/m.md")
        os.symlink("sub/one.md", self.folder / "link-in.md")
        os.symlink(self.outside / "other.md", self.folder / "link-out.md")
        os.symlink("sub", self.folder / "link-dir.md")
        os.symlink("sub", self.folder / "linked-folder")
        os.symlink("missing.md", self.folder / "link-broken.md")
        os.symlink("loop-b.md", self.folder / "loop-a.md")
        os.symlink("loop-a.md", self.folder / "loop-b.md")
        os.symlink("sub/one.md", self.folder / "link-as-image.png")
        os.symlink(".hidden/x.md", self.folder / "link-into-hidden.md")
        os.symlink("big.md", self.folder / "link-to-big.md")
        os.symlink("c.txt", self.folder / "link-to-text.md")
        os.symlink("link-in.md", self.folder / "link-to-link.md")
        os.mkfifo(self.folder / "fifo.md")
        (self.folder / "folder.md").mkdir()
        self.write("folder.md/inside.md")
        locked = self.folder / "locked"
        self.write("locked/hidden-from-us.md")
        os.chmod(locked, 0)
        self.addCleanup(os.chmod, locked, 0o700)

    def same(self, folder=None):
        folder = folder or self.folder
        expected = plain_task_files(folder)
        self.assertEqual(builder.task_files(folder), expected)
        return expected

    def test_it_lists_what_the_walk_it_replaced_listed(self):
        self.fill()
        for limit in (400, 40, 7, 1):
            with self.subTest(limit=limit), mock.patch.object(builder, "MAX_TASK_FILES", limit):
                files, left = self.same()
                self.assertEqual(len(files), min(limit, len(files)))
        files, left = plain_task_files(self.folder)
        names = {path.name for path, _ in files}
        for listed in ("a.md", "B.MD", "d.html", "e.HTM", "f.png", "g.JPEG", "h.svg", "i.webp", "j.gif", "é ü.md", "two.dots.md", "one.md", "three.md", "four.html",
                       "empty.md", "limit.md", "m.md", "inside.md", "c.txt", "x.md"):  # the last two only through a link: link-to-text.md, link-into-hidden.md
            self.assertIn(listed, names, "the premise: the fixture holds it")
        for left_out in ("no-suffix", "trailing.", ".hidden.md", "y.md", "z.md", "big.md", "big.html", "big.png", "over.md", "other.md", "fifo.md", "hidden-from-us.md"):
            self.assertNotIn(left_out, names, "the premise: the fixture leaves it out")
        self.assertEqual(len([path for path, _ in files if path.name == "m.md"]), 10, "the folders below depth 10 are not walked")

    def test_a_task_folder_reached_through_a_link_lists_the_real_files(self):
        self.fill()
        via = self.root / "via"
        os.symlink(self.root / "data", via)
        files, _ = self.same(via / "task")
        self.assertTrue(files and all(self.root / "data" in path.parents for path, _ in files))

    def test_the_places_a_file_may_be_in_are_asked_per_folder(self):
        self.fill()
        for roots in ([], [self.root / "elsewhere"], [self.folder / "sub"], [self.folder / "sub" / "deeper", self.outside], [Path("/")], [self.root]):
            with self.subTest(roots=[str(root) for root in roots]), mock.patch.object(builder, "mention_roots", lambda roots=roots: roots):
                self.same()

    def test_an_empty_or_missing_folder_lists_nothing(self):
        self.folder.mkdir(parents=True)
        self.assertEqual(self.same(), ([], 0))
        self.assertEqual(self.same(self.root / "data" / "nothing"), ([], 0))

    def test_what_it_asks_is_recorded_each_folder_it_listed_and_each_file_it_could_list(self):
        for name in ("a.md", "b.html", "c.png", "d.txt", "sub/e.md", ".hidden/f.md", "node_modules/g.md", "big.md"):
            self.write(name, "b" * 200 if name == "big.md" else "x")
        with build_cache.recording() as reads:
            files, _ = builder.task_files(self.folder)
        seen = reads.seen
        self.assertEqual(sorted(path.name for path, _ in files), ["a.md", "b.html", "c.png", "e.md"])
        self.assertEqual(sorted(path for path in seen["dir"] if path.startswith(str(self.folder))), [str(self.folder), str(self.folder / "sub")],
                         "a folder the walk does not go into is not listed")
        self.assertEqual(sorted(path for path in seen["lstat"] if path.startswith(str(self.folder) + os.sep)),
                         sorted(str(self.folder / name) for name in ("a.md", "b.html", "c.png", "sub/e.md", "big.md")),
                         "the files that could be listed, large ones too, and no other")
        self.assertTrue(reads.hold({}))
        time.sleep(0.01)
        (self.folder / "a.md").write_text("an edit in place", encoding="utf-8")
        self.assertFalse(reads.hold({}), "an edit in place changes no folder: the file's own record shows it")

    def test_a_large_file_that_shrinks_and_a_listed_one_that_grows_are_seen(self):
        big, small = self.write("big.md", "b" * 200), self.write("small.md")
        with build_cache.recording() as reads:
            builder.task_files(self.folder)
        for path, text in ((big, "b"), (small, "s" * 200)):
            self.assertTrue(reads.hold({}))
            time.sleep(0.01)
            path.write_text(text, encoding="utf-8")
            self.assertFalse(reads.hold({}), path.name)
            with build_cache.recording() as reads:
                builder.task_files(self.folder)


class Case(unittest.TestCase):
    """A lab, and builds of it made both ways."""

    def setUp(self):
        self.lab = Lab(self)
        patch = mock.patch.dict(os.environ, {builder.FLEET_TIMELINE_ENV: ""})  # the lab switches the timeline on; the reader's page leaves it off, and so does a build kept
        patch.start()
        self.addCleanup(patch.stop)
        self.main = str(self.lab.main)
        self.sessions = [A, W, M]
        self.addCleanup(drop_caches)
        drop_caches()
        self.derived = []
        real = build_cache.derive

        def derive(home, chain, parent, cache, key):
            self.derived.append(builder.log_key(chain[-1]))
            return real(home, chain, parent, cache, key)
        patch = mock.patch.object(build_cache, "derive", derive)
        patch.start()
        self.addCleanup(patch.stop)

    def args(self, sessions=None, out=None):
        return argparse.Namespace(main_home=self.main, home=None, session=sessions or self.sessions, since_hours=None, listed=True, stats=False,
                                  out=str(out or self.lab.root / "out" / "prototype.html"))

    def both(self, sessions=None):
        """(the page payload build_prototype.build makes, the one build_cache.build makes, the Built), at one moment."""
        stamp = time.time()
        args = self.args(sessions)
        with mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            payload = builder.build(args)
            for session in payload["sessions"]:
                tool_steps.take_outputs(session["exchanges"])  # write_page moves the tool output aside before it writes the page
            expected = builder.payload_json(payload).encode("utf-8")
            plain_live = builder.live_from_payload(payload, Path(args.out).parent / "parsed")
            built = build_cache.build(args)
        self.same_live(plain_live, built.live)
        return expected, b"".join(built.payload), built

    def same_live(self, expected, got):
        """What the lite page and the glance are made of agrees too: each conversation's object, answer sheet, glance record and index entry, and the markdown listing."""
        self.assertEqual([c.id for c in got.conversations], [c.id for c in expected.conversations])
        for one, other in zip(got.conversations, expected.conversations):
            self.assertEqual(b"".join(one.pieces), b"".join(other.pieces), f"the object of {one.id}")
            self.assertEqual(one.stamp, other.stamp, one.id)
            self.assertEqual((one.entry, one.glance, one.pane, one.reopened), (other.entry, other.glance, other.pane, other.reopened), one.id)
            self.assertEqual(None if one.sheet is None else (one.sheet.list, one.sheet.piece, one.sheet.stamp), None if other.sheet is None else (other.sheet.list, other.sheet.piece, other.sheet.stamp), f"the sheet of {one.id}")
        self.assertEqual(json.dumps(got.md_files), json.dumps(expected.md_files))
        self.assertEqual((got.homes, got.closed, got.since), (expected.homes, expected.closed, expected.since))

    def same(self, sessions=None, derived=None):
        """The two builds agree; and, with <derived>, exactly these conversations were built anew by the build from kept ones."""
        self.derived.clear()
        builder._LOG_INDEX.clear()  # what the worker does at the start of each request
        expected, got, built = self.both(sessions)
        self.assertEqual(got, expected)
        if derived is not None:
            self.assertEqual(sorted(self.derived), sorted(derived))
        return built

    def newer(self, *paths):
        """A moment later than anything written so far, for a file written again to differ from its record."""
        time.sleep(0.01)
        for path in paths:
            os.utime(path, None)


class SameAsFromNothing(Case):
    def test_the_first_build_and_a_second_with_nothing_changed(self):
        self.same(derived=[A, W, M])
        built = self.same(derived=[])
        self.assertIn(b'"id":"' + A.encode() + b'"', b"".join(built.payload))

    def test_a_copilot_conversation_is_kept_with_its_agent_mark_as_a_build_from_nothing_has_it(self):
        from test_copilot import SID, reply, start_event, typed, write_session
        home = self.lab.root / "copilot"
        write_session(home, SID, [start_event(), typed("Is it read only?", 1), reply(2, "Yes, it is.")])
        with mock.patch.object(builder, "COPILOT_HOME", home), mock.patch.object(builder, "_COPILOT_INDEX", None):
            built = self.same(sessions=[A, SID], derived=[A, SID])
            payload = b"".join(built.payload)
            self.assertEqual(payload.count(b'"agent":"copilot"'), 1, "only the Copilot conversation carries the mark")
            self.assertIn(b"Yes, it is.", payload)
            self.same(sessions=[A, SID], derived=[])

    def test_a_new_turn_builds_that_conversation_again_and_no_other(self):
        self.same()
        append_log(self.lab.logs[A], [user("Go ahead.", LAB_T0 + 800, self.main), say("Starting now.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        built = self.same(derived=[A])
        self.assertIn(b"Starting now.", b"".join(built.payload))
        self.same(derived=[])

    def test_a_file_a_reply_names_changes_the_page_though_no_log_did(self):
        notes = self.lab.main / "notes.md"
        self.same()
        notes.write_text("# Notes\n\nThe plan, revised.\n", encoding="utf-8")
        built = self.same(derived=[A])
        self.assertIn(b"The plan, revised.", b"".join(built.payload))
        notes.unlink()
        built = self.same(derived=[A])
        self.assertNotIn(b"The plan, revised.", b"".join(built.payload))
        notes.write_text("# Notes\n\nBack.\n", encoding="utf-8")
        self.same(derived=[A])

    def test_a_file_a_reply_names_that_was_not_there_shows_once_it_is(self):
        append_log(self.lab.logs[A], [user("Write it down.", LAB_T0 + 800, self.main), say("It is in `later.md`.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.same(derived=[A, W, M])
        later = self.lab.main / "later.md"
        self.same(derived=[])
        later.write_text("# Later\n", encoding="utf-8")
        built = self.same(derived=[A])
        self.assertIn(b"# Later", b"".join(built.payload))

    def test_a_file_written_beside_the_ones_a_conversation_looked_at_changes_nothing_for_it(self):
        self.same()
        (self.lab.main / "unrelated.txt").write_text("x", encoding="utf-8")
        (self.lab.main / "state" / "another.status").write_text("working: x\n", encoding="utf-8")
        (self.lab.root / "elsewhere" / "more.txt").write_text("x", encoding="utf-8")
        self.same(derived=[])

    def test_a_message_that_arrives_in_an_inbox_a_steer_named_is_shown(self):
        self.same()
        inbox = self.lab.main / "state" / "fix-login.inbox"
        (inbox / "2.msg").write_text(f"at={lab_iso(LAB_T0 + 299)}\n--\n[fm-from-firstmate] And run the tests.", encoding="utf-8")
        built = self.same(derived=[A])
        self.assertIn(b"And run the tests.", b"".join(built.payload))
        (inbox / "handled").mkdir(exist_ok=True)
        os.replace(inbox / "2.msg", inbox / "handled" / "2.msg")
        self.same(derived=[A])

    def test_the_instructions_a_pointer_names_are_read_again_when_that_file_changes(self):
        self.same()
        self.lab.brief.write_text("⁣FIRSTMATE_OP: v1 launch-brief: # Role\nYou are a worker.\n# Task\nFix the logout page.\n", encoding="utf-8")
        built = self.same(derived=[W])
        self.assertIn(b"Fix the logout page.", b"".join(built.payload))

    def test_a_session_joining_the_list_or_leaving_it(self):
        self.same()
        self.same([A, M], derived=[])
        self.same([A, W, M], derived=[W])  # a conversation that left the list is not kept
        new = "ffffffff-6666-4666-8666-666666666666"
        write_log(self.lab.projects / "main" / f"{new}.jsonl", [user("A new task.", LAB_T0 + 900, self.main), say("On it.", LAB_T0 + 910, self.main)], LAB_T0 + 920)
        self.same([A, W, M, new], derived=[new])

    def test_a_clear_joins_the_new_log_to_the_conversation_and_builds_it_again(self):
        self.same()
        new = "eeeeeeee-5555-4555-8555-555555555555"
        clear = {"type": "user", "timestamp": lab_iso(LAB_T0 + 701), "cwd": self.main, "message": {"role": "user", "content": CLEAR}}
        write_log(self.lab.projects / "main" / f"{new}.jsonl", [clear, user("Carry on.", LAB_T0 + 720, self.main), say("Carrying on.", LAB_T0 + 730, self.main)], LAB_T0 + 740)
        built = self.same(derived=[new])
        self.assertIn(b'"ids":["' + A.encode() + b'","' + new.encode() + b'"]', b"".join(built.payload))

    def long_pane(self, count=24):
        """The ids of <count> sessions of one pane, each started by a /clear of the one before, oldest first (a chain is cut at 20)."""
        ids = [f"{n:08x}-7777-4777-8777-777777777777" for n in range(count)]
        folder = self.lab.projects / "pane"
        for n, sid in enumerate(ids):
            start = LAB_T0 + 5000 + n * 1000
            clear = [{"type": "user", "timestamp": lab_iso(start), "cwd": self.main, "message": {"role": "user", "content": CLEAR}}] if n else []
            write_log(folder / f"{sid}.jsonl", clear + [user(f"Task {n}.", start + 20, self.main), say(f"Done {n}.", start + 30, self.main)], start + 999)
        return ids

    def test_an_older_session_of_a_long_lived_pane_listed_beside_its_newest_is_not_a_second_conversation(self):
        # The owner's list held leader-platformkit five times: a pane with more than 20 sessions, each of the older ones listed too (reopened,
        # starred). A chain is cut at 20 counted back from the session it is asked for, so an older session never reaches the newer ones, while
        # the newest session's chain holds it.
        ids = self.long_pane()
        old, new = ids[3], ids[-1]
        chain = builder.session_chain(self.lab.projects / "pane" / f"{old}.jsonl")
        self.assertEqual([len(chain), chain[-1].stem], [20, ids[19]], "the premise: the older session's chain stops at 20, short of the newest")
        self.assertIn(ids[19], [m.stem for m in builder.session_chain(self.lab.projects / "pane" / f"{new}.jsonl")])
        self.sessions = [old, new]
        expected, got, built = self.both()
        listed = [session["id"] for session in builder.build(self.args())["sessions"]]
        self.assertEqual(listed, [new], "one conversation, under the newest session")
        self.assertEqual(expected, got, "the cached build agrees")
        # Every session of the pane is still covered, so none is offered again as a closed pane to reopen.
        self.lab.panes[new] = {"label": "leader", "title": "x", "herdr": "lab", "pane": "w1:p1", "status": "idle"}
        payload = builder.build(self.args())
        self.assertEqual([c["id"] for c in payload["closed"] if c["id"] in ids], [])
        # The row that stays reads the whole pane back, the older sessions put in front of its own window of 20.
        self.assertEqual(payload["sessions"][0]["ids"], ids)
        turns = [e["input"] for e in payload["sessions"][0]["exchanges"] if e.get("source") == "captain"]
        self.assertEqual(turns[:2] + turns[-1:], ["Task 0.", "Task 1.", "Task 23."])

    def test_two_listed_sessions_of_different_panes_stay_two_conversations(self):
        ids = self.long_pane(3)
        self.sessions = [A, ids[2]]
        listed = [session["id"] for session in builder.build(self.args())["sessions"]]
        self.assertEqual(sorted(listed), sorted([A, ids[2]]))

    def test_what_herdr_says_changes_the_page_without_building_any_conversation_again(self):
        self.same()
        self.lab.panes[A] = {"label": "renamed", "title": "Alpha work", "herdr": "lab", "pane": "w1:p1", "status": "idle"}
        built = self.same(derived=[])
        self.assertIn(b'"label":"renamed"', b"".join(built.payload))
        self.lab.panes.clear()
        self.same(derived=[])
        (self.lab.root / "out" / "reopened.txt").write_text(f"{A}\n", encoding="utf-8")
        built = self.same(derived=[])
        self.assertIn(b'"reopened":true', b"".join(built.payload))

    def test_the_order_is_newest_activity_first_and_a_tie_keeps_the_lists_order(self):
        built = self.same()
        ids = [session["id"] for session in builder.build(self.args())["sessions"]]
        text = b"".join(built.payload)
        self.assertEqual(sorted(ids, key=lambda sid: text.index(sid.encode())), ids)
        append_log(self.lab.logs[M], [user("Anything else?", LAB_T0 + 2000, str(self.lab.mate)), say("No.", LAB_T0 + 2010, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        built = self.same(derived=[M])
        self.assertLess(b"".join(built.payload).index(M.encode()), b"".join(built.payload).index(A.encode()))

    def test_the_statistics_a_hand_run_prints_are_the_plain_builds(self):
        built = self.same()
        payload = builder.build(self.args())
        self.assertEqual(built.stats, builder.stats(payload))


class Leaders(Case):
    """A conversation whose working folder is a Firstmate home lists that home's backlog and task folders."""

    def setUp(self):
        super().setUp()
        (self.lab.main / "projects").mkdir()
        (self.lab.main / "data" / "backlog.md").write_text("## In flight\n- [ ] fix-login - Fix the login page (repo: x)\n", encoding="utf-8")
        self.task = self.lab.main / "data" / "fix-login"
        self.task.mkdir()
        (self.task / "report.md").write_text("# Report\n", encoding="utf-8")
        (self.task / "shot.png").write_bytes(b"\x89PNG")

    def test_the_task_folders_files_and_the_backlog(self):
        built = self.same(derived=[A, W, M])
        text = b"".join(built.payload)
        self.assertIn(b'"leader":{"dir":', text)
        self.assertIn(b"Fix the login page", text)
        self.assertIn(b'"lazy":true', text)
        self.same(derived=[])

    def test_a_file_in_a_task_folder_changes_the_page_and_builds_no_conversation_again(self):
        self.same()
        (self.task / "taskfile.md").write_text("# Notes\n", encoding="utf-8")
        built = self.same(derived=[])
        self.assertIn(b'"name":"taskfile.md"', b"".join(built.payload))
        (self.task / "taskfile.md").unlink()
        built = self.same(derived=[])
        self.assertNotIn(b'"name":"taskfile.md"', b"".join(built.payload))
        (self.task / "deeper").mkdir()
        (self.task / "deeper" / "plan.html").write_text("<p>plan</p>", encoding="utf-8")
        built = self.same(derived=[])
        self.assertIn(b'"kind":"html"', b"".join(built.payload))
        self.same(derived=[])

    def test_the_backlog_changing_builds_the_leader_again(self):
        self.same()
        (self.lab.main / "data" / "backlog.md").write_text("## Done\n- [x] fix-login - Fix the login page\n", encoding="utf-8")
        built = self.same(derived=[A])
        self.assertIn(b'"state":"Done"', b"".join(built.payload))

    def leader_turns(self, built):
        """The turns of the leader conversation (A) as the page holds them."""
        payload = json.loads(b"".join(built.payload).decode("utf-8"))
        return next(s for s in payload["sessions"] if s["id"] == A)["exchanges"]

    def test_the_turns_of_a_leader_carry_their_tasks_and_a_worker_s_do_not(self):
        built = self.same()
        turns = self.leader_turns(built)
        tagged = [t for t in turns if t.get("tags")]
        self.assertTrue(tagged and all(tag[0] == "fix-login" for t in tagged for tag in t["tags"]), "the wake-up for fix-login and its reply are about that task")
        payload = json.loads(b"".join(built.payload).decode("utf-8"))
        worker = next(s for s in payload["sessions"] if s["id"] == W)
        self.assertTrue(all("tags" not in t and "tag_row" not in t for t in worker["exchanges"]), "a worker's conversation is not a leader's and carries no tags")

    def test_a_reply_mark_on_a_task_changes_the_tags_and_builds_the_leader_again(self):
        built = self.same()
        turn = next(t for t in self.leader_turns(built) if t.get("tags") and t.get("reply"))
        index = self.leader_turns(built).index(turn)
        sid, uid = A[:8], turn["uid"][:8]
        (self.task / "reply-marks.jsonl").write_text(json.dumps({"turn": f"{sid}:{uid}:reply", "mark": "out", "at": 1, "by": "card"}) + "\n", encoding="utf-8")
        built = self.same(derived=[A])
        marked = self.leader_turns(built)[index]
        self.assertFalse(any(tag[0] == "fix-login" for tag in marked.get("tags", [])), "the board's out mark takes the task off the turn here too")
        (self.task / "reply-marks.jsonl").write_text("", encoding="utf-8")
        self.newer(self.task / "reply-marks.jsonl")
        built = self.same(derived=[A])
        self.assertTrue(any(tag[0] == "fix-login" for tag in self.leader_turns(built)[index].get("tags", [])))
        self.same(derived=[])

    def test_a_new_task_in_the_backlog_tags_turns_already_kept(self):
        self.same()
        (self.lab.main / "data" / "backlog.md").write_text("## In flight\n- [ ] fix-login - Fix the login page (repo: x)\n- [ ] another-task-here - Another (repo: x)\n", encoding="utf-8")
        built = self.same(derived=[A])
        self.assertIn(b'"another-task-here"', b"".join(built.payload))

    def test_a_task_folder_cut_short_says_how_many_files_it_left_out(self):
        for number in range(5):
            (self.task / f"extra-{number}.md").write_text("x", encoding="utf-8")
        with mock.patch.object(builder, "MAX_TASK_FILES", 2):
            built = self.same()
            self.assertIn(b'"more":5', b"".join(built.payload))
            for number in range(3):
                (self.task / f"extra-{number}.md").unlink()
            built = self.same(derived=[])
            self.assertIn(b'"more":2', b"".join(built.payload))
            for number in range(3, 5):
                (self.task / f"extra-{number}.md").unlink()
            built = self.same(derived=[])
            self.assertNotIn(b'"more"', b"".join(built.payload))

    def spy(self):
        """The task folders build_cache walks and the lists of them it makes from now on (a build from nothing makes neither)."""
        spies = []
        for name in ("Folder", "Tasks"):
            patch = mock.patch.object(build_cache, name, wraps=getattr(build_cache, name))
            spies.append(patch.start())
            self.addCleanup(patch.stop)
        return spies

    def walked(self, folders):
        names = [call.args[0].name for call in folders.call_args_list]
        folders.reset_mock()
        return sorted(names)

    def other_task(self, name="other-task"):
        folder = self.lab.main / "data" / name
        folder.mkdir()
        (folder / "other-notes.md").write_text("# Other\n", encoding="utf-8")
        return folder

    def test_only_the_task_folder_that_changed_is_walked_again(self):
        other = self.other_task()
        folders, lists = self.spy()
        self.same(derived=[A, W, M])
        self.assertEqual(self.walked(folders), ["fix-login", "other-task"], "the first build walks each")
        self.same(derived=[])
        self.assertEqual(self.walked(folders), [], "nothing changed: nothing is walked")
        (self.task / "taskfile.md").write_text("# Notes\n", encoding="utf-8")
        self.same(derived=[])
        self.assertEqual(self.walked(folders), ["fix-login"], "a file written in one folder")
        (other / "other-notes.md").write_text("# Other, written again in place\n", encoding="utf-8")
        self.same(derived=[])
        self.assertEqual(self.walked(folders), ["other-task"], "a file of another folder edited in place")
        self.newer(self.task / "report.md")
        self.same(derived=[])
        self.assertEqual(self.walked(folders), ["fix-login"], "a file touched in place")
        lists.reset_mock()
        (self.lab.main / "data" / "loose.txt").write_text("not a task folder", encoding="utf-8")
        self.same(derived=[])
        self.assertEqual((self.walked(folders), lists.call_count), ([], 1), "a file beside the task folders lists them again and walks none")
        newest = self.other_task("newest-task")
        self.same(derived=[])
        self.assertEqual(self.walked(folders), ["newest-task"], "a new task folder is the only one walked")
        (newest / "other-notes.md").unlink()
        newest.rmdir()
        built = self.same(derived=[])
        self.assertEqual(self.walked(folders), [], "a task folder that went is not walked")
        self.assertEqual(sorted(path.name for path in build_cache._FOLDERS), ["fix-login", "other-task"], "and is not kept")
        self.assertEqual(b"".join(built.payload).count(b'"name":"other-notes.md"'), 1)

    def test_an_edit_in_place_of_a_file_a_task_folder_lists_changes_the_page(self):
        self.same()
        report, shot = self.task / "report.md", self.task / "shot.png"
        before = b"".join(self.same(derived=[]).payload)
        time.sleep(0.01)
        shot.write_bytes(b"\x89PNG and a longer picture")
        report.write_text("# Report\n\nWith a second paragraph.\n", encoding="utf-8")
        built = self.same(derived=[])
        self.assertNotEqual(b"".join(built.payload), before, "no folder listing changed, a file did")
        self.assertIn(b'"size":%d' % shot.stat().st_size, b"".join(built.payload))

    def test_a_file_that_grows_past_the_size_a_task_folder_lists_leaves_the_list_and_comes_back(self):
        with mock.patch.object(builder, "MAX_DOCUMENT_BYTES", 64):
            grow = self.task / "grow.md"
            grow.write_text("short", encoding="utf-8")
            built = self.same()
            self.assertIn(b'"name":"grow.md"', b"".join(built.payload))
            grow.write_text("long" * 40, encoding="utf-8")  # the same file, in the same folder
            built = self.same(derived=[])
            self.assertNotIn(b'"name":"grow.md"', b"".join(built.payload))
            grow.write_text("short again", encoding="utf-8")
            built = self.same(derived=[])
            self.assertIn(b'"name":"grow.md"', b"".join(built.payload))

    def test_an_edit_in_place_of_a_file_a_cut_folder_left_out_changes_how_many_it_says_it_left_out(self):
        for number in range(5):
            (self.task / f"extra-{number}.md").write_text("x", encoding="utf-8")
        with mock.patch.object(builder, "MAX_TASK_FILES", 2), mock.patch.object(builder, "MAX_DOCUMENT_BYTES", 100):
            built = self.same()
            self.assertIn(b'"more":5', b"".join(built.payload))  # extra-0 to extra-4, report.md and shot.png, of which two are listed
            (self.task / "extra-4.md").write_text("x" * 200, encoding="utf-8")
            built = self.same(derived=[])
            self.assertIn(b'"more":4', b"".join(built.payload), "a file left out by the cut that grew past the size")
            (self.task / "extra-4.md").write_text("x", encoding="utf-8")
            built = self.same(derived=[])
            self.assertIn(b'"more":5', b"".join(built.payload))

    def test_a_task_folder_that_becomes_a_link_is_left_out_and_is_listed_again_as_a_folder(self):
        other = self.other_task()
        (self.lab.root / "elsewhere" / "away.md").write_text("# Away\n", encoding="utf-8")
        self.same()
        (other / "other-notes.md").unlink()
        other.rmdir()
        other.symlink_to(self.lab.root / "elsewhere")  # a link could lead anywhere: a task folder is never one
        page = b"".join(self.same(derived=[]).payload)
        self.assertNotIn(b'"name":"away.md"', page)
        self.assertNotIn(b'"name":"other-notes.md"', page)
        other.unlink()
        other.mkdir()
        (other / "other-notes.md").write_text("# Other\n", encoding="utf-8")
        self.assertIn(b'"name":"other-notes.md"', b"".join(self.same(derived=[]).payload))

    def test_a_change_deep_in_a_task_folder_is_seen_by_the_folders_walked_before_it(self):
        self.same()
        deep = self.task / "a" / "b" / "c"
        deep.mkdir(parents=True)
        (deep / "first.md").write_text("1", encoding="utf-8")
        self.assertIn(b'"name":"first.md"', b"".join(self.same(derived=[]).payload))
        (deep / "second.html").write_text("<p>2</p>", encoding="utf-8")  # only the deepest folder's listing changed
        self.assertIn(b'"name":"second.html"', b"".join(self.same(derived=[]).payload))
        (deep / "first.md").write_text("one, edited", encoding="utf-8")
        self.same(derived=[])
        (deep / "second.html").unlink()
        self.assertNotIn(b'"name":"second.html"', b"".join(self.same(derived=[]).payload))
        (deep / "first.md").unlink()
        deep.rmdir()
        self.assertNotIn(b'"name":"first.md"', b"".join(self.same(derived=[]).payload))
        (self.task / "a" / "b").rmdir()
        (self.task / "a").rmdir()
        self.same(derived=[])

    def test_a_link_in_a_task_folder_is_followed_as_a_build_from_nothing_follows_it(self):
        with mock.patch.object(builder, "MAX_DOCUMENT_BYTES", 64):
            self.same()
            inside, outside = self.task / "linked.md", self.task / "outside.md"
            inside.symlink_to(self.task / "report.md")
            (self.lab.main / "state" / "elsewhere.md").write_text("# Elsewhere\n", encoding="utf-8")
            outside.symlink_to(self.lab.main / "state" / "elsewhere.md")  # under the home, but not in the task folder: left out
            page = b"".join(self.same(derived=[]).payload)
            self.assertNotIn(b'"name":"linked.md"', page, "a document is named for the file the link leads to")
            self.assertNotIn(b'"name":"elsewhere.md"', page)
            outside.unlink()
            outside.symlink_to(self.task / "report.md")
            self.same(derived=[])
            # A link named as a markdown file to a file that is not one: the file it leads to is read each time (its size is what the link is held to).
            target = self.task / "target.txt"
            target.write_text("small", encoding="utf-8")
            inside.unlink()
            inside.symlink_to(target)
            page = b"".join(self.same(derived=[]).payload)
            self.assertIn(b'"name":"target.txt"', page)
            target.write_text("large" * 40, encoding="utf-8")  # in place: no folder's listing, and not the link, changed
            self.assertNotIn(b'"name":"target.txt"', b"".join(self.same(derived=[]).payload))
            target.write_text("small again", encoding="utf-8")
            self.assertIn(b'"name":"target.txt"', b"".join(self.same(derived=[]).payload))
            inside.unlink()
            inside.symlink_to(self.task / "missing.md")
            self.same(derived=[])
            inside.unlink()
            outside.unlink()
            self.same(derived=[])

    def test_a_leader_list_that_loses_its_leader_drops_the_homes_files(self):
        self.same()
        self.same([W, M], derived=[])
        self.assertEqual(build_cache._TASKS, {})
        self.assertEqual(build_cache._FOLDERS, {})


class Fuzz(Leaders):
    """Whatever mix of changes comes, the build from kept conversations is the build from nothing."""

    NAMES = ["notes.md", "later.md", "sketch.html", "shot.png", "taskfile.md", "report.md", "missing.md"]

    def step(self, rng, number):
        main, task = self.lab.main, self.task
        kind = rng.choice(["turn", "turn", "file", "file", "unlink", "inbox", "panes", "unrelated", "backlog", "taskfile", "taskdir", "reopen", "order",
                           "taskedit", "taskedit", "tasknest", "tasknest", "tasklink", "taskgrow"])
        if kind == "turn":
            session = rng.choice([A, W, M])
            cwd = self.main if session != M else str(self.lab.mate)
            named = " and ".join(f"`{name}`" for name in rng.sample(self.NAMES, rng.randint(0, 3)))
            reply = f"Step {number}: see {named}." if named else f"Step {number}: nothing to name."
            append_log(self.lab.logs[session], [user(f"Turn {number}.", LAB_T0 + 1000 + number * 10, cwd), say(reply, LAB_T0 + 1005 + number * 10, cwd)])
            self.newer(self.lab.logs[session])
        elif kind == "file":
            name = rng.choice(self.NAMES)
            folder = rng.choice([main, task, main / "state"])
            (folder / name).write_bytes(b"\x89PNG" + bytes([number]) if name.endswith(".png") else f"# {name} {number}\n".encode())
        elif kind == "unlink":
            for folder in (main, task):
                target = folder / rng.choice(self.NAMES)
                if target.exists():
                    target.unlink()
                    break
        elif kind == "inbox":
            inbox = main / "state" / "fix-login.inbox"
            (inbox / f"{number + 10}.msg").write_text(f"at={lab_iso(LAB_T0 + 280 + number)}\n--\n[fm-from-firstmate] Message {number}.", encoding="utf-8")
        elif kind == "panes":
            self.lab.panes.clear()
            if rng.random() < 0.7:
                self.lab.panes[rng.choice([A, W, M])] = {"label": f"pane {number}", "title": "t", "herdr": "lab", "pane": f"w1:p{number}", "status": "idle"}
        elif kind == "unrelated":
            (rng.choice([main, task, main / "data", self.lab.root / "elsewhere"]) / f"unrelated-{number}.txt").write_text("x", encoding="utf-8")
        elif kind == "backlog":
            (main / "data" / "backlog.md").write_text(f"## In flight\n- [ ] fix-login - Step {number}\n- [x] other-{number} - Done thing\n", encoding="utf-8")
        elif kind == "taskfile":
            (task / f"extra-{rng.randint(0, 4)}.md").write_text(f"x{number}", encoding="utf-8")
        elif kind == "taskdir":
            folder = main / "data" / f"task-{rng.randint(0, 2)}"
            folder.mkdir(exist_ok=True)
            (folder / "one.md").write_text(f"y{number}", encoding="utf-8")
        elif kind == "reopen":
            (self.lab.root / "out" / "reopened.txt").write_text(rng.choice([f"{A}\n", "", f"{M}\n"]), encoding="utf-8")
        elif kind == "taskedit":  # in place: no folder's listing changes, a file does
            files = sorted(path for path in task.rglob("*") if path.is_file() and not path.is_symlink())
            if files:
                rng.choice(files).write_text(f"edited {number}" * rng.randint(1, 8), encoding="utf-8")
        elif kind == "tasknest":
            folder = task / rng.choice(["n0", "n0/n1", "n0/n1/n2", "m0"])
            folder.mkdir(parents=True, exist_ok=True)
            target = folder / rng.choice(["a.md", "b.html", "c.png", "d.txt"])
            if target.exists() and rng.random() < 0.4:
                target.unlink()
            else:
                target.write_text(f"nested {number}", encoding="utf-8")
        elif kind == "tasklink":
            link = task / f"link-{rng.randint(0, 2)}.md"
            if link.is_symlink():
                link.unlink()
            else:
                link.symlink_to(rng.choice([task / "report.md", main / "notes.md", task / "n0" / "a.md", task / "d.txt", task / "missing.md"]))
        elif kind == "taskgrow":  # past the size a task folder lists, and back
            (task / "grow.md").write_text("g" * rng.choice([5, 200]), encoding="utf-8")
        else:
            self.sessions = rng.sample([A, W, M], rng.randint(1, 3))
        time.sleep(0.002)
        return kind

    def run_seed(self, seed):
        rng = random.Random(seed)
        (self.lab.main / "state" / "fix-login.inbox").mkdir(exist_ok=True)
        with mock.patch.object(builder, "MAX_TASK_FILES", 3), mock.patch.object(builder, "MAX_DOCUMENT_BYTES", 100):
            self.same()
            for number in range(30):
                kind = self.step(rng, number)
                self.same(self.sessions)
                self.assertTrue(True, kind)
            self.same(self.sessions, derived=[])


for seed in range(12):
    setattr(Fuzz, f"test_a_random_run_of_changes_seed_{seed}", lambda self, seed=seed: self.run_seed(seed))


class Reading(unittest.TestCase):
    """What a recording sees, and when what it saw still holds."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        (self.root / "sub").mkdir()
        (self.root / "sub" / "a.md").write_text("a", encoding="utf-8")

    def holds(self, reads):
        return reads.hold({})

    def test_what_pathlib_and_open_and_walk_ask_is_recorded_whether_the_path_is_there_or_not(self):
        with build_cache.recording() as reads:
            self.assertTrue((self.root / "sub" / "a.md").is_file())
            self.assertFalse((self.root / "sub" / "b.md").is_file())
            (self.root / "sub" / "a.md").resolve()
            (self.root / "sub" / "a.md").read_text(encoding="utf-8")
            with open(self.root / "sub" / "a.md", encoding="utf-8"):
                pass
            list(os.walk(self.root))
            sorted(os.listdir(self.root))
            (self.root / "sub" / "a.md").lstat()
        seen = reads.seen
        self.assertIn(str(self.root / "sub" / "a.md"), seen["stat"])
        self.assertIsNone(seen["stat"][str(self.root / "sub" / "b.md")])
        self.assertIn(str(self.root / "sub" / "a.md"), seen["lstat"])
        self.assertIn(str(self.root / "sub" / "a.md"), seen["file"])
        self.assertIn(str(self.root / "sub"), seen["dir"])
        self.assertIn(str(self.root), seen["dir"])
        self.assertTrue(self.holds(reads))

    def test_a_change_to_anything_it_saw_is_seen(self):
        target = self.root / "sub" / "a.md"
        for what, change in {
            "its text": lambda: target.write_text("longer", encoding="utf-8"),
            "its removal": lambda: target.unlink(),
            "its replacement": lambda: (target.with_name("new"), target.with_name("new").write_text("a", encoding="utf-8"), os.replace(target.with_name("new"), target))[-1],
        }.items():
            with self.subTest(what):
                target.write_text("a", encoding="utf-8")
                with build_cache.recording() as reads:
                    target.read_text(encoding="utf-8")
                    target.stat()
                self.assertTrue(self.holds(reads))
                time.sleep(0.01)
                change()
                self.assertFalse(self.holds(reads))

    def test_a_path_that_was_not_there_is_seen_arriving_and_a_listing_is_seen_changing(self):
        with build_cache.recording() as reads:
            (self.root / "sub" / "b.md").exists()
            os.listdir(self.root / "sub")
        self.assertTrue(self.holds(reads))
        (self.root / "sub" / "b.md").write_text("b", encoding="utf-8")
        self.assertFalse(self.holds(reads))
        with build_cache.recording() as listed:
            os.listdir(self.root / "sub")
        (self.root / "sub" / "b.md").unlink()
        self.assertFalse(self.holds(listed), "an entry removed from a listed folder")

    def test_a_link_is_seen_pointing_elsewhere(self):
        (self.root / "sub" / "b.md").write_text("b", encoding="utf-8")
        link = self.root / "link.md"
        link.symlink_to(self.root / "sub" / "a.md")
        with build_cache.recording() as reads:
            self.assertEqual(link.resolve(), self.root / "sub" / "a.md")
        self.assertTrue(self.holds(reads))
        link.unlink()
        link.symlink_to(self.root / "sub" / "b.md")
        self.assertFalse(self.holds(reads))

    def test_a_file_written_in_a_folder_the_path_passed_through_is_not_a_change(self):
        with build_cache.recording() as reads:
            (self.root / "sub" / "a.md").resolve()
            (self.root / "sub" / "a.md").stat()
        (self.root / "sub" / "unrelated.md").write_text("x", encoding="utf-8")
        (self.root / "top.md").write_text("x", encoding="utf-8")
        self.assertTrue(self.holds(reads), "only a listing is changed by an entry coming and going")

    def test_a_file_that_changes_while_the_work_runs_is_not_taken_for_what_it_became(self):
        target = self.root / "sub" / "a.md"
        with build_cache.recording() as reads:
            target.read_text(encoding="utf-8")
            time.sleep(0.01)
            target.write_text("changed meanwhile", encoding="utf-8")  # a write: not recorded, but the read was
            target.read_text(encoding="utf-8")
        self.assertFalse(self.holds(reads), "the first look is what is recorded")

    def test_writing_is_not_recorded_nothing_nests_and_the_calls_come_back_after_an_error(self):
        real = (os.stat, os.lstat, os.scandir, os.listdir)
        import builtins
        import io
        opened = (io.open, builtins.open)
        with build_cache.recording() as reads:
            (self.root / "written.txt").write_text("x", encoding="utf-8")
            with self.assertRaises(RuntimeError):
                with build_cache.recording():
                    pass
        self.assertNotIn(str(self.root / "written.txt"), reads.seen["file"])
        with self.assertRaises(ValueError):
            with build_cache.recording():
                raise ValueError("inside")
        self.assertEqual((os.stat, os.lstat, os.scandir, os.listdir), real)
        self.assertEqual((io.open, builtins.open), opened)
        with build_cache.recording():
            pass  # no longer in one

    def test_the_answers_of_a_build_are_asked_once_for_every_conversation_that_asks(self):
        with build_cache.recording() as first:
            (self.root / "sub" / "a.md").stat()
        with build_cache.recording() as second:
            (self.root / "sub" / "a.md").stat()
        now = {}
        with mock.patch.object(build_cache, "look", wraps=build_cache.look) as look:
            self.assertTrue(first.hold(now))
            self.assertTrue(second.hold(now))
        self.assertEqual(look.call_count, 1)


class Writing(Case):
    """The files a build writes are the files the plain build writes."""

    def written(self, folder):
        """What a build left in its folder for the page and the server: not the parsed logs, which a kept conversation has no need to read."""
        return {str(path.relative_to(folder)): path.read_bytes() for path in sorted(folder.rglob("*"))
                if path.is_file() and not path.name.endswith(".lock") and "parsed" not in path.relative_to(folder).parts}

    def both_written(self, name=""):
        """The folder the plain build writes and the one build_cache writes, from one moment."""
        stamp = time.time()
        plain, cached = self.lab.root / f"plain{name}", self.lab.root / f"cached{name}"
        with mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain / "prototype.html")), plain / "prototype.html")
            built = build_cache.build(self.args(out=cached / "prototype.html"))
            build_cache.write(built, cached / "prototype.html")
        return plain, cached

    def test_the_page_its_stamp_the_lists_of_files_and_the_tool_output_are_the_same_bytes(self):
        for number in range(2):
            builder._LOG_INDEX.clear()
            plain, cached = self.both_written(f"-{number}")
            theirs, ours = self.written(plain), self.written(cached)
            self.assertEqual(sorted(ours), sorted(theirs), f"round {number}")
            for name in theirs:
                if name != "pane-labels.json":
                    self.assertEqual(ours[name], theirs[name], f"{name}, round {number}")
            self.assertIn("prototype.html", ours)
            self.assertIn("html-files.json", ours)
            for name in ("glance.json", "live/index.html", "live/index.json", "live/md-files.json", f"live/s/{A}.json"):
                self.assertIn(name, ours, f"the lite page's files and the glance are written the same way: {name}")

    def test_a_page_that_is_the_one_already_written_leaves_it_and_its_stamp_alone(self):
        out = self.lab.root / "out" / "prototype.html"
        built = self.same()
        self.assertTrue(build_cache.write(built, out))
        before = {name: (path.stat().st_mtime_ns, path.read_bytes()) for name, path in ((n, out.with_name(n)) for n in ("prototype.html", "prototype.stamp"))}
        time.sleep(0.02)
        builder._LOG_INDEX.clear()
        built = self.same(derived=[])
        self.assertTrue(build_cache.write(built, out))
        after = {name: (out.with_name(name).stat().st_mtime_ns, out.with_name(name).read_bytes()) for name in before}
        self.assertEqual(after, before, "nothing a page shows has changed")
        append_log(self.lab.logs[A], [user("Go ahead.", LAB_T0 + 800, self.main), say("Starting now.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        builder._LOG_INDEX.clear()
        time.sleep(0.02)
        build_cache.write(self.same(derived=[A]), out)
        self.assertGreater(float(out.with_suffix(".stamp").read_text()), float(before["prototype.stamp"][1]))
        self.assertIn(b"Starting now.", out.read_bytes())

    def test_a_page_written_by_another_process_is_not_taken_for_this_ones(self):
        out = self.lab.root / "out" / "prototype.html"
        build_cache.write(self.same(), out)
        out.write_text("another process's page", encoding="utf-8")
        builder._LOG_INDEX.clear()
        build_cache.write(self.same(derived=[]), out)
        self.assertEqual(out.read_text(encoding="utf-8") == "another process's page", True, "its (newer) page stays: nothing to say that this one is better")

    def test_a_template_that_changes_is_written_though_no_conversation_did(self):
        out = self.lab.root / "out" / "prototype.html"
        build_cache.write(self.same(), out)
        template = self.lab.root / "template.html"
        template.write_text(builder.TEMPLATE.read_text(encoding="utf-8").replace("<title>", "<title>(changed) ", 1), encoding="utf-8")
        with mock.patch.object(builder, "TEMPLATE", template):
            builder._LOG_INDEX.clear()
            time.sleep(0.02)
            built = self.same(derived=[])
            self.assertTrue(build_cache.write(built, out))
        self.assertIn(b"(changed) ", out.read_bytes())

    def test_the_tool_output_goes_beside_the_page_and_comes_back_when_it_is_taken_away(self):
        append_log(self.lab.logs[A], [user("Run it.", LAB_T0 + 800, self.main), {
            "type": "assistant", "timestamp": lab_iso(LAB_T0 + 801), "cwd": self.main,
            "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "toolu_1", "name": "Bash", "input": {"command": "echo hi"}}]}},
            {"type": "user", "timestamp": lab_iso(LAB_T0 + 802), "cwd": self.main,
             "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_1", "content": "hi there"}]}},
            say("Ran it.", LAB_T0 + 803, self.main)])
        self.newer(self.lab.logs[A])
        out = self.lab.root / "out" / "prototype.html"
        build_cache.write(self.same(), out)
        output = out.with_name("steps") / f"{A}.json"
        self.assertIn(b"hi there", output.read_bytes())
        self.assertNotIn(b"hi there", out.read_bytes(), "the page never holds it")
        stale = out.with_name("steps") / "gone.json"
        stale.write_text("{}", encoding="utf-8")
        output.unlink()
        builder._LOG_INDEX.clear()
        build_cache.write(self.same(derived=[A]), out)
        self.assertIn(b"hi there", output.read_bytes())
        self.assertFalse(stale.exists(), "a conversation with none left has no file")

    def test_a_build_made_later_than_this_one_is_not_overwritten_and_nothing_stale_is_kept(self):
        out = self.lab.root / "out" / "prototype.html"
        built = self.same()
        build_cache.write(built, out)
        out.with_suffix(".stamp").write_text(repr(time.time() + 1000), encoding="utf-8")
        builder._LOG_INDEX.clear()
        self.assertFalse(build_cache.write(self.same(derived=[]), out))
        self.assertEqual(build_cache._THREADS, {}, "what was kept may be ahead of what was written")

    def test_the_files_are_the_owners_alone(self):
        out = self.lab.root / "out" / "prototype.html"
        build_cache.write(self.same(), out)
        for path in out.parent.rglob("*"):
            if path.is_file() and not path.name.endswith(".lock"):
                self.assertEqual(path.stat().st_mode & 0o077, 0, path.name)


class RunByHand(Case):
    """builder.main is the plain build unless it is the worker's, and then the same page."""

    def test_a_worker_and_a_hand_run_write_the_same_page(self):
        argv = lambda out: ["--main-home", self.main, "--listed", *(a for sid in self.sessions for a in ("--session", sid)), "--out", str(out)]
        stamp = time.time()
        plain, cached = self.lab.root / "plain" / "prototype.html", self.lab.root / "cached" / "prototype.html"
        with mock.patch("time.time", lambda: stamp), mock.patch("builtins.print"), builder.chains_frozen():
            with mock.patch.object(builder, "__name__", "__main__"):
                self.assertEqual(builder.main(argv(plain)), 0)  # the plain build, as a script
            self.assertEqual(builder.main(argv(cached)), 0)
        self.assertEqual(self.derived and sorted(self.derived), sorted(self.sessions), "only the second made it from kept conversations")
        self.assertEqual(cached.read_bytes(), plain.read_bytes())
        self.assertEqual(cached.with_suffix(".stamp").read_bytes(), plain.with_suffix(".stamp").read_bytes())

    def test_a_python_whose_calls_cannot_be_recorded_is_built_for_from_nothing(self):
        self.assertTrue(build_cache.recording_works(), "this Python can be recorded, or nothing here would be kept")
        with mock.patch.object(build_cache, "_WORKS", []), mock.patch.object(build_cache, "recording") as broken:
            broken.return_value.__enter__.return_value = build_cache.Reads()  # sees nothing, as a pathlib with its own copy of os.stat would
            self.assertFalse(build_cache.recording_works())
            self.assertFalse(build_cache.usable(self.args()))

    def test_the_fleet_timeline_and_the_statistics_are_the_plain_builds(self):
        with mock.patch.dict(os.environ, {builder.FLEET_TIMELINE_ENV: "on"}):
            self.assertFalse(build_cache.usable(self.args()))
        self.assertTrue(build_cache.usable(self.args()))
        self.assertFalse(build_cache.usable(argparse.Namespace(session=None, since_hours=None)))
        with mock.patch("builtins.print") as shown:
            builder.main(["--main-home", self.main, "--stats", "--session", A, "--out", str(self.lab.root / "x" / "p.html")])
        self.assertEqual(self.derived, [])
        self.assertTrue(shown.call_args.args[0].startswith("main"))


class Sheets(Case):
    """The answer sheet is built from the same logs, and is left alone when no sheet changed."""

    def collect(self):
        with mock.patch.object(build_questionnaire, "OUT", self.lab.root / "out"):
            return build_questionnaire.collect([A, W, M])

    def test_what_a_log_asked_is_kept_while_the_log_is_as_it_was_and_asked_again_when_it_is_not(self):
        build_questionnaire._MEMBERS.clear()
        self.addCleanup(build_questionnaire._MEMBERS.clear)
        first = self.collect()
        self.assertTrue(first)
        with mock.patch.object(build_questionnaire, "member_questionnaires", side_effect=AssertionError("asked again")):
            self.assertEqual(self.collect(), first)
        append_log(self.lab.logs[M], [user("Another?", LAB_T0 + 2000, str(self.lab.mate)), say("No.", LAB_T0 + 2010, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.assertEqual(self.collect(), first, "a turn without a sheet adds none")
        with mock.patch.object(build_questionnaire, "kept_questionnaires", wraps=build_questionnaire.kept_questionnaires):
            plain = [q for chain in ([self.lab.logs[M]],) for q in build_questionnaire.chain_questionnaires(chain, self.lab.root / "out" / "parsed")]
        self.assertEqual([q["title"] for q in plain], [q["title"] for q in first])

    def test_a_sheet_that_changes_nothing_a_page_shows_leaves_the_page_and_its_stamp(self):
        out = self.lab.root / "out" / "questionnaire.html"
        with mock.patch.object(build_questionnaire, "OUT", self.lab.root / "out"), mock.patch("builtins.print"):
            self.assertEqual(build_questionnaire.main(["--session", A, "--session", M, "--out", str(out)]), 0)
            first = (out.read_bytes(), out.with_suffix(".stamp").read_bytes(), out.stat().st_mtime_ns)
            time.sleep(0.02)
            self.assertEqual(build_questionnaire.main(["--session", A, "--session", M, "--out", str(out)]), 0)
            self.assertEqual((out.read_bytes(), out.with_suffix(".stamp").read_bytes(), out.stat().st_mtime_ns), first)
            append_log(self.lab.logs[M], [user("More?", LAB_T0 + 3000, str(self.lab.mate)), say("Two choices:\n\n| ID | Question | Answer |\n| --- | --- | --- |\n| B1 | Ship? | `yes` / `no` |\n\nReply with: B1=...", LAB_T0 + 3010, str(self.lab.mate))])
            self.newer(self.lab.logs[M])
            builder._LOG_INDEX.clear()
            self.assertEqual(build_questionnaire.main(["--session", A, "--session", M, "--out", str(out)]), 0)
        self.assertNotEqual(out.read_bytes(), first[0])
        self.assertIn(b"B1", out.read_bytes())
        self.assertGreater(float(out.with_suffix(".stamp").read_text()), float(first[1]))


class Rebuilds(unittest.TestCase):
    """The parts of a rebuild that ask the same thing of the same logs, Herdr and clears many times."""

    def test_herdr_is_asked_once_for_a_rebuild_and_again_for_the_next(self):
        reading = mock.Mock(side_effect=lambda: ({"s": {"label": "x"}}, {("lab", "w1:p1")}))
        with mock.patch.object(builder, "read_herdr", reading):
            with builder.chains_frozen():
                first = builder.herdr_inventory()
                first[0]["s"] = "changed by a caller"
                self.assertEqual(builder.herdr_inventory(), ({"s": {"label": "x"}}, {("lab", "w1:p1")}), "a caller changing what it was given changes no other")
                builder.herdr_panes()
                with builder.chains_frozen():
                    builder.herdr_inventory()
            self.assertEqual(reading.call_count, 1)
            builder.herdr_inventory()
            builder.herdr_inventory()
            self.assertEqual(reading.call_count, 3, "outside a rebuild every call asks")
            with builder.chains_frozen():
                builder.herdr_inventory()
            self.assertEqual(reading.call_count, 4)

    def test_a_herdr_that_could_not_be_read_stays_unread_for_the_rest_of_the_rebuild(self):
        with mock.patch.object(builder, "read_herdr", return_value=({}, None)) as reading:
            with builder.chains_frozen():
                self.assertEqual(builder.herdr_inventory(), ({}, None))
                self.assertEqual(builder.herdr_inventory(), ({}, None))
        self.assertEqual(reading.call_count, 1)

    def test_a_clear_is_looked_up_once_for_a_rebuild(self):
        path = Path("/x/log.jsonl")
        with mock.patch.object(builder, "cleared_from_log", return_value=None) as looked:
            with builder.chains_frozen():
                for _ in range(5):
                    builder.cleared_from(path, 100.0)
                builder.cleared_from(path, 200.0)
            self.assertEqual(looked.call_count, 2)
            builder.cleared_from(path, 100.0)
            builder.cleared_from(path, 100.0)
            self.assertEqual(looked.call_count, 4, "outside a rebuild every call looks")

    def test_what_a_path_is_asked_of_the_log_index_is_one_tuple(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(builder, "PROJECTS", Path(tmp)):
            drop_caches()
            self.addCleanup(drop_caches)
            self.assertIs(builder.log_index(), builder.log_index())

    def test_a_shown_folder_is_the_same_text_it_was_with_a_path_for_each_piece(self):
        home = Path(os.path.expanduser("~"))
        for path, shown in ((home / "a" / "b.md", "~/a"), (home / "b.md", "~/."), (Path("/tmp/x/b.md"), "/tmp/x"), (Path(str(home) + "x") / "b.md", str(home) + "x"),
                            (home / "a" / "b" / "c" / "d.md", "~/a/b/c")):
            self.assertEqual(builder.shown_dir(path), shown)

class TypedAsksSameAsFromNothing(Case):
    """With the typed-ask flag on, a conversation with a typed ask is the same page both ways (the kept build and the plain one read the record
    and the backlog through the same functions) and is built again when its record, its events or its backlog change."""

    def setUp(self):
        super().setUp()
        patch = mock.patch.dict(os.environ, {"CONN_READER_TYPED_ASKS": "1"})
        patch.start()
        self.addCleanup(patch.stop)
        sys.path.insert(0, str(Path(__file__).resolve().parent))
        import typed_asks
        typed_asks._FILES.clear()
        typed_asks._BACKLOGS.clear()

    def typed_turn(self):
        import test_typed_asks as t
        main = self.lab.main
        gate = {"task": "g1", "mode": "done", "identity": "2026-11-01T01:00:00Z#0"}
        cards = [t.card("Z1", "Which mapping?", [("a", "one", True)], gate=gate), t.card("Z2", "Who closes it?", gate=gate)]
        sha = t.write_record(main, t.ASK, cards, writer=A)
        (main / "data").mkdir(parents=True, exist_ok=True)
        (main / "data" / "backlog.md").write_text("## In flight\n\n## Queued\n- [ ] g1 - Mapping (repo: x) (kind: captain) (hold: fm-hold-v1:cGljayBpdA) (hold-kind: captain)\n  Captain hold set: 2026-11-01T01:00:00Z\n\n## Done\n", encoding="utf-8")
        at = LAB_T0 + 900
        call = {"type": "assistant", "timestamp": lab_iso(at + 1), "cwd": self.main, "message": {"role": "assistant", "content": [
            {"type": "tool_use", "id": "toolu_typed", "name": "Bash", "input": {"command": "bin/fm-captain-ask.sh open --title T"}}]}}
        result = {"type": "user", "timestamp": lab_iso(at + 2), "message": {"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "toolu_typed", "content": t.line_of(t.ASK, sha)}]}}
        append_log(self.lab.logs[A], [user("Ask me.", at, self.main), call, result, say(t.REPLY, at + 3, self.main)])
        return t, main

    def test_the_two_builds_agree_and_a_change_to_the_record_or_the_backlog_builds_the_conversation_again(self):
        t, main = self.typed_turn()
        self.same(derived=[A, W, M])
        # A conversation with tool output is built again when the page writer has not left its output file (steps/<id>.json): leave one.
        (self.lab.root / "out" / "steps").mkdir(parents=True, exist_ok=True)
        (self.lab.root / "out" / "steps" / f"{A}.json").write_text("{}", encoding="utf-8")
        built = self.same(derived=[])
        page = b"".join(built.payload)
        self.assertIn(b'"typed":{"id":"' + t.ASK.encode() + b'"', page)
        self.assertIn(b'"sheet_cards"', page)
        t.write_record(main, t.ASK, [t.card("Z1", "Which mapping?", [("a", "one", True)], gate={"task": "g1", "mode": "done", "identity": "2026-11-01T01:00:00Z#0"}),
                                     t.card("Z2", "Who closes it?", gate={"task": "g1", "mode": "done", "identity": "2026-11-01T01:00:00Z#0"})], writer=A,
                       events=[{"at": "2026-11-01T02:00:00Z", "event": "card_answered", "key": "Z1", "value": "a"}])
        self.newer(main / "state" / "ask-records" / (t.ASK + ".events"))
        built = self.same(derived=[A])
        self.assertIn(b'"state":"partial"', b"".join(built.payload))
        (main / "data" / "backlog.md").write_text("## In flight\n\n## Queued\n\n## Done\n", encoding="utf-8")
        self.newer(main / "data" / "backlog.md")
        built = self.same(derived=[A])
        self.assertIn(b'closed-elsewhere', b"".join(built.payload))
        self.same(derived=[])



class EmbeddedPageOff(Writing):
    """S4a: with CONN_READER_SKIP_EMBEDDED_PAGE on the build writes everything it wrote but the embedded page, and says how many bytes it wrote."""

    def folder(self, name, flag):
        """One build of the lab, written into its own folder with the flag as given ("" leaves it as the owner's environment does: on)."""
        out = self.lab.root / name / "prototype.html"
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: flag}):
            builder._LOG_INDEX.clear()
            built = build_cache.build(self.args(out=out))
            before = builder.writes_snapshot()
            build_cache.write(built, out)
            return out.parent, builder.writes_snapshot()[0] - before[0], builder.writes_line(before)

    def test_every_file_but_the_page_is_written_as_before_and_the_stamp_still_wakes_the_pages(self):
        on, off = self.folder("on", "")[0], self.folder("off", "1")[0]
        theirs, ours = self.written(on), self.written(off)
        self.assertIn("prototype.html", theirs)
        self.assertNotIn("prototype.html", ours, "the 86 MB page is not written")
        self.assertEqual(sorted(set(theirs) - {"prototype.html"}), sorted(ours))
        for name in ours:
            if name not in ("pane-labels.json", "prototype.stamp", "live/index.json", "glance.json"):  # the build time differs between the two builds
                self.assertEqual(ours[name], theirs[name], name)
        self.assertTrue((off / "prototype.stamp").is_file(), "the stamp is what tells an open page a build exists")
        for name in ("live/index.html", "live/index.json", "glance.json", "html-files.json", "md-files.json", f"live/s/{A}.json"):
            self.assertTrue((off / name).is_file(), name)

    def test_the_words_of_the_flag(self):
        for value, on in (("", True), ("0", True), ("off", True), ("no", True), ("false", True), ("maybe", True), ("1", False), ("on", False), ("TRUE", False), (" yes ", False)):
            with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: value}):
                self.assertEqual(builder.embedded_page_enabled(), on, repr(value))

    def test_the_plain_build_writes_no_page_either_and_the_sheet_page_is_still_written(self):
        out = self.lab.root / "plain" / "prototype.html"
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: "1"}), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=out)), out)
            sheet = out.with_name("questionnaire.html")
            builder.write_page(build_questionnaire.TEMPLATE, {"generated": time.time(), "questionnaires": []}, sheet, only_if_changed=True)
        self.assertFalse(out.exists())
        self.assertTrue(out.with_suffix(".stamp").is_file())
        self.assertTrue((out.parent / "live" / "index.json").is_file())
        self.assertTrue(sheet.is_file(), "only the reader page is switched off")

    def test_a_second_build_with_nothing_changed_writes_nothing_though_there_is_no_page_to_find(self):
        out = self.lab.root / "off" / "prototype.html"
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: "1"}):
            builder._LOG_INDEX.clear()
            build_cache.write(build_cache.build(self.args(out=out)), out)
            kept = {name: (path.stat().st_mtime_ns, path.read_bytes()) for name, path in ((n, out.parent / n) for n in ("prototype.stamp", "live/index.json", "glance.json"))}
            time.sleep(0.02)
            builder._LOG_INDEX.clear()
            built = build_cache.build(self.args(out=out))  # (a build may keep what it parsed: that is not what is written for the pages)
            before = builder.writes_snapshot()
            build_cache.write(built, out)
            self.assertEqual(builder.writes_snapshot(), before, "no byte written")
            self.assertEqual({name: (( out.parent / name).stat().st_mtime_ns, (out.parent / name).read_bytes()) for name in kept}, kept)

    def test_turning_the_switch_off_and_on_in_one_process_writes_the_page_again_though_nothing_else_changed(self):
        out = self.lab.root / "flip" / "prototype.html"
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: "1"}):
            builder._LOG_INDEX.clear()
            build_cache.write(build_cache.build(self.args(out=out)), out)
        self.assertFalse(out.exists())
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: ""}):
            builder._LOG_INDEX.clear()
            build_cache.write(build_cache.build(self.args(out=out)), out)
        self.assertTrue(out.is_file(), "the page is written once the switch is off, though no conversation changed")
        with mock.patch.dict(os.environ, {builder.EMBEDDED_PAGE_ENV: "1"}):
            builder._LOG_INDEX.clear()
            build_cache.write(build_cache.build(self.args(out=out)), out)
        self.assertTrue(out.is_file(), "and a page already there is left as it is, never deleted")

    def test_the_byte_counter_counts_what_went_to_disk_and_the_page_is_what_the_flag_saves(self):
        on_folder, on_bytes, on_line = self.folder("on", "")
        off_folder, off_bytes, off_line = self.folder("off", "1")
        page = (on_folder / "prototype.html").stat().st_size
        self.assertGreater(page, 0)
        self.assertLess(abs((on_bytes - off_bytes) - page), 64, "the difference is the page (and a few bytes: the two builds' stamps are not the same length)")
        written = sum(path.stat().st_size for path in off_folder.rglob("*") if path.is_file() and not path.name.endswith(".lock") and "parsed" not in path.relative_to(off_folder).parts)
        built = ("pane-labels.json", builder.HOME_WATCH)  # written by the build itself, before the count here starts
        self.assertGreaterEqual(off_bytes, written - sum((off_folder / n).stat().st_size for n in built if (off_folder / n).is_file()), "everything in the folder was counted")
        self.assertRegex(on_line, r"^Bytes written: %d in \d+ files \(embedded page written; page \d+, live \d+, parsed \d+, tool output \d+, other \d+\)$" % on_bytes)
        self.assertRegex(off_line, r"^Bytes written: %d in \d+ files \(embedded page off; page 0, live \d+, parsed \d+, tool output \d+, other \d+\)$" % off_bytes)
        kinds = lambda line: {name: int(size) for name, size in re.findall(r"(page|live|parsed|tool output|other) (\d+)", line.split(";", 1)[1])}
        self.assertEqual(kinds(on_line)["page"], page, "the page's own bytes are the embedded page's size")
        self.assertEqual(sum(kinds(off_line).values()), off_bytes, "every byte is in one kind")
        self.assertGreater(kinds(off_line)["live"], 0, "the lite page's objects and the glance feed")


if __name__ == "__main__":
    unittest.main()
