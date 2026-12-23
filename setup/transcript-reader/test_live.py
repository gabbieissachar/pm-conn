"""Tests for what every page build leaves beside the reader page for the lite page and for a native client: out/live/ (the lite page, its
index, one object for each conversation, the list of the markdown files those name, the answer sheet and one object for each conversation
that has one) and out/glance.json (build_prototype's section on
them, written by both build paths).

Run from the repo root: python3 -m unittest setup/transcript-reader/test_live.py
The fixtures are test_cache's: synthetic logs and fleet records in a temporary folder, Herdr faked. Nothing real is read.
(test_cache.Writing compares every file the plain build and the kept-conversation build write, these included, byte for byte.)
"""

import hashlib
import json
import os
import re
import stat
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "prototype"))
import build_cache  # noqa: E402
from reader import builder  # noqa: E402
from test_cache import Case  # noqa: E402
from test_sync import A, M, W, T0 as LAB_T0, append_log, say, user  # noqa: E402


class Gist(unittest.TestCase):
    def test_the_marks_that_only_shape_a_reply_are_dropped_and_the_lines_joined(self):
        text = "# Heading\n\n> quoted\n\n- **First** point with `code`\n2. Second  point\n\n   \nThe end."
        self.assertEqual(builder.gist(text, 200), "Heading quoted First point with code Second point The end.")

    def test_a_long_one_is_clipped_with_an_ellipsis_within_the_limit(self):
        clipped = builder.gist("word " * 100, 40)
        self.assertEqual(len(clipped), 40)
        self.assertTrue(clipped.endswith("…"))
        self.assertEqual(builder.gist("short", 40), "short")
        self.assertEqual(builder.gist("", 40), "")
        self.assertEqual(builder.gist(None, 40), "")


