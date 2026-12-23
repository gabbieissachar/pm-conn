"""The hook's own first write (the sixth review, should-fix 1): the text the harness hands the hook (its folder, permission mode, why a rule file loaded, the file that included it,
a rule file's globs) is masked by the script before the line reaches the spool, as the reader masks it again when it stores it, so the spool file never holds it in clear; and the
`scope` an older hook copied from the event's memory type, unmasked, into `instruction_items` is repaired by `remask`. Every value is made up and plain."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import config, hooks, mask, remask  # noqa: E402
from test_hooks import HookCase  # noqa: E402

VALUE = "aaaabbbb1111"
OTHER = "ccccdddd2222"
GONE = "[masked:secret]"
NOW = 1796284800.0


class FirstWrite(HookCase):
    def loaded(self, **more) -> dict:
        path = self.instruction_file("rule.md", "# Rule\n\n- plain\n")
        return {"hook_event_name": "InstructionsLoaded", "session_id": "s-g", "file_path": path, "memory_type": "Project", "load_reason": "path_glob_match",
                "parent_file_path": "/work/parent.md", "cwd": "/work", "permission_mode": "default", **more}

    def spool_text(self) -> str:
        (spool,) = list((self.root / "hook-spool").glob("*.jsonl"))
        return spool.read_text()

    def test_globs_and_the_display_fields_of_an_instruction_event_are_masked_before_they_are_written(self):
        payload = self.loaded(globs=["src/**", "api_key=%s" % VALUE], load_reason="glob token=%s" % VALUE, parent_file_path="/work/p token=%s" % VALUE,
                              memory_type="Project secret=%s" % VALUE, cwd="/work secret=%s" % OTHER, permission_mode={"mode": "x", "api_key": OTHER}, effort="high token=%s" % OTHER)
        done = self.hook(payload)
        self.assertEqual((done.returncode, done.stdout, done.stderr), (0, "", ""))
        text = self.spool_text()
        self.assertNotIn(VALUE, text)
        self.assertNotIn(OTHER, text)
        line = json.loads(text)
        self.assertEqual(line["payload"]["globs"], ["src/**", "api_key=%s" % GONE])
        self.assertEqual(line["load_reason"], "glob token=%s" % GONE)
        self.assertEqual(line["parent_file_path"], "/work/p token=%s" % GONE)
        self.assertEqual(json.loads(line["permission_mode"]), {"api_key": GONE, "mode": "x"})
        self.assertGreaterEqual(line["masked"]["secret"], 6)

    def test_the_transcript_path_the_harness_hands_the_hook_is_not_written_to_the_spool(self):
        """The seventh review (nit): nothing reads `transcript_path`, and it holds the user's and the project's folder names."""
        folder = "/Users/someone/.claude/projects/-work-secret-project"
        for payload in (self.loaded(transcript_path=folder + "/s-g.jsonl"),
                        {"hook_event_name": "UserPromptSubmit", "session_id": "s-g", "prompt": "hello", "transcript_path": folder + "/s-g.jsonl"},
                        {"hook_event_name": "PostToolUse", "session_id": "s-g", "tool_name": "Bash", "tool_use_id": "t-1", "tool_input": {"command": "ls"},
                         "transcript_path": folder + "/s-g.jsonl"}):
            self.hook(payload)
        text = self.spool_text()
        self.assertNotIn("transcript_path", text)
        self.assertNotIn("someone", text)
        self.assertNotIn("secret-project", text)
        self.assertEqual(len(text.splitlines()), 3)

    def test_the_reader_stores_the_same_text_and_counts_each_finding_once(self):
        self.hook(self.loaded(globs=["api_key=%s" % VALUE], load_reason="glob token=%s" % VALUE))
        line = json.loads(self.spool_text())
        self.ingest()
        row = self.events("InstructionsLoaded")[0]
        self.assertEqual(row["load_reason"], line["load_reason"])
        self.assertEqual(json.loads(row["payload"])["globs"], line["payload"]["globs"])
        self.assertEqual(json.loads(row["masked"]), line["masked"])   # masked again on the way in, nothing new found, nothing counted twice
        meta = json.loads(self.one("SELECT meta FROM instruction_items"))
        self.assertEqual(meta["globs"], line["payload"]["globs"])
        self.assertNotIn(VALUE, json.dumps(self.rows("SELECT * FROM hook_events") + self.rows("SELECT * FROM instruction_items")))

    def test_ids_and_paths_the_row_joins_the_log_by_stay_as_the_harness_gave_them(self):
        payload = self.loaded()
        payload.update(session_id="5e5510a1-0000-4000-8000-0000000000cc", prompt_id="p-1", agent_id="a-1", tool_use_id="t-1")
        self.hook(payload)
        line = json.loads(self.spool_text())
        self.assertEqual((line["session_id"], line["prompt_id"], line["agent_id"], line["file_path"]), (payload["session_id"], "p-1", "a-1", payload["file_path"]))
        self.assertEqual((line["cwd"], line["permission_mode"], line["memory_type"], line["load_reason"]), ("/work", "default", "Project", "path_glob_match"))

    def test_a_tool_event_and_a_session_start_are_masked_the_same_way(self):
        self.hook({"hook_event_name": "PreToolUse", "session_id": "s-t", "tool_name": "Bash", "tool_use_id": "t-1", "tool_input": {"command": "ls"}, "cwd": "/w secret=%s" % VALUE,
                   "permission_mode": "default", "effort": {"level": "high"}})
        self.hook({"hook_event_name": "SessionStart", "session_id": "s-t", "source": "startup", "model": "model-a token=%s" % OTHER, "cwd": "/w"})
        text = self.spool_text()
        self.assertNotIn(VALUE, text)
        self.assertNotIn(OTHER, text)
        pre, start = [json.loads(line) for line in text.splitlines()]
        self.assertEqual((pre["cwd"], pre["effort"]), ("/w secret=%s" % GONE, "high"))
        self.assertEqual(start["model"], "model-a token=%s" % GONE)


class LegacyScope(HookCase):
    """The first hook copied the memory type into `instruction_items.scope` as it was handed; the reader masks it now, and `remask` repairs the rows that are there."""

    def item(self, basis: str, scope: str, name: str | None = None) -> None:
        self.conn.execute("INSERT INTO instruction_items(session_id, basis, kind, path, scope, hash, size, observed_at, meta) VALUES ('s1', ?, 'agents', ?, ?, ?, 5, 1.0, '{}')",
                          (basis, f"/work/{name or basis}.md", scope, name or basis))

    def scopes(self) -> dict:
        return {r["basis"]: r["scope"] for r in self.rows("SELECT basis, scope FROM instruction_items")}

    def test_a_hook_items_scope_is_masked_and_another_bases_scope_is_left_alone(self):
        self.item("hook", "Project token=%s" % VALUE)
        self.item("as_given", "Project token=%s" % VALUE)   # structure the reader built: not touched, whatever it reads like
        where = config.paths(self.root)
        dry = remask.run(self.conn, where, tables=("instruction_items",), dry_run=True)["tables"]["instruction_items"]
        self.assertEqual((dry["rows"], dry["changed"], dry["masked"]), (2, 1, {"secret": 1}))
        self.assertEqual(self.scopes()["hook"], "Project token=%s" % VALUE)   # a preview writes nothing
        remask.run(self.conn, where, tables=("instruction_items",), dry_run=False, now=NOW)
        self.assertEqual(self.scopes(), {"hook": "Project token=%s" % GONE, "as_given": "Project token=%s" % VALUE})
        self.assertEqual(remask.run(self.conn, where, tables=("instruction_items",), dry_run=False, now=NOW)["tables"]["instruction_items"]["changed"], 0)

    def test_an_ordinary_scope_is_not_a_change(self):
        for scope in ("Project", "User", "Local", "Managed"):
            self.item("hook", scope, name=scope)
        self.assertEqual(remask.run(self.conn, config.paths(self.root), tables=("instruction_items",), dry_run=True)["tables"]["instruction_items"]["changed"], 0)


if __name__ == "__main__":
    unittest.main()
