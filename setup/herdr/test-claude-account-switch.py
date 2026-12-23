#!/usr/bin/env python3
"""Checks for claude-account-switch.py: switching a Claude session to another account by copying its log and its subagents folder.

Every test runs in a scratch HOME with made-up config folders, an account map and a few lines of plain text that look like a
session log. The real ~/.claude* folders are never read, and no file here is shaped like a login, token, key or settings file,
not even as a decoy. The script runs through its real command line (a subprocess with a clean environment) and in process
(for the audit-hook test that records every file it opens and every folder it lists). Run from this folder:
    python3 test-claude-account-switch.py
"""
import hashlib
import importlib.util
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import claude_config_dirs as DIRS  # noqa: E402
import transfer as TRANSFER  # noqa: E402

SCRIPT = HERE / "claude-account-switch.py"
SPEC = importlib.util.spec_from_file_location("claude_account_switch_for_tests", SCRIPT)
SWITCH = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SWITCH)

SID = "11111111-1111-4111-8111-111111111111"
OTHER_SID = "22222222-2222-4222-8222-222222222222"
KEY = "-odd--key-that-no-path-would-make"
CANARY = "CANARY-LINE-THAT-MUST-NEVER-BE-PRINTED"
LOG = f'{{"line":1,"text":"{CANARY}"}}\n{{"line":2,"text":"second made-up line"}}\n'
AGENT_A = '{"agent":"a","text":"made up"}\n'
AGENT_B = '{"agent":"b","text":"made up too"}\n'
NESTED = '{"agent":"c","text":"nested"}\n'

# Every open and every folder listing while a test records, plus the calls that would start a process or a connection.
RECORDING = [False]
EVENTS = []
WATCHED = ("open", "os.listdir", "os.scandir", "subprocess.Popen", "os.system", "os.exec", "os.posix_spawn", "os.spawn", "socket.connect", "socket.getaddrinfo")


def _hook(event, args):
    if RECORDING[0] and event in WATCHED:
        EVENTS.append((event, args))


sys.addaudithook(_hook)


def snapshot(root: Path) -> dict:
    """Everything under root: kind, mode, size, times and a content hash, so a test can say nothing changed."""
    found = {}
    for path in sorted(root.rglob("*")):
        info = path.lstat()
        digest = hashlib.sha256(path.read_bytes()).hexdigest() if stat.S_ISREG(info.st_mode) else None
        found[str(path.relative_to(root))] = (stat.S_IFMT(info.st_mode), stat.S_IMODE(info.st_mode), info.st_size, info.st_mtime_ns, digest)
    return found


