"""A tool event's result survives wherever a duplicate hook row is removed (the eleventh Codex review, must-fix 1).

The repair took a metadata-only `PostToolUse` of this version and the deployed writer's later hook for the same call for one line, because the tool fields (`tool_input`, `tool_response`) were left out of
the comparison, and removed the later row: the only copy of the response, when `tool_io` held none. A field that only the row to be dropped holds is dropped with it only when `tool_io` holds the same
content under the call (`backing.retained`: the same text, the same length and cut state, or a call the credential-path rule hid); otherwise both rows stay. An ingest follows the same rule. Every id and
text is made up."""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import hooks  # noqa: E402
from test_repair_proof import LateHooks  # noqa: E402

CALL = "toolu_made_up_1"
RESPONSE = "total 8\ndrwxr-xr-x  2 made-up staff  64 Dec  1 12:00 depot\n"
ARGUMENTS = {"command": "ls -l depot"}


class ToolFields(LateHooks):
    def tool_line(self, *, full: bool, at: float = 1796261361.5, call: str = CALL, **payload) -> dict:
        base = {"v": 1, "session_id": "s-1", "cwd": "/work", "permission_mode": "default", "effort": "high", "masked": {}}
        body = {"duration_ms": 12, **payload}
        if full:
            body.update({"tool_input": ARGUMENTS, "tool_response": RESPONSE, "tool_response_len": len(RESPONSE), "tool_response_cut": 0})
        return {**base, "at": at, "event": "PostToolUse", "tool_name": "Bash", "tool_use_id": call, "payload": body}

    def tool_io(self, call: str = CALL, *, result: str = RESPONSE, hidden: int = 0) -> None:
        arguments = json.dumps(ARGUMENTS, separators=(",", ":"))
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, hidden, masked, at) VALUES (1, 's-1', ?, 'Bash', ?, ?, ?, ?, ?, '{}', 1.0)",
                          (call, arguments, len(arguments), result, len(result), hidden))

    def payloads(self) -> list:
        return [json.loads(row["payload"]) for row in self.rows("SELECT payload FROM hook_events ORDER BY hook_id")]

    def test_the_only_copy_of_a_response_is_kept_by_the_repair_when_tool_io_holds_none(self):
        self.head_reads(self.tool_line(full=False))
        self.assertEqual(self.main_reads(self.tool_line(full=True)), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)
        self.assertEqual([p.get("tool_response") for p in self.payloads()], [None, RESPONSE])

    def test_the_late_row_is_removed_when_tool_io_holds_what_it_says(self):
        self.tool_io()
        self.head_reads(self.tool_line(full=False))
        self.assertEqual(self.main_reads(self.tool_line(full=True)), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 1)

    def test_a_row_tool_io_holds_another_text_for_is_not_backed(self):
        self.tool_io(result="another text altogether")
        self.head_reads(self.tool_line(full=False))
        self.main_reads(self.tool_line(full=True))
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)

    def test_a_call_the_credential_rule_hid_is_backed_by_nothing_being_kept(self):
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, hidden, masked, at) VALUES (1, 's-1', ?, 'Bash', NULL, 0, NULL, 0, 1, '{}', 1.0)", (CALL,))
        self.head_reads(self.tool_line(full=False))
        self.main_reads(self.tool_line(full=True))
        self.assertEqual(self.repair()["duplicates"], 1)

    def test_the_row_that_is_kept_holding_the_fields_loses_nothing_when_the_other_goes(self):
        self.head_reads(self.tool_line(full=True))
        self.assertEqual(self.main_reads(self.tool_line(full=False)), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.payloads()[0].get("tool_response"), RESPONSE)

    def test_both_with_the_same_fields_are_one_line_and_with_another_response_two(self):
        self.head_reads(self.tool_line(full=True))
        self.main_reads(self.tool_line(full=True))
        self.assertEqual(self.repair()["duplicates"], 1)
        other = self.tool_line(full=True, at=1796261362.5, call="toolu_made_up_2")
        self.head_reads(other)
        changed = json.loads(json.dumps(other))
        changed["payload"]["tool_response"] = RESPONSE + "more\n"
        self.assertEqual(self.main_reads(changed), 1)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)

    def test_an_ingest_follows_the_same_rule(self):
        """A full line that reaches this version's reader after the metadata-only line of its call: stored when tool_io holds none of it, a repeat when it does."""
        self.head_reads(self.tool_line(full=False))
        self.write_spool([self.tool_line(full=True)])
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", 1796261400.0)["events"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)
        self.tool_io(call="toolu_made_up_2")
        self.head_reads(self.tool_line(full=False, at=1796261362.5, call="toolu_made_up_2"))
        self.write_spool([self.tool_line(full=True, at=1796261362.5, call="toolu_made_up_2")])
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", 1796261400.0)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 3)


class Overflow(LateHooks):
    def test_the_thirty_third_distinct_line_of_a_key_is_kept_and_a_replay_adds_nothing(self):
        """Codex should-fix 2, for hooks: with every slot of a key taken the next distinct line was only counted, and the spool cursor moved on."""
        lines = [self.line(f"prompt number {number}") for number in range(hooks.FAMILY_LIMIT + 2)]
        self.write_spool(lines)
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", 1796261400.0)["events"], len(lines))
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), len(lines))
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'hook_family_overflow'"), 2)
        self.conn.execute("DELETE FROM spool_files")
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", 1796261401.0)["events"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), len(lines))


if __name__ == "__main__":
    unittest.main()
