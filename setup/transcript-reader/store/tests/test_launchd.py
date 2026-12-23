"""The LaunchAgents the store prints: right for the paths this machine has today, never run by the store, and an undo that moves files aside."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from base import StoreCase
from rstore import cli, config, db, launchd

STORE = Path(__file__).resolve().parent.parent


class Plan(unittest.TestCase):
    def setUp(self):
        self.store = Path(tempfile.mkdtemp(prefix="rstore-launchd-"))
        self.checkout = Path(tempfile.mkdtemp(prefix="rstore-checkout-"))
        (self.checkout / ".git").mkdir()

    def plan(self, **kwargs):
        return launchd.plan(self.store, checkout=self.checkout, **kwargs)

    def test_the_daemon_agent_starts_at_login_restarts_and_is_not_throttled_below_ten_seconds(self):
        text = next(t for path, t in self.plan()["files"].items() if path.name == "com.conn.reader-store.plist")
        self.assertIn("<key>RunAtLoad</key><true/>", text)
        self.assertIn("<key>KeepAlive</key><true/>", text)
        self.assertIn("<key>ThrottleInterval</key><integer>10</integer>", text)
        self.assertIn("<string>run</string>", text)
        self.assertIn(f"<key>WorkingDirectory</key><string>{self.checkout}</string>", text)
        self.assertIn(str(self.store / "logs" / "daemon.log"), text)

    def test_the_daemon_agent_waits_for_the_lock_instead_of_exiting_and_runs_as_a_standard_process(self):
        text = next(t for path, t in self.plan()["files"].items() if path.name == "com.conn.reader-store.plist")
        self.assertIn("<string>run</string>\n    <string>--wait</string>", text, "run --wait: no exit and restart every 10 s while another ingest holds the lock")
        self.assertIn("<key>ProcessType</key><string>Standard</string>", text, "Background throttles CPU and I/O: the hot-log lag p95 was 0.435 s under it, worst 1.97 s")
        self.assertIn("<key>Nice</key><integer>10</integer>", text)
        self.assertNotIn("Background", text)

    def test_the_nightly_agent_runs_at_half_past_three_and_is_not_kept_alive(self):
        text = next(t for path, t in self.plan()["files"].items() if path.name == "com.conn.reader-store-nightly.plist")
        self.assertIn("<key>Hour</key><integer>3</integer>", text)
        self.assertIn("<key>Minute</key><integer>30</integer>", text)
        self.assertNotIn("KeepAlive", text)
        self.assertIn("<string>nightly</string>", text)

    def test_the_path_names_folders_that_outlive_an_upgrade_and_holds_the_tools_the_daemon_starts(self):
        text = "\n".join(self.plan()["files"].values())
        path = next(line for line in text.splitlines() if "<key>PATH</key>" in line)
        self.assertNotIn("/Cellar/", path, "a versioned Homebrew folder is gone after the next upgrade")
        self.assertIn(str(Path.home() / ".local" / "bin"), path, "Herdr and tasks-axi live there, and an agent reads no shell start-up file")
        self.assertIn("/usr/bin", path)

    def test_tool_dirs_are_the_folders_the_path_names_and_not_what_they_resolve_to(self):
        folder = Path(tempfile.mkdtemp(prefix="rstore-bin-"))
        real = folder / "versioned" / "1.2.3" / "bin"
        real.mkdir(parents=True)
        (real / "node").write_text("#!/bin/sh\n", encoding="utf-8")
        (real / "node").chmod(0o755)
        (folder / "bin").mkdir()
        (folder / "bin" / "node").symlink_to(real / "node")
        with mock.patch.dict(os.environ, {"PATH": f"{folder / 'bin'}{os.pathsep}/usr/bin"}):
            dirs = launchd.tool_dirs().split(":")
        self.assertIn(str(folder / "bin"), dirs)
        self.assertNotIn(str(real), dirs)

    def test_the_interpreter_is_the_stable_name_when_it_is_the_one_running(self):
        folder = Path(tempfile.mkdtemp(prefix="rstore-py-"))
        (folder / "python3").symlink_to(sys.executable)
        with mock.patch.dict(os.environ, {"PATH": f"{folder}{os.pathsep}{os.environ['PATH']}"}):
            self.assertEqual(launchd.python_path(), str(folder / "python3"))
        other = folder / "other"
        other.mkdir()
        (other / "python3").write_text("#!/bin/sh\n", encoding="utf-8")
        (other / "python3").chmod(0o755)
        with mock.patch.dict(os.environ, {"PATH": f"{other}{os.pathsep}/usr/bin"}):
            self.assertEqual(launchd.python_path(), sys.executable, "a python3 on the PATH that is another interpreter is not this one")
        self.assertEqual(launchd.python_path("/x/python"), "/x/python")

    def test_what_runs_by_hand_is_stopped_first_and_the_lock_is_waited_for(self):
        before = self.plan()["before"]
        self.assertIn(str(self.store / "daemon-loop.pid"), before[0])
        self.assertIn(str(self.store / "ingest.lock"), before[1])
        self.assertTrue(before[2].startswith("until [ ! -s"), "launchd would start the agent while the old daemon still holds the lock, and retry every 10 s for ever")
        self.assertIn(str(self.store / "nightly-loop.pid"), before[3])
        order = [i for i, c in enumerate(before) if "daemon-loop.pid" in c], [i for i, c in enumerate(before) if "ingest.lock\")\"" in c]
        self.assertLess(order[0][0], order[1][0], "the loop first: otherwise it starts another daemon")

    def test_the_undo_moves_files_aside_and_goes_back_to_the_loops(self):
        data = self.plan()
        self.assertEqual(len([u for u in data["undo"] if u.startswith("launchctl bootout")]), 2)
        self.assertEqual(len([u for u in data["undo"] if u.startswith("mv ")]), 2)
        everything = "\n".join([*data["undo"], *data["back"], *data["before"], *data["commands"]])
        self.assertNotIn("rm ", everything.replace("rmdir", ""))
        self.assertIn("nightly", data["back"][-1])
        self.assertIn("nohup nice -n 10", data["back"][0], "no loop script here: the daemon is started by hand")
        (self.store / "daemon-loop.sh").write_text("#!/bin/bash\n", encoding="utf-8")
        self.assertIn(f'nohup bash "{self.store / "daemon-loop.sh"}"', self.plan()["back"][0])

    def test_the_checks_and_the_two_tests_that_decide_it_are_printed(self):
        data = self.plan()
        self.assertTrue(any("launchctl print" in c and "com.conn.reader-store " in c + " " for c in data["verify"]))
        self.assertTrue(any(" status" in c for c in data["verify"]))
        self.assertTrue(any("kern.boottime" in c for c in data["reboot_test"]))
        self.assertTrue(any("60 s" in c for c in data["reboot_test"]))
        self.assertTrue(any("kill -9" in c for c in data["kill_test"]))
        self.assertTrue(any(" gaps " in c for c in [*data["reboot_test"], *data["kill_test"]]))

    def test_a_linked_worktree_is_warned_about_and_a_primary_checkout_is_not(self):
        worktree = Path(tempfile.mkdtemp(prefix="rstore-wt-"))
        (worktree / ".git").write_text("gitdir: /elsewhere\n", encoding="utf-8")
        self.assertTrue(launchd.is_worktree(worktree))
        self.assertFalse(launchd.is_worktree(self.checkout))
        self.assertIn("WARNING: that checkout is a linked git worktree", launchd.describe(self.store, checkout=worktree))
        self.assertNotIn("WARNING", launchd.describe(self.store, checkout=self.checkout))

    def test_the_text_says_who_holds_the_lock_now(self):
        self.assertIn("no ingest daemon holds the lock", launchd.describe(self.store, checkout=self.checkout))
        (self.store / "ingest.lock").write_text("4242\n", encoding="utf-8")
        self.assertIn("the ingest daemon runs now as pid 4242", launchd.describe(self.store, checkout=self.checkout))


class Printing(StoreCase):
    def test_the_command_prints_the_whole_change_and_writes_nothing(self):
        self.conn.close()
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        done = subprocess.run([sys.executable, str(STORE / "reader_store.py"), "launchd"], capture_output=True, text=True, env=env)
        self.assertEqual(done.returncode, 0, done.stderr)
        for part in ("LIVE WRITE - nothing below has been run.", "1. Stop what runs now by hand", "2. Write these files:", "3. Then run:", "4. Check it", "5. The tests that decide it",
                     "To undo", "To go back to the hand-started loops", "launchctl bootout"):
            self.assertIn(part, done.stdout)
        self.assertFalse((self.home / "Library" / "LaunchAgents").exists())
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)


class Status(StoreCase):
    def run_status(self):
        self.conn.close()
        env = {**os.environ, "CONN_READER_STORE_DIR": str(self.root), "CONN_READER_STORE_HOME": str(self.home), "HOME": str(self.home)}
        done = subprocess.run([sys.executable, str(STORE / "reader_store.py"), "status"], capture_output=True, text=True, env=env)
        self.conn = db.connect(config.paths(self.root).db)
        self.addCleanup(self.conn.close)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)["heartbeat"]

    def test_status_shows_how_long_since_herdr_last_answered(self):
        now = time.time()
        detail = json.dumps({"identity_read_at": now - 125.0, "herdr_read_busy_s": 31.5})
        self.conn.execute("INSERT INTO ingest_heartbeat(id, at, pid, status, detail) VALUES (1, ?, 4242, 'ok', ?)", (now - 1, detail))
        beat = self.run_status()
        self.assertAlmostEqual(beat["identity_read_age_s"], 125.0, delta=15.0)
        self.assertEqual(beat["herdr_read_busy_s"], 31.5)
        self.assertEqual(beat["status"], "ok")

    def test_a_run_that_has_not_read_herdr_yet_says_none_and_an_old_heartbeat_row_has_no_detail_to_read(self):
        self.conn.execute("INSERT INTO ingest_heartbeat(id, at, pid, status, detail) VALUES (1, ?, 4242, 'ok', '{}')", (time.time(),))
        self.assertEqual((self.run_status()["identity_read_age_s"], self.run_status()["herdr_read_busy_s"]), (None, None))
        self.conn.execute("UPDATE ingest_heartbeat SET detail = 'not json'")
        self.assertIsNone(self.run_status()["identity_read_age_s"])

    def test_the_helper_reads_what_the_daemon_writes(self):
        self.assertEqual(cli.identity_read_of({"detail": json.dumps({"identity_read_at": 90.0})}, 100.0), {"identity_read_age_s": 10.0, "herdr_read_busy_s": None})
        self.assertEqual(cli.identity_read_of({"detail": None}, 100.0), {"identity_read_age_s": None, "herdr_read_busy_s": None})


if __name__ == "__main__":
    unittest.main()