class SwitchCase(unittest.TestCase):
    """A scratch HOME with four config folders: work (.claude), a second work one, and two personal ones."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.root = Path(self._tmp.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()
        environment = patch.dict(os.environ, {"HOME": str(self.home)})
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("CLAUDE_CONFIG_DIR", None)
        self.work = self.config(".claude")
        self.work2 = self.config(".claude-work-2")
        self.personal = self.config(".claude-personal")
        self.personal2 = self.config(".claude-personal-2")
        self.write_map({
            "work": {"config_dir": "~/.claude", "kind": "work"},
            "work-2": {"config_dir": "~/.claude-work-2", "kind": "work"},
            "personal": {"config_dir": "~/.claude-personal", "kind": "personal"},
            "personal-2": {"config_dir": "~/.claude-personal-2", "kind": "personal"},
        })

    # ---- fixtures ----

    def config(self, name):
        folder = self.home / name
        (folder / "projects").mkdir(parents=True)
        return folder

    def map_path(self):
        return self.home / ".config" / "conn" / "claude-accounts.json"

    def write_map(self, accounts, mode=0o600):
        path = self.map_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.exists() or path.is_symlink():
            path.unlink()
        path.write_text(json.dumps({"accounts": accounts}))
        path.chmod(mode)

    def make_session(self, folder, session_id=SID, key=KEY, log=LOG, agents=True, decoys=True):
        project = folder / "projects" / key
        project.mkdir(parents=True, exist_ok=True)
        (project / f"{session_id}.jsonl").write_text(log)
        if agents:
            side = project / session_id / "subagents"
            (side / "nested").mkdir(parents=True)
            (side / "agent-a.jsonl").write_text(AGENT_A)
            (side / "agent-b.jsonl").write_text(AGENT_B)
            (side / "nested" / "agent-c.jsonl").write_text(NESTED)
        if decoys:
            (project / session_id / "notes.txt").parent.mkdir(parents=True, exist_ok=True)
            (project / session_id / "notes.txt").write_text("a made-up note beside the subagents folder\n")
            (project / f"{OTHER_SID}.jsonl").write_text('{"other":"session"}\n')
            (folder / "todos").mkdir(exist_ok=True)
            (folder / "todos" / "list.txt").write_text("made-up\n")
            (folder / "history.txt").write_text("made-up\n")
        return project

    def run_main(self, *args):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            try:
                code = SWITCH.main(list(args))
            except SystemExit as stop:
                code = stop.code
        return code, out.getvalue(), err.getvalue()

    def run_cli(self, *args):
        # No bytecode: the Mac's own Python 3.9 writes its caches under HOME, which would show up as a folder the script never made.
        environment = {"HOME": str(self.home), "PATH": os.environ.get("PATH", "/usr/bin:/bin"), "PYTHONDONTWRITEBYTECODE": "1"}
        done = subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, env=environment, cwd=str(self.root), timeout=60)
        return done.returncode, done.stdout, done.stderr

    def target_project(self, folder=None):
        return (folder or self.personal) / "projects" / KEY

    def standard(self):
        """The session lives in personal-2 and is switched to personal."""
        self.make_session(self.personal2)
        return (SID, "--to", "personal")


class AccountMapTests(SwitchCase):
    def test_a_missing_map_is_refused_with_its_path_and_an_example(self):
        self.map_path().unlink()
        code, out, err = self.run_main("--list-accounts")
        self.assertEqual(code, 1)
        self.assertIn("~/.config/conn/claude-accounts.json", err)
        self.assertIn('"kind": "work"', err)

    def test_a_map_that_is_a_link_is_refused(self):
        real = self.root / "elsewhere.json"
        real.write_text(json.dumps({"accounts": {"work": {"config_dir": "~/.claude", "kind": "work"}}}))
        self.map_path().unlink()
        self.map_path().symlink_to(real)
        code, _out, err = self.run_main("--list-accounts")
        self.assertEqual(code, 1)
        self.assertIn("plain file", err)

    def test_a_map_other_users_can_write_is_refused(self):
        self.map_path().chmod(0o664)
        code, _out, err = self.run_main("--list-accounts")
        self.assertEqual(code, 1)
        self.assertIn("can be written by other users", err)

    def test_a_map_that_is_not_json_is_refused_without_quoting_it(self):
        self.map_path().write_text("this is not json at all\n")
        code, _out, err = self.run_main("--list-accounts")
        self.assertEqual(code, 1)
        self.assertIn("not valid JSON", err)
        self.assertNotIn("this is not json", err)

    def test_every_bad_entry_is_refused_with_the_account_named(self):
        cases = {
            "a bad kind": ({"x": {"config_dir": "~/.claude", "kind": "staff"}}, "needs \"kind\""),
            "a bad name": ({"Bad Name": {"config_dir": "~/.claude", "kind": "work"}}, "not allowed"),
            "a relative folder": ({"x": {"config_dir": "claude", "kind": "work"}}, "needs \"config_dir\""),
            "no folder": ({"x": {"kind": "work"}}, "needs \"config_dir\""),
            "two names for one folder": ({"a": {"config_dir": "~/.claude", "kind": "work"}, "b": {"config_dir": "~/.claude/", "kind": "work"}}, "name the same folder"),
            "no accounts": ({}, "at least one account"),
        }
        for label, (accounts, words) in cases.items():
            with self.subTest(label):
                self.write_map(accounts)
                code, _out, err = self.run_main("--list-accounts")
                self.assertEqual(code, 1)
                self.assertIn(words, err)

    def test_a_folder_that_is_not_a_config_folder_is_refused_when_it_is_used(self):
        self.make_session(self.personal2)
        (self.home / ".claude-empty").mkdir()
        self.write_map({
            "personal-2": {"config_dir": "~/.claude-personal-2", "kind": "personal"},
            "empty": {"config_dir": "~/.claude-empty", "kind": "personal"},
        })
        code, _out, err = self.run_main(SID, "--to", "empty")
        self.assertEqual(code, 1)
        self.assertIn("no projects folder", err)
        self.assertFalse((self.home / ".claude-empty" / "projects").exists(), "a typo in the map must not create a config folder")

    def test_a_folder_with_projects_that_the_lookup_does_not_know_is_refused_with_the_true_reason(self):
        self.make_session(self.personal2)
        (self.home / "accounts" / "other" / "projects").mkdir(parents=True)
        self.write_map({
            "personal-2": {"config_dir": "~/.claude-personal-2", "kind": "personal"},
            "other": {"config_dir": "~/accounts/other", "kind": "personal"},
        })
        code, _out, err = self.run_main(SID, "--to", "other")
        self.assertEqual(code, 1)
        self.assertIn("not one of the Claude config folders this tool looks in", err)
        self.assertIn("~/.claude-<name>", err)
        self.assertNotIn("no projects folder", err, "the folder has one, so the message must not say it lacks it")

    def test_the_list_shows_names_kinds_and_folders_and_in_json_only_names_and_kinds(self):
        code, out, _err = self.run_main("--list-accounts")
        self.assertEqual(code, 0)
        self.assertIn("personal-2", out)
        self.assertIn("~/.claude-personal-2", out)
        code, out, _err = self.run_main("--list-accounts", "--json")
        data = json.loads(out)
        self.assertEqual([item["name"] for item in data["accounts"]], ["work", "work-2", "personal", "personal-2"])
        self.assertEqual(set(data["accounts"][0]), {"name", "kind"}, "no folder leaves the script in the JSON list")

    def test_an_unreadable_map_is_an_error_object_in_json(self):
        self.map_path().unlink()
        code, out, _err = self.run_main("--list-accounts", "--json")
        self.assertEqual(code, 1)
        data = json.loads(out)
        self.assertEqual(data["accounts"], [])
        self.assertIn("no account map", data["error"])


class GuardTests(SwitchCase):
    def test_work_to_personal_is_refused_in_the_preview_and_with_execute_and_nothing_is_written(self):
        self.make_session(self.work)
        before = snapshot(self.home)
        for extra in ((), ("--execute",)):
            code, _out, err = self.run_main(SID, "--to", "personal", *extra)
            self.assertEqual(code, 1, extra)
            self.assertIn("work account", err)
            self.assertIn("cannot be overridden", err)
        self.assertEqual(snapshot(self.home), before)

    def test_work_to_personal_is_refused_in_json_too(self):
        self.make_session(self.work)
        code, out, _err = self.run_main(SID, "--to", "personal", "--json")
        data = json.loads(out)
        self.assertEqual((code, data["state"]), (1, "refused"))
        self.assertIsNone(data["resume_command"])

    def test_the_other_directions_are_allowed(self):
        cases = (
            ("33333333-3333-4333-8333-333333333333", self.work, "work-2", self.work2),
            ("44444444-4444-4444-8444-444444444444", self.personal2, "personal", self.personal),
            ("55555555-5555-4555-8555-555555555555", self.personal, "work", self.work),
        )
        for session, source, target_name, target_folder in cases:
            with self.subTest(target=target_name):
                self.make_session(source, session_id=session, decoys=False)
                code, out, err = self.run_main(session, "--to", target_name, "--execute")
                self.assertEqual(code, 0, err)
                self.assertTrue((target_folder / "projects" / KEY / f"{session}.jsonl").is_file())

    def test_an_account_missing_from_the_map_is_refused_with_the_line_to_add(self):
        self.make_session(self.personal2)
        code, _out, err = self.run_main(SID, "--to", "brand-new")
        self.assertEqual(code, 1)
        self.assertIn("'brand-new'", err)
        self.assertIn("~/.config/conn/claude-accounts.json", err)
        self.assertIn('"kind": "work or personal"', err)

    def test_a_session_in_a_folder_the_map_does_not_list_is_refused_with_the_line_to_add(self):
        old = self.config(".claude-old")
        self.make_session(old)
        code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertIn("not in the account map", err)
        self.assertIn('"old": {"config_dir": "~/.claude-old"', err)
        self.assertFalse((self.personal / "projects" / KEY).exists())

    def test_no_option_lifts_the_guard(self):
        self.make_session(self.work)
        before = snapshot(self.home)
        for flag in ("--force", "--yes", "--allow-work-to-personal", "--override", "--no-guard", "--accounts-file"):
            with self.subTest(flag=flag):
                code, _out, err = self.run_main(SID, "--to", "personal", flag)
                self.assertEqual(code, 2)
        options = {option for action in SWITCH.parser()._actions for option in action.option_strings}
        self.assertEqual(options, {"-h", "--help", "--to", "--from", "--fm-home", "--pane", "--herdr-session", "--execute", "--json", "--list-accounts"})
        self.assertNotRegex(SWITCH.parser().format_help().lower(), r"override|force|bypass")
        self.assertEqual(snapshot(self.home), before)

    def test_a_map_in_another_place_cannot_be_named(self):
        self.make_session(self.work)
        other = self.root / "other-map.json"
        other.write_text(json.dumps({"accounts": {"work": {"config_dir": "~/.claude", "kind": "work"}, "personal": {"config_dir": "~/.claude-personal", "kind": "work"}}}))
        with patch.dict(os.environ, {"CONN_CLAUDE_ACCOUNTS": str(other), "CLAUDE_ACCOUNTS_FILE": str(other)}):
            code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1, "the map under HOME still decides")
        self.assertIn("work account", err)


class LookupTests(SwitchCase):
    def test_the_session_is_found_in_the_one_folder_that_holds_it(self):
        code, out, _err = self.run_main(*self.standard())
        self.assertEqual(code, 0)
        self.assertIn("from account 'personal-2'", out)
        self.assertIn("to account   'personal'", out)

    def test_a_target_that_already_holds_a_copy_is_not_the_source(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, decoys=False)
        code, out, _err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 0)
        self.assertIn("from account 'personal-2'", out)

    def test_two_other_holders_need_from(self):
        self.make_session(self.personal2)
        self.make_session(self.work2, decoys=False)
        code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertIn("more than one other account", err)
        self.assertIn("--from", err)
        code, out, _err = self.run_main(SID, "--to", "personal", "--from", "work-2")
        self.assertEqual(code, 1, "work-2 is a work account, so the guard refuses it")
        code, out, err = self.run_main(SID, "--to", "personal", "--from", "personal-2")
        self.assertEqual(code, 0, err)

    def test_from_must_hold_the_session_and_differ_from_to(self):
        self.make_session(self.personal2)
        code, _out, err = self.run_main(SID, "--to", "personal", "--from", "work")
        self.assertEqual(code, 1)
        self.assertIn("no log under account 'work'", err)
        code, _out, err = self.run_main(SID, "--to", "personal-2", "--from", "personal-2")
        self.assertEqual(code, 1)
        self.assertIn("same account", err)

    def test_when_only_the_target_holds_it_there_is_no_other_copy_and_the_command_is_still_printed(self):
        self.make_session(self.personal, decoys=False)
        before = snapshot(self.home)
        code, out, _err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0)
        self.assertIn("no other copy", out)
        self.assertIn(f"claude --resume {SID}", out)
        self.assertEqual(snapshot(self.home), before)

    def test_a_session_no_folder_holds_is_refused(self):
        code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertIn("not in any Claude config folder", err)

    def test_a_bad_session_id_is_refused(self):
        for bad in ("not-an-id", "1234", "../../etc/passwd"):
            with self.subTest(bad=bad):
                code, _out, err = self.run_main(bad, "--to", "personal")
                self.assertEqual(code, 1)
                self.assertIn("36 characters", err)

    def test_two_logs_under_different_project_folders_are_refused(self):
        self.make_session(self.personal2)
        other = self.personal2 / "projects" / "-another-key"
        other.mkdir()
        (other / f"{SID}.jsonl").write_text(LOG)
        code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertIn("exactly one", err)

    def test_a_log_that_is_a_link_is_refused(self):
        project = self.personal2 / "projects" / KEY
        project.mkdir()
        real = self.root / "real.jsonl"
        real.write_text(LOG)
        (project / f"{SID}.jsonl").symlink_to(real)
        code, _out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertIn("not a plain file", err)
        self.assertFalse(self.target_project().exists())


class PlanTests(SwitchCase):
    def test_the_preview_lists_every_file_and_writes_nothing_at_all(self):
        args = self.standard()
        before = snapshot(self.home)
        code, out, _err = self.run_cli(*args)
        self.assertEqual(code, 0)
        self.assertIn("Preview only", out)
        for rel in (f"{SID}.jsonl", f"{SID}/subagents/agent-a.jsonl", f"{SID}/subagents/agent-b.jsonl", f"{SID}/subagents/nested/agent-c.jsonl"):
            self.assertRegex(out, rf"new\s+{rel.replace('/', '/')}  [0-9,]+ bytes")
        self.assertIn("4 of 4 files to copy", out)
        self.assertEqual(snapshot(self.home), before, "no file, no folder, no time changed")
        self.assertFalse(self.target_project().exists())

    def test_the_project_key_is_the_source_folder_name_and_not_computed_from_a_path(self):
        self.make_session(self.personal2)
        plan = SWITCH.plan_switch(SID, "personal")
        self.assertEqual(plan["key"], KEY)
        self.assertEqual(plan["files"][0]["target"], self.personal / "projects" / KEY / f"{SID}.jsonl")

    def test_only_the_log_and_the_subagents_are_planned(self):
        self.make_session(self.personal2)
        plan = SWITCH.plan_switch(SID, "personal")
        self.assertEqual(
            [item["rel"] for item in plan["files"]],
            [f"{SID}.jsonl", f"{SID}/subagents/agent-a.jsonl", f"{SID}/subagents/agent-b.jsonl", f"{SID}/subagents/nested/agent-c.jsonl"],
        )

    def test_a_session_with_no_subagents_is_just_the_log(self):
        self.make_session(self.personal2, agents=False)
        plan = SWITCH.plan_switch(SID, "personal")
        self.assertEqual([item["rel"] for item in plan["files"]], [f"{SID}.jsonl"])

    def test_the_compare_loop_works_across_chunks(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, decoys=False)
        with patch.object(SWITCH, "CHUNK", 5):
            plan = SWITCH.plan_switch(SID, "personal")
        self.assertEqual({item["action"] for item in plan["files"]}, {"same"})
        (self.target_project() / f"{SID}.jsonl").write_text(LOG[:-3] + "xyz")
        with patch.object(SWITCH, "CHUNK", 5):
            plan = SWITCH.plan_switch(SID, "personal")
        self.assertIn("differ", " ".join(plan["problems"]))


class ApplyTests(SwitchCase):
    def test_the_log_and_the_subagents_are_copied_byte_for_byte_and_nothing_else(self):
        args = self.standard()
        code, out, err = self.run_cli(*args, "--execute")
        self.assertEqual(code, 0, err)
        self.assertIn("Copied:", out)
        self.assertIn("Checked: every file", out)
        source, target = self.personal2 / "projects" / KEY, self.target_project()
        for rel in (f"{SID}.jsonl", f"{SID}/subagents/agent-a.jsonl", f"{SID}/subagents/agent-b.jsonl", f"{SID}/subagents/nested/agent-c.jsonl"):
            self.assertEqual((target / rel).read_bytes(), (source / rel).read_bytes(), rel)
        copied = sorted(str(path.relative_to(self.personal)) for path in self.personal.rglob("*"))
        self.assertEqual(
            copied,
            sorted([
                "projects", f"projects/{KEY}", f"projects/{KEY}/{SID}.jsonl", f"projects/{KEY}/{SID}",
                f"projects/{KEY}/{SID}/subagents", f"projects/{KEY}/{SID}/subagents/agent-a.jsonl",
                f"projects/{KEY}/{SID}/subagents/agent-b.jsonl", f"projects/{KEY}/{SID}/subagents/nested",
                f"projects/{KEY}/{SID}/subagents/nested/agent-c.jsonl",
            ]),
            "the note beside the subagents, the other session's log, the todos folder and the history file stay behind",
        )
        self.assertTrue((source / f"{SID}.jsonl").exists(), "the source is never touched")

    def test_copied_files_are_private_and_the_folders_made_are_too(self):
        self.run_cli(*self.standard(), "--execute")
        target = self.target_project()
        self.assertEqual(stat.S_IMODE((target / f"{SID}.jsonl").stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((target / SID / "subagents" / "nested").stat().st_mode), 0o700)

    def test_a_target_that_is_an_earlier_part_of_the_source_is_extended(self):
        self.make_session(self.personal2)
        project = self.make_session(self.personal, log=LOG.split("\n")[0] + "\n", agents=False, decoys=False)
        old = (self.personal2 / "projects" / KEY / f"{SID}.jsonl").stat().st_mtime - 100
        os.utime(project / f"{SID}.jsonl", (old, old))
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, err)
        self.assertIn("extend", out)
        self.assertEqual((project / f"{SID}.jsonl").read_text(), LOG)

    def test_a_target_that_holds_more_is_refused_and_nothing_is_written(self):
        self.make_session(self.personal2)
        project = self.make_session(self.personal, log=LOG + '{"line":3,"text":"continued in the target"}\n', agents=False, decoys=False)
        before = snapshot(self.home)
        code, _out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("already holds more", err.replace("\n", " ") + _out)
        self.assertEqual(snapshot(self.home), before)
        self.assertFalse((project / SID).exists(), "the subagents were not copied either")

    def test_a_target_that_differs_is_refused(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, log=LOG.replace("second", "other"), agents=False, decoys=False)
        before = snapshot(self.home)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("the two differ", out)
        self.assertEqual(snapshot(self.home), before)

    def test_an_earlier_part_written_after_the_source_is_refused_as_newer(self):
        self.make_session(self.personal2)
        project = self.make_session(self.personal, log=LOG.split("\n")[0] + "\n", agents=False, decoys=False)
        later = (self.personal2 / "projects" / KEY / f"{SID}.jsonl").stat().st_mtime + 1000
        os.utime(project / f"{SID}.jsonl", (later, later))
        before = snapshot(self.home)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("written after the source's last change", out)
        self.assertEqual(snapshot(self.home), before)

    def test_a_subagent_file_that_differs_stops_the_whole_switch(self):
        self.make_session(self.personal2)
        project = self.target_project()
        (project / SID / "subagents").mkdir(parents=True)
        (project / SID / "subagents" / "agent-a.jsonl").write_text("not the same\n")
        before = snapshot(self.home)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("agent-a.jsonl", out)
        self.assertEqual(snapshot(self.home), before, "the new log and the other subagent files were not written either")
        self.assertFalse((project / f"{SID}.jsonl").exists())

    def test_files_only_the_target_holds_are_left_alone_and_counted(self):
        self.make_session(self.personal2)
        extra = self.target_project() / SID / "subagents" / "agent-only-here.jsonl"
        extra.parent.mkdir(parents=True)
        extra.write_text("only in the target\n")
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, err)
        self.assertIn("1 files only the target holds", out)
        self.assertEqual(extra.read_text(), "only in the target\n")

    def test_a_link_in_the_source_subagents_is_refused(self):
        self.make_session(self.personal2)
        real = self.root / "outside.jsonl"
        real.write_text("outside\n")
        (self.personal2 / "projects" / KEY / SID / "subagents" / "agent-link.jsonl").symlink_to(real)
        code, _out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("not a plain file", err)
        self.assertFalse(self.target_project().exists())

    def test_a_folder_under_subagents_that_cannot_be_read_is_refused_and_never_called_checked(self):
        self.make_session(self.personal2)
        nested = self.personal2 / "projects" / KEY / SID / "subagents" / "nested"
        nested.chmod(0)
        try:
            code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        finally:
            nested.chmod(0o700)
        self.assertEqual(code, 1, out)
        self.assertIn("cannot be read", err)
        self.assertNotIn("Checked", out)
        self.assertFalse(self.target_project().exists(), "nothing was written")

    def test_a_folder_in_the_target_that_cannot_be_read_is_refused_too(self):
        self.make_session(self.personal2)
        hidden = self.target_project() / SID / "subagents" / "nested"
        hidden.mkdir(parents=True)
        hidden.chmod(0)
        try:
            code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        finally:
            hidden.chmod(0o700)
        self.assertEqual(code, 1, out)
        self.assertIn("cannot be read", out + err)
        self.assertFalse((self.target_project() / f"{SID}.jsonl").exists())

    def test_a_subagents_folder_that_is_a_link_is_refused(self):
        project = self.make_session(self.personal2, agents=False)
        outside = self.root / "outside-folder"
        outside.mkdir()
        (outside / "agent-x.jsonl").write_text("outside\n")
        (project / SID).mkdir(exist_ok=True)
        (project / SID / "subagents").symlink_to(outside)
        code, _out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("link", err)
        self.assertFalse(self.target_project().exists())

    def test_a_target_project_folder_that_leads_outside_is_refused(self):
        self.make_session(self.personal2)
        outside = self.root / "outside-project"
        outside.mkdir()
        (self.personal / "projects" / KEY).symlink_to(outside)
        code, _out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("leads outside", err)
        self.assertEqual(list(outside.iterdir()), [])

    def test_a_link_where_the_target_would_be_is_refused(self):
        self.make_session(self.personal2, agents=False)
        project = self.target_project()
        project.mkdir()
        real = self.root / "real-target.jsonl"
        real.write_text("x\n")
        (project / f"{SID}.jsonl").symlink_to(real)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("plain file", out)
        self.assertEqual(real.read_text(), "x\n")


class RefusalTextTests(SwitchCase):
    """A refused plan does not invite the owner to resume the copy it just refused, except the one case where the target's copy is the longer one."""

    def refused(self, *args):
        code, out, err = self.run_cli(*args)
        self.assertEqual(code, 1)
        return out + err

    def test_a_guard_refusal_prints_no_resume_command(self):
        self.make_session(self.work)
        text = self.refused(SID, "--to", "personal")
        self.assertNotIn("claude --resume", text)
        self.assertNotIn("Resume it", text)

    def test_a_differing_or_newer_target_prints_no_resume_command(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, log=LOG.replace("second", "other"), agents=False, decoys=False)
        text = self.refused(SID, "--to", "personal")
        self.assertIn("the two differ", text)
        self.assertNotIn("claude --resume", text)
        self.assertNotIn("Resume it", text)

    def test_a_target_that_holds_more_says_so_and_names_the_command_that_goes_on_with_it(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, log=LOG + '{"line":3}\n', agents=False, decoys=False)
        text = self.refused(SID, "--to", "personal")
        self.assertIn("already holds more", text)
        self.assertIn("holds the longer copy", text)
        self.assertIn(f"claude --resume {SID}", text)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--json")
        self.assertEqual(json.loads(out)["state"], "refused")
        self.assertIn(f"claude --resume {SID}", json.loads(out)["resume_command"])

    def test_a_json_refusal_of_any_other_kind_has_no_resume_command(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, log=LOG.replace("second", "other"), agents=False, decoys=False)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--json")
        self.assertIsNone(json.loads(out)["resume_command"])