class Live(Case):
    def setUp(self):
        super().setUp()
        self.out = self.lab.root / "out" / "prototype.html"
        self.live = self.out.parent / "live"
        # What this process remembers of a folder is the point of some tests, and a fresh folder each time must start from nothing.
        builder._LIVE_WRITTEN.clear()
        self.addCleanup(builder._LIVE_WRITTEN.clear)

    def write(self, derived=None):
        builder._LOG_INDEX.clear()
        built = self.same(derived=derived)
        self.assertTrue(build_cache.write(built, self.out))
        return built

    def index(self):
        return json.loads((self.live / "index.json").read_text(encoding="utf-8"))

    def glance(self):
        return json.loads((self.out.parent / "glance.json").read_text(encoding="utf-8"))

    def object(self, sid):
        return json.loads((self.live / "s" / f"{sid}.json").read_text(encoding="utf-8"))

    def mtimes(self):
        """The lite page's files, the glance and the page with its stamp: what these tests are about (a build also rewrites the pane cache and the lists of files)."""
        return {str(path.relative_to(self.out.parent)): path.stat().st_mtime_ns for path in sorted(self.out.parent.rglob("*"))
                if path.is_file() and (path.parent.name in ("live", "s", "n", "a") or path.name in ("glance.json", "prototype.html", "prototype.stamp"))}

    def restart(self):
        """A new process: it remembers nothing it wrote or kept, and the page it wrote is on disk."""
        builder._LIVE_WRITTEN.clear()
        build_cache._WRITTEN.clear()
        build_cache._THREADS.clear()
        build_cache._TASKS.clear()
        build_cache._FOLDERS.clear()

    # ------------------------------------------------------------------------------------------------ what is written

    def test_a_build_writes_the_lite_page_its_index_one_object_for_each_conversation_and_the_glance(self):
        self.write(derived=[A, W, M])
        names = sorted(str(path.relative_to(self.live)) for path in self.live.rglob("*") if path.is_file())
        self.assertEqual(names, sorted(["index.html", "index.json", "md-files.json", "sheet.html", f"a/{M}.json", *(f"s/{sid}.json" for sid in (A, W, M))]),
                         "the answer sheet has an object only for the conversation whose reply asks for keyed answers")
        self.assertTrue((self.out.parent / "glance.json").is_file())

    def test_the_lite_page_is_the_reader_page_in_its_live_mode_and_the_index_names_its_template(self):
        self.write(derived=[A, W, M])
        page = (self.live / "index.html").read_text(encoding="utf-8")
        self.assertIn('const MODE = "live";', page)
        self.assertIn('<script id="payload" type="application/json">null</script>', page)
        self.assertIn("const hosted = (() => {", page, "it loads one conversation at a time with the hosted loader")
        self.assertNotIn("const hosted = null;", page)
        self.assertEqual(re.search(r'<meta name="template" content="([^"]*)">', page).group(1), self.index()["template"],
                         "so a page that finds a newer index than its own code reloads")
        self.assertNotIn("Plan the login fix", page, "no transcript in it")
        local, _ = builder.fill_template(builder.TEMPLATE, "null", "local")
        self.assertIn("const hosted = null;", local)

    def test_every_page_carries_the_turn_window_and_an_empty_tag_the_server_fills_in_only_for_a_phone(self):
        """The phone draws only the newest turns of a long conversation (turnwindow.js). The built file holds the module and the tag empty, so a page opened
        on the laptop draws every turn, and the number is written at serve time (api.js) for the phone's listeners alone, like the token."""
        self.write(derived=[A, W, M])
        for name in ("index.html",):
            page = (self.live / name).read_text(encoding="utf-8")
            self.assertIn("const turnWindow = (() => {", page, name)
            self.assertNotIn("/*__TURNWINDOW__*/", page, name + ": the slot is filled")
            self.assertIn('<meta name="reader-turns" content="">', page, name + ": the tag is empty in the built file")
        local, _ = builder.fill_template(builder.TEMPLATE, "null", "local")
        hosted, _ = builder.fill_template(builder.TEMPLATE, "null", "hosted")
        for page in (local, hosted):
            self.assertIn('<meta name="reader-turns" content="">', page)
            self.assertIn("const turnWindow = (() => {", page)
        page = (self.live / "index.html").read_text(encoding="utf-8")
        self.assertIn('MODE === "live" ? turnWindow.limit(', page, "only the lite page reads the number")

    def test_the_index_is_the_hosted_indexs_shape_newest_activity_first_with_the_pane_as_of_the_build(self):
        self.write(derived=[A, W, M])
        index = self.index()
        orders = [entry["order"] for entry in index["conversations"]]
        self.assertEqual(orders, sorted(orders, reverse=True))
        alpha = index["conversations"][0]
        self.assertEqual(alpha["id"], A)
        self.assertEqual((alpha["pane"]["label"], alpha["pane"]["status"], alpha["pane"]["live"], alpha["reopened"]), ("alpha", "working", True, False))
        self.assertEqual((alpha["needs"], alpha["turns"], alpha["last"]), (2, 3, LAB_T0 + 670), "two asks since your last message")
        self.assertEqual(alpha["object"], f"s/{A}.json")
        self.assertEqual(index["as_of"], float((self.out.parent / "prototype.stamp").read_text(encoding="utf-8")), "the build time, which is the page's own stamp")
        self.assertEqual((index["fleet_timeline"], index["weeks"], index["documents"], index["closed"], index["live"]), (False, {}, {}, [], True))
        self.assertEqual(index["homes"], ["main", "secondmate-mate"])

    def test_an_objects_stamp_is_the_hash_of_its_bytes(self):
        self.write(derived=[A, W, M])
        for entry in self.index()["conversations"]:
            data = (self.live / entry["object"]).read_bytes()
            self.assertEqual(entry["stamp"], hashlib.sha1(data).hexdigest()[:16], entry["id"])

    def test_an_object_is_the_conversations_entry_in_the_page_without_its_pane_and_with_the_files_it_names(self):
        built = self.write(derived=[A, W, M])
        payload = json.loads(b"".join(built.payload))
        for session in payload["sessions"]:
            made = self.object(session["id"])
            expected = {key: value for key, value in session.items() if key not in ("pane", "reopened", "runs_on")}  # the list entry carries runs_on (test_sessionchip.py)
            self.assertEqual({key: value for key, value in made.items() if key != "documents"}, expected, session["id"])
            self.assertEqual(list(made)[-1], "documents")
        # The file A names comes as a record without its text, listed to open through the server as it is on disk.
        [(doc_id, record)] = self.object(A)["documents"].items()
        self.assertEqual((record["name"], record["lazy"], "text" in record), ("notes.md", True, False))
        self.assertEqual(json.loads((self.live / "md-files.json").read_text(encoding="utf-8")), {doc_id: str(self.lab.main / "notes.md")})
        self.assertEqual(payload["documents"][doc_id]["text"], "# Notes\n\nThe plan.\n", "the page itself still holds the text")
        self.assertEqual(self.object(W)["documents"], {})

    def test_a_picture_or_a_page_a_reply_names_keeps_its_kind_and_is_not_listed_for_md_open(self):
        picture = self.lab.main / "shot.png"
        picture.write_bytes(b"\x89PNG\r\n\x1a\n" + b"\0" * 32)
        sketch = self.lab.main / "sketch.html"
        sketch.write_text("<p>sketch</p>", encoding="utf-8")
        append_log(self.lab.logs[A], [user("Show me.", LAB_T0 + 800, self.main), say("See `shot.png` and `sketch.html`.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A, W, M])
        records = self.object(A)["documents"]
        kinds = {record["name"]: (record.get("kind"), record.get("lazy"), "text" in record) for record in records.values()}
        self.assertEqual(kinds, {"notes.md": (None, True, False), "shot.png": ("image", None, False), "sketch.html": ("html", None, False)})
        self.assertEqual(sorted(Path(path).name for path in json.loads((self.live / "md-files.json").read_text(encoding="utf-8")).values()), ["notes.md"])
        self.assertEqual(list(records), sorted(records), "in id order, so two builds agree")

    def test_the_files_are_the_owners_alone(self):
        self.write(derived=[A, W, M])
        paths = [path for path in [*self.live.rglob("*"), self.out.parent / "glance.json"]]
        self.assertTrue(paths)
        for path in paths:
            mode = stat.S_IMODE(path.stat().st_mode)
            self.assertEqual(mode & 0o077, 0, f"{path.name} {oct(mode)}")

    # ----------------------------------------------------------------------------------------- what a rebuild leaves alone

    def test_a_reply_in_one_conversation_writes_that_conversations_object_and_no_other(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()
        time.sleep(0.02)
        append_log(self.lab.logs[M], [user("And the notes?", LAB_T0 + 800, str(self.lab.mate)), say("Fine too. Anything else you need from me?", LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        after = self.mtimes()
        changed = sorted(name for name in after if before.get(name) != after[name])
        self.assertEqual(changed, sorted(["glance.json", "live/index.json", "live/md-files.json", "prototype.html", "prototype.stamp", f"live/s/{M}.json"]),
                         "the one object, the index, the listing, the glance and the page: no other conversation's object, and no sheet (it asked nothing new)")
        self.assertIn("Anything else you need", self.object(M)["exchanges"][-1]["reply"])
        entry = next(e for e in self.index()["conversations"] if e["id"] == M)
        self.assertEqual(entry["stamp"], hashlib.sha1((self.live / f"s/{M}.json").read_bytes()).hexdigest()[:16])

    def test_a_build_that_changes_nothing_a_page_shows_writes_nothing(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()
        time.sleep(0.02)
        self.write(derived=[])
        self.assertEqual(self.mtimes(), before)

    def test_what_herdr_says_changes_the_index_but_no_object_and_not_the_glance_unless_a_pane_comes_or_goes(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()
        stamps = {entry["id"]: entry["stamp"] for entry in self.index()["conversations"]}
        time.sleep(0.02)
        self.lab.panes[A] = {**self.lab.panes[A], "status": "idle"}
        self.write(derived=[])
        self.assertEqual({entry["id"]: entry["stamp"] for entry in self.index()["conversations"]}, stamps, "an object carries no pane, so its stamp stays")
        after = self.mtimes()
        self.assertEqual(sorted(name for name in after if before.get(name) != after[name]), sorted(["live/index.json", "live/md-files.json", "prototype.html", "prototype.stamp"]),
                         "the glance holds no pane state: a Herdr state change leaves the file a client watches alone")
        self.assertEqual(self.index()["conversations"][0]["pane"]["status"], "idle")
        time.sleep(0.02)
        self.lab.panes[A] = {**self.lab.panes[A], "label": "renamed"}
        self.write(derived=[])
        self.assertEqual(self.glance()["conversations"][0]["pane"]["label"], "renamed")

    def test_a_restarted_worker_does_not_write_every_object_again(self):
        self.write(derived=[A, W, M])
        before = {name: value for name, value in self.mtimes().items() if name.startswith("live/s/")}
        self.restart()
        time.sleep(0.02)
        self.write(derived=[A, W, M])
        self.assertEqual({name: value for name, value in self.mtimes().items() if name.startswith("live/s/")}, before)

    def test_an_object_that_is_gone_is_written_again_and_one_no_conversation_has_is_removed(self):
        self.write(derived=[A, W, M])
        (self.live / "s" / f"{W}.json").unlink()
        stale = self.live / "s" / "gone.json"
        stale.write_text("{}", encoding="utf-8")
        partial = self.live / "s" / ".x.json.1.partial"
        partial.write_text("{", encoding="utf-8")
        append_log(self.lab.logs[A], [user("Again.", LAB_T0 + 800, self.main), say("Done.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        self.assertTrue((self.live / "s" / f"{W}.json").is_file())
        self.assertFalse(stale.exists())
        self.assertFalse(partial.exists())

    def test_the_live_folder_taken_away_is_written_again_though_the_page_is_the_same(self):
        self.write(derived=[A, W, M])
        for path in sorted(self.live.rglob("*"), reverse=True):
            path.unlink() if path.is_file() else path.rmdir()
        builder._LIVE_WRITTEN.clear()
        self.write(derived=[])
        self.assertTrue((self.live / "index.json").is_file())
        self.assertEqual(len(list((self.live / "s").glob("*.json"))), 3)

    def test_the_lite_pages_files_are_written_before_the_stamp_a_waiting_page_wakes_on(self):
        order = []
        real = builder.write_pieces

        def spy(target, pieces):
            order.append(target.name)
            return real(target, pieces)
        with mock.patch.object(builder, "write_pieces", spy):
            self.write(derived=[A, W, M])
        self.assertGreater(order.index("index.json"), max(order.index(f"{sid}.json") for sid in (A, W, M)), "the index, which names each object's stamp, follows the objects")
        self.assertEqual(self.index()["as_of"], float((self.out.parent / "prototype.stamp").read_text(encoding="utf-8")))
        newest_live = max(path.stat().st_mtime_ns for path in self.live.rglob("*") if path.is_file())
        self.assertGreaterEqual((self.out.parent / "prototype.stamp").stat().st_mtime_ns, newest_live, "the stamp is the last file written")

    # --------------------------------------------------------------------------------------------------- the glance feed

    def test_the_glance_is_one_record_for_each_listed_conversation_newest_first(self):
        self.write(derived=[A, W, M])
        feed = self.glance()
        self.assertEqual(feed["version"], 1)
        self.assertEqual(feed["as_of"], self.index()["as_of"])
        self.assertEqual([c["id"] for c in feed["conversations"]], [e["id"] for e in self.index()["conversations"]])
        alpha = feed["conversations"][0]
        self.assertEqual(sorted(alpha), sorted(["id", "ids", "home", "where", "last", "wake_at", "message_at", "open_asks", "ask", "pane"]), "what a list of open asks needs and when an alert and a message last began an exchange, and no gist of the talk")
        self.assertEqual((alpha["id"], alpha["home"], alpha["last"]), (A, "main", LAB_T0 + 670))
        self.assertEqual(alpha["pane"], {"label": "alpha", "herdr": "lab", "live": True}, "which pane it is, not what the pane is doing")

    # ------------------------------------------------------------------------- who began the newest exchange (Conn's hidden Watch columns count replies by it)

    WAKE = "<task-notification>\nfirstmate watcher wake\nsignal: /home/state/fix-login.status\n</task-notification>"

    def test_the_glance_says_when_a_message_and_when_an_alert_last_began_an_exchange(self):
        self.write(derived=[A, W, M])
        feed = {c["id"]: c for c in self.glance()["conversations"]}
        # The lab's main conversation: your message at 0, Firstmate's steer at 300 (a message: it asks the session for something) and a watcher's status wake-up at 660.
        self.assertEqual((feed[A]["wake_at"], feed[A]["message_at"]), (float(LAB_T0 + 660), float(LAB_T0 + 300)), "the wake-up began the newest exchange; the newest message is the steer before it")
        self.assertEqual((feed[W]["wake_at"], feed[W]["message_at"]), (None, float(LAB_T0 + 50)), "a conversation no alert has reached has no alert time")
        self.assertEqual((feed[M]["wake_at"], feed[M]["message_at"]), (None, float(LAB_T0 + 42)))
        # Another alert begins an exchange of its own: its time is wake_at and the message time stays where it was.
        append_log(self.lab.logs[A], [user(self.WAKE, LAB_T0 + 900, self.main, origin={"kind": "task-notification"}), say("Nothing to do.", LAB_T0 + 905, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        alpha = next(c for c in self.glance()["conversations"] if c["id"] == A)
        self.assertEqual((alpha["wake_at"], alpha["message_at"]), (float(LAB_T0 + 900), float(LAB_T0 + 300)))
        # A message after it moves message_at and leaves wake_at.
        append_log(self.lab.logs[A], [user("Thanks, carry on.", LAB_T0 + 1000, self.main), say("Carrying on.", LAB_T0 + 1005, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        alpha = next(c for c in self.glance()["conversations"] if c["id"] == A)
        self.assertEqual((alpha["wake_at"], alpha["message_at"]), (float(LAB_T0 + 900), float(LAB_T0 + 1000)))

    def test_a_stop_hook_feedback_and_a_hand_back_are_alerts_and_an_interrupt_is_neither(self):
        self.write(derived=[A, W, M])
        hook = "Stop hook feedback: the turn may not end yet."
        append_log(self.lab.logs[M], [user(hook, LAB_T0 + 1100, str(self.lab.mate), isMeta=True), say("Carrying on.", LAB_T0 + 1105, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        mate = next(c for c in self.glance()["conversations"] if c["id"] == M)
        self.assertEqual((mate["wake_at"], mate["message_at"]), (float(LAB_T0 + 1100), float(LAB_T0 + 42)), "the turn-end check's feedback begins a turn the reader folds as a wake-up")
        append_log(self.lab.logs[M], [user("[Request interrupted by user]", LAB_T0 + 1200, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        mate = next(c for c in self.glance()["conversations"] if c["id"] == M)
        self.assertEqual((mate["wake_at"], mate["message_at"]), (float(LAB_T0 + 1100), float(LAB_T0 + 42)), "an interrupt is a divider, not a turn: neither time moves")

    def test_the_two_times_are_in_the_glance_only_as_numbers_or_null(self):
        self.write(derived=[A, W, M])
        for record in self.glance()["conversations"]:
            for key in ("wake_at", "message_at"):
                self.assertTrue(record[key] is None or (isinstance(record[key], (int, float)) and not isinstance(record[key], bool)), (record["id"], key, record[key]))

    def test_the_glance_names_how_many_asks_are_open_and_the_first_lines_of_the_newest_one(self):
        self.write(derived=[A, W, M])
        alpha = self.glance()["conversations"][0]
        self.assertEqual(alpha["open_asks"], 2)
        self.assertEqual((alpha["ask"]["at"], alpha["ask"]["lines"]), (LAB_T0 + 670, ["The worker needs a layout. Which one do you want?"]))
        worker = next(c for c in self.glance()["conversations"] if c["id"] == W)
        self.assertEqual((worker["open_asks"], worker["ask"]), (0, None))
        self.assertEqual(worker["pane"], None, "no Herdr pane was seen for it")

    def test_the_ask_names_its_turn_so_a_list_can_open_the_conversation_on_it(self):
        self.write(derived=[A, W, M])
        alpha = self.glance()["conversations"][0]
        turn = next(e for e in self.object(A)["exchanges"] if (e["reply_at"] or e["at"]) == alpha["ask"]["at"])
        self.assertEqual(alpha["ask"]["uid"], turn["uid"])
        self.assertRegex(alpha["ask"]["uid"], r"^[0-9A-Za-z_-]{6,64}$", "the form the page's #s=<id>&m=<turn> address takes")

    def test_the_ask_carries_the_tags_a_list_shows_beside_it_the_sheets_size_and_the_asks_before_it(self):
        self.write(derived=[A, W, M])
        feed = {c["id"]: c for c in self.glance()["conversations"]}
        self.assertEqual(feed[A]["ask"]["tags"], ["+1 earlier"], "two asks are open: the newest one's tag counts the other")
        self.assertEqual(feed[M]["ask"]["tags"], ["Answer sheet · 2 questions"], "a reply that opens a sheet says how many questions it asks, and nothing is before it")
        self.assertEqual(feed[W]["ask"], None)
        reply = "Which colour do you want for the notes?"
        append_log(self.lab.logs[M], [user("Details?", LAB_T0 + 800, str(self.lab.mate)), say(reply, LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        mate = next(c for c in self.glance()["conversations"] if c["id"] == M)
        self.assertEqual(mate["ask"]["tags"], [], "your message after the sheet's reply closed it, so the new ask is alone and says no more than its lines")

    def test_an_ask_of_several_lines_gives_at_most_three_and_each_is_clipped(self):
        self.write(derived=[A, W, M])
        long_line = "Should I use the first or the second layout for the settings page, " + "and why " * 40 + "?"
        reply = f"{long_line}\nOne more question: do you want tests?\nAnd another: should I open a PR?\nAnd a fourth: when?\nNot an ask."
        append_log(self.lab.logs[M], [user("Details?", LAB_T0 + 800, str(self.lab.mate)), say(reply, LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        mate = next(c for c in self.glance()["conversations"] if c["id"] == M)
        self.assertEqual(len(mate["ask"]["lines"]), 3)
        self.assertLessEqual(len(mate["ask"]["lines"][0]), 200)
        self.assertTrue(mate["ask"]["lines"][0].endswith("…"))
        self.assertEqual(mate["ask"]["lines"][1], "One more question: do you want tests?")

    def test_an_answered_ask_is_not_open(self):
        append_log(self.lab.logs[A], [user("Use the left layout.", LAB_T0 + 800, self.main), say("Doing that now.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A, W, M])
        alpha = self.glance()["conversations"][0]
        self.assertEqual((alpha["open_asks"], alpha["ask"]), (0, None))
        self.assertEqual(self.index()["conversations"][0]["needs"], 0)

    def test_the_glance_is_written_only_when_it_changes_and_a_restart_does_not_rewrite_it(self):
        self.write(derived=[A, W, M])
        feed = self.out.parent / "glance.json"
        first = (feed.stat().st_mtime_ns, feed.read_bytes())
        time.sleep(0.02)
        self.restart()
        self.write(derived=[A, W, M])
        self.assertEqual((feed.stat().st_mtime_ns, feed.read_bytes()), first, "the same asks and panes: the file a native client watches is left as it was")
        self.lab.panes[A] = {**self.lab.panes[A], "label": "renamed"}
        time.sleep(0.02)
        self.write(derived=[])
        self.assertNotEqual(feed.read_bytes(), first[1])
        self.assertEqual(self.glance()["conversations"][0]["pane"]["label"], "renamed")

    def test_the_glance_carries_no_more_of_a_conversation_than_its_asks(self):
        self.write(derived=[A, W, M])
        feed = (self.out.parent / "glance.json").read_text(encoding="utf-8")
        self.assertNotIn("tool", feed)
        self.assertNotIn(str(self.lab.projects), feed, "no log path")
        self.assertLess(len(feed), 10000)

    # ----------------------------------------------------------------------------------------------------- the answer sheet

    def sheet_index(self):
        return self.index()["sheets"]

    def test_a_conversation_whose_reply_asks_for_keyed_answers_has_a_sheet_the_index_lists(self):
        self.write(derived=[A, W, M])
        sheets = self.sheet_index()
        self.assertEqual(list(sheets), [M], "only the conversation that asks for keyed answers has one")
        entry = sheets[M]
        data = (self.live / "a" / f"{M}.json").read_bytes()
        self.assertEqual(entry["object"], f"a/{M}.json")
        self.assertEqual(entry["stamp"], hashlib.sha1(data).hexdigest()[:16], "the stamp is the hash of the object's bytes, as a conversation's is")
        self.assertEqual(entry["list"], [{"at": LAB_T0 + 44, "open": 2, "title": "Two choices for the notes:"}], "the picker's line: when it was asked, how many cards are open, its title")
        made = json.loads(data)
        [questionnaire] = made["questionnaires"]
        self.assertEqual([card["key"] for card in questionnaire["cards"]], ["A1", "A2"])
        self.assertEqual((questionnaire["session"], questionnaire["sent"], questionnaire["at"]), (M, {}, LAB_T0 + 44))
        self.assertIn("Reply with: A1=...; A2=...", questionnaire["reply"])

    def test_the_sheet_is_what_the_local_sheet_and_the_hosted_copy_collect_for_the_conversation(self):
        from build_questionnaire import chain_questionnaires
        self.write(derived=[A, W, M])
        found = chain_questionnaires(builder.session_chain(self.lab.logs[M]), self.out.parent / "parsed")
        self.assertEqual(json.loads((self.live / "a" / f"{M}.json").read_text(encoding="utf-8")), json.loads(builder.payload_json({"questionnaires": found})))

    def test_the_lite_sheet_is_the_sheets_page_in_its_live_mode_and_the_index_names_its_template(self):
        self.write(derived=[A, W, M])
        page = (self.live / "sheet.html").read_text(encoding="utf-8")
        self.assertIn('const MODE = "live";', page)
        self.assertIn("const hosted = (() => {", page, "it loads one conversation's sheet at a time with the hosted loader")
        self.assertEqual(re.search(r'<meta name="template" content="([^"]*)">', page).group(1), self.index()["sheet_template"], "so a sheet that finds a newer index than its own code reloads")
        self.assertNotEqual(self.index()["sheet_template"], self.index()["template"], "it is a page of its own")
        self.assertNotIn("Keep the intro", page, "no transcript in it")
        self.assertIn('content="__READER_TOKEN__"', page, "the server fills the token in when it serves the page")

    def test_an_answer_sent_in_the_session_changes_that_sheet_and_its_conversation_and_nothing_else(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()
        time.sleep(0.02)
        append_log(self.lab.logs[M], [user("A1=keep;A2=short", LAB_T0 + 800, str(self.lab.mate)), say("Thanks, applying.", LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        after = self.mtimes()
        self.assertEqual(sorted(name for name in after if before.get(name) != after[name]),
                         sorted(["glance.json", "live/index.json", "live/md-files.json", "prototype.html", "prototype.stamp", f"live/s/{M}.json", f"live/a/{M}.json"]),
                         "the conversation's object and its sheet, the index, the glance and the page: no other conversation's")
        [questionnaire] = json.loads((self.live / "a" / f"{M}.json").read_text(encoding="utf-8"))["questionnaires"]
        self.assertEqual(questionnaire["sent"], {"A1": "keep", "A2": "short"})
        self.assertEqual(self.sheet_index()[M]["list"][0]["open"], 0, "answered: no card is open")
        self.assertEqual(self.sheet_index()[M]["stamp"], hashlib.sha1((self.live / "a" / f"{M}.json").read_bytes()).hexdigest()[:16])

    def test_a_reply_that_asks_nothing_keyed_leaves_the_sheet_as_it_was(self):
        self.write(derived=[A, W, M])
        stamp = self.sheet_index()[M]["stamp"]
        before = self.mtimes()[f"live/a/{M}.json"]
        time.sleep(0.02)
        append_log(self.lab.logs[M], [user("And the notes?", LAB_T0 + 800, str(self.lab.mate)), say("Fine too. Anything else you need from me?", LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        self.write(derived=[M])
        self.assertEqual((self.sheet_index()[M]["stamp"], self.mtimes()[f"live/a/{M}.json"]), (stamp, before))

    def test_a_restarted_worker_does_not_write_every_sheet_again_and_a_sheet_taken_away_is_written_again(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()[f"live/a/{M}.json"]
        self.restart()
        time.sleep(0.02)
        self.write(derived=[A, W, M])
        self.assertEqual(self.mtimes()[f"live/a/{M}.json"], before)
        (self.live / "a" / f"{M}.json").unlink()
        append_log(self.lab.logs[A], [user("Again.", LAB_T0 + 800, self.main), say("Done.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        self.assertTrue((self.live / "a" / f"{M}.json").is_file())

    def test_a_sheet_no_conversation_has_is_removed(self):
        self.write(derived=[A, W, M])
        stale = self.live / "a" / "gone.json"
        stale.write_text("{}", encoding="utf-8")
        partial = self.live / "a" / ".x.json.1.partial"
        partial.write_text("{", encoding="utf-8")
        append_log(self.lab.logs[A], [user("Again.", LAB_T0 + 800, self.main), say("Done.", LAB_T0 + 810, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        self.assertFalse(stale.exists())
        self.assertFalse(partial.exists())
        self.assertEqual(sorted(path.name for path in (self.live / "a").iterdir()), [f"{M}.json"])

    def test_the_sheets_files_are_written_before_the_index_that_names_them(self):
        order = []
        real = builder.write_pieces

        def spy(target, pieces):
            order.append(target.name)
            return real(target, pieces)
        with mock.patch.object(builder, "write_pieces", spy):
            self.write(derived=[A, W, M])
        self.assertGreater(order.index("index.json"), order.index(f"{M}.json"))
        self.assertGreater(order.index("index.json"), order.index("sheet.html"))

    def test_the_sheet_of_a_pane_cleared_with_clear_is_the_chains_under_the_newest_session(self):
        from test_cache import CLEAR
        from test_sync import write_log
        self.write(derived=[A, W, M])
        new = "eeeeeeee-5555-4555-8555-555555555555"
        clear = {"type": "user", "timestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(LAB_T0 + 701)), "cwd": self.main, "message": {"role": "user", "content": CLEAR}}
        sheet = "Which layout?\n\n| ID | Question | Answer |\n| --- | --- | --- |\n| B1 | Layout | `left` / `right` |\n\nReply with: B1=..."
        write_log(self.lab.projects / "main" / f"{new}.jsonl", [clear, user("Carry on.", LAB_T0 + 720, self.main), say(sheet, LAB_T0 + 730, self.main)], LAB_T0 + 740)
        self.write(derived=[new])
        self.assertIn(new, self.sheet_index(), "the chain's newest session names the conversation, and its sheet")
        self.assertNotIn(A, self.sheet_index())
        [questionnaire] = json.loads((self.live / "a" / f"{new}.json").read_text(encoding="utf-8"))["questionnaires"]
        self.assertEqual((questionnaire["session"], [card["key"] for card in questionnaire["cards"]]), (new, ["B1"]))

    # ------------------------------------------------------------------------------------------------ the plain build too

    def test_the_plain_build_writes_the_same_files_as_a_hand_run(self):
        """build_prototype.write_page (a hand run, or a worker whose calls cannot be recorded) writes the lite page's files as the kept build does."""
        plain = self.lab.root / "plain" / "prototype.html"
        with builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain)), plain)
        names = sorted(str(path.relative_to(plain.parent)) for path in plain.parent.rglob("*") if path.is_file() and not path.name.endswith(".lock") and "parsed" not in path.parts)
        self.assertIn("glance.json", names)
        self.assertIn("live/index.html", names)
        self.assertIn("live/index.json", names)
        self.assertIn("live/sheet.html", names)
        self.assertEqual(sum(name.startswith("live/s/") for name in names), 3)
        self.assertEqual([name for name in names if name.startswith("live/a/")], [f"live/a/{M}.json"])

    def test_a_conversations_agent_is_in_its_object_where_the_page_has_it_in_both_build_paths(self):
        """A Copilot session carries `agent` after its turns and before its leader (thread_session); the object keeps it, as the page does."""
        real = builder.thread_session

        def tagged(home, chain, loaded, parent):
            session = real(home, chain, loaded, parent)
            if session["id"] == A:
                leader = session.pop("leader", None)
                session["agent"] = "copilot"
                if leader:
                    session["leader"] = leader
            return session
        stamp = time.time()
        plain, cached = self.lab.root / "plain" / "prototype.html", self.lab.root / "cached" / "prototype.html"
        with mock.patch.object(builder, "thread_session", tagged), mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain)), plain)
            build_cache.write(build_cache.build(self.args(out=cached)), cached)
        one, other = (folder.parent / "live" / "s" / f"{A}.json" for folder in (plain, cached))
        self.assertEqual(one.read_bytes(), other.read_bytes())
        made = json.loads(one.read_text(encoding="utf-8"))
        self.assertEqual(made["agent"], "copilot")
        self.assertLess(list(made).index("exchanges"), list(made).index("agent"))
        self.assertLess(list(made).index("agent"), list(made).index("documents"))

    def test_a_reply_that_names_a_key_an_earlier_reply_asked_links_to_it_in_both_build_paths(self):
        """The keys A1 and A2 are asked in M's keyed reply; a later reply that names them carries key_links, the uid of the asking turn, in the lite object as in the page's
        payload, and the plain build and the kept build write the same bytes (build_prototype.link_key_mentions, which mark_sheets runs in both)."""
        append_log(self.lab.logs[M], [user("Anything still open?", LAB_T0 + 800, str(self.lab.mate)), say("Still open: A1-A2, and A1=a is the form. Z9 was never asked.", LAB_T0 + 810, str(self.lab.mate))])
        self.newer(self.lab.logs[M])
        stamp = time.time()
        plain, cached = self.lab.root / "plain" / "prototype.html", self.lab.root / "cached" / "prototype.html"
        with mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain)), plain)
            build_cache.write(build_cache.build(self.args(out=cached)), cached)
        one, other = (folder.parent / "live" / "s" / f"{M}.json" for folder in (plain, cached))
        self.assertEqual(one.read_bytes(), other.read_bytes())
        turns = json.loads(one.read_text(encoding="utf-8"))["exchanges"]
        asking = next(turn for turn in turns if turn.get("sheet_cards"))
        self.assertEqual(turns[-1]["key_links"], {"A1": asking["uid"], "A2": asking["uid"]}, "the keys the earlier reply asked, and not Z9")
        self.assertNotIn("key_links", asking, "the reply that asks the keys links nothing")

    def test_a_template_that_is_not_the_reader_page_writes_no_lite_page(self):
        template = self.lab.root / "t.html"
        template.write_text("<script>x</script>__PAYLOAD__", encoding="utf-8")
        out = self.lab.root / "sheet" / "q.html"
        builder.write_page(template, {"generated": 1.0, "sessions": [], "documents": {}}, out)
        self.assertFalse((out.parent / "live").exists())
        self.assertFalse((out.parent / "glance.json").exists())


class LiveNewest(Live):
    """The newest object (build_prototype, "The newest object"): beside the object of a long conversation, one with its newest turns in full and every older turn as a
    skeleton, which a phone loads first. The constants are lowered so that a handful of short turns is a long conversation."""

    BUDGET, FEWEST, MOST = 2400, 3, 12

    def setUp(self):
        super().setUp()
        for name, value in (("NEWEST_BYTES", self.BUDGET), ("NEWEST_MIN_TURNS", self.FEWEST), ("NEWEST_MAX_TURNS", self.MOST)):
            patch = mock.patch.object(builder, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.at = LAB_T0 + 1000

    def talk(self, sid, turns, words=60):
        """<turns> more exchanges in conversation <sid>: a message of yours and a reply of <words> words each."""
        records = []
        cwd = str(self.lab.mate) if sid == M else self.main
        for number in range(turns):
            self.at += 20
            records += [user(f"Question {number} " + "q" * 10, self.at, cwd), say(f"Answer {number}: " + "word " * words, self.at + 5, cwd)]
        append_log(self.lab.logs[sid], records)
        self.newer(self.lab.logs[sid])

    def newest(self, sid):
        return json.loads((self.live / "n" / f"{sid}.json").read_text(encoding="utf-8"))

    def entry(self, sid):
        return next(e for e in self.index()["conversations"] if e["id"] == sid)

    def names(self):
        return sorted(path.name for path in (self.live / "n").iterdir())

    def test_a_long_conversation_has_a_newest_object_and_the_index_entry_names_it_and_the_first_turn_it_holds(self):
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        entry = self.entry(A)
        made = self.newest(A)
        self.assertEqual(entry["newest"], {"object": f"n/{A}.json", "stamp": hashlib.sha1((self.live / "n" / f"{A}.json").read_bytes()).hexdigest()[:16], "from": made["from"]})
        self.assertGreater(made["from"], 0)
        self.assertEqual(made["from"] + len(made["exchanges"]), made["total"])
        self.assertEqual(made["total"], entry["turns"], "the page learns how long the conversation is from the index and from this")

    def test_a_short_conversation_has_none(self):
        self.write(derived=[A, W, M])
        self.assertEqual(self.names(), [])
        self.assertTrue(all("newest" not in entry for entry in self.index()["conversations"]))

    def test_the_newest_turns_are_the_whole_objects_last_ones_exactly_and_the_older_turns_are_skeletons_of_its_own(self):
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        whole, made = self.object(A), self.newest(A)
        start = made["from"]
        self.assertEqual(made["exchanges"], whole["exchanges"][start:])
        self.assertEqual(len(made["earlier"]), start)
        for light, full in zip(made["earlier"], whole["exchanges"]):
            self.assertEqual(light, {key: value for key, value in full.items() if key not in builder.SKELETON_DROPS})
            for dropped in ("reply", "input", "steps", "uid"):
                self.assertNotIn(dropped, light)
        for key in ("home", "id", "ids", "file", "where"):
            self.assertEqual(made[key], whole[key])

    def test_the_newest_turns_are_as_many_as_fit_the_budget_never_fewer_than_the_least_nor_more_than_the_most(self):
        self.talk(A, 60)
        self.write(derived=[A, W, M])
        sizes = [len(json.dumps(turn, ensure_ascii=False, separators=(",", ":"))) for turn in self.newest(A)["exchanges"]]
        self.assertLessEqual(sum(sizes), self.BUDGET)
        self.assertGreaterEqual(len(sizes), self.FEWEST)
        # With room for more than the most, the most it is.
        self.talk(A, 1)
        with mock.patch.object(builder, "NEWEST_BYTES", 10_000_000):
            self.write(derived=[A])
        self.assertEqual(len(self.newest(A)["exchanges"]), self.MOST)
        # With room for fewer than the least, the least it is.
        self.talk(A, 1)
        with mock.patch.object(builder, "NEWEST_BYTES", 10):
            self.write(derived=[A])
        self.assertEqual(len(self.newest(A)["exchanges"]), self.FEWEST)

    def test_a_conversation_the_newest_object_would_not_shrink_has_none(self):
        """When the newest turns are most of it (a long reply in each of a few turns), a second object would save little: the page loads the whole one."""
        self.talk(A, 4, words=400)
        self.write(derived=[A, W, M])
        self.assertEqual(self.names(), [])

    def test_it_lists_only_the_files_the_newest_turns_name_and_carries_the_agent_and_the_leader_as_the_whole_object_does(self):
        # A names notes.md in its first reply (the fixture's); a long talk after it leaves that turn among the older ones.
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        self.assertTrue(self.object(A)["documents"], "the whole object lists the file")
        self.assertEqual(self.newest(A)["documents"], {}, "the newest turns name none, so the newest object lists none")
        append_log(self.lab.logs[A], [user("See notes.md again", self.at + 40, self.main), say("Yes, `notes.md` has it.", self.at + 45, self.main)])
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        [(doc, record)] = self.newest(A)["documents"].items()
        self.assertEqual((record["name"], record["lazy"], "text" in record), ("notes.md", True, False))
        self.assertEqual(self.object(A)["documents"][doc], record)

    def test_a_reply_writes_that_conversations_newest_object_and_no_other_and_a_rebuild_that_changes_nothing_writes_none(self):
        self.talk(A, 20)
        self.talk(M, 20)
        self.write(derived=[A, W, M])
        before = {name: value for name, value in self.mtimes().items() if name.startswith("live/")}
        time.sleep(0.02)
        self.write(derived=[])
        self.assertEqual({name: value for name, value in self.mtimes().items() if name.startswith("live/")}, before)
        self.talk(M, 1)
        self.write(derived=[M])
        after = self.mtimes()
        changed = sorted(name for name in after if name.startswith("live/") and before.get(name) != after[name])
        self.assertIn(f"live/n/{M}.json", changed)
        self.assertNotIn(f"live/n/{A}.json", changed)
        self.assertEqual(self.entry(M)["newest"]["stamp"], hashlib.sha1((self.live / "n" / f"{M}.json").read_bytes()).hexdigest()[:16])

    def test_a_restarted_worker_does_not_write_the_newest_objects_again_and_one_that_is_gone_is_written_again(self):
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        before = {name: value for name, value in self.mtimes().items() if name.startswith("live/n/")}
        self.restart()
        time.sleep(0.02)
        self.write(derived=[A, W, M])
        self.assertEqual({name: value for name, value in self.mtimes().items() if name.startswith("live/n/")}, before)
        (self.live / "n" / f"{A}.json").unlink()
        self.talk(W, 1)
        self.write(derived=[W])
        self.assertEqual(self.names(), [f"{A}.json"])

    def test_one_that_no_conversation_has_any_more_is_removed(self):
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        stale = self.live / "n" / "gone.json"
        stale.write_text("{}", encoding="utf-8")
        partial = self.live / "n" / ".x.json.1.partial"
        partial.write_text("{", encoding="utf-8")
        self.talk(W, 1)
        self.write(derived=[W])
        self.assertEqual(self.names(), [f"{A}.json"], "a file no conversation names is removed")
        self.assertFalse(partial.exists())
        # The conversation no longer qualifies (a longer least number of turns than it has): its object goes and its entry stops naming it.
        self.talk(A, 1)
        with mock.patch.object(builder, "NEWEST_MIN_TURNS", 500):
            self.write(derived=[A])
        self.assertEqual(self.names(), [], "and so is the object of a conversation that no longer has one")
        self.assertNotIn("newest", self.entry(A))

    def test_the_files_are_the_owners_alone(self):
        self.talk(A, 20)
        self.write(derived=[A, W, M])
        for path in (self.live / "n").iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode) & 0o077, 0, path.name)
        self.assertEqual(stat.S_IMODE((self.live / "n").stat().st_mode) & 0o077, 0)

    def test_the_plain_build_writes_the_same_newest_object_as_the_kept_build(self):
        self.talk(A, 20)
        stamp = time.time()
        plain, cached = self.lab.root / "plain" / "prototype.html", self.lab.root / "cached" / "prototype.html"
        with mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain)), plain)
            build_cache.write(build_cache.build(self.args(out=cached)), cached)
        one, other = (folder.parent / "live" / "n" / f"{A}.json" for folder in (plain, cached))
        self.assertTrue(one.is_file())
        self.assertEqual(one.read_bytes(), other.read_bytes())
        entries = [{e["id"]: e.get("newest") for e in json.loads((folder.parent / "live" / "index.json").read_text(encoding="utf-8"))["conversations"]} for folder in (plain, cached)]
        self.assertEqual(entries[0], entries[1])


# LiveNewest shares Live's lab and helpers, not its tests (they are run once, as Live).
for _name in [n for n in dir(Live) if n.startswith("test_") and n not in LiveNewest.__dict__]:
    setattr(LiveNewest, _name, None)


class LiveLeader(Case):
    """A conversation whose working folder is a Firstmate home lists that home's task folders in its lite object, as the page's By task view does."""

    write, index, glance, object, mtimes = Live.write, Live.index, Live.glance, Live.object, Live.mtimes

    def setUp(self):
        super().setUp()
        self.out = self.lab.root / "out" / "prototype.html"
        self.live = self.out.parent / "live"
        builder._LIVE_WRITTEN.clear()
        self.addCleanup(builder._LIVE_WRITTEN.clear)
        (self.lab.main / "projects").mkdir()
        (self.lab.main / "data" / "backlog.md").write_text("## In flight\n- [ ] fix-login - Fix the login page (repo: x)\n", encoding="utf-8")
        self.task = self.lab.main / "data" / "fix-login"
        (self.task / "notes").mkdir(parents=True)
        (self.task / "report.md").write_text("# Report\n", encoding="utf-8")
        (self.task / "notes" / "plan.md").write_text("# Plan\n", encoding="utf-8")
        (self.task / "shot.png").write_bytes(b"\x89PNG")
        (self.task / "sketch.html").write_text("<p>sketch</p>", encoding="utf-8")

    def listed(self, sid):
        return {record["name"]: record for record in self.object(sid)["documents"].values()}

    def test_a_leaders_object_lists_the_files_of_its_homes_task_folders_named_or_not(self):
        self.write(derived=[A, W, M])
        listed = self.listed(A)
        self.assertEqual(sorted(listed), ["notes.md", "plan.md", "report.md", "shot.png", "sketch.html"], "the one it names and each file of the task folder")
        self.assertEqual({name: (record.get("kind"), record.get("lazy")) for name, record in listed.items()},
                         {"notes.md": (None, True), "plan.md": (None, True), "report.md": (None, True), "shot.png": ("image", None), "sketch.html": ("html", None)})
        self.assertTrue(all("text" not in record for record in listed.values()), "none with its text")
        self.assertEqual(list(self.object(A)["documents"]), sorted(self.object(A)["documents"]), "in id order, so two builds agree")
        self.assertEqual(sorted(Path(path).name for path in json.loads((self.live / "md-files.json").read_text(encoding="utf-8")).values()), ["notes.md", "plan.md", "report.md"],
                         "the markdown ones are opened through md-open, as they are on disk now")
        self.assertEqual(self.listed(W), {}, "a worker's copy is no leader's: it lists nothing it does not name")
        self.assertIn("leader", self.object(A), "and its tasks, for the By task view")

    def test_what_a_leader_lists_is_what_the_page_lists_by_task(self):
        """The page's By task list (template.html taskDocuments) is every document whose folder is under <home>/data/ and every one the conversation named."""
        built = self.write(derived=[A, W, M])
        payload = json.loads(b"".join(built.payload))
        session = next(s for s in payload["sessions"] if s["id"] == A)
        root = session["leader"]["dir"] + "/data/"
        named = {doc for e in session["exchanges"] for doc in (*e.get("documents", ()), *e.get("input_documents", ()))}
        expected = sorted(named | {doc for doc, record in payload["documents"].items() if str(record["dir"]).startswith(root)})
        self.assertEqual(sorted(self.object(A)["documents"]), expected)

    def test_a_file_added_to_a_task_folder_changes_the_leaders_object_and_no_other(self):
        self.write(derived=[A, W, M])
        before = self.mtimes()
        stamps = {entry["id"]: entry["stamp"] for entry in self.index()["conversations"]}
        time.sleep(0.02)
        (self.task / "later.md").write_text("# Later\n", encoding="utf-8")
        self.write(derived=[])
        after = self.mtimes()
        self.assertEqual(sorted(name for name in after if before.get(name) != after[name]),
                         sorted(["live/index.json", "live/md-files.json", "prototype.html", "prototype.stamp", f"live/s/{A}.json"]), "the leader's object, the index and the listing: no other conversation's")
        self.assertIn("later.md", self.listed(A))
        self.assertNotEqual({e["id"]: e["stamp"] for e in self.index()["conversations"]}[A], stamps[A])
        (self.task / "later.md").unlink()
        self.write(derived=[])
        self.assertNotIn("later.md", self.listed(A))

    def test_a_file_a_leader_named_that_another_conversation_also_names_is_listed_once(self):
        picture = self.lab.main / "shot2.png"
        picture.write_bytes(b"\x89PNG")
        self.write(derived=[A, W, M])
        self.assertEqual(sorted(self.listed(A)).count("notes.md"), 1)

    def test_the_plain_build_and_the_kept_build_write_the_same_lite_files(self):
        """Both build paths write the leader's object, the sheet, the index, the listing and the glance byte for byte."""
        stamp = time.time()
        plain, cached = self.lab.root / "plain" / "prototype.html", self.lab.root / "cached" / "prototype.html"
        with mock.patch("time.time", lambda: stamp), builder.chains_frozen():
            builder.write_page(builder.TEMPLATE, builder.build(self.args(out=plain)), plain)
            build_cache.write(build_cache.build(self.args(out=cached)), cached)

        def written(folder):
            return {str(path.relative_to(folder.parent)): path.read_bytes() for path in sorted(folder.parent.rglob("*"))
                    if path.is_file() and (path.name == "glance.json" or "live" in path.relative_to(folder.parent).parts)}
        theirs, ours = written(plain), written(cached)
        self.assertEqual(sorted(ours), sorted(theirs))
        for name in theirs:
            self.assertEqual(ours[name], theirs[name], name)
        self.assertIn(f"live/a/{M}.json", ours)
        self.assertIn("live/sheet.html", ours)
        self.assertEqual(len(json.loads(ours[f"live/s/{A}.json"])["documents"]), 5)

    def test_a_leader_that_loses_its_leader_lists_only_what_it_names(self):
        self.write(derived=[A, W, M])
        self.assertEqual(len(self.object(A)["documents"]), 5)
        for child in sorted(self.lab.main.joinpath("projects").iterdir()):
            child.unlink()
        self.lab.main.joinpath("projects").rmdir()
        self.newer(self.lab.logs[A])
        self.write(derived=[A])
        self.assertEqual(sorted(self.listed(A)), ["notes.md"])


if __name__ == "__main__":
    unittest.main()
