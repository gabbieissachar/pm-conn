"""Tests for Craft Anything builds in the reader (prototype/craft_anything.py and what the builders and reader.py do with it).

Run from the repo root: python3 -m unittest setup/transcript-reader/test_craft_anything.py
Every fixture is synthetic and made in a temporary folder: a project folder with a craft.json and a build-activity.log, and a Claude Code
log of the builder's session. Nothing real is read, and the live reader is never touched.
"""

import inspect
import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "prototype"))
import build_cache  # noqa: E402,F401  (test_cache's lab imports it)
import craft_anything as craft  # noqa: E402
import reader  # noqa: E402
import test_cache  # noqa: E402
from reader import builder  # noqa: E402
from test_sync import A, say, user, write_log  # noqa: E402

Q = "77777777-4444-4444-8444-444444444444"  # the builder session of a Craft Anything project; no log of the shared lab (test_sync) has this id, so the newest copy of it is the one written here
R = "eeeeeeee-5555-4555-8555-555555555555"  # the builder session of another project
S = "ffffffff-6666-4666-8666-666666666666"  # a session that only ran in a project's folder

LOG = """--- Craft Anything 0.6.1: a run started 2026-11-26 01:41:39 UTC ---
01:41:39 stage Getting the builder ready…
01:41:45 stage Building the first version…
01:41:45 note  Asking Claude Code…
01:41:46 start Running ls
01:41:47 done  Running ls: 3 files
01:42:39 note  Updated its checklist
01:48:27 FAIL  Running make: it did not work
02:00:58 stage The builder is checking its work…
02:01:16 stage Checking its work (1 of 2): build…
02:01:16 stage The builder checked its work: all 2 checks pass.
02:01:44 note  The builder's turn ended (100 tokens in, 20 out)
02:01:58 stage Ready: all 2 checks pass. 2 questions about the original are still open.
02:01:58 stage Ready: all 2 checks pass. 2 questions about the original are still open.
--- Craft Anything 0.6.1: a run started 2026-11-26 23:50:00 UTC ---
23:50:00 stage Getting the builder ready…
23:59:59 note  Waiting for your answer: Which colour should the buttons be?
00:00:05 stage Preview is up at http://localhost:5173/ for you to try
00:00:09 ERROR The app could not save its state
"""


def at(year, month, day, hour=0, minute=0, second=0):
    import calendar
    return float(calendar.timegm((year, month, day, hour, minute, second)))


def make_project(folder, session=Q, name="simple-gardenplan", updated_ms=None, checks=None, log=LOG, **extra):
    folder = Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    data = {"version": 5, "name": name, "status": "ready", "agent_session": session, "agent_session_by": "claude-code", "app_in_root": True,
            "checks": checks if checks is not None else [], "updated_ms": updated_ms if updated_ms is not None else int(time.time() * 1000), **extra}
    (folder / "craft.json").write_text(json.dumps(data), encoding="utf-8")
    if log is not None:
        (folder / "build-activity.log").write_text(log, encoding="utf-8")
    return folder