def record(kind, **fields):
    """One line of a made-up session log."""
    return json.dumps({"type": kind, **fields}) + "\n"


SHARED = record("user", uuid="u-1", message={"content": CANARY}) + record("assistant", uuid="u-2", message={"content": "made-up answer"})
MOVED_ON = record("user", uuid="u-3", message={"content": "made-up next question"})
EXIT_LINE = record("cost-state", totalCostUSD=0.1)
BACKUP = r"\.before-switch-[0-9]{8}T[0-9]{12}Z"


class BookkeepingTests(SwitchCase):
    """Switching back to an account that holds an old copy. Claude writes records with no message uuid when it exits, after the copy was
    taken: a target whose own lines are only such records is backed up and replaced; one with a message of its own is still refused."""

    def copies(self, source, target):
        """The session in personal-2 (the source) and in personal (the target), the target's copy written after the source's."""
        origin = self.make_session(self.personal2, log=source, agents=False, decoys=False) / f"{SID}.jsonl"
        old = self.make_session(self.personal, log=target, agents=False, decoys=False) / f"{SID}.jsonl"
        later = origin.stat().st_mtime + 1000
        os.utime(old, (later, later))
        return origin, old

    def backups(self, name=f"{SID}.jsonl"):
        return sorted(self.target_project().rglob(f"{name}.before-switch-*"))

    def assert_replaced(self, source, target):
        origin, old = self.copies(source, target)
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, out + err)
        self.assertEqual(old.read_text(), source)
        self.assertEqual(origin.read_text(), source, "the source is never touched")
        [backup] = self.backups()
        self.assertEqual(backup.read_text(), target, "the backup holds what the target held")
        self.assertEqual(stat.S_IMODE(backup.stat().st_mode), 0o600)
        self.assertRegex(backup.name, rf"^{SID}\.jsonl{BACKUP}$")
        self.assertRegex(out, rf"replace\s+{SID}\.jsonl")
        self.assertIn(backup.name, out)
        self.assertIn("Checked: every file", out)
        self.assertNotIn(CANARY, out + err)
        self.assertEqual(sorted(path.name for path in old.parent.iterdir()), sorted([old.name, backup.name]), "no temporary file is left behind")

    def test_one_extra_exit_line_in_the_old_copy_is_backed_up_and_replaced(self):
        self.assert_replaced(SHARED + MOVED_ON, SHARED + EXIT_LINE)

    def test_any_record_with_no_message_uuid_counts_not_only_the_cost_state_line(self):
        tail = (
            EXIT_LINE + record("last-prompt", lastPrompt="made-up") + record("file-history-snapshot", messageId="u-2", snapshot={})
            + record("summary", leafUuid="u-2", summary="made-up") + record("queue-operation", operation="enqueue", content="made-up")
        )
        self.assert_replaced(SHARED + MOVED_ON, SHARED + tail)

    def test_a_target_that_is_longer_only_by_bookkeeping_is_replaced_too(self):
        self.assert_replaced(SHARED, SHARED + EXIT_LINE + record("last-prompt", lastPrompt="made-up"))

    def test_a_message_the_source_lacks_is_refused_and_nothing_is_written(self):
        extra = record("assistant", uuid="u-9", message={"content": "only in the target"})
        cases = {
            "a message where the source went on": (SHARED + MOVED_ON, SHARED + extra, "the two differ"),
            "a message between bookkeeping lines": (SHARED + MOVED_ON, SHARED + EXIT_LINE + extra + EXIT_LINE, "the two differ"),
            "a message past the end of the source": (SHARED, SHARED + EXIT_LINE + extra, "already holds more"),
        }
        for label, (source, target, words) in cases.items():
            with self.subTest(label):
                self.copies(source, target)
                before = snapshot(self.home)
                code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
                self.assertEqual(code, 1)
                self.assertIn(words, out + err)
                self.assertEqual(snapshot(self.home), before)

    def with_a_subagent_that_went_on_in_the_target(self, source, target):
        """`copies`, plus one subagent log that holds a message more in the target. A target of None has no session log."""
        mine = record("assistant", uuid="s-1", message={"content": "made-up subagent work"})
        for folder, log, side in ((self.personal2, source, mine), (self.personal, target, mine + record("assistant", uuid="s-2"))):
            project = folder / "projects" / KEY
            (project / SID / "subagents").mkdir(parents=True, exist_ok=True)
            (project / SID / "subagents" / "agent-a.jsonl").write_text(side)
            (project / f"{SID}.jsonl").unlink(missing_ok=True)
            if log is not None:
                (project / f"{SID}.jsonl").write_text(log)
        if target is not None:  # written before the source's, so an earlier part is not refused for its time
            earlier = (self.personal2 / "projects" / KEY / f"{SID}.jsonl").stat().st_mtime - 1000
            os.utime(self.target_project() / f"{SID}.jsonl", (earlier, earlier))

    def test_a_longer_subagent_log_does_not_offer_a_target_whose_session_log_lacks_lines(self):
        cases = {"an exit line of its own": SHARED + EXIT_LINE, "only an earlier part": SHARED, "no session log": None}
        for label, old in cases.items():
            with self.subTest(label):
                self.with_a_subagent_that_went_on_in_the_target(SHARED + MOVED_ON, old)
                before = snapshot(self.home)
                code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
                self.assertEqual(code, 1)
                self.assertIn("already holds more", out)
                for words in ("longer copy", "claude --resume", "switch from 'personal'"):
                    self.assertNotIn(words, out + err)
                self.assertIn("neither account holds the whole session", out)
                data = json.loads(self.run_cli(SID, "--to", "personal", "--json")[1])
                self.assertEqual((data["state"], data["resume_command"], data["next_step_after_resume"], data["kit"]), ("refused", None, None, None))
                self.assertEqual(snapshot(self.home), before)

    def test_a_target_that_is_behind_on_another_subagent_log_is_not_offered(self):
        cases = {"an exit line of its own": SHARED + EXIT_LINE, "only an earlier part": SHARED}
        for label, old in cases.items():
            with self.subTest(label):
                self.with_a_subagent_that_went_on_in_the_target(SHARED, SHARED)
                logs = [folder / "projects" / KEY / SID / "subagents" / "agent-b.jsonl" for folder in (self.personal2, self.personal)]
                for log, text in zip(logs, (SHARED + MOVED_ON, old)):
                    log.write_text(text)
                earlier = logs[0].stat().st_mtime - 1000
                os.utime(logs[1], (earlier, earlier))
                code, out, err = self.run_cli(SID, "--to", "personal")
                self.assertEqual(code, 1)
                for words in ("longer copy", "claude --resume", "switch from 'personal'"):
                    self.assertNotIn(words, out + err)
                self.assertIn("neither account holds the whole session", out)

    def test_a_longer_subagent_log_offers_a_target_whose_session_log_lacks_nothing(self):
        cases = {"the same log": SHARED, "the log with an exit line of its own": SHARED + EXIT_LINE, "a log that went on": SHARED + MOVED_ON}
        for label, newer in cases.items():
            with self.subTest(label):
                self.with_a_subagent_that_went_on_in_the_target(SHARED, newer)
                os.utime(self.target_project() / f"{SID}.jsonl")
                code, out, _err = self.run_cli(SID, "--to", "personal")
                self.assertEqual(code, 1)
                self.assertIn("holds the longer copy", out)
                self.assertIn(f"claude --resume {SID}", out)

    def test_a_line_that_is_not_proven_bookkeeping_is_refused(self):
        deep = '{"type":"mode","value":' + "[" * 1_000_000 + "]" * 1_000_000 + "}\n"  # Python 3.15 still reads 100,000 levels
        cases = {
            "a user line with no uuid": record("user", message={"content": "made-up"}),
            "an assistant line with no uuid": record("assistant"),
            "a system line with no uuid": record("system"),
            "an attachment with no uuid": record("attachment"),
            "a record of another type that has a uuid": record("progress", uuid="u-9"),
            "a record with an empty uuid": record("mode", uuid=None),
            "a line with no type": '{"line":3}\n',
            "a type that is not text": '{"type":3}\n',
            "a line that is not JSON": "made-up words\n",
            "a line that is a list": "[1]\n",
            "an empty line": "\n",
            "a cut line": '{"type":"cost-st',
            "a line nested too deeply to read": deep,
        }
        for label, line in cases.items():
            with self.subTest(label):
                _origin, old = self.copies(SHARED + MOVED_ON, SHARED + EXIT_LINE + line)
                code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
                self.assertEqual(code, 1, err[-500:])
                self.assertIn("the two differ", out)
                self.assertEqual(old.read_text(), SHARED + EXIT_LINE + line)
                self.assertEqual(self.backups(), [])

    def test_the_preview_and_json_say_replace_and_write_nothing(self):
        self.copies(SHARED + MOVED_ON, SHARED + EXIT_LINE)
        before = snapshot(self.home)
        code, out, _err = self.run_cli(SID, "--to", "personal")
        self.assertEqual(code, 0, out)
        self.assertIn("Preview only", out)
        self.assertRegex(out, rf"replace\s+{SID}\.jsonl")
        self.assertIn("backup", out)
        code, out, _err = self.run_cli(SID, "--to", "personal", "--json")
        data = json.loads(out)
        self.assertEqual((code, data["state"], data["replace"], data["files"], data["problems"]), (0, "ready", 1, 1, []))
        self.assertEqual(data["bytes"], len((SHARED + MOVED_ON).encode()))
        self.assertEqual(snapshot(self.home), before)

    def test_a_second_run_is_up_to_date_and_makes_no_second_backup(self):
        self.copies(SHARED + MOVED_ON, SHARED + EXIT_LINE)
        self.assertEqual(self.run_cli(SID, "--to", "personal", "--execute")[0], 0)
        before = snapshot(self.home)
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, err)
        self.assertIn("already up to date", out)
        self.assertEqual(snapshot(self.home), before)

    def test_a_subagent_log_follows_the_same_rule_and_its_backup_is_never_carried_on(self):
        for folder, text in ((self.personal2, SHARED + MOVED_ON), (self.personal, SHARED + EXIT_LINE)):
            project = self.make_session(folder, log=text, agents=False, decoys=False)
            (project / SID / "subagents").mkdir(parents=True)
            (project / SID / "subagents" / "agent-a.jsonl").write_text(text)
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, out + err)
        [backup] = self.backups("agent-a.jsonl")
        self.assertEqual(backup.read_text(), SHARED + EXIT_LINE)
        self.assertEqual((self.target_project() / SID / "subagents" / "agent-a.jsonl").read_text(), SHARED + MOVED_ON)
        code, out, _err = self.run_cli(SID, "--to", "personal")
        self.assertNotIn("only the target holds", out, "the backup is not counted as a file of the session")
        code, out, err = self.run_cli(SID, "--to", "work", "--from", "personal", "--execute")
        self.assertEqual(code, 0, out + err)
        self.assertEqual(sorted(path.name for path in (self.work / "projects" / KEY / SID / "subagents").iterdir()), ["agent-a.jsonl"])

    def test_only_a_session_log_or_a_subagent_log_follows_the_rule(self):
        """Any other file under `subagents` may hold content in records with no uuid, so a difference there stays a refusal."""
        for name in ("agent-a.meta.json", "workflows/run-1/journal.jsonl"):
            with self.subTest(name):
                for folder, text in ((self.personal2, record("made-up", n=1)), (self.personal, record("made-up", n=2))):
                    project = self.make_session(folder, log=SHARED, agents=False, decoys=False)
                    side = project / SID / "subagents" / name
                    side.parent.mkdir(parents=True, exist_ok=True)
                    side.write_text(text)
                before = snapshot(self.home)
                code, out, _err = self.run_cli(SID, "--to", "personal", "--execute")
                self.assertEqual(code, 1)
                self.assertIn(f"{name}: the target's copy", out)
                self.assertEqual(snapshot(self.home), before)

    def test_a_target_that_gains_a_message_after_the_plan_is_not_replaced(self):
        _origin, old = self.copies(SHARED + MOVED_ON, SHARED + EXIT_LINE)
        late = record("user", uuid="u-9", message={"content": "written while the copy ran"})
        real = TRANSFER.copy_streaming

        def grow_before_the_replace(source, destination, expect=None, guard=None):
            if destination == old:
                with open(old, "a") as handle:
                    handle.write(late)
            return real(source, destination, expect, guard)

        with patch.object(TRANSFER, "copy_streaming", grow_before_the_replace):
            code, _out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("changed in the target", err)
        self.assertEqual(old.read_text(), SHARED + EXIT_LINE + late)

    def test_a_backup_that_cannot_be_written_replaces_nothing(self):
        _origin, old = self.copies(SHARED + MOVED_ON, SHARED + EXIT_LINE)
        real = TRANSFER.copy_streaming

        def no_room_for_the_backup(source, destination, expect=None, guard=None):
            if ".before-switch-" in destination.name:
                raise OSError("no space left")
            return real(source, destination, expect, guard)

        with patch.object(TRANSFER, "copy_streaming", no_room_for_the_backup):
            code, _out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("no space left", err)
        self.assertEqual(old.read_text(), SHARED + EXIT_LINE)


