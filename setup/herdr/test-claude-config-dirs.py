"""Tests for claude_config_dirs.py: where Claude keeps a session, and the command that resumes it under the right account.

Every test runs against a scratch HOME, so no real ~/.claude* folder is read.
"""

from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

# Imported now, not inside a test that pretends to be macOS: a Debian or Ubuntu Python has no ctypes.macholib, which ctypes.util loads when it is first imported there.
import ctypes.util  # noqa: F401

import claude_config_dirs as DIRS


SESSION_A = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
SESSION_B = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
EARLY, LATE = 1_797_400_000 * 10**9, 1_797_410_000 * 10**9  # two modification times in nanoseconds, the second later


class ClaudeConfigDirsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name).resolve() / "home"
        self.home.mkdir()
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)

    def folder(self, name, *, sessions=(), pid_records=()):
        folder = self.home / name
        project = folder / "projects" / "encoded"
        project.mkdir(parents=True)
        for session_id in sessions:
            (project / f"{session_id}.jsonl").write_text('{"type":"summary"}\n')
        (folder / "sessions").mkdir()
        for pid, record in pid_records:
            (folder / "sessions" / f"{pid}.json").write_text(json.dumps(record))
        return folder

    def test_every_config_folder_is_found_by_the_one_rule_without_knowing_its_name(self):
        default = self.folder(".claude")
        personal = self.folder(".claude-personal")
        self.folder(".claude-org2")
        (self.home / ".claude.json").write_text("{}")  # a file, not a config folder
        (self.home / ".claude-mem").mkdir()  # another tool's folder: no projects/
        (self.home / "elsewhere" / "projects").mkdir(parents=True)  # not named .claude*, and nothing names it
        self.assertEqual(
            DIRS.claude_config_dirs(), [default, self.home / ".claude-org2", personal], "~/.claude first, then the others by name"
        )
        self.assertEqual(DIRS.claude_projects_dirs()[0], default / "projects")

    def test_the_process_own_folder_comes_first_and_the_folder_claude_config_dir_names_counts(self):
        default = self.folder(".claude")
        personal = self.folder(".claude-personal")
        outside = self.home.parent / "outside-config"
        (outside / "projects").mkdir(parents=True)
        with patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": str(personal)}):
            self.assertEqual(DIRS.own_config_dir(), personal)
            self.assertEqual(DIRS.claude_config_dirs(), [personal, default])
        with patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": str(outside)}):
            self.assertEqual(DIRS.claude_config_dirs(), [outside, default, personal])
        self.assertEqual(DIRS.claude_config_dirs(personal), [personal, default])

    def test_an_account_set_up_later_is_found_by_the_next_lookup(self):
        self.folder(".claude")
        self.assertEqual(len(DIRS.claude_config_dirs()), 1)
        late = self.folder(".claude-late")
        self.assertIn(late, DIRS.claude_config_dirs())

    def test_a_link_to_the_same_folder_is_not_a_second_folder(self):
        default = self.folder(".claude")
        (self.home / ".claude-alias").symlink_to(default)
        self.assertEqual(DIRS.claude_config_dirs(), [default])

    def test_the_default_folder_is_stored_as_nothing_and_another_one_as_its_path(self):
        default = self.folder(".claude")
        personal = self.folder(".claude-personal")
        (self.home / ".claude-alias").symlink_to(default)
        self.assertIsNone(DIRS.config_dir_field(default))
        self.assertIsNone(DIRS.config_dir_field(str(self.home / ".claude-alias")), "the default folder through a link is still the default")
        self.assertIsNone(DIRS.config_dir_field(None))
        self.assertIsNone(DIRS.config_dir_field(""))
        self.assertIsNone(DIRS.config_dir_field("relative/.claude-personal"), "a relative path says no folder")
        self.assertEqual(DIRS.config_dir_field(personal), str(personal))
        self.assertTrue(DIRS.is_default_config_dir(default))
        self.assertFalse(DIRS.is_default_config_dir(personal))

    def test_the_resume_command_names_a_second_account_folder_and_quotes_it(self):
        spaced = self.home / "my claude"
        self.assertEqual(DIRS.claude_resume_command(SESSION_A), f"claude --resume {SESSION_A}")
        self.assertEqual(DIRS.claude_resume_command(SESSION_A, self.home / ".claude"), f"claude --resume {SESSION_A}")
        self.assertEqual(
            DIRS.claude_resume_command(SESSION_A, self.home / ".claude-personal"),
            f"CLAUDE_CONFIG_DIR={self.home}/.claude-personal claude --resume {SESSION_A}",
        )
        self.assertEqual(
            DIRS.claude_resume_command(SESSION_A, spaced), f"CLAUDE_CONFIG_DIR='{spaced}' claude --resume {SESSION_A}"
        )

    def test_a_session_is_found_in_the_folder_that_holds_it_and_an_equal_copy_never_shadows_the_usual_one(self):
        default = self.folder(".claude", sessions=(SESSION_A,))
        personal = self.folder(".claude-personal", sessions=(SESSION_A, SESSION_B))
        for log in (default / "projects" / "encoded" / f"{SESSION_A}.jsonl", personal / "projects" / "encoded" / f"{SESSION_A}.jsonl"):
            os.utime(log, ns=(EARLY, EARLY))  # two equal copies written at the same time: the usual folder keeps the session
        self.assertEqual(DIRS.session_config_dirs(SESSION_A), [default, personal])
        self.assertEqual(DIRS.session_config_dir(SESSION_A), default)
        self.assertEqual(DIRS.session_config_dir(SESSION_A, prefer=personal), personal, "the folder a pid record sits in settles it")
        self.assertEqual(DIRS.session_config_dir(SESSION_B), personal)
        self.assertEqual(DIRS.session_config_dir(SESSION_B, prefer=default), personal, "a preferred folder without the session is ignored")
        self.assertTrue(DIRS.claude_session_exists(SESSION_B))
        self.assertIsNone(DIRS.session_config_dir("cccccccc-cccc-4ccc-8ccc-cccccccccccc"))
        for bad in ("", "../x", "short", None, 5):
            self.assertEqual(DIRS.session_config_dirs(bad), [], bad)
            self.assertFalse(DIRS.claude_session_exists(bad), bad)

    def test_a_pid_record_is_found_in_the_folder_the_process_runs_under_and_a_stale_one_is_dropped(self):
        start = "Thu Nov  5 07:09:29 2026"
        record = {"pid": 41, "sessionId": SESSION_A, "cwd": "/w", "procStart": start}
        stale = {"pid": 41, "sessionId": SESSION_B, "cwd": "/w", "procStart": "Mon Oct 12 01:02:03 2026"}
        personal = self.folder(".claude-personal", pid_records=((41, record),))
        self.folder(".claude", pid_records=((41, stale),))
        with patch.object(DIRS, "process_start_utc", return_value=start):
            self.assertEqual(DIRS.pid_session_records(41), [(personal, record)])
        with patch.object(DIRS, "process_start_utc", return_value=None):
            self.assertEqual(len(DIRS.pid_session_records(41)), 2, "with no live start to compare, a record is kept")
        with patch.object(DIRS, "process_start_utc", return_value=start):
            self.assertEqual(DIRS.pid_session_records(42), [])

    def test_a_pid_record_for_another_pid_or_that_is_not_json_is_ignored(self):
        self.folder(".claude", pid_records=((41, {"pid": 99, "sessionId": SESSION_A}),))
        folder = self.folder(".claude-personal")
        (folder / "sessions" / "41.json").write_text("not json")
        with patch.object(DIRS, "process_start_utc", return_value=None):
            self.assertEqual(DIRS.pid_session_records(41), [])

    def test_the_process_start_is_asked_for_in_utc(self):
        seen = {}

        def fake_run(command, **kwargs):
            seen["command"], seen["env"] = command, kwargs.get("env") or {}
            return SimpleNamespace(stdout="Thu Nov  5 07:09:29 2026\n")

        with patch.object(DIRS.sys, "platform", "darwin"), patch.object(DIRS.subprocess, "run", fake_run):
            self.assertEqual(DIRS.process_start_utc(41), "Thu Nov  5 07:09:29 2026")
        self.assertEqual(seen["command"][:3], ["ps", "-o", "lstart="])
        self.assertEqual(seen["env"].get("TZ"), "UTC")


