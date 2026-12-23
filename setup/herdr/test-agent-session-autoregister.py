"""Tests for unattended capture across all running named Herdr sessions."""

from __future__ import annotations

import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path



ROOT = Path(__file__).resolve().parent
SCRIPT = ROOT / "agent-session-registry.py"
CLAUDE_ID = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
CODEX_ID = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"


FAKE_HERDR = r'''#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
session = os.environ.get("HERDR_SESSION")
if len(args) >= 2 and args[0] == "--session":
    session = args[1]
    args = args[2:]

with open(os.environ["FAKE_HERDR_LOG"], "a", encoding="utf-8") as handle:
    handle.write(json.dumps({"session": session, "args": args}) + "\n")

if args == ["session", "list", "--json"]:
    print(json.dumps({"sessions": [
        {"name": "default", "default": True, "running": True, "socket_path": "/default.sock"},
        {"name": "alpha", "running": True, "socket_path": "/alpha.sock"},
        {"name": "beta", "running": True, "socket_path": "/beta.sock"},
        {"name": "stopped", "running": False, "socket_path": "/stopped.sock"},
    ]}))
    raise SystemExit(0)

if args == ["api", "snapshot"]:
    client = "claude" if session == "alpha" else "codex"
    pane_id = "w1:p1" if session == "alpha" else "w2:p1"
    print(json.dumps({"result": {"snapshot": {
        "panes": [{
            "pane_id": pane_id,
            "workspace_id": "w1" if session == "alpha" else "w2",
            "tab_id": "w1:t1" if session == "alpha" else "w2:t1",
            "cwd": os.environ["FAKE_CWD"],
            "foreground_cwd": os.environ["FAKE_CWD"],
            "agent": client,
            "agent_status": "working",
            "label": pane_id,
        }],
        "tabs": [],
        "workspaces": [],
    }}}))
    raise SystemExit(0)

if len(args) >= 3 and args[0] == "pane" and args[1] == "process-info":
    # No process, unless the test says the claude pane runs this one (a real process of the test, by pid).
    pid = os.environ.get("FAKE_CLAUDE_PID")
    processes = [{"pid": int(pid), "argv": ["claude"], "cmdline": "claude"}] if pid and session == "alpha" else []
    print(json.dumps({"result": {"process_info": {"foreground_processes": processes}}}))
    raise SystemExit(0)

if len(args) >= 3 and args[0] == "pane" and args[1] == "get":
    client = "claude" if session == "alpha" else "codex"
    session_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" if session == "alpha" else "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    source = "claude-hook" if client == "claude" else "herdr:codex"
    print(json.dumps({"result": {"pane": {"agent_session": {
        "source": source, "agent": client, "value": session_id,
    }}}}))
    raise SystemExit(0)

if args[:2] in (["pane", "send-text"], ["pane", "send-keys"]):
    raise SystemExit("pane input is forbidden in this test")

raise SystemExit("unexpected herdr call: " + " ".join(sys.argv[1:]))
'''


class AutoregisterAllTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.work = self.root / "work"
        self.work.mkdir()
        self.state = self.root / "state"
        self.state.mkdir(mode=0o700)
        self.state.chmod(0o700)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        herdr = self.bin / "herdr"
        herdr.write_text(FAKE_HERDR)
        herdr.chmod(herdr.stat().st_mode | stat.S_IXUSR)
        self.log = self.root / "herdr-calls.jsonl"

        claude_projects = self.home / ".claude-personal" / "projects" / "encoded"
        claude_projects.mkdir(parents=True)
        (claude_projects / f"{CLAUDE_ID}.jsonl").write_text('{"type":"summary"}\n')
        codex_home = self.home / ".codex"
        codex_home.mkdir()
        (codex_home / "session_index.jsonl").write_text(json.dumps({"id": CODEX_ID}) + "\n")

        self.manifest = self.state / "manifest.json"
        self.env = {
            "HOME": str(self.home),
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "FAKE_HERDR_LOG": str(self.log),
            "FAKE_CWD": str(self.work),
            "CONN_HERDR_AGENT_MANIFEST": str(self.manifest),
            "CONN_HERDR_AGENT_MISSING_JSON": str(self.state / "missing.json"),
            "CONN_HERDR_AGENT_STATUS_LOG": str(self.state / "status.jsonl"),
        }

    def run_registry(self, *args):
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            text=True,
            capture_output=True,
            env=self.env,
            cwd=self.work,
            timeout=60,
            check=False,
        )

    def test_autoregister_all_visits_each_running_named_session_without_status_input(self):
        result = self.run_registry("autoregister-all")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(self.manifest.read_text())
        self.assertEqual(
            {(item["herdr_session"], item["client"]) for item in data["panes"]},
            {("alpha", "claude"), ("beta", "codex")},
        )
        claude = next(item for item in data["panes"] if item["client"] == "claude")
        self.assertEqual(claude["config_dir"], str(self.home / ".claude-personal"))
        self.assertFalse((self.state / "missing.json").exists())
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertTrue(any(call["args"] == ["session", "list", "--json"] for call in calls))
        self.assertFalse(any(call["args"][:2] == ["pane", "send-text"] for call in calls))
        self.assertFalse(any(call["args"][:2] == ["pane", "send-keys"] for call in calls))

    # ---- the Firstmate home (FM_HOME) of a running Claude

    def claude_process(self, **environment):
        """A real running process with exactly this environment, standing for the pane's Claude: its pid record is written under the
        account's folder (as Claude writes it) and the fake Herdr lists it as the pane's foreground process. Python, not a system binary:
        the system hides the environment of the programs it protects, and the real Claude is not one."""
        ready = self.root / f"ready-{len(list(self.root.glob('ready-*')))}"
        process = subprocess.Popen(
            [sys.executable, "-c", f"import pathlib, time; pathlib.Path({str(ready)!r}).write_text('1'); time.sleep(300)"], env={"PATH": "/usr/bin:/bin", **environment}
        )
        self.addCleanup(lambda: (process.terminate(), process.wait()))
        waited = time.monotonic()
        while time.monotonic() - waited < 10 and not ready.exists():
            time.sleep(0.01)  # until its program is running: before that it shows the environment of the process that started it
        self.assertTrue(ready.exists(), "the stand-in Claude did not start")
        sessions = self.home / ".claude-personal" / "sessions"
        sessions.mkdir(exist_ok=True)
        (sessions / f"{process.pid}.json").write_text(json.dumps({"pid": process.pid, "sessionId": CLAUDE_ID, "cwd": str(self.work)}))
        self.env["FAKE_CLAUDE_PID"] = str(process.pid)
        return process.pid

    def claude_record(self):
        return next(item for item in json.loads(self.manifest.read_text())["panes"] if item["client"] == "claude")

    def test_autoregister_records_the_home_the_running_claude_was_started_with_and_resumes_with_it(self):
        self.claude_process(FM_HOME="/Users/someone/fm-homes/ex-lab")
        result = self.run_registry("autoregister-all")
        self.assertEqual(result.returncode, 0, result.stderr)
        claude = self.claude_record()
        personal = str(self.home / ".claude-personal")
        self.assertEqual(claude["fm_home"], "/Users/someone/fm-homes/ex-lab")
        self.assertEqual(claude["config_dir"], personal)
        self.assertEqual(claude["resume_command"], f"CLAUDE_CONFIG_DIR={personal} FM_HOME=/Users/someone/fm-homes/ex-lab claude --resume {CLAUDE_ID}")
        codex = next(item for item in json.loads(self.manifest.read_text())["panes"] if item["client"] == "codex")
        self.assertNotIn("fm_home", codex)
        self.assertEqual(codex["resume_command"], f"codex resume {CODEX_ID}")

    def test_autoregister_of_a_claude_without_fm_home_writes_the_record_it_always_did(self):
        for environment in ({}, {"FM_HOME": ""}, {"FM_HOME": "relative"}):
            if self.manifest.exists():
                self.manifest.unlink()
            self.claude_process(**environment)
            result = self.run_registry("autoregister-all")
            self.assertEqual(result.returncode, 0, result.stderr)
            claude = self.claude_record()
            self.assertNotIn("fm_home", claude, environment)
            self.assertEqual(claude["resume_command"], f"CLAUDE_CONFIG_DIR={self.home / '.claude-personal'} claude --resume {CLAUDE_ID}", environment)

    def test_autoregister_with_no_process_to_read_records_no_home(self):
        result = self.run_registry("autoregister-all")  # the fake Herdr lists no foreground process
        self.assertEqual(result.returncode, 0, result.stderr)
        claude = self.claude_record()
        self.assertNotIn("fm_home", claude)
        self.assertEqual(claude["resume_command"], f"CLAUDE_CONFIG_DIR={self.home / '.claude-personal'} claude --resume {CLAUDE_ID}")

    def old_registration(self, **fields):
        """The record an earlier registry wrote for the claude pane, before it recorded a home."""
        personal = str(self.home / ".claude-personal")
        record = {
            "herdr_session": "alpha", "workspace_id": "w1", "tab_id": "w1:t1", "pane_id": "w1:p1", "session_id": CLAUDE_ID, "client": "claude",
            "cwd": str(self.work.resolve()), "foreground_cwd": str(self.work.resolve()), "config_dir": personal, "status": "active",
            "restore_policy": "manual_confirm", "resume_command": f"CLAUDE_CONFIG_DIR={personal} claude --resume {CLAUDE_ID}",
            "updated_at": "2026-11-01T00:00:00+00:00", **fields,
        }
        self.manifest.write_text(json.dumps({"version": 1, "panes": [record]}))
        self.manifest.chmod(0o600)
        return record

    def test_a_registration_made_before_gets_the_running_claudes_home_added_on_the_next_pass(self):
        before = self.old_registration()
        self.claude_process(FM_HOME="/Users/someone/fm-homes/ex-lab")
        result = self.run_registry("autoregister-all")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("its Firstmate home added", result.stdout)
        claude = self.claude_record()
        self.assertEqual(claude["fm_home"], "/Users/someone/fm-homes/ex-lab")
        self.assertEqual(claude["resume_command"], f"CLAUDE_CONFIG_DIR={self.home / '.claude-personal'} FM_HOME=/Users/someone/fm-homes/ex-lab claude --resume {CLAUDE_ID}")
        self.assertEqual({k: v for k, v in claude.items() if k not in ("fm_home", "resume_command", "updated_at")},
                         {k: v for k, v in before.items() if k not in ("fm_home", "resume_command", "updated_at")}, "nothing else of the record changed")
        saved = self.manifest.read_text()
        again = self.run_registry("autoregister-all")
        self.assertNotIn("its Firstmate home added", again.stdout)
        self.assertEqual(self.claude_record(), claude, "a second pass changes nothing")
        self.assertEqual(saved.count("fm_home"), 1)

    def test_a_registration_whose_claude_has_no_home_is_left_exactly_as_it_was(self):
        before = self.old_registration()
        self.claude_process()
        self.assertEqual(self.run_registry("autoregister-all").returncode, 0)
        claude = self.claude_record()
        self.assertEqual({k: v for k, v in claude.items() if k != "updated_at"}, {k: v for k, v in before.items() if k != "updated_at"})
        self.assertNotIn("fm_home", claude)

    def test_a_resume_command_somebody_wrote_and_a_home_already_recorded_are_not_rewritten(self):
        by_hand = f"claude --resume {CLAUDE_ID} --model opus"
        self.old_registration(resume_command=by_hand)
        self.claude_process(FM_HOME="/Users/someone/fm-homes/ex-lab")
        self.assertEqual(self.run_registry("autoregister-all").returncode, 0)
        claude = self.claude_record()
        self.assertEqual(claude["resume_command"], by_hand)
        self.assertNotIn("fm_home", claude)
        # A record that has its home keeps it, whatever the process shows now: only a pass that registers anew changes a record.
        personal = str(self.home / ".claude-personal")
        recorded = f"CLAUDE_CONFIG_DIR={personal} FM_HOME=/Users/someone/fm-homes/older claude --resume {CLAUDE_ID}"
        self.old_registration(resume_command=recorded, fm_home="/Users/someone/fm-homes/older")
        self.assertEqual(self.run_registry("autoregister-all").returncode, 0)
        claude = self.claude_record()
        self.assertEqual((claude["fm_home"], claude["resume_command"]), ("/Users/someone/fm-homes/older", recorded))

    def test_launch_agent_prints_run_at_load_five_minute_plist(self):
        result = self.run_registry("launch-agent")
        self.assertEqual(result.returncode, 0, result.stderr)
        plist = plistlib.loads(result.stdout.encode())
        self.assertEqual(plist["Label"], "dev.local.conn.herdr-agent-autoregister")
        self.assertEqual(plist["ProgramArguments"][-1], "autoregister-all")
        self.assertTrue(plist["RunAtLoad"])
        self.assertEqual(plist["StartInterval"], 300)
        self.assertNotIn("/status", plist["ProgramArguments"])


if __name__ == "__main__":
    unittest.main()