class RerunTests(SwitchCase):
    def test_a_second_run_says_up_to_date_changes_nothing_and_still_prints_the_command(self):
        args = self.standard()
        self.assertEqual(self.run_cli(*args, "--execute")[0], 0)
        before = snapshot(self.home)
        code, out, err = self.run_cli(*args, "--execute")
        self.assertEqual(code, 0, err)
        self.assertIn("already up to date", out)
        self.assertIn(f"claude --resume {SID}", out)
        self.assertEqual(snapshot(self.home), before, "contents, modes and times are all as they were")
        code, out, _err = self.run_cli(*args)
        self.assertIn("already up to date", out)

    def test_a_cut_run_is_finished_by_running_again_and_leaves_no_temporary_file(self):
        self.make_session(self.personal2)
        real = TRANSFER.copy_streaming

        def cut_on_the_log(source, destination, expect=None, guard=None):
            if destination.name == f"{SID}.jsonl":
                raise OSError("the disk went away")
            return real(source, destination, expect, guard)

        with patch.object(TRANSFER, "copy_streaming", cut_on_the_log):
            code, _out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("the disk went away", err)
        project = self.target_project()
        self.assertTrue((project / SID / "subagents" / "agent-a.jsonl").is_file(), "the subagents went first")
        self.assertFalse((project / f"{SID}.jsonl").exists(), "the log is last, so a cut run never leaves a log without its side files")
        (project / f".{SID}.jsonl.transfer-part").write_text("half a file\n")
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, err)
        self.assertEqual((project / f"{SID}.jsonl").read_text(), LOG)
        self.assertFalse((project / f".{SID}.jsonl.transfer-part").exists())

    def test_a_source_that_grows_during_the_copy_is_reported_and_the_next_run_finishes_it(self):
        self.make_session(self.personal2)
        source_log = self.personal2 / "projects" / KEY / f"{SID}.jsonl"
        real = TRANSFER.copy_streaming

        def grow_after_the_log(source, destination, expect=None, guard=None):
            result = real(source, destination, expect, guard)
            if destination.name == f"{SID}.jsonl":
                with open(source_log, "a") as handle:
                    handle.write('{"line":3,"text":"written while the copy ran"}\n')
            return result

        with patch.object(TRANSFER, "copy_streaming", grow_after_the_log):
            code, out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("The copy is not complete", err)
        self.assertEqual(SWITCH.compare_files(source_log, self.target_project() / f"{SID}.jsonl"), "behind", "what was copied is a true start of the source")
        code, out, err = self.run_cli(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0, err)
        self.assertEqual((self.target_project() / f"{SID}.jsonl").read_bytes(), source_log.read_bytes())