class Tmp(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        craft.forget()
        self.addCleanup(craft.forget)
        patch = mock.patch.dict(os.environ, {craft.ROOTS_ENV: str(self.root / "work")})
        patch.start()
        self.addCleanup(patch.stop)


class ProjectFile(Tmp):
    def test_reads_the_name_the_session_the_status_and_the_checks(self):
        folder = make_project(self.root / "p", checks=[
            {"round": 1, "check": "build", "passed": True, "note": "ok", "at_ms": 1795658476506},
            {"round": 2, "check": "own-tests", "passed": False, "note": "2 failed", "at_ms": 1795659152612, "artifacts": ["x"]},
            "not a check", {"round": "one", "check": 5, "passed": "yes"}])
        project = craft.read_project(folder)
        self.assertEqual((project["name"], project["agent_session"], project["status"]), ("simple-gardenplan", Q, "ready"))
        self.assertEqual(project["checks"][0], {"at": 1795658476.506, "round": 1, "name": "build", "passed": True, "note": "ok"})
        self.assertEqual(project["checks"][1]["passed"], False)
        self.assertEqual(project["checks"][2], {"at": None, "round": None, "name": "", "passed": False, "note": ""})
        self.assertEqual(len(project["checks"]), 3, "an entry that is not an object is left out")

    def test_the_name_is_one_clean_line_and_falls_back_to_the_folder(self):
        folder = make_project(self.root / "p", name="  A  new\napp/with\tslashes \x07 and " + "long " * 40)
        name = craft.read_project(folder)["name"]
        self.assertNotIn("\n", name)
        self.assertNotIn("/", name)
        self.assertLessEqual(len(name), craft.NAME_CHARS)
        self.assertTrue(name.startswith("A new app-with slashes"))
        self.assertEqual(craft.read_project(make_project(self.root / "q", name=""))["name"], "q")
        self.assertEqual(craft.read_project(make_project(self.root / "r", name=None))["name"], "r")

    def test_a_missing_session_is_none_and_the_project_is_still_read(self):
        for value in (None, "", "x", 5, "has a space", "a" * 200):
            project = craft.read_project(make_project(self.root / "p", session=value))
            self.assertIsNotNone(project, value)
            self.assertIsNone(project["agent_session"], value)

    def test_what_is_not_a_craft_json_is_not_read(self):
        folder = self.root / "p"
        folder.mkdir()
        self.assertIsNone(craft.read_project(folder), "none there")
        (folder / "craft.json").write_text("{not json", encoding="utf-8")
        self.assertIsNone(craft.read_project(folder))
        (folder / "craft.json").write_text("[1, 2]", encoding="utf-8")
        self.assertIsNone(craft.read_project(folder), "not an object")
        (folder / "craft.json").write_text(json.dumps({"name": "x" * (craft.MAX_JSON + 1)}), encoding="utf-8")
        self.assertIsNone(craft.read_project(folder), "too large")
        (folder / "craft.json").unlink()
        (self.root / "elsewhere.json").write_text(json.dumps({"name": "linked", "agent_session": Q}), encoding="utf-8")
        os.symlink(self.root / "elsewhere.json", folder / "craft.json")
        self.assertIsNone(craft.read_project(folder), "a link is not followed")

    def test_the_time_is_the_projects_own_or_the_files(self):
        folder = make_project(self.root / "p", updated_ms=1795659161356)
        self.assertEqual(craft.read_project(folder)["updated"], 1795659161.356)
        (folder / "craft.json").write_text(json.dumps({"name": "n", "agent_session": Q, "updated_ms": True}), encoding="utf-8")
        self.assertAlmostEqual(craft.read_project(folder)["updated"], (folder / "craft.json").stat().st_mtime, delta=1)


class WhichSession(Tmp):
    def test_the_working_folder_or_its_parent_names_the_session(self):
        folder = make_project(self.root / "work" / "app")
        inner = folder / "app" / "src"
        inner.mkdir(parents=True)
        self.assertEqual(craft.project_for(str(folder), [Q])["name"], "simple-gardenplan")
        self.assertEqual(craft.project_for(str(folder / "app"), [Q])["name"], "simple-gardenplan", "an app kept in a folder of the project")
        self.assertIsNone(craft.project_for(str(inner), [Q]), "two folders down is not looked at")

    def test_only_the_session_the_project_names_is_the_projects(self):
        folder = make_project(self.root / "work" / "app")
        self.assertIsNone(craft.project_for(str(folder), [S]), "another session that ran in the folder")
        self.assertIsNone(craft.project_for(str(folder), []))
        self.assertIsNone(craft.project_for("", [Q]))
        self.assertIsNotNone(craft.project_for(str(folder), [S, Q.upper()]), "any session of the conversation, in any case")
        self.assertIsNone(craft.project_for(str(self.root / "work" / "nothing"), [Q]))

    def test_the_name_in_a_list(self):
        self.assertEqual(craft.display_name("simple-gardenplan"), "Craft Anything · simple-gardenplan")
        self.assertEqual(craft.display_name(""), "Craft Anything")


class Finding(Tmp):
    def test_roots_come_from_the_environment_or_the_workspace(self):
        with mock.patch.dict(os.environ, {craft.ROOTS_ENV: f"{self.root}/a{os.pathsep}{self.root}/b"}):
            self.assertEqual(craft.roots(), [self.root / "a", self.root / "b"])
        for off in ("off", "OFF", "0", "none", "false"):
            with mock.patch.dict(os.environ, {craft.ROOTS_ENV: off}):
                self.assertEqual(craft.roots(), [], off)
        env = {key: value for key, value in os.environ.items() if key != craft.ROOTS_ENV}
        with mock.patch.dict(os.environ, env, clear=True):
            self.assertEqual(craft.roots(), [Path.home() / "workspace"])

    def test_projects_are_found_at_the_root_and_two_levels_down_newest_first(self):
        work = self.root / "work"
        now = time.time()
        make_project(work, session=Q, name="root", updated_ms=(now - 50) * 1000)
        make_project(work / "one", session=R, name="one", updated_ms=(now - 10) * 1000)
        make_project(work / "group" / "two", session=S, name="two", updated_ms=(now - 30) * 1000)
        make_project(work / "a" / "b" / "three", session="aaaaaaaa-7777-4777-8777-777777777777", name="too deep")
        names = [project["name"] for project in craft.find_projects(now)]
        self.assertEqual(names, ["one", "two", "root"])

    def test_what_is_hidden_old_or_without_a_session_is_not_listed_on_its_own(self):
        work = self.root / "work"
        now = time.time()
        make_project(work / ".hidden" / "p", session=Q, name="hidden")
        make_project(work / "node_modules" / "p", session=Q, name="vendored")
        make_project(work / "old", session=R, name="old", updated_ms=(now - 20 * 86400) * 1000)
        make_project(work / "none", session=None, name="not started")
        make_project(work / "fresh", session=S, name="fresh", updated_ms=(now - 3600) * 1000)
        self.assertEqual([project["name"] for project in craft.find_projects(now)], ["fresh"])
        self.assertEqual([project["name"] for project in craft.find_projects(now, recent_days=30)], ["fresh", "old"])

    def test_at_most_a_limit_the_newest_first(self):
        now = time.time()
        for n in range(5):
            make_project(self.root / "work" / f"p{n}", session=f"{n:08d}-1111-4111-8111-111111111111", name=f"p{n}", updated_ms=(now - n * 60) * 1000)
        self.assertEqual([p["name"] for p in craft.find_projects(now, limit=2)], ["p0", "p1"])

    def test_a_look_is_kept_for_a_moment_and_forgotten_on_request(self):
        work = self.root / "work"
        make_project(work / "a", session=Q, name="a")
        self.assertEqual(len(craft.find_projects()), 1)
        make_project(work / "b", session=R, name="b")
        self.assertEqual(len(craft.find_projects()), 1, "kept")
        craft.forget()
        self.assertEqual(len(craft.find_projects()), 2)

    def test_a_folder_that_is_not_there_finds_nothing(self):
        self.assertEqual(craft.find_projects(), [])

    def test_a_link_to_a_folder_is_not_followed(self):
        work = self.root / "work"
        make_project(self.root / "outside", session=Q, name="outside")
        work.mkdir()
        os.symlink(self.root / "outside", work / "link")
        self.assertEqual(craft.find_projects(), [])


class AppLog(Tmp):
    def lines(self, text=LOG):
        folder = self.root / "p"
        folder.mkdir(exist_ok=True)
        (folder / "build-activity.log").write_text(text, encoding="utf-8")
        return craft.read_log(folder / "build-activity.log")

    def test_the_apps_lines_with_the_runs_date_and_only_those_the_transcript_lacks(self):
        got = self.lines()
        first = at(2026, 11, 26, 1, 41, 39)
        self.assertEqual({line["run"] for line in got[:7]}, {first}, "each line of the first run knows when it began")
        self.assertEqual([(line["at"] - first, line["k"], line["t"]) for line in got[:5]], [
            (0, "stage", "Getting the builder ready…"),
            (6, "stage", "Building the first version…"),
            (1159, "check", "The builder is checking its work…"),
            (1177, "check", "Checking its work (1 of 2): build…"),
            (1177, "check", "The builder checked its work: all 2 checks pass."),
        ])
        texts = [line["t"] for line in got]
        for left_out in ("Asking Claude Code…", "Updated its checklist", "Running ls", "Running make: it did not work"):
            self.assertFalse(any(left_out in text for text in texts), left_out)
        self.assertIn("The builder's turn ended (100 tokens in, 20 out)", texts)

    def test_a_line_repeated_in_the_same_second_is_one_line(self):
        ready = [line for line in self.lines() if line["t"].startswith("Ready")]
        self.assertEqual(len(ready), 1)
        self.assertEqual(ready[0]["k"], "check")

    def test_the_clock_going_back_over_midnight_is_the_next_day(self):
        got = self.lines()
        ask = next(line for line in got if line["k"] == "ask")
        preview = next(line for line in got if line["k"] == "preview")
        error = next(line for line in got if line["k"] == "error")
        self.assertEqual(ask["at"], at(2026, 11, 26, 23, 59, 59))
        self.assertEqual(ask["t"], "Waiting for your answer: Which colour should the buttons be?")
        self.assertEqual(preview["at"], at(2026, 11, 27, 0, 0, 5))
        self.assertIn("http://localhost:5173/", preview["t"])
        self.assertEqual(error["at"], at(2026, 11, 27, 0, 0, 9))
        self.assertEqual([line["at"] for line in got], sorted(line["at"] for line in got))

    def test_a_check_that_failed_is_a_fail_line_and_all_passing_is_a_check(self):
        got = self.lines("--- Craft Anything 0.6.1: a run started 2026-11-26 01:00:00 UTC ---\n"
                         "01:00:01 stage The builder checked its work: 1 of 2 checks fail: own-tests.\n"
                         "01:00:02 stage The builder checked its work: all 2 checks pass.\n"
                         "01:00:03 stage Checking the build…\n")
        self.assertEqual([line["k"] for line in got], ["fail", "check", "check"])

    def test_text_is_one_clipped_line_and_lines_before_any_header_have_no_day(self):
        got = self.lines("01:00:00 stage no header yet\n"
                         "--- Craft Anything 0.6.1: a run started 2026-11-26 01:00:00 UTC ---\n"
                         "01:00:01 stage " + "x" * 900 + "\n"
                         "not a line at all\n"
                         "01:00:02\n")
        self.assertEqual(len(got), 1)
        self.assertLessEqual(len(got[0]["t"]), craft.LINE_CHARS)
        self.assertTrue(got[0]["t"].endswith("…"))

    def test_a_missing_unreadable_or_linked_log_has_no_lines(self):
        self.assertEqual(craft.read_log(self.root / "nowhere" / "build-activity.log"), [])
        (self.root / "real.log").write_text(LOG, encoding="utf-8")
        os.symlink(self.root / "real.log", self.root / "linked.log")
        self.assertEqual(craft.read_log(self.root / "linked.log"), [])

    def test_a_long_log_is_read_from_its_newest_end(self):
        old = "--- Craft Anything 0.6.1: a run started 2026-11-01 01:00:00 UTC ---\n" + "01:00:01 stage an old line\n" * 100000
        new = "--- Craft Anything 0.6.1: a run started 2026-11-26 01:00:00 UTC ---\n01:00:01 stage the newest line\n"
        got = self.lines(old + new)
        self.assertEqual(got[-1]["t"], "the newest line")
        self.assertLessEqual(len(got), 1 + craft.MAX_LOG // len("01:00:01 stage an old line\n") + 2)

    def test_the_checks_of_the_project_are_lines_and_a_failed_one_carries_its_note(self):
        project = craft.read_project(make_project(self.root / "p", checks=[
            {"round": 1, "check": "build", "passed": True, "note": "fine", "at_ms": 1795658476506},
            {"round": 2, "check": "own-tests", "passed": False, "note": "2 of 9 failed", "at_ms": 1795659152612},
            {"round": 3, "check": "no time", "passed": True, "note": ""}]))
        self.assertEqual(craft.check_lines(project), [
            {"at": 1795658476.506, "k": "check", "t": "Round 1 · build · passed"},
            {"at": 1795659152.612, "k": "fail", "t": "Round 2 · own-tests · failed · 2 of 9 failed"}])

    def test_the_lines_of_a_project_are_the_log_and_the_checks_in_time_order_and_the_newest_are_kept(self):
        project = craft.read_project(make_project(self.root / "p", checks=[{"round": 1, "check": "build", "passed": True, "at_ms": int(at(2026, 11, 26, 2, 1, 16) * 1000)}]))
        got = craft.app_lines(project)
        self.assertEqual([line["at"] for line in got], sorted(line["at"] for line in got))
        self.assertIn("Round 1 · build · passed", [line["t"] for line in got])
        big = "--- Craft Anything 0.6.1: a run started 2026-11-26 01:00:00 UTC ---\n" + "".join(f"01:{n // 60:02d}:{n % 60:02d} stage line {n}\n" for n in range(500))
        project = craft.read_project(make_project(self.root / "q", log=big))
        got = craft.app_lines(project)
        self.assertEqual(len(got), craft.MAX_LINES)
        self.assertEqual(got[-1]["t"], "line 499")


class Placing(unittest.TestCase):
    def turns(self, *starts):
        return [{"source": "captain", "at": start, "kind": "message"} for start in starts]

    def line(self, at, text="x"):
        return {"at": at, "k": "stage", "t": text}

    def test_a_line_is_on_the_last_turn_that_began_no_later(self):
        turns = self.turns(100, 200, 300)
        placed = craft.attach_app_lines(turns, [self.line(99, "before"), self.line(150, "in one"), self.line(200, "at two"), self.line(250, "in two"), self.line(900, "after")])
        self.assertEqual(placed, 5)
        self.assertEqual([[line["t"] for line in turn.get("app", [])] for turn in turns], [["before", "in one"], ["at two", "in two"], ["after"]])

    def test_a_line_the_second_before_its_turn_is_that_turns(self):
        turns = self.turns(100, 200)
        craft.attach_app_lines(turns, [self.line(199.4, "just before")])
        self.assertEqual([[line["t"] for line in turn.get("app", [])] for turn in turns], [[], ["just before"]])

    def test_a_run_s_lines_are_its_first_turn_s_even_when_written_after_it_ended(self):
        turns = self.turns(100, 400)
        lines = [dict(self.line(96, "run starts"), run=96), dict(self.line(120, "mid"), run=96), dict(self.line(390, "its last check, after the turn ended"), run=96),
                 dict(self.line(396, "next run starts"), run=396), dict(self.line(450, "the next run's"), run=396)]
        craft.attach_app_lines(turns, lines)
        self.assertEqual([[line["t"] for line in turn.get("app", [])] for turn in turns],
                         [["run starts", "mid", "its last check, after the turn ended"], ["next run starts", "the next run's"]])
        self.assertTrue(all("run" not in line for turn in turns for line in turn["app"]), "the run is placement only: the page's lines are {at, k, t}")

    def test_a_run_no_turn_followed_is_placed_by_its_time_and_a_check_by_its_time_too(self):
        turns = self.turns(100, 1000)
        craft.attach_app_lines(turns, [dict(self.line(500, "a run that began a turn's length before the next one"), run=480), self.line(1100, "a check of craft.json")])
        self.assertEqual([[line["t"] for line in turn.get("app", [])] for turn in turns], [["a run that began a turn's length before the next one"], ["a check of craft.json"]])

    def test_dividers_and_turns_without_a_time_take_none_and_no_turns_places_none(self):
        turns = [{"source": "session", "at": 50}, {"source": "captain", "at": 100}, {"source": "captain", "at": None}, {"source": "session", "at": 200}]
        self.assertEqual(craft.attach_app_lines(turns, [self.line(10), self.line(500)]), 2)
        self.assertEqual([len(turn.get("app", [])) for turn in turns], [0, 2, 0, 0])
        self.assertEqual(craft.attach_app_lines([{"source": "session", "at": 1}], [self.line(5)]), 0)
        self.assertEqual(craft.attach_app_lines([], [self.line(5)]), 0)

    def test_placing_again_replaces_the_lines_and_clears_the_turns_that_get_none(self):
        turns = self.turns(100, 200)
        craft.attach_app_lines(turns, [self.line(150, "one"), self.line(250, "two")])
        craft.attach_app_lines(turns, [self.line(150, "one")])
        self.assertEqual([[line["t"] for line in turn.get("app", [])] for turn in turns], [["one"], []])
        self.assertNotIn("app", turns[1])
        craft.attach_app_lines(turns, [])
        self.assertTrue(all("app" not in turn for turn in turns))


class CraftBuild(test_cache.Case):
    """A conversation that is a Craft Anything build, in the lab's page build made both ways (build_prototype.build and build_cache.build)."""

    def setUp(self):
        super().setUp()
        craft.forget()
        self.addCleanup(craft.forget)
        self.project = self.lab.root / "craft" / "simple-gardenplan"
        make_project(self.project, session=Q, updated_ms=int((time.time()) * 1000), log=LOG)
        began = at(2026, 11, 26, 1, 41, 46)
        self.log = self.lab.projects / "craft" / f"{Q}.jsonl"
        write_log(self.log, [user("Build me a plant list app.", began, str(self.project)), say("Starting on it.", began + 5, str(self.project)),
                             user("Make the buttons bigger.", at(2026, 11, 26, 2, 5, 41), str(self.project)), say("Done.", at(2026, 11, 26, 2, 12, 39), str(self.project))],
                  at(2026, 11, 26, 2, 12, 40))
        self.sessions = [A, Q]

    def conversation(self, built, sid=Q):
        return next(c for c in built.live.conversations if c.id == sid)

    def payload_session(self, sid=Q):
        args = self.args(self.sessions)
        with builder.chains_frozen():
            return next(s for s in builder.build(args)["sessions"] if s["id"] == sid)

    def test_it_is_listed_under_its_own_home_named_by_its_project_with_the_apps_lines_on_its_turns(self):
        session = self.payload_session()
        self.assertEqual((session["home"], session["where"]), ("craft-anything", "simple-gardenplan"))
        first, second = (turn.get("app", []) for turn in session["exchanges"])
        self.assertEqual(first[0]["t"], "Getting the builder ready…", "the line the app writes just before the builder's first message")
        self.assertIn("The builder is checking its work…", [line["t"] for line in first])
        self.assertEqual(second[0]["t"], "Getting the builder ready…", "the second run's first line")
        self.assertEqual(second[-1]["k"], "error")

    def test_the_page_built_from_kept_conversations_is_the_page_built_from_nothing(self):
        built = self.same()
        conversation = self.conversation(built)
        self.assertEqual(conversation.entry["home"], "craft-anything")
        self.assertEqual(conversation.glance["title"], "Craft Anything · simple-gardenplan")
        self.assertEqual(conversation.glance["home"], "craft-anything")
        self.assertNotIn("title", self.conversation(built, A).glance, "a conversation a pane names carries no title")

    def test_a_line_the_app_writes_builds_that_conversation_again_and_no_other(self):
        self.same()
        with open(self.project / "build-activity.log", "a", encoding="utf-8") as handle:
            handle.write("00:00:30 stage Checking the build…\n")
        self.newer(self.project / "build-activity.log")
        self.same(derived=[Q])
        session = self.payload_session()
        self.assertEqual(session["exchanges"][-1]["app"][-1]["t"], "Checking the build…")

    def test_a_renamed_project_builds_the_conversation_again_under_its_new_name(self):
        self.same()
        make_project(self.project, session=Q, name="plant-list", updated_ms=int(time.time() * 1000), log=LOG)
        self.newer(self.project / "craft.json")
        built = self.same(derived=[Q])
        self.assertEqual(self.conversation(built).glance["title"], "Craft Anything · plant-list")

    def test_a_project_that_names_another_session_leaves_the_conversation_as_any_other(self):
        make_project(self.project, session=R, updated_ms=int(time.time() * 1000), log=LOG)
        session = self.payload_session()
        self.assertEqual(session["home"], "main")
        self.assertTrue(all("app" not in turn for turn in session["exchanges"]))

    def test_a_conversation_outside_a_project_is_as_before(self):
        session = self.payload_session(A)
        self.assertEqual(session["home"], "main")
        self.assertTrue(all("app" not in turn for turn in session["exchanges"]))

    def test_the_hosted_copy_does_not_read_a_project_folder(self):
        home = {"id": "main", "home": self.lab.main}
        chain = [self.log]
        loaded = {self.log: builder.parsed_log(self.log, None)}
        with builder.chains_frozen():
            plain = builder.thread_session(home, chain, loaded, None, typed=False, craft=False)
            named = builder.thread_session(home, chain, {self.log: builder.parsed_log(self.log, None)}, None, typed=False)
        self.assertEqual((plain["home"], plain["where"]), ("main", ""))
        self.assertTrue(all("app" not in turn for turn in plain["exchanges"]))
        self.assertEqual(named["home"], "craft-anything")

    def test_the_phones_skeleton_of_an_older_turn_holds_no_app_line(self):
        turn = {"source": "captain", "at": 1.0, "reply": "x", "steps": [], "app": [{"at": 1.0, "k": "stage", "t": "t"}], "folded": False}
        self.assertNotIn("app", builder.skeleton(turn))


class ListedLab(Tmp):
    """Two Craft Anything projects with a builder log each, and a reader whose list and out/ folder are in the temporary folder."""

    def setUp(self):
        super().setUp()
        self.projects = self.root / "claude" / "projects"
        for sid in (Q, R):
            log = self.projects / "-craft" / f"{sid}.jsonl"
            write_log(log, [user("hello", time.time() - 60, str(self.root / "work" / "p")), say("hi", time.time() - 50, str(self.root / "work" / "p"))])
        out = self.root / "out"
        out.mkdir()
        saved = (builder.PROJECTS, reader.OUT, reader.LIST, builder._LOG_INDEX.copy())
        builder.PROJECTS, reader.OUT, reader.LIST = self.projects, out, out / "sessions.txt"
        builder._LOG_INDEX.clear()
        self.addCleanup(lambda: (setattr(builder, "PROJECTS", saved[0]), setattr(reader, "OUT", saved[1]), setattr(reader, "LIST", saved[2]), builder._LOG_INDEX.clear()))
        now = int(time.time() * 1000)
        make_project(self.root / "work" / "p", session=Q, name="first", updated_ms=now)
        make_project(self.root / "work" / "q", session=R, name="second", updated_ms=now - 1000)


class Listing(ListedLab):
    """reader.py lists the Craft Anything sessions it finds, once, and not again after a person closed one."""

    def test_the_sessions_of_the_projects_found_are_listed_once_and_written(self):
        with mock.patch("sys.stdout"):
            ids = reader.list_craft([A])
        self.assertEqual(ids, [A, Q, R])
        self.assertEqual(builder.read_ids(reader.LIST), [A, Q, R], "written when the list grew")
        with mock.patch("sys.stdout"):
            self.assertEqual(reader.list_craft(ids), ids, "listed once")

    def test_a_session_a_person_closed_or_removed_is_not_listed_again(self):
        reader.mark_closed({R})
        with mock.patch("sys.stdout"):
            self.assertEqual(reader.list_craft([]), [Q])
        reader.forget_closed({R})
        craft.forget()
        with mock.patch("sys.stdout"):
            self.assertEqual(reader.list_craft([Q]), [Q, R], "added by name again, it is listed")

    def test_a_session_with_no_log_yet_waits_for_one(self):
        make_project(self.root / "work" / "new", session="99999999-9999-4999-8999-999999999999", name="not started", updated_ms=int(time.time() * 1000))
        with mock.patch("sys.stdout"):
            self.assertEqual(reader.list_craft([]), [Q, R])

    def test_nothing_is_listed_when_the_roots_are_off(self):
        with mock.patch.dict(os.environ, {craft.ROOTS_ENV: "off"}), mock.patch("sys.stdout"):
            self.assertEqual(reader.list_craft([A]), [A])
        self.assertFalse(reader.LIST.exists())

    def test_a_whole_rebuild_lists_them_and_a_quick_one_does_not(self):
        seen = []
        saved = reader.BUILDERS
        reader.BUILDERS = lambda page, sheet: seen.append(list(page)) or 0
        self.addCleanup(lambda: setattr(reader, "BUILDERS", saved))
        with mock.patch.object(reader, "drop_closed", lambda ids: ids), mock.patch.object(builder, "chains_frozen"), mock.patch("sys.stdout"):
            with mock.patch.object(builder, "session_chain", lambda path: [path]):
                reader.rebuild_frozen([], None, False, quick=True)
                self.assertEqual(reader.read_list(), [])
                reader.rebuild_frozen([], None, False)
        self.assertEqual(reader.read_list(), [Q, R])
        self.assertEqual(seen[-1].count("--session"), 2)


class Watching(ListedLab):
    """out/craft-watch.json names the files of the listed projects the server watches beside the logs."""

    def read(self):
        return json.loads((reader.OUT / reader.CRAFT_WATCH).read_text(encoding="utf-8"))

    def test_the_files_of_the_listed_projects_and_only_those(self):
        reader.write_craft_watch([A, Q])
        folder = self.root / "work" / "p"
        self.assertEqual(self.read(), {"version": 1, "files": [str(folder / "build-activity.log"), str(folder / "craft.json")]})
        reader.write_craft_watch([Q, R])
        self.assertEqual(len(self.read()["files"]), 4)

    def test_nothing_is_written_for_a_reader_that_never_listed_one_and_the_list_empties_when_they_go(self):
        reader.write_craft_watch([A])
        self.assertFalse((reader.OUT / reader.CRAFT_WATCH).exists())
        reader.write_craft_watch([Q])
        self.assertEqual(len(self.read()["files"]), 2)
        reader.write_craft_watch([A])
        self.assertEqual(self.read(), {"version": 1, "files": []}, "a list that was there says none now")

    def test_an_unchanged_list_is_not_written_again(self):
        reader.write_craft_watch([Q])
        path = reader.OUT / reader.CRAFT_WATCH
        os.utime(path, (1000, 1000))
        reader.write_craft_watch([Q])
        self.assertEqual(path.stat().st_mtime, 1000)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600, "the owner's alone, like everything in out/")

    def test_a_whole_rebuild_writes_it_before_the_builders_run(self):
        seen = []
        saved = reader.BUILDERS
        reader.BUILDERS = lambda page, sheet: seen.append((reader.OUT / reader.CRAFT_WATCH).exists()) or 0
        self.addCleanup(lambda: setattr(reader, "BUILDERS", saved))
        with mock.patch.object(reader, "drop_closed", lambda ids: ids), mock.patch.object(builder, "chains_frozen"), mock.patch("sys.stdout"):
            with mock.patch.object(builder, "session_chain", lambda path: [path]):
                reader.rebuild_frozen([], None, False)
        self.assertEqual(seen, [True])


class Names(unittest.TestCase):
    def test_the_page_serving_function_is_not_the_workers(self):
        """`serve` was shadowed by the worker's request loop for two weeks: every `add` and every plain run ended in a TypeError after its build."""
        self.assertEqual(list(inspect.signature(reader.serve).parameters), ["focus"])
        self.assertEqual(list(inspect.signature(reader.serve_requests).parameters), ["replay", "say"])

    def test_the_worker_reloads_when_the_module_changes(self):
        self.assertIn(Path(craft.__file__).resolve(), [path.resolve() for path in reader.SOURCES])


if __name__ == "__main__":
    unittest.main()
