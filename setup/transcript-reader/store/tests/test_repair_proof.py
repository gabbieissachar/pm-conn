"""A late copy is removed only when it is proved to be the event a stored row holds (the ninth review, must-fix 1).

A row the deployed writer stores after the upgrade (a rolled-back daemon, an ingest of the old version that outlived the upgrade) is given the key this version makes for it
(`upgrade.repair_late_rows`). When another row already holds that key the late row was removed as the second copy of that row's event, on the strength of a sequence number or of
nothing at all, and two requests a nanosecond apart that both carry sequence 5 (or two prompts that came in at one moment) became one: the tokens, the cost and the second prompt
were gone and the report said nothing. A row is now removed only when the two are the same event on what each says of itself: the counters and models (`telemetry.STABLE_FIELDS`),
the exact time where both rows have one, the text of a message, and no attribute that certainly differs (a number, a flag or a short text that is clear in both: the writers mask the
rest by rules of their own); or, for a hook, the payload read as this version reads it. What differs keeps both rows. A request that has no sequence number (every Codex one) is judged
by the same rule, which is what an ingest applies to the same event arriving again (the tenth review, Opus MF1).
Every id, number and text is made up."""

from __future__ import annotations

import json
import sqlite3
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import db, hooks, telemetry, upgrade  # noqa: E402
from test_telemetry_identity import log_export  # noqa: E402
from test_telemetry_simultaneous import export, record  # noqa: E402
from test_upgrade_keys import FromMain, Hooks  # noqa: E402

T0 = 1796261361000000000


class Late(FromMain):
    def main_stores(self, body: dict) -> int:
        """The deployed writer takes an export into the store through a connection of its own, as a rolled-back ingest does."""
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def request(self, at: int, tokens: int, cost: float, sequence: int = 5, **extra) -> dict:
        return export(record(at, **{"event.sequence": sequence}, model="model-a", input_tokens=tokens, output_tokens=0, cost_usd=cost, **extra))

    def test_two_requests_a_nanosecond_apart_with_one_sequence_number_stay_two_rows(self):
        mine, theirs = self.request(T0, 53, 1.5), self.request(T0 + 1, 7, 0.5)
        first = telemetry.normalize_logs(mine)[0]
        second = telemetry.normalize_logs(theirs)[0]
        self.assertEqual(first["ekey"], second["ekey"], "the float of seconds and the sequence number are all the key holds: one key for two events")
        self.head_send(mine)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.main_stores(theirs), 1)   # the deployed writer's key holds the attributes: it stores the second request
        self.assertEqual(self.totals(), (2, 60, 2.0))
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"], report["kept_distinct"]), (0, 1, 0), "the second request takes the next slot of the key's family")
        self.assertEqual(self.totals(), (2, 60, 2.0), "nothing the store holds is deleted when the two cannot be proved to be one event")
        self.assertEqual(self.repair(), {"repaired": 0})   # and the repair settled both rows: it does not look at them again

    def test_the_same_request_the_deployed_writer_stores_again_is_removed_when_it_is_proved_the_same(self):
        body = self.request(T0, 53, 1.5)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.main_stores(body), 1)
        report = self.repair()
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.totals(), (1, 53, 1.5))

    def test_a_request_with_other_counters_and_the_same_key_is_not_the_same_event(self):
        mine = self.request(T0, 53, 1.5)
        theirs = self.request(T0, 7, 0.5)   # the very same moment: the float, the nanoseconds and the sequence number agree, the counters do not
        self.head_send(mine)
        self.head_ingest()
        self.main_stores(theirs)
        report = self.repair()
        self.assertEqual(report["duplicates"], 0)
        self.assertEqual(self.totals(), (2, 60, 2.0))

    def test_a_request_with_another_model_or_cost_is_not_the_same_event_either(self):
        self.head_send(self.request(T0, 5, 0.5))
        self.head_ingest()
        self.main_stores(export(record(T0, **{"event.sequence": 5}, model="model-b", input_tokens=5, output_tokens=0, cost_usd=0.5)))
        self.main_stores(export(record(T0, **{"event.sequence": 5}, model="model-a", input_tokens=5, output_tokens=0, cost_usd=0.75)))
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 3)

    def test_two_requests_that_differ_only_in_an_attribute_both_stay(self):
        self.head_send(self.request(T0, 5, 0.5, **{"request.note": "one"}))
        self.head_ingest()
        self.main_stores(self.request(T0, 5, 0.5, **{"request.note": "two"}))
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)

    def test_a_message_the_deployed_writer_stores_again_is_the_row_that_is_there(self):
        """The review's case: 'Queue drained.' was stored by this version (its name is `log`, its text an attribute); the deployed writer stores the same line with the text as its name
        and a row stayed doubled, because the key the deployed writer would make was worked out from a row that does not say the text where it did."""
        body = log_export("Queue drained.")
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.main_stores(body), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        report = self.repair()
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)
        self.assertEqual(self.one("SELECT event_name FROM telemetry_events"), "log")

    def test_another_message_at_the_same_moment_is_another_row(self):
        self.head_send(log_export("Queue drained."))
        self.head_ingest()
        self.main_stores(log_export("Queue refilled."))
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"]), (0, 1))
        self.assertEqual(sorted(json.loads(r["attrs"]).get("log.body", r["event_name"]) for r in self.rows("SELECT event_name, attrs FROM telemetry_events")),
                         ["Queue drained.", "Queue refilled."])