class RaceTests(SwitchCase):
    """The plan and the copy are separate steps. A file that appears or grows in the target in between is never replaced."""

    def test_a_file_that_appears_where_a_new_file_was_planned_is_not_overwritten(self):
        self.make_session(self.personal2, agents=False)
        planted = self.target_project() / f"{SID}.jsonl"
        real = TRANSFER.copy_streaming

        def plant_while_copying(source, destination, expect=None, guard=None):
            destination.parent.mkdir(parents=True, exist_ok=True)
            planted.write_text("written by another run while this one was copying\n")
            return real(source, destination, expect, guard)

        with patch.object(TRANSFER, "copy_streaming", plant_while_copying):
            code, _out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("appeared in the target", err)
        self.assertEqual(planted.read_text(), "written by another run while this one was copying\n")
        self.assertEqual([path.name for path in planted.parent.iterdir()], [planted.name], "no temporary file is left behind")

    def test_a_target_file_that_grows_after_the_plan_is_not_replaced(self):
        self.make_session(self.personal2, agents=False)
        project = self.make_session(self.personal, log=LOG.split("\n")[0] + "\n", agents=False, decoys=False)
        old = (self.personal2 / "projects" / KEY / f"{SID}.jsonl").stat().st_mtime - 100
        os.utime(project / f"{SID}.jsonl", (old, old))
        target_log = project / f"{SID}.jsonl"
        real = TRANSFER.copy_streaming

        def grow_while_copying(source, destination, expect=None, guard=None):
            with open(target_log, "a") as handle:
                handle.write('{"line":9,"text":"the target moved on"}\n')
            return real(source, destination, expect, guard)

        with patch.object(TRANSFER, "copy_streaming", grow_while_copying):
            code, _out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("changed in the target", err)
        self.assertIn("the target moved on", target_log.read_text())
        self.assertNotIn("second made-up line", target_log.read_text())


