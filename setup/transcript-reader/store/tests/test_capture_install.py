"""The settings changes capture options 3 and 5 make to the owner's own harness files: shown first, written only on `go`, backed up, idempotent, and
undone exactly. Every file here is a made-up copy in a temporary home; the real ~/.claude* and ~/.codex are never opened."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import tomllib
import unittest
from pathlib import Path

import base  # noqa: F401  (puts the store on sys.path)
from fm_fixture import tree_fingerprint
from rstore import capture_install

STORE = Path(__file__).resolve().parent.parent
SCRIPT = Path("/checkout/setup/transcript-reader/store/hooks/capture_hook.py")
COMMAND = capture_install.hook_command(SCRIPT)

CLAUDE_MAIN = {
    "cleanupPeriodDays": 365,
    "permissions": {"allow": ["Bash(ls:*)"], "deny": []},
    "env": {"SOME_OTHER_SETTING": "kept"},
    "hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "echo existing"}]}], "Stop": [{"hooks": [{"type": "command", "command": "echo stop"}]}]},
    "model": "sonnet",
}
CODEX_TOML = 'model = "gpt"\nnotify = ["python3", "/x/notify.py"]\n\n[projects."/work"]\ntrust_level = "trusted"\n\n[hooks]\nenabled = true\n'


def write_json(path: Path, data) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(data, indent=2, ensure_ascii=False) + "\n"
    path.write_text(text)
    return text


class Install(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="rstore-install-")).resolve()
        self.main = self.home / ".claude" / "settings.json"
        self.personal = self.home / ".claude-personal" / "settings.json"
        self.clash = self.home / ".claude-org2" / "settings.json"
        self.codex = self.home / ".codex" / "config.toml"
        for folder in (".claude", ".claude-personal", ".claude-org2"):
            (self.home / folder / "projects").mkdir(parents=True)  # what makes a folder a Claude home (sources.claude_homes)
        self.main_text = write_json(self.main, CLAUDE_MAIN)
        self.personal_text = write_json(self.personal, {})
        self.clash_text = write_json(self.clash, {"env": {"OTEL_EXPORTER_OTLP_ENDPOINT": "http://collector.example:4318", "CLAUDE_CODE_ENABLE_TELEMETRY": "1"}})
        self.codex.parent.mkdir(parents=True, exist_ok=True)
        self.codex.write_text(CODEX_TOML)

    def plan(self, **kw):
        return capture_install.plan(self.home, port=14318, script=SCRIPT, **kw)

    def by(self, changes):
        return {c.target.parent.name: c for c in changes}

    def test_showing_the_plan_reads_files_and_writes_nothing(self):
        before = tree_fingerprint(self.home)
        changes = self.plan()
        text = capture_install.show(changes)
        self.assertEqual(tree_fingerprint(self.home), before)
        self.assertIn("+    \"CLAUDE_CODE_ENABLE_TELEMETRY\": \"1\"", text)
        self.assertIn("NO CHANGE: these telemetry settings are already set to other values", text)

    def test_the_claude_diff_adds_the_env_keys_and_the_hook_entries_and_nothing_else(self):
        change = self.by(self.plan())[".claude"]
        added = [line[1:].strip() for line in change.diff().splitlines() if line.startswith("+") and not line.startswith("+++")]
        for expected in ('"CLAUDE_CODE_ENABLE_TELEMETRY": "1",', '"OTEL_LOGS_EXPORTER": "otlp",', '"OTEL_METRICS_EXPORTER": "none",', '"OTEL_EXPORTER_OTLP_PROTOCOL": "http/json",',
                         '"OTEL_EXPORTER_OTLP_ENDPOINT": "http://127.0.0.1:14318",', '"OTEL_LOG_TOOL_DETAILS": "1"'):
            self.assertIn(expected, added)
        self.assertEqual(sum(1 for line in added if line.startswith('"command"')), len(capture_install.HOOK_EVENTS))
        removed = [line[1:].strip().rstrip(",") for line in change.diff().splitlines() if line.startswith("-") and not line.startswith("---")]
        self.assertEqual(removed, ['"SOME_OTHER_SETTING": "kept"'])  # the one line that gets a comma after it: nothing of the owner's is removed
        self.assertIn('"SOME_OTHER_SETTING": "kept",', added)
        data = json.loads(change.new)
        self.assertEqual(data["model"], "sonnet")
        self.assertEqual(data["permissions"], CLAUDE_MAIN["permissions"])
        self.assertEqual(data["env"]["SOME_OTHER_SETTING"], "kept")
        self.assertEqual(data["hooks"]["SessionStart"][0], CLAUDE_MAIN["hooks"]["SessionStart"][0])  # the person's own hook first and untouched
        self.assertEqual(data["hooks"]["SessionStart"][1]["hooks"][0], {"type": "command", "command": COMMAND, "async": True, "timeout": 10})

    def test_prompts_responses_and_raw_bodies_stay_off(self):
        data = json.loads(self.by(self.plan())[".claude"].new)
        for name in ("OTEL_LOG_USER_PROMPTS", "OTEL_LOG_ASSISTANT_RESPONSES", "OTEL_LOG_RAW_API_BODIES", "OTEL_LOG_TOOL_CONTENT"):
            self.assertNotIn(name, data["env"])
        toml = tomllib.loads(self.by(self.plan())[".codex"].new)
        self.assertIs(toml["otel"]["log_user_prompt"], False)
        no_details = json.loads(self.by(self.plan(tool_details=False))[".claude"].new)
        self.assertNotIn("OTEL_LOG_TOOL_DETAILS", no_details["env"])

    def test_the_codex_block_is_valid_toml_with_the_exporter_the_receiver_reads_and_the_rest_of_the_file_intact(self):
        change = self.by(self.plan())[".codex"]
        self.assertTrue(change.new.startswith(CODEX_TOML))
        data = tomllib.loads(change.new)
        self.assertEqual(data["otel"]["exporter"], {"otlp-http": {"endpoint": "http://127.0.0.1:14318/v1/logs", "protocol": "json"}})
        self.assertEqual((data["otel"]["trace_exporter"], data["otel"]["metrics_exporter"]), ("none", "none"))
        self.assertEqual(data["projects"]["/work"], {"trust_level": "trusted"})
        self.assertEqual(data["hooks"], {"enabled": True})

    def test_a_home_that_already_sets_other_values_is_left_alone_and_says_why(self):
        change = self.by(self.plan())[".claude-org2"]
        self.assertTrue(change.skipped)
        self.assertFalse(change.changed)

    def test_an_existing_otel_table_in_the_codex_file_is_not_touched(self):
        self.codex.write_text(CODEX_TOML + '\n[otel]\nenvironment = "prod"\n')
        change = self.by(self.plan())[".codex"]
        self.assertIn("merge by hand", change.skipped)

    def test_apply_writes_a_dated_copy_first_and_then_the_change_and_a_second_plan_finds_nothing_to_do(self):
        results = capture_install.apply(self.plan(), now=1_800_000_000.0)
        written = {Path(r["target"]).parent.name: r for r in results}
        self.assertEqual(set(written), {".claude", ".claude-personal", ".codex"})  # the home with a clash was not written
        backup = Path(written[".claude"]["backup"])
        self.assertTrue(backup.name.startswith("settings.json.reader-store-backup-2027"))
        self.assertEqual(backup.read_text(), self.main_text)
        self.assertEqual(oct(backup.stat().st_mode & 0o777), "0o600")  # a copy of settings is for the owner alone
        self.assertEqual(self.clash.read_text(), self.clash_text)
        self.assertIn("CLAUDE_CODE_ENABLE_TELEMETRY", self.main.read_text())
        self.assertIn("[otel]", self.codex.read_text())
        self.assertFalse([c for c in self.plan() if c.changed])  # applying again does nothing
        self.assertEqual(len(list(self.main.parent.glob("settings.json.reader-store-backup-*"))), 1)

    def test_a_file_that_changed_after_it_was_planned_is_refused_not_merged_over(self):
        changes = self.plan()
        data = json.loads(self.main.read_text())
        data["model"] = "opus"
        write_json(self.main, data)  # the person edits the settings between show and apply
        results = capture_install.apply(changes)
        refused = [r for r in results if "refused" in r["result"]]
        self.assertEqual([Path(r["target"]).parent.name for r in refused], [".claude"])
        self.assertEqual(json.loads(self.main.read_text())["model"], "opus")
        self.assertNotIn("CLAUDE_CODE_ENABLE_TELEMETRY", self.main.read_text())

    def test_undo_takes_out_exactly_what_apply_added(self):
        capture_install.apply(self.plan(), now=1_800_000_000.0)
        undo = capture_install.undo_plan(self.home, port=14318, script=SCRIPT)
        capture_install.apply(undo, now=1_800_000_100.0)
        self.assertEqual(self.main.read_text(), self.main_text)
        self.assertEqual(self.personal.read_text(), self.personal_text)
        self.assertEqual(self.codex.read_text(), CODEX_TOML)
        self.assertEqual(self.clash.read_text(), self.clash_text)

    def test_undo_keeps_anything_jordan_added_after_apply(self):
        capture_install.apply(self.plan(), now=1_800_000_000.0)
        data = json.loads(self.main.read_text())
        data["env"]["MY_NEW_SETTING"] = "1"
        data["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": "echo mine"}]})
        write_json(self.main, data)
        capture_install.apply(capture_install.undo_plan(self.home, port=14318, script=SCRIPT))
        after = json.loads(self.main.read_text())
        self.assertEqual(after["env"], {"SOME_OTHER_SETTING": "kept", "MY_NEW_SETTING": "1"})
        self.assertEqual(after["hooks"]["Stop"], CLAUDE_MAIN["hooks"]["Stop"] + [{"hooks": [{"type": "command", "command": "echo mine"}]}])
        self.assertNotIn(COMMAND, self.main.read_text())

    def test_the_hook_command_can_never_block_a_tool_call(self):
        self.assertTrue(COMMAND.endswith("; exit 0"))
        self.assertIn("2>/dev/null", COMMAND)
        done = subprocess.run(["/bin/sh", "-c", COMMAND], capture_output=True, text=True, input="{}")  # the way a harness runs it; the script path does not exist here
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))

    def test_telemetry_only_and_hooks_only(self):
        only_hooks = json.loads(self.by(self.plan(telemetry=False))[".claude"].new)
        self.assertNotIn("CLAUDE_CODE_ENABLE_TELEMETRY", only_hooks["env"])
        self.assertIn("PostToolUse", only_hooks["hooks"])
        only_telemetry = json.loads(self.by(self.plan(hooks=False))[".claude"].new)
        self.assertEqual(set(only_telemetry["hooks"]), {"SessionStart", "Stop"})
        self.assertNotIn(".codex", self.by(self.plan(telemetry=False)))

    def test_a_settings_file_that_is_not_json_is_left_alone(self):
        self.personal.write_text("{ not json")
        change = self.by(self.plan())[".claude-personal"]
        self.assertIn("not valid JSON", change.skipped)
        capture_install.apply(self.plan())
        self.assertEqual(self.personal.read_text(), "{ not json")


class Cli(unittest.TestCase):
    def setUp(self):
        self.home = Path(tempfile.mkdtemp(prefix="rstore-install-cli-")).resolve()
        self.store = Path(tempfile.mkdtemp(prefix="rstore-install-store-")).resolve()
        self.settings = self.home / ".claude" / "settings.json"
        self.text = write_json(self.settings, {"model": "sonnet"})
        self.env = {**os.environ, "CONN_READER_STORE_HOME": str(self.home), "CONN_READER_STORE_DIR": str(self.store), "HOME": str(self.home)}

    def run_cli(self, *args):
        return subprocess.run([sys.executable, str(STORE / "reader_store.py"), "capture-install", *args], capture_output=True, text=True, env=self.env, timeout=60)

    def test_show_changes_nothing_and_apply_or_undo_without_go_is_refused(self):
        shown = self.run_cli("show", "--claude-home", str(self.home / ".claude"))
        self.assertEqual(shown.returncode, 0, shown.stderr)
        self.assertIn("OTEL_EXPORTER_OTLP_ENDPOINT", shown.stdout)
        self.assertIn("Nothing was written", shown.stdout)
        self.assertEqual(self.settings.read_text(), self.text)
        for action in ("apply", "undo"):
            refused = self.run_cli(action, "--claude-home", str(self.home / ".claude"))
            self.assertEqual(refused.returncode, 2)
            self.assertIn("--go", refused.stderr)
            self.assertEqual(self.settings.read_text(), self.text)
        self.assertFalse(list(self.settings.parent.glob("*backup*")))

    def shown_digest(self, *args):
        shown = self.run_cli(*args)
        self.assertEqual(shown.returncode in (0, 2), True, shown.stderr)
        return re.search(r"Approval digest: ([0-9a-f]{12})|--expect ([0-9a-f]{12})", shown.stdout + shown.stderr).groups()

    def home_args(self, *extra):
        return ("--claude-home", str(self.home / ".claude"), "--port", "14999", *extra)

    def test_apply_with_go_writes_and_undo_with_go_restores(self):
        digest = next(d for d in self.shown_digest("show", *self.home_args()) if d)
        done = self.run_cli("apply", "--go", "--expect", digest, *self.home_args())
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(json.loads(self.settings.read_text())["env"]["OTEL_EXPORTER_OTLP_ENDPOINT"], "http://127.0.0.1:14999")
        undo_digest = next(d for d in self.shown_digest("undo", *self.home_args()) if d)
        undone = self.run_cli("undo", "--go", "--expect", undo_digest, *self.home_args())
        self.assertEqual(undone.returncode, 0, undone.stderr)
        self.assertEqual(self.settings.read_text(), self.text)

    def test_go_without_the_shown_digest_writes_nothing(self):
        refused = self.run_cli("apply", "--go", *self.home_args())
        self.assertEqual(refused.returncode, 2)
        self.assertIn("--expect", refused.stderr)
        wrong = self.run_cli("apply", "--go", "--expect", "000000000000", *self.home_args())
        self.assertEqual(wrong.returncode, 2)
        self.assertIn("not as they were", wrong.stderr)
        self.assertEqual(self.settings.read_text(), self.text)
        self.assertFalse(list(self.settings.parent.glob("*backup*")))

    def test_a_file_that_changed_between_the_show_and_the_go_is_refused_and_a_second_show_gives_the_new_digest(self):
        digest = next(d for d in self.shown_digest("show", *self.home_args()) if d)
        edited = json.loads(self.text)
        edited["model"] = "opus"  # what a plugin install or Claude Code itself writes while Jordan reads the diff
        self.settings.write_text(json.dumps(edited, indent=2) + "\n")
        refused = self.run_cli("apply", "--go", "--expect", digest, *self.home_args())
        self.assertEqual(refused.returncode, 2)
        self.assertNotIn("env", json.loads(self.settings.read_text()))
        self.assertFalse(list(self.settings.parent.glob("*backup*")))
        again = next(d for d in self.shown_digest("show", *self.home_args()) if d)
        self.assertNotEqual(again, digest)
        self.assertEqual(self.run_cli("apply", "--go", "--expect", again, *self.home_args()).returncode, 0)

    def test_the_digest_depends_on_the_files_the_options_and_nothing_else(self):
        first = next(d for d in self.shown_digest("show", *self.home_args()) if d)
        self.assertEqual(next(d for d in self.shown_digest("show", *self.home_args()) if d), first)
        self.assertNotEqual(next(d for d in self.shown_digest("show", *self.home_args("--hooks-only")) if d), first)


if __name__ == "__main__":
    unittest.main()