def codex_export(at: int, name: str = "codex.sse_event", session: str = "c-1", **attrs) -> dict:
    """One Codex record: no sequence number (none of Codex's has one), its counters under Codex's own names."""
    values = {"event.name": {"stringValue": name}, "conversation.id": {"stringValue": session}, **{k: ({"stringValue": v} if isinstance(v, str) else {"intValue": str(v)}) for k, v in attrs.items()}}
    return {"resourceLogs": [{"resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "codex_exec"}}]},
                              "scopeLogs": [{"logRecords": [{"timeUnixNano": str(at), "attributes": [{"key": k, "value": v} for k, v in values.items()]}]}]}]}


class LateCodex(Late):
    """The tenth-round review (Opus MF1): a Codex request has no sequence number, and the deployed writer masks `input_token_count` and `output_token_count` as secrets where this version
    keeps the numbers, and lays out a tool's arguments its own way: the row it stores again after a rollback was kept as a second row for good, and 300 tokens became 500."""

    def main_stores_masked(self, body: dict, **masked) -> int:
        """The deployed writer's insert of an export whose attributes it masked as it masks them (the values in <masked>), which also changes the key it makes."""
        events = self.main_telemetry.normalize_logs(body)
        for event in events:
            event["attrs"].update(masked)
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, events, time.time())
        finally:
            raw.close()

    def test_a_response_the_deployed_writer_stores_again_with_its_counters_masked_is_the_row_that_is_there(self):
        body = codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 100, "model": "model-a"})
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        before = self.one("SELECT output_tokens FROM telemetry_events")
        self.assertEqual(before, 100)
        self.assertEqual(self.main_stores_masked(body, input_token_count="[masked:secret]", output_token_count="[masked:secret]"), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        report = self.repair()
        self.assertEqual((report["duplicates"], report["kept_distinct"], report["rekeyed"]), (1, 0, 0))
        self.assertEqual(self.totals()[0], 1)
        self.assertEqual(self.one("SELECT output_tokens FROM telemetry_events"), 100)
        self.head_send(body)   # and a resend reaches this version: nothing to add
        self.assertEqual(self.head_ingest()["events"], 0)

    def test_a_tool_result_whose_arguments_the_two_writers_lay_out_differently_is_the_same_event(self):
        arguments = '{"command":"ls -la /work/project","description":"list the project folder and show every file in it with its size"}'
        body = codex_export(T0, "codex.tool_result", tool_name="shell", call_id="call-1", success="true", arguments=arguments, output="ok")
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 1)
        self.main_stores_masked(body, arguments='{"command":"ls -la [masked:path]","description":"[masked:secret]"}')
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_a_response_with_other_counters_is_another_request_however_it_was_masked(self):
        self.head_send(codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 100, "model": "model-a"}))
        self.head_ingest()
        other = codex_export(T0, **{"event.kind": "response.completed", "input_token_count": 200, "output_token_count": 40, "model": "model-a"})
        self.main_stores_masked(other, input_token_count="[masked:secret]", output_token_count="[masked:secret]")
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)


class LateHooks(Hooks):
    def line(self, prompt: str, at: float = 1796261361.25, **more) -> dict:
        base = {"v": 1, "session_id": "s-1", "cwd": "/work", "permission_mode": "default", "effort": "high", "masked": {}}
        return {**base, "at": at, "event": "UserPromptSubmit", "payload": {"prompt": prompt, "prompt_len": len(prompt)}, **more}

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def head_reads(self, *lines) -> None:
        self.write_spool(lines)
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], len(lines))

    def main_reads(self, *lines) -> int:
        folder = self.root / "hook-spool-main"
        folder.mkdir(exist_ok=True)
        with open(folder / "20261201.jsonl", "a") as handle:
            for line in lines:
                handle.write(json.dumps({**line, "received_at": 5.0}) + "\n")
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_hooks.ingest_spool(raw, folder, time.time())["events"]
        finally:
            raw.close()

    def test_two_prompts_at_one_moment_with_other_texts_stay_two_rows(self):
        self.head_reads(self.line("alpha text"))
        self.assertEqual(self.main_reads(self.line("beta text")), 1)   # the deployed writer's key holds the payload: a second row
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 2)
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"], report["kept_distinct"]), (0, 1, 0))
        self.assertEqual(sorted(json.loads(r["payload"])["prompt"] for r in self.rows("SELECT payload FROM hook_events")), ["alpha text", "beta text"])

    def test_the_same_prompt_the_deployed_writer_stores_again_is_removed(self):
        self.head_reads(self.line("alpha text"))
        self.assertEqual(self.main_reads(self.line("alpha text")), 1)
        report = self.repair()
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 1)

    def test_a_prompt_masking_changes_is_still_the_same_prompt_it_was(self):
        """The deployed writer stores the line as the hook script masked it; this version masks it again with its own rules on the way in. The payload of the late row is read
        the same way before it is compared, so a rule that has changed since does not keep a copy."""
        text = "please use api_key=aaaabbbbccccdddd1111 now"
        self.head_reads(self.line(text))
        self.assertNotIn("aaaabbbbccccdddd1111", self.one("SELECT payload FROM hook_events"))
        self.assertEqual(self.main_reads(self.line(text)), 1)   # the line as the script wrote it (unmasked here: it was written by an older script)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM hook_events"), 1)


if __name__ == "__main__":
    unittest.main()