class SafetyTests(SwitchCase):
    def inside_home(self, events, kind):
        found = []
        for event, args in events:
            if event != kind:
                continue
            path = args[0]
            if isinstance(path, int):
                continue
            text = os.fsdecode(path)
            if text == str(self.home) or text.startswith(str(self.home) + os.sep):
                found.append(text)
        return found

    def test_only_the_map_the_log_and_the_subagents_are_opened_and_nothing_else_is_listed(self):
        self.make_session(self.personal2)
        EVENTS.clear()
        RECORDING[0] = True
        try:
            code, out, err = self.run_main(SID, "--to", "personal", "--execute")
        finally:
            RECORDING[0] = False
        self.assertEqual(code, 0, err)
        source, target = self.personal2 / "projects" / KEY, self.target_project()
        allowed = {str(self.map_path())}
        for rel in (f"{SID}.jsonl", f"{SID}/subagents/agent-a.jsonl", f"{SID}/subagents/agent-b.jsonl", f"{SID}/subagents/nested/agent-c.jsonl"):
            allowed.add(str(source / rel))
            allowed.add(str(target / rel))
            allowed.add(str((target / rel).with_name(f".{(target / rel).name}.transfer-part")))
        opened = self.inside_home(EVENTS, "open")
        self.assertTrue(opened)
        self.assertEqual(sorted(set(opened) - allowed), [], "nothing but the map, the log and the subagents is opened, in the source or the target")
        projects = {str(folder / "projects") for folder in (self.work, self.work2, self.personal, self.personal2)}
        for listed in set(self.inside_home(EVENTS, "os.listdir") + self.inside_home(EVENTS, "os.scandir")):
            ok = listed == str(self.home) or any(listed == root or listed.startswith(root + os.sep) for root in projects)
            self.assertTrue(ok, f"listed outside the lookup's own folders: {listed}")
        for text in opened + self.inside_home(EVENTS, "os.listdir") + self.inside_home(EVENTS, "os.scandir"):
            for decoy in ("notes.txt", "history.txt", "todos", f"{OTHER_SID}.jsonl"):
                self.assertNotIn(decoy, text, "a decoy beside the session was opened or listed")

    def test_no_process_is_started_and_no_connection_is_made(self):
        self.make_session(self.personal2)
        EVENTS.clear()
        RECORDING[0] = True
        try:
            self.run_main(SID, "--to", "personal", "--execute")
        finally:
            RECORDING[0] = False
        started = [event for event, _args in EVENTS if event not in ("open", "os.listdir", "os.scandir")]
        self.assertEqual(started, [])

    def test_the_log_text_is_never_printed(self):
        args = self.standard()
        for extra in ((), ("--execute",), ("--json",)):
            code, out, err = self.run_cli(*args, *extra)
            self.assertNotIn(CANARY, out + err, extra)

    def test_the_resume_command_is_the_one_claude_config_dirs_builds(self):
        args = self.standard()
        code, out, _err = self.run_cli(*args)
        self.assertIn(DIRS.claude_resume_command(SID, self.personal), out)
        self.assertIn(f"CLAUDE_CONFIG_DIR={self.personal} claude --resume {SID}", out)
        self.assertIn("No --fm-home was given", out)
        code, out, _err = self.run_cli(*args, "--fm-home", "/tmp/a home")
        self.assertIn(DIRS.claude_resume_command(SID, self.personal, "/tmp/a home"), out)
        self.assertNotIn("No --fm-home was given", out)
        code, _out, err = self.run_cli(*args, "--fm-home", "relative/home")
        self.assertEqual(code, 2)
        self.assertIn("absolute", err)

    def test_the_default_folder_s_command_unsets_an_exported_config_folder(self):
        self.make_session(self.personal2)
        # personal to work: the work account is the default folder, so its command sets no folder and drops one the shell exports
        code, out, err = self.run_cli(SID, "--to", "work")
        self.assertEqual(code, 0, err)
        self.assertIn(f"\n  (unset CLAUDE_CONFIG_DIR; claude --resume {SID})\n", out)
        self.assertNotIn("CLAUDE_CONFIG_DIR=", out)

    def test_the_default_folder_s_command_runs_in_a_real_shell(self):
        self.make_session(self.personal2)
        stubs = self.home / "stubs"
        stubs.mkdir()
        (stubs / "claude").write_text('#!/bin/sh\necho "folder=${CLAUDE_CONFIG_DIR-unset} home=${FM_HOME-unset} args=$*"\n')
        (stubs / "claude").chmod(0o755)
        line = json.loads(self.run_cli(SID, "--to", "work", "--fm-home", "/tmp/a home", "--json")[1])["resume_command"]
        for shell in [name for name in ("sh", "bash", "zsh") if shutil.which(name)]:
            # -f and a scratch HOME: a zsh without them reads the person's own startup file, which can put the real claude ahead of the stub
            done = subprocess.run(
                [shutil.which(shell), *(["-f"] if shell == "zsh" else []), "-c", f'{line}; echo "kept=$CLAUDE_CONFIG_DIR"'], capture_output=True, text=True,
                env={"PATH": f"{stubs}:/usr/bin:/bin", "HOME": str(self.home), "CLAUDE_CONFIG_DIR": "/made/up/old"},
            )
            self.assertEqual(done.stdout, f"folder=unset home=/tmp/a home args=--resume {SID}\nkept=/made/up/old\n", (shell, done.stderr))


class JsonTests(SwitchCase):
    def test_a_ready_up_to_date_and_refused_preview_have_the_documented_fields(self):
        args = self.standard()
        before = snapshot(self.home)
        code, out, _err = self.run_cli(*args, "--json")
        ready = json.loads(out)
        self.assertEqual(code, 0)
        self.assertEqual(
            (ready["state"], ready["from"], ready["to"], ready["files"], ready["new"], ready["extend"], ready["same"]),
            ("ready", "personal-2", "personal", 4, 4, 0, 0),
        )
        self.assertEqual(ready["bytes"], sum(len(text.encode()) for text in (LOG, AGENT_A, AGENT_B, NESTED)))
        self.assertEqual(ready["problems"], [])
        self.assertIn(f"claude --resume {SID}", ready["resume_command"])
        self.assertEqual(snapshot(self.home), before, "--json never writes")
        self.run_cli(*args, "--execute")
        code, out, _err = self.run_cli(*args, "--json")
        done = json.loads(out)
        self.assertEqual((code, done["state"], done["same"], done["bytes"]), (0, "up_to_date", 4, 0))
        (self.target_project() / f"{SID}.jsonl").write_text(LOG + "more\n")
        code, out, _err = self.run_cli(*args, "--json")
        refused = json.loads(out)
        self.assertEqual((code, refused["state"]), (1, "refused"))
        self.assertIn("already holds more", refused["problems"][0])
        self.assertIn(f"claude --resume {SID}", refused["resume_command"], "the target holds the longer copy, so the command that goes on with it is kept")

    def test_a_refusal_before_any_plan_is_json_with_no_accounts(self):
        code, out, _err = self.run_cli(SID, "--to", "nope", "--json")
        data = json.loads(out)
        self.assertEqual((code, data["state"], data["from"], data["to"]), (1, "refused", None, "nope"))
        self.assertIn("not in the account map", data["problems"][0])

    def test_json_cannot_be_combined_with_execute_or_list_options(self):
        args = self.standard()
        self.assertEqual(self.run_main(*args, "--json", "--execute")[0], 2)
        self.assertEqual(self.run_main("--list-accounts", SID)[0], 2)
        self.assertEqual(self.run_main("--list-accounts", "--execute")[0], 2)


class CommandLineTests(SwitchCase):
    def test_each_option_is_read_by_the_parser(self):
        args = SWITCH.parser().parse_args([SID, "--to", "personal", "--from", "personal-2", "--fm-home", "/tmp/home", "--execute", "--json"])
        self.assertEqual((args.session_id, args.to, args.source, args.fm_home, args.execute, args.json, args.list_accounts), (SID, "personal", "personal-2", "/tmp/home", True, True, False))
        args = SWITCH.parser().parse_args(["--list-accounts"])
        self.assertTrue(args.list_accounts)
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            SWITCH.parser().parse_args([SID, "--t", "personal"])  # no abbreviations

    def test_exit_codes_through_the_real_command_line(self):
        args = self.standard()
        self.assertEqual(self.run_cli(*args)[0], 0)
        self.assertEqual(self.run_cli(*args, "--execute")[0], 0)
        self.assertEqual(self.run_cli(*args, "--execute")[0], 0)
        self.assertEqual(self.run_cli("66666666-6666-4666-8666-666666666666", "--to", "personal")[0], 1)
        self.assertEqual(self.run_cli(SID)[0], 2)
        self.assertEqual(self.run_cli("--to", "personal")[0], 2)
        self.assertEqual(self.run_cli("--bogus")[0], 2)

    def test_help_lists_every_option_and_names_no_override(self):
        code, out, _err = self.run_cli("--help")
        self.assertEqual(code, 0)
        for option in ("--to", "--from", "--fm-home", "--execute", "--json", "--list-accounts"):
            self.assertIn(option, out)
        self.assertNotRegex(out.lower(), r"override|force|bypass", "the help advertises no way round the guard")

    def test_no_account_map_option_exists_in_the_environment_either(self):
        self.assertNotIn("environ", SCRIPT.read_text(), "the script reads no variable that could point it at another map")


class ReaderHintTests(SwitchCase):
    """The transcript reader finds ~/.claude and every ~/.claude<anything> folder by itself; an account folder anywhere else needs the reader's
    CONN_READER_CLAUDE_HOMES, and the switch says so instead of leaving the session missing from the reader without a word."""

    def test_a_folder_the_reader_finds_by_itself_gets_no_hint(self):
        args = self.standard()
        code, out, _err = self.run_main(*args)
        self.assertEqual(code, 0)
        self.assertNotIn("CONN_READER_CLAUDE_HOMES", out)
        code, out, _err = self.run_cli(*args, "--json")
        self.assertTrue(json.loads(out)["reader_finds"])

    def test_a_folder_outside_the_home_s_claude_folders_is_named_with_the_setting_the_reader_needs(self):
        # The tool takes such a folder only when it runs under it (CLAUDE_CONFIG_DIR); the reader, another process, does not see it by itself.
        elsewhere = self.root / "accounts" / "side"
        (elsewhere / "projects").mkdir(parents=True)
        self.write_map({"personal-2": {"config_dir": "~/.claude-personal-2", "kind": "personal"},
                        "side": {"config_dir": str(elsewhere), "kind": "personal"}})
        self.make_session(self.personal2)
        with patch.dict(os.environ, {"CLAUDE_CONFIG_DIR": str(elsewhere)}):
            code, out, err = self.run_main(SID, "--to", "side", "--json")
            self.assertEqual(code, 0, out + err)
            self.assertFalse(json.loads(out)["reader_finds"])
            code, out, err = self.run_main(SID, "--to", "side", "--execute")
        self.assertEqual(code, 0, out + err)
        self.assertIn(f"CONN_READER_CLAUDE_HOMES={elsewhere}", out)
        self.assertTrue((elsewhere / "projects" / KEY / f"{SID}.jsonl").is_file(), "the hint does not stop the copy")

    def test_a_folder_one_level_down_or_named_otherwise_is_not_found_by_the_reader(self):
        self.assertTrue(SWITCH.reader_finds(self.home / ".claude"))
        self.assertTrue(SWITCH.reader_finds("~/.claude-personal"))
        self.assertFalse(SWITCH.reader_finds(self.home / "claude-personal"))
        self.assertFalse(SWITCH.reader_finds(self.home / "accounts" / ".claude-x"))