CAN_READ_ENVIRONMENT = sys.platform == "darwin" or sys.platform.startswith("linux")


class CopyPickTests(unittest.TestCase):
    """One session in two config folders (an account switch): which copy is read. The rule is the reader store's, the page's and the
    server's; the last test checks it against the page's own function when the reader's code is in this checkout."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name).resolve() / "home"
        self.home.mkdir()
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)

    def log(self, folder_name, text, mtime, *, session=SESSION_A, key="encoded"):
        folder = self.home / folder_name
        project = folder / "projects" / key
        project.mkdir(parents=True, exist_ok=True)
        path = project / f"{session}.jsonl"
        path.write_text(text)
        os.utime(path, ns=(mtime, mtime))
        return path

    def test_the_longer_copy_wins_when_one_is_the_start_of_the_other_whatever_its_time(self):
        short = self.log(".claude", "one\ntwo\n", LATE)
        longer = self.log(".claude-personal", "one\ntwo\nthree\n", EARLY)
        self.assertEqual(DIRS.pick_copy([short, longer]), longer)
        self.assertEqual(DIRS.pick_copy([longer, short]), longer)
        self.assertEqual(DIRS.session_log(SESSION_A), longer)
        self.assertEqual(DIRS.session_config_dir(SESSION_A), longer.parents[2])

    def test_copies_that_went_apart_read_as_the_one_written_last(self):
        old = self.log(".claude", "same start\nold only\n", EARLY)
        new = self.log(".claude-personal", "same start\nnew only\n", LATE)
        self.assertEqual(DIRS.pick_copy([old, new]), new)
        self.assertEqual(DIRS.pick_copy([new, old]), new)
        self.assertEqual(DIRS.session_config_dir(SESSION_A), new.parents[2])

    def test_equal_copies_go_to_the_one_written_last_and_on_a_tie_to_the_first_folder(self):
        first = self.log(".claude", "same\n", EARLY)
        second = self.log(".claude-personal", "same\n", LATE)
        self.assertEqual(DIRS.pick_copy([first, second]), second)
        os.utime(second, ns=(EARLY, EARLY))
        self.assertEqual(DIRS.pick_copy([first, second]), first)
        self.assertEqual(DIRS.pick_copy([second, first]), second, "the order the caller gives is the folder order")

    def test_an_empty_copy_never_takes_a_session_from_one_that_holds_something(self):
        full = self.log(".claude", "one line\n", EARLY)
        empty = self.log(".claude-personal", "", LATE)
        self.assertEqual(DIRS.pick_copy([full, empty]), full)
        self.assertEqual(DIRS.pick_copy([empty, full]), full)

    def test_a_long_log_is_told_apart_by_its_head_and_tail_as_the_store_does(self):
        head = "h" * 5000 + "\n"
        body = "b" * 6000 + "\n"
        short = self.log(".claude", head + body, LATE)
        longer = self.log(".claude-personal", head + body + "tail line\n", EARLY)
        self.assertEqual(DIRS.pick_copy([short, longer]), longer, "a start of the other, whatever the times")
        changed = self.log(".claude-org", head + body.replace("b", "c", 1) + "x\n", EARLY - 1)
        # the change sits inside the middle the store does not compare, so it still reads as a start: this is the store's own test
        self.assertEqual(DIRS.pick_copy([short, changed]), changed)

    def test_a_link_or_a_folder_is_left_out_when_asked_and_one_copy_is_returned_as_it_is(self):
        real = self.log(".claude", "real\n", EARLY)
        other = self.home / ".claude-personal" / "projects" / "encoded"
        other.mkdir(parents=True)
        (other / f"{SESSION_A}.jsonl").symlink_to(real)
        self.assertEqual(len(DIRS.session_log_copies(SESSION_A)), 2)
        self.assertEqual(DIRS.session_log_copies(SESSION_A, regular_only=True), [real])
        self.assertEqual(DIRS.session_log(SESSION_A, regular_only=True), real)
        self.assertIsNone(DIRS.session_log("cccccccc-cccc-4ccc-8ccc-cccccccccccc"))
        for bad in ("", "../x", "short", None, 5):
            self.assertEqual(DIRS.session_log_copies(bad), [], bad)
            self.assertIsNone(DIRS.session_log(bad), bad)
        self.assertIsNone(DIRS.pick_copy([]))

    def test_the_folder_of_a_process_still_settles_where_a_session_is_resumed(self):
        old = self.log(".claude", "same start\nold only\n", EARLY)
        self.log(".claude-personal", "same start\nnew only\nmore\n", LATE)
        self.assertEqual(DIRS.session_config_dir(SESSION_A, prefer=old.parents[2]), old.parents[2])

    def test_the_rule_is_the_pages_rule(self):
        script = Path(__file__).resolve().parents[1] / "transcript-reader" / "prototype" / "build_prototype.py"
        if not script.is_file():
            self.skipTest("the reader's code is not in this checkout")
        import importlib.util

        spec = importlib.util.spec_from_file_location("build_prototype_for_copy_parity", script)
        builder = importlib.util.module_from_spec(spec)
        sys.modules[spec.name] = builder
        spec.loader.exec_module(builder)
        cases = [
            ("one\n", EARLY, "one\ntwo\n", LATE), ("one\ntwo\n", LATE, "one\n", EARLY), ("same\n", EARLY, "same\n", LATE),
            ("same\n", LATE, "same\n", EARLY), ("same\n", EARLY, "same\n", EARLY), ("a\nx\n", EARLY, "a\ny\n", LATE),
            ("a\nx\n", LATE, "a\ny\n", EARLY), ("", LATE, "one\n", EARLY), ("one\n", EARLY, "", LATE),
        ]
        for number, (first_text, first_time, second_text, second_time) in enumerate(cases):
            with self.subTest(case=number):
                key = f"case{number}"
                first = self.log(".claude", first_text, first_time, key=key)
                second = self.log(".claude-personal", second_text, second_time, key=key)
                self.assertEqual(DIRS.pick_copy([first, second]), builder.pick_copy([first, second]))


class LiveSessionTests(unittest.TestCase):
    """live_session_pid: the proof that a session runs under one account's folder (its running process wrote a pid record there)."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.folder = Path(self._tmp.name).resolve() / "config"
        (self.folder / "sessions").mkdir(parents=True)

    def record(self, name, content):
        (self.folder / "sessions" / name).write_text(content if isinstance(content, str) else json.dumps(content))

    def test_a_record_of_a_running_process_that_names_the_session_is_found_and_only_that(self):
        self.record(f"{os.getpid()}.json", {"pid": os.getpid(), "sessionId": SESSION_A, "cwd": "/made/up"})
        self.assertEqual(DIRS.live_session_pid(self.folder, SESSION_A), os.getpid())
        self.assertIsNone(DIRS.live_session_pid(self.folder, SESSION_B), "another session")

    def test_a_record_whose_start_marker_is_not_the_live_process_is_a_dead_claudes_and_counts_for_nothing(self):
        live = DIRS.process_start_utc(os.getpid())
        if live is None:
            self.skipTest("no process start time on this system")
        self.record("1.json", {"pid": os.getpid(), "sessionId": SESSION_A, "procStart": "Mon Jan  1 00:00:00 2001"})
        self.assertIsNone(DIRS.live_session_pid(self.folder, SESSION_A), "the pid now belongs to another process")
        self.record("1.json", {"pid": os.getpid(), "sessionId": SESSION_A, "procStart": live})
        self.assertEqual(DIRS.live_session_pid(self.folder, SESSION_A), os.getpid())

    def test_a_record_of_a_process_that_is_gone_counts_for_nothing(self):
        done = subprocess.run([sys.executable, "-c", "pass"])
        gone = subprocess.Popen([sys.executable, "-c", "pass"])
        gone.wait()
        self.record(f"{gone.pid}.json", {"pid": gone.pid, "sessionId": SESSION_A})
        self.assertEqual(done.returncode, 0)
        self.assertIsNone(DIRS.live_session_pid(self.folder, SESSION_A))

    def test_a_record_that_is_not_json_or_has_no_pid_or_a_bad_one_is_ignored_and_a_missing_folder_is_none(self):
        self.record("1.json", "{not json")
        self.record("2.json", {"sessionId": SESSION_A})
        self.record("3.json", {"pid": "12", "sessionId": SESSION_A})
        self.record("4.json", {"pid": -5, "sessionId": SESSION_A})
        self.record("5.json", "[1, 2]")
        self.record("notes.txt", {"pid": os.getpid(), "sessionId": SESSION_A})
        self.assertIsNone(DIRS.live_session_pid(self.folder, SESSION_A))
        self.assertIsNone(DIRS.live_session_pid(self.folder / "nowhere", SESSION_A))