class NextStepTests(SwitchCase):
    """The lines that name what goes on after the copy. The tool only writes them: a pane is never opened."""

    PANE = "w1:p2:0b407c12"

    def test_the_text_names_the_whole_chain_and_the_handoff_after_a_hand_resume_with_placeholders_when_no_pane_is_known(self):
        args = self.standard()
        code, out, _err = self.run_main(*args)
        self.assertEqual(code, 0)
        organizer = str(SWITCH.ORGANIZER)
        self.assertTrue(Path(organizer).is_absolute() and organizer.endswith("workspace-organizer.py"))
        self.assertIn(f"python3 {organizer} --session <herdr session> switch-restart --pane <pane id>:<first 8 characters of the session id> --to personal", out)
        self.assertIn(f"python3 {organizer} --session <herdr session> handoff-restart --pane <pane id>:<first 8 characters of the session id>", out)
        self.assertLess(out.index("claude --resume"), out.index("switch-restart"), "the next step follows the resume line")

    def test_a_known_pane_and_session_fill_the_lines_and_the_home_is_carried(self):
        args = self.standard()
        code, out, _err = self.run_main(*args, "--pane", self.PANE, "--herdr-session", "demo", "--fm-home", "/made/up home")
        self.assertEqual(code, 0)
        self.assertIn(f"{SWITCH.ORGANIZER} --session demo switch-restart --pane {self.PANE} --to personal --fm-home '/made/up home'", out)
        self.assertIn(f"{SWITCH.ORGANIZER} --session demo handoff-restart --pane {self.PANE}", out)
        _code, text, _err = self.run_main(*args, "--pane", self.PANE, "--herdr-session", "demo", "--json")
        data = json.loads(text)
        self.assertEqual(data["next_step"], f"python3 {SWITCH.ORGANIZER} --session demo switch-restart --pane {self.PANE} --to personal")
        self.assertEqual(data["next_step_after_resume"], f"python3 {SWITCH.ORGANIZER} --session demo handoff-restart --pane {self.PANE}")

    def test_the_json_gains_the_lines_for_a_ready_and_an_up_to_date_session_and_nothing_when_refused_or_with_no_copy_to_bring(self):
        args = self.standard()
        before = snapshot(self.home)
        _code, text, _err = self.run_main(*args, "--json")
        ready = json.loads(text)
        self.assertEqual(ready["state"], "ready")
        self.assertIn("switch-restart", ready["next_step"])
        self.assertIn("handoff-restart", ready["next_step_after_resume"])
        self.assertEqual(snapshot(self.home), before, "the lines are text: nothing is written")
        only_here = self.run_main(SID, "--to", "personal-2", "--json")  # the session lives only in this account: no copy to bring over
        self.assertEqual(json.loads(only_here[1])["next_step"], None)
        self.assertEqual(json.loads(only_here[1])["next_step_after_resume"], None)
        self.run_main(*args, "--execute")
        _code, text, _err = self.run_main(*args, "--json")
        self.assertEqual(json.loads(text)["state"], "up_to_date")
        self.assertIn("switch-restart", json.loads(text)["next_step"])

    def test_a_refused_switch_offers_no_next_step_and_the_guard_still_runs_first(self):
        self.make_session(self.work)
        code, out, err = self.run_main(SID, "--to", "personal", "--pane", self.PANE)
        self.assertEqual(code, 1)
        self.assertNotIn("switch-restart", out + err)
        self.assertNotIn("handoff-restart", out + err)
        _code, text, _err = self.run_main(SID, "--to", "personal", "--json")
        self.assertEqual(json.loads(text)["next_step"], None)

    def test_a_target_that_holds_the_longer_copy_offers_only_the_handoff_for_the_session_resumed_there(self):
        self.make_session(self.personal2)
        self.make_session(self.personal, log=LOG + '{"line":3}\n', agents=False, decoys=False)
        _code, text, _err = self.run_main(SID, "--to", "personal", "--pane", self.PANE, "--herdr-session", "demo")
        self.assertIn("handoff-restart", text)
        self.assertNotIn("switch-restart", text)
        _code, data, _err = self.run_main(SID, "--to", "personal", "--json")
        self.assertEqual(json.loads(data)["next_step"], None)
        self.assertIn("handoff-restart", json.loads(data)["next_step_after_resume"])

    def test_a_pane_or_session_that_is_not_one_is_refused_before_anything_is_written(self):
        args = self.standard()
        before = snapshot(self.home)
        for bad in (["--pane", "w1:p2"], ["--pane", "w1:p2:0b407c1"], ["--pane", "w1 p2:0b407c12"], ["--pane", "$(id):0b407c12"], ["--herdr-session", "a b"], ["--herdr-session", "$(id)"], ["--herdr-session", ""]):
            code, _out, err = self.run_main(*args, *bad, "--execute")
            self.assertEqual(code, 2, bad)
            self.assertIn("must", err)
        self.assertEqual(snapshot(self.home), before)

    def test_the_tool_opens_no_pane_and_starts_no_process_for_the_lines(self):
        args = self.standard()
        EVENTS.clear()
        RECORDING[0] = True
        try:
            self.run_main(*args, "--pane", self.PANE, "--herdr-session", "demo")
        finally:
            RECORDING[0] = False
        self.assertEqual([event for event, _args in EVENTS if event not in ("open", "os.listdir", "os.scandir")], [])


class KitLinesTests(SwitchCase):
    """What the preview says of the kit (claude_account_kit.py) for the target account. It only reads; the switch goes on whatever the kit says."""

    def make_kit(self, mode=0o600):
        program = self.home / "bin" / "fm-session"
        program.parent.mkdir(exist_ok=True)
        program.write_text("# made-up program\n")
        program.chmod(0o755)
        source = self.home / ".agents" / "skills" / "handoff"
        source.mkdir(parents=True, exist_ok=True)
        (source / "SKILL.md").write_text("made-up skill\n")
        kit = {"version": 1, "reference": "work",
               "skills": [{"name": "handoff", "source": "~/.agents/skills/handoff", "work_only": False}],
               "hooks": [{"id": "fm-prompt", "event": "UserPromptSubmit", "matcher": None, "hook": {"type": "command", "command": f"{program} hook --claude"}, "work_only": False}]}
        path = self.home / ".config" / "conn" / "claude-kit.json"
        path.write_text(json.dumps(kit))
        path.chmod(mode)
        return kit, program

    def fill_target(self, program):
        (self.personal / "settings.json").write_text(json.dumps({"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": f"{program} hook --claude"}]}]}}, indent=2) + "\n")
        (self.personal / "skills").mkdir()
        (self.personal / "skills" / "handoff").symlink_to(self.home / ".agents" / "skills" / "handoff")

    def test_with_no_kit_file_the_preview_says_so_names_the_command_that_makes_one_and_the_switch_goes_on(self):
        args = self.standard()
        code, out, _err = self.run_main(*args)
        self.assertEqual(code, 0)
        self.assertIn("No kit file yet (~/.config/conn/claude-kit.json)", out)
        self.assertIn("claude-account-kit.py", out)
        self.assertIn("init --from <account>", out)
        self.assertLess(out.index("No kit file yet"), out.index("claude --resume"), "the kit lines come before the resume line")
        _code, text, _err = self.run_main(*args, "--json")
        kit = json.loads(text)["kit"]
        self.assertEqual((kit["kit_file"], kit["error"], kit["target"]), (False, None, "personal"))
        self.assertEqual(kit["chain_gaps"], ["the handoff skill", "the Herdr state hook"])
        self.assertEqual(self.run_main(*args, "--execute")[0], 0, "no kit file never stops a switch")

    def test_a_target_that_lacks_kit_entries_is_told_by_name_with_the_command_that_shows_the_changes(self):
        self.make_kit()
        args = self.standard()
        before = snapshot(self.home)
        code, out, _err = self.run_main(*args)
        self.assertEqual(code, 0)
        self.assertIn("Kit for account 'personal': missing: fm-prompt, handoff.", out)
        self.assertIn("claude-account-kit.py show --account personal", out)
        _code, text, _err = self.run_main(*args, "--json")
        kit = json.loads(text)["kit"]
        self.assertEqual((kit["kit_file"], kit["missing"], kit["differs"], kit["not_installed"]), (True, ["fm-prompt", "handoff"], [], []))
        self.assertEqual(snapshot(self.home), before, "the preview writes nothing")

    def test_a_target_that_holds_the_kit_says_it_is_all_there(self):
        _kit, program = self.make_kit()
        self.fill_target(program)
        args = self.standard()
        _code, out, _err = self.run_main(*args)
        self.assertIn("Kit for account 'personal': all there.", out)
        self.assertIn("The switch-and-restart chain needs the Herdr state hook in account 'personal'.", out, "the chain's own needs are checked whatever the kit says: the handoff skill is there, the state hook is not")
        _code, text, _err = self.run_main(*args, "--json")
        self.assertEqual(json.loads(text)["kit"]["missing"], [])

    def test_a_kit_file_that_cannot_be_used_is_reported_and_never_stops_the_switch(self):
        self.make_kit(mode=0o666)
        args = self.standard()
        code, out, _err = self.run_main(*args)
        self.assertEqual(code, 0)
        self.assertIn("Kit not checked:", out)
        self.assertIn("can be written by other users", out)
        self.assertIn(f"claude --resume {SID}", out)
        _code, text, _err = self.run_main(*args, "--json")
        self.assertIn("can be written by other users", json.loads(text)["kit"]["error"])

    def test_a_refused_switch_says_nothing_of_the_kit_and_the_guard_still_runs_first(self):
        self.make_kit()
        self.make_session(self.work)
        code, out, err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 1)
        self.assertNotIn("Kit", out + err)
        _code, text, _err = self.run_main(SID, "--to", "personal", "--json")
        self.assertIsNone(json.loads(text)["kit"])

    def test_the_preview_reads_only_the_targets_settings_file_for_the_kit(self):
        _kit, program = self.make_kit()
        self.fill_target(program)
        args = self.standard()
        EVENTS.clear()
        RECORDING[0] = True
        try:
            self.run_main(*args)
        finally:
            RECORDING[0] = False
        opened = {os.path.basename(str(path[0])) for event, path in EVENTS if event == "open"}
        self.assertLessEqual(opened, {"claude-accounts.json", "claude-kit.json", "settings.json", f"{SID}.jsonl", "agent-a.jsonl", "agent-b.jsonl", "agent-c.jsonl"})
        self.assertIn("settings.json", opened)
        for forbidden in (".claude.json", "remote-settings.json", "policy-limits.json"):
            self.assertNotIn(forbidden, opened)