class LoadScriptTests(unittest.TestCase):
    def test_a_script_with_a_hyphen_loads_once_as_a_module_and_runs_nothing(self):
        first = DIRS.load_script("claude-account-switch.py")
        self.assertIs(DIRS.load_script("claude-account-switch.py"), first)
        self.assertTrue(callable(first.run_switch) and callable(first.plan_switch))
        with self.assertRaises(ImportError):
            DIRS.load_script("no-such-script.py")


class FmHomeTests(unittest.TestCase):
    """The Firstmate home (FM_HOME) a Claude session was started with, read from its process and put in its resume command.
    The processes here are real children of the test, started with an environment of its own: the read is the system's, not a stand-in."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.home = Path(self._tmp.name).resolve() / "home"
        self.home.mkdir()
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)

    def child(self, **environment):
        """A running process that does nothing, with exactly this environment (and a PATH); returns its pid."""
        # Python, not a system binary: the system hides the environment of the programs it protects (the real Claude is not one).
        process = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(300)"], env={"PATH": "/usr/bin:/bin", **environment})
        self.addCleanup(lambda: (process.terminate(), process.wait()))
        # A process just started can still show the environment of the one that started it, until its program has been loaded.
        waited = time.monotonic()
        while time.monotonic() - waited < 10 and CAN_READ_ENVIRONMENT and b"PATH=/usr/bin:/bin" not in (DIRS._process_environ(process.pid) or []):
            time.sleep(0.01)
        return process.pid

    # ---- what is kept, and how it is quoted

    def test_a_home_is_kept_only_as_an_absolute_path_without_control_characters(self):
        self.assertEqual(DIRS.fm_home_field("/Users/someone/fm-homes/ex-lab"), "/Users/someone/fm-homes/ex-lab")
        self.assertEqual(DIRS.fm_home_field("/Users/some one/it's \"home\""), "/Users/some one/it's \"home\"")
        for value in (None, "", "relative/home", "~/fm-homes/ex-lab", "fm-homes", 5, ["/x"], "/x\ny", "/x\0y", "/x\x1b[0m", "/x\x7f", "/" + "a" * 5000):
            self.assertIsNone(DIRS.fm_home_field(value), repr(value)[:40])

    def test_the_resume_command_of_a_session_without_a_home_is_what_it_always_was(self):
        personal = self.home / ".claude-personal"
        for home in (None, "", "relative"):
            self.assertEqual(DIRS.claude_resume_command(SESSION_A, None, home), f"claude --resume {SESSION_A}", home)
            self.assertEqual(
                DIRS.claude_resume_command(SESSION_A, personal, home), f"CLAUDE_CONFIG_DIR={personal} claude --resume {SESSION_A}", home
            )
        self.assertEqual(DIRS.claude_resume_command(SESSION_A, personal), DIRS.claude_resume_command(SESSION_A, personal, None))

    def test_the_resume_command_sets_the_home_after_the_account_and_quotes_it(self):
        personal = self.home / ".claude-personal"
        self.assertEqual(
            DIRS.claude_resume_command(SESSION_A, personal, "/Users/someone/fm-homes/ex-lab"),
            f"CLAUDE_CONFIG_DIR={personal} FM_HOME=/Users/someone/fm-homes/ex-lab claude --resume {SESSION_A}",
        )
        self.assertEqual(
            DIRS.claude_resume_command(SESSION_A, self.home / ".claude", "/Users/someone/fm-homes/ex-lab"),
            f"FM_HOME=/Users/someone/fm-homes/ex-lab claude --resume {SESSION_A}",
            "the default account names no folder, and a home alone is still set",
        )
        self.assertEqual(
            DIRS.claude_resume_command(SESSION_A, None, "/Users/some one/fm-homes"), f"FM_HOME='/Users/some one/fm-homes' claude --resume {SESSION_A}"
        )

    def test_a_home_with_shell_characters_reaches_claude_as_one_value_and_runs_nothing(self):
        # The command is typed into a shell, so it is run in one, with a stand-in claude that prints the FM_HOME it was given.
        bin_dir = self.home / "bin"
        bin_dir.mkdir()
        (bin_dir / "claude").write_text('#!/bin/sh\nprintf "%s" "$FM_HOME"\n')
        (bin_dir / "claude").chmod(0o755)
        marker = self.home / "ran"
        values = [
            "/Users/some one/fm homes/lab",
            "/Users/it's/a \"lab\"",
            f"/x/$(touch {marker})",
            f"/x/`touch {marker}`",
            f"/x/a; touch {marker}",
            f"/x/a && touch {marker} #",
            "/x/$HOME/${PATH}/*",
            "/x/a|b>c<d",
            "/x/\\n and \\",
        ]
        for value in values:
            command = DIRS.claude_resume_command(SESSION_A, self.home / ".claude-personal", value)
            self.assertEqual(shlex.split(command)[:2], [f"CLAUDE_CONFIG_DIR={self.home}/.claude-personal", f"FM_HOME={value}"], value)
            done = subprocess.run(["sh", "-c", command], env={"PATH": f"{bin_dir}:/usr/bin:/bin"}, capture_output=True, text=True)
            self.assertEqual((done.returncode, done.stdout), (0, value), value)
            if shutil.which("zsh"):  # a machine with no zsh (a Linux node) is checked with sh alone
                done = subprocess.run(["zsh", "-f", "-c", command], env={"PATH": f"{bin_dir}:/usr/bin:/bin"}, capture_output=True, text=True)
                self.assertEqual((done.returncode, done.stdout), (0, value), value)
        self.assertFalse(marker.exists(), "no part of a home was run")

    # ---- reading one variable of a running process

    @unittest.skipUnless(CAN_READ_ENVIRONMENT, "reads a process's environment on macOS and Linux")
    def test_one_variable_of_a_running_process_is_read_and_nothing_else_is_returned(self):
        pid = self.child(FM_HOME="/Users/some one/fm-homes/ex-lab", FM_HOME_OTHER="/not/this", FM_EMPTY="", API_TOKEN="do-not-leak", LANG="C")
        self.assertEqual(DIRS.process_env_value(pid, "FM_HOME"), (True, "/Users/some one/fm-homes/ex-lab"), "FM_HOME_OTHER is another name")
        self.assertEqual(DIRS.process_env_value(pid, "FM_HOME_OTHER"), (True, "/not/this"))
        self.assertEqual(DIRS.process_env_value(pid, "FM_EMPTY"), (True, None), "set and empty is the same as not set")
        self.assertEqual(DIRS.process_env_value(pid, "FM_UNSET"), (True, None))
        self.assertEqual(DIRS.process_env_value(pid, "FM"), (True, None), "a name is whole, never a start")
        for answer in (DIRS.process_env_value(pid, "FM_HOME"), DIRS.process_env_value(pid, "FM_UNSET")):
            self.assertEqual(len(answer), 2)
            self.assertNotIn("do-not-leak", repr(answer))

    @unittest.skipUnless(CAN_READ_ENVIRONMENT, "reads a process's environment on macOS and Linux")
    def test_a_program_the_system_protects_shows_no_environment_and_is_unreadable_not_unset(self):
        process = subprocess.Popen(["sleep", "300"], env={"PATH": "/usr/bin:/bin", "FM_HOME": "/Users/someone/fm-homes/ex-lab"})
        self.addCleanup(lambda: (process.terminate(), process.wait()))
        time.sleep(0.3)
        readable, value = DIRS.process_env_value(process.pid, "FM_HOME")
        self.assertIn((readable, value), [(False, None), (True, "/Users/someone/fm-homes/ex-lab")], "never an answer of 'not set' for a process that has it")
        with patch.object(DIRS, "_read_process_environ", return_value=[]):
            self.assertEqual(DIRS.process_env_value(process.pid, "FM_HOME"), (False, None))

    def test_a_read_the_system_refuses_once_is_tried_again_and_three_refusals_make_a_process_unreadable(self):
        with patch.object(DIRS.time, "sleep") as slept:
            with patch.object(DIRS, "_read_process_environ", side_effect=[None, [], [b"FM_HOME=/a b"]]) as reads:
                self.assertEqual(DIRS.process_env_value(41, "FM_HOME"), (True, "/a b"))
                self.assertEqual(reads.call_count, 3)
            with patch.object(DIRS, "_read_process_environ", side_effect=[None, [b"A=1"]]) as reads:
                self.assertEqual(DIRS.process_env_value(41, "FM_HOME"), (True, None), "read, and not set")
                self.assertEqual(reads.call_count, 2, "a read that works is not repeated")
            with patch.object(DIRS, "_read_process_environ", return_value=None) as reads:
                self.assertEqual(DIRS.process_env_value(41, "FM_HOME"), (False, None))
                self.assertEqual(reads.call_count, DIRS.ENVIRONMENT_READS)
        self.assertEqual(slept.call_count, 2 + 1 + 2)

    @unittest.skipUnless(CAN_READ_ENVIRONMENT, "reads a process's environment on macOS and Linux")
    def test_a_process_that_is_gone_or_a_bad_ask_is_unreadable_not_unset(self):
        process = subprocess.Popen(["true"], env={"PATH": "/usr/bin:/bin"})
        process.wait()
        self.assertEqual(DIRS.process_env_value(process.pid, "FM_HOME"), (False, None))
        for pid, name in ((None, "FM_HOME"), (0, "FM_HOME"), (-3, "FM_HOME"), ("41", "FM_HOME"), (41, ""), (41, "A=B")):
            self.assertEqual(DIRS.process_env_value(pid, name), (False, None), (pid, name))
        with patch.object(DIRS, "_process_environ", return_value=None):
            self.assertEqual(DIRS.process_env_value(41, "FM_HOME"), (False, None))

    @unittest.skipUnless(CAN_READ_ENVIRONMENT, "reads a process's environment on macOS and Linux")
    def test_the_home_of_a_process_is_what_a_record_keeps_or_nothing(self):
        self.assertEqual(DIRS.process_fm_home(self.child(FM_HOME="/Users/someone/fm-homes/ex-lab")), (True, "/Users/someone/fm-homes/ex-lab"))
        self.assertEqual(DIRS.process_fm_home(self.child(PATH_ONLY="1")), (True, None), "a process that had none")
        self.assertEqual(DIRS.process_fm_home(self.child(FM_HOME="relative")), (True, None), "a value that is no absolute path")
        self.assertEqual(DIRS.process_fm_home(self.child(FM_HOME="/x\ny")), (True, None), "a value with a line break")
        self.assertEqual(DIRS.process_fm_home(None), (False, None))
        with patch.object(DIRS, "_process_environ", return_value=[b"A=1", b"FM_HOME=/from/stand-in"]):
            self.assertEqual(DIRS.process_fm_home(41), (True, "/from/stand-in"))

    def test_the_environment_is_read_from_the_systems_argument_block(self):
        # A stand-in for the block the system gives: argc, the executable's path, padding, argv, then the environment.
        import struct

        block = struct.pack("i", 2) + b"/bin/claude\0\0\0" + b"claude\0--resume\0" + b"FM_HOME=/a b\0LANG=C\0\0"
        with patch.object(DIRS.sys, "platform", "darwin"), patch("ctypes.CDLL") as libc:
            def fake_sysctl(mib, count, buffer, size, new, newlen):
                import ctypes
                if buffer is None:
                    size._obj.value = len(block)
                else:
                    ctypes.memmove(buffer, block, len(block))
                return 0
            libc.return_value.sysctl.side_effect = fake_sysctl
            self.assertEqual(DIRS._process_environ(41), [b"FM_HOME=/a b", b"LANG=C"], "argv is not taken for environment, nor the reverse")
            self.assertEqual(DIRS.process_env_value(41, "FM_HOME"), (True, "/a b"))
            self.assertEqual(DIRS.process_env_value(41, "claude"), (True, None))

    # ---- which process of a pane runs the session

    def test_the_claude_process_of_a_session_is_the_one_its_pid_record_or_its_command_line_names(self):
        folder = self.home / ".claude-personal"
        (folder / "projects").mkdir(parents=True)
        (folder / "sessions").mkdir()
        (folder / "sessions" / "41.json").write_text(json.dumps({"pid": 41, "sessionId": SESSION_A, "cwd": "/w"}))
        (folder / "sessions" / "43.json").write_text(json.dumps({"pid": 43, "sessionId": SESSION_B, "cwd": "/w"}))
        processes = [
            {"pid": 40, "argv": ["zsh"], "cmdline": "-zsh"},
            {"pid": 43, "argv": ["/opt/bin/claude"], "cmdline": "claude"},
            {"pid": 41, "argv": ["/opt/bin/claude"], "cmdline": "claude"},
            {"pid": 44, "name": "claude", "argv0": "claude", "cmdline": f"claude --resume {SESSION_B}"},
        ]
        with patch.object(DIRS, "process_start_utc", return_value=None):
            self.assertEqual(DIRS.claude_process_pid(processes, SESSION_A), 41, "the pid record names the session")
            self.assertEqual(DIRS.claude_process_pid(processes, SESSION_B), 43, "the first process that runs it")
            self.assertEqual(DIRS.claude_process_pid(processes[3:], SESSION_B), 44, "its command line resumes it")
            self.assertIsNone(DIRS.claude_process_pid(processes, "cccccccc-cccc-4ccc-8ccc-cccccccccccc"))
            self.assertIsNone(DIRS.claude_process_pid([{"pid": 41, "argv": ["vim"], "cmdline": "vim"}], SESSION_A), "not a claude")
            self.assertIsNone(DIRS.claude_process_pid([{"argv": ["claude"], "cmdline": "claude"}, "claude", None], SESSION_A), "no pid")
            self.assertIsNone(DIRS.claude_process_pid([{"pid": 45, "argv": ["claude"], "cmdline": f"claude --resume {SESSION_A}x"}], SESSION_A))

    def test_a_detection_is_a_plain_pair_that_also_says_which_process_it_came_from(self):
        found = DIRS.AgentSession("claude", SESSION_A, 41)
        client, session_id = found
        self.assertEqual((client, session_id, found.pid), ("claude", SESSION_A, 41))
        self.assertEqual(found, ("claude", SESSION_A))
        self.assertEqual(tuple(found), ("claude", SESSION_A))
        self.assertIsNone(DIRS.AgentSession("codex", SESSION_A).pid)
        self.assertIsNone(DIRS.AgentSession("claude", SESSION_A, "41").pid)


if __name__ == "__main__":
    unittest.main()