class KitAtSwitchTests(SwitchCase):
    """`--execute` puts what the kit lacks into the target account after the copy and its byte check, before it prints the resume line."""

    make_kit = KitLinesTests.make_kit
    fill_target = KitLinesTests.fill_target

    def target_settings(self):
        return json.loads((self.personal / "settings.json").read_text())

    def test_execute_copies_then_applies_the_kit_then_prints_the_resume_line_and_names_what_it_changed(self):
        self.make_kit()
        args = self.standard()
        code, out, err = self.run_main(*args, "--execute")
        self.assertEqual((code, err), (0, ""))
        self.assertTrue((self.target_project() / f"{SID}.jsonl").is_file())
        self.assertEqual(list(self.target_settings()), ["hooks"], "a target with no settings.json gets one that holds only the kit's hooks")
        self.assertEqual(os.readlink(self.personal / "skills" / "handoff"), str(self.home / ".agents" / "skills" / "handoff"))
        for text in ("added hook fm-prompt", "added skill link handoff", "journal:", "claude-account-kit.py undo --account personal --go", "Kit for account 'personal':"):
            self.assertIn(text, out)
        self.assertLess(out.index("Checked: every file in the target is byte-identical"), out.index("added hook fm-prompt"), "the kit follows the copy and its check")
        self.assertLess(out.index("added hook fm-prompt"), out.index("claude --resume"), "and comes before the resume line")
        self.assertNotIn("Nothing was written", out)

    def test_the_kit_leaves_every_other_key_of_the_targets_settings_alone_and_prints_none_of_them(self):
        self.make_kit()
        (self.personal / "settings.json").write_text(json.dumps({"env": {"EXAMPLE_FLAG": CANARY}, "model": "made-up-model", "permissions": {"allow": ["Bash(ls:*)"]}}, indent=4) + "\n")
        before = json.loads((self.personal / "settings.json").read_text())
        args = self.standard()
        code, out, err = self.run_main(*args, "--execute")
        self.assertEqual(code, 0)
        after = self.target_settings()
        for key in before:
            self.assertEqual(after[key], before[key])
        self.assertEqual(list(after), list(before) + ["hooks"])
        for text in (out, err):
            self.assertNotIn(CANARY, text)
            self.assertNotIn("made-up-model", text)
            self.assertNotIn("Bash(ls", text)
        backups = [name for name in os.listdir(self.personal) if ".conn-kit-backup-" in name]
        self.assertEqual(len(backups), 1)
        self.assertEqual(json.loads((self.personal / backups[0]).read_text()), before)

    def test_a_session_only_the_target_holds_shows_the_kit_in_the_preview_and_applies_it_at_execute(self):
        self.make_kit()
        self.make_session(self.personal)
        before = snapshot(self.home)
        code, out, _err = self.run_main(SID, "--to", "personal")
        self.assertEqual(code, 0)
        self.assertIn("Kit for account 'personal': missing: fm-prompt, handoff.", out, "the preview shows what --execute will write")
        self.assertEqual(snapshot(self.home), before)
        code, out, _err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0)
        self.assertIn("added hook fm-prompt", out)
        self.assertIn("Nothing was copied.", out)
        self.assertEqual(list(self.target_settings()), ["hooks"])

    def test_a_session_only_the_target_holds_reports_a_kit_it_could_not_apply(self):
        self.make_kit()
        self.make_session(self.personal)
        (self.personal / "settings.json").write_text("{broken: " + CANARY)
        code, out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 0)
        self.assertIn("Kit not applied:", out + err)
        self.assertIn("is not valid JSON", out)
        self.assertNotIn(CANARY, out + err)
        self.assertEqual((self.personal / "settings.json").read_text(), "{broken: " + CANARY)

    def test_a_second_run_finds_nothing_to_add_and_writes_no_second_backup(self):
        self.make_kit()
        args = self.standard()
        self.run_main(*args, "--execute")
        files = sorted(os.listdir(self.personal))
        code, out, _err = self.run_main(*args, "--execute")
        self.assertEqual(code, 0)
        self.assertIn("up to date", out)
        self.assertIn("nothing needed adding", out)
        self.assertIn("Kit for account 'personal': all there.", out)
        self.assertEqual(sorted(os.listdir(self.personal)), files)

    def test_a_work_only_entry_never_goes_into_a_personal_account_through_a_switch(self):
        kit, _program = self.make_kit()
        kit["skills"][0]["work_only"] = True
        (self.home / ".config" / "conn" / "claude-kit.json").write_text(json.dumps(kit))
        args = self.standard()
        code, out, _err = self.run_main(*args, "--execute")
        self.assertEqual(code, 0)
        self.assertFalse(os.path.lexists(self.personal / "skills" / "handoff"))
        self.assertIn("added hook fm-prompt", out)
        self.assertIn("work accounts only: handoff", out)

    def test_a_refused_switch_applies_nothing(self):
        self.make_kit()
        self.make_session(self.work)
        before = snapshot(self.home)
        code, out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertEqual(snapshot(self.home), before, "the guard stops everything: no copy and no kit")
        self.assertNotIn("Kit", out + err)

    def test_a_copy_that_is_not_complete_applies_no_kit(self):
        self.make_kit()
        self.make_session(self.personal2)
        source_log = self.personal2 / "projects" / KEY / f"{SID}.jsonl"
        real = TRANSFER.copy_streaming

        def grow_after_the_log(source, destination, expect=None, guard=None):
            result = real(source, destination, expect, guard)
            if destination.name == f"{SID}.jsonl":
                with open(source_log, "a") as handle:
                    handle.write('{"line":3}\n')
            return result

        with patch.object(TRANSFER, "copy_streaming", grow_after_the_log):
            code, out, err = self.run_main(SID, "--to", "personal", "--execute")
        self.assertEqual(code, 1)
        self.assertIn("The copy is not complete", err)
        self.assertFalse((self.personal / "settings.json").exists())
        self.assertNotIn("added hook", out)

    def test_a_settings_file_the_kit_cannot_use_is_reported_and_the_copy_stays(self):
        self.make_kit()
        (self.personal / "settings.json").write_text("{broken: " + CANARY)
        args = self.standard()
        code, out, err = self.run_main(*args, "--execute")
        self.assertEqual(code, 0, "the copy is done and checked; the kit is the part that did not go")
        self.assertTrue((self.target_project() / f"{SID}.jsonl").is_file())
        self.assertIn("Kit not applied:", out + err)
        self.assertIn("is not valid JSON", out)
        self.assertNotIn(CANARY, out + err)
        self.assertEqual((self.personal / "settings.json").read_text(), "{broken: " + CANARY, "nothing was overwritten")

    def test_a_kit_file_that_cannot_be_used_does_not_stop_the_copy_and_applies_nothing(self):
        self.make_kit(mode=0o666)
        args = self.standard()
        code, out, _err = self.run_main(*args, "--execute")
        self.assertEqual(code, 0)
        self.assertIn("Kit not applied:", out)
        self.assertFalse((self.personal / "settings.json").exists())

    def test_the_only_files_the_kit_opens_at_a_switch_are_the_kit_and_the_targets_settings_and_its_own(self):
        self.make_kit()
        args = self.standard()
        EVENTS.clear()
        RECORDING[0] = True
        try:
            self.run_main(*args, "--execute")
        finally:
            RECORDING[0] = False
        opened = {os.path.basename(str(path[0])) for event, path in EVENTS if event == "open" and isinstance(path[0], (str, bytes, os.PathLike))}  # an int is a file descriptor already opened
        for name in opened:
            self.assertTrue(
                name in ("claude-accounts.json", "claude-kit.json", "settings.json", f"{SID}.jsonl", "agent-a.jsonl", "agent-b.jsonl", "agent-c.jsonl")
                or name.startswith("settings.json.conn-kit-") or name.startswith(".") or name.endswith(".tmp"),
                f"unexpected file opened: {name}",
            )
        for forbidden in (".claude.json", "remote-settings.json", "policy-limits.json"):
            self.assertNotIn(forbidden, opened)

    def test_the_preview_without_execute_applies_nothing_and_json_cannot_execute(self):
        self.make_kit()
        args = self.standard()
        before = snapshot(self.home)
        self.run_main(*args)
        self.assertEqual(snapshot(self.home), before)
        self.assertEqual(self.run_main(*args, "--json", "--execute")[0], 2)


if __name__ == "__main__":
    unittest.main()
