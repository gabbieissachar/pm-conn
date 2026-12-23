"""One identity rule for an ingest, a migration and a repair (the tenth Codex review, must-fix 1 to 3 and should-fix 2).

Before: the repair skipped long text and the hook's start kind when it asked whether two rows were one event, an ingest took a record with a sequence number (or a hook line) for a repeat
on its key alone, a replay could claim the row of another prompt, a stamp and `timeUnixNano` a nanosecond apart made one resend two rows, and a `log` message found through its masked key
suppressed any other event with that text. Now one rule (`sameness`, `telemetry.same_retained`, `hooks.same_line`) says two records are the same: what each retained says the same, a mark of
masking standing for the text it replaced; anything visible that differs makes two records and both stay. Every id, number and text is made up."""

from __future__ import annotations

import json
import sqlite3
import sys
import time
import unittest
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import db, hooks, outcomes, sameness, telemetry, upgrade  # noqa: E402
from test_repair_proof import codex_export  # noqa: E402
from test_telemetry_simultaneous import export, record  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

T0 = 1796261361000000000
NOTE_ONE = "Delivery note of the first request: the parcel goes to the side door of the depot, ring twice, leave nothing with the neighbours."
NOTE_TWO = "Delivery note of the second request: the parcel goes to the front desk of the depot, sign the sheet, keep a copy for the records."


def request(at: int = T0, tokens: int = 7, cost: float = 0.5, **extra) -> dict:
    return export(record(at, **{"event.sequence": 5}, model="model-a", input_tokens=tokens, output_tokens=0, cost_usd=cost, **extra))


class TheRule(unittest.TestCase):
    def test_a_mark_stands_for_the_text_it_replaced_and_other_differences_are_differences(self):
        same = sameness.same_text
        self.assertTrue(same("token=[masked:secret] more", "token=abc123 more"))
        self.assertTrue(same("token=abc123 more", "token=[masked:secret] more"))
        self.assertTrue(same("[masked:secret]", "anything at all"))
        self.assertTrue(same("head\n[... 40 characters cut ...]\ntail", "head and a long middle that was kept tail"))
        self.assertFalse(same("note one " * 20, "note two " * 20), "a long text that differs where no mark stands is another text")
        self.assertFalse(same("a [masked:secret] b", "a x c"))
        self.assertFalse(same("a [masked:secret] b", "b x a"))
        self.assertTrue(same("a [masked:token] b [masked:token] c", "a 1 b 2 c"))

    def test_two_json_documents_that_hold_one_value_are_one_text_however_they_are_laid_out(self):
        """The Opus review, should-fix 2: this version writes a document held in an attribute compactly and the deployed writer keeps the producer's text."""
        same = sameness.same_text
        self.assertTrue(same('{"cmd": "ls -la"}', '{"cmd":"ls -la"}'))
        self.assertTrue(same('{"cmd":"ls -la /work","n": 3}', '{ "n":3, "cmd" : "ls -la [masked:path]" }'))
        self.assertTrue(same('[1, 2, {"a": "b"}]', '[1,2,{"a":"b"}]'))
        self.assertFalse(same('{"cmd": "ls -la"}', '{"cmd":"ls -lh"}'))
        self.assertFalse(same('{"cmd": "ls"}', '{"cmd": "ls", "x": 1'), "text that is not a document is compared as text")
        self.assertFalse(same('{"n": 1}', '{"n": 2}'))

    def test_a_document_nested_deeper_than_ours_are_is_not_proved_the_same_and_costs_no_crash(self):
        """The automated security review: a value nested to the depth the parser allows made the comparison recurse without a bound."""
        deep = "[" * 900 + "]" * 900
        self.assertFalse(sameness.same_text(deep, deep.replace("[]", "[ ]")))
        nested = {}
        node = nested
        for _ in range(200):
            node["a"] = {}
            node = node["a"]
        self.assertFalse(sameness.same_json(nested, json.loads(json.dumps(nested))), "deeper than the bound: not proved")
        shallow = {"a": {"b": [1, {"c": 2}]}}
        self.assertTrue(sameness.same_json(shallow, json.loads(json.dumps(shallow))))

    def test_json_values_are_compared_by_key_item_and_number(self):
        self.assertTrue(sameness.same_attrs({"a": 1, "b": "x"}, {"a": 1, "c": "other"}), "a top-level attribute one side lacks is no difference")
        self.assertFalse(sameness.same_json({"a": 1, "b": "x"}, {"a": 1, "c": "other"}), "a document is compared whole (the twelfth round)")
        self.assertFalse(sameness.same_json({"a": 1}, {"a": 2}))
        self.assertTrue(sameness.same_json({"a": 1}, {"a": "[masked:secret]"}), "a value masked whole stands for any value")
        self.assertFalse(sameness.same_json({"a": [1, 2]}, {"a": [1, 2, 3]}))
        self.assertFalse(sameness.same_json({"a": True}, {"a": 1}))


class LateTelemetry(FromMain):
    def main_stores(self, body: dict) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time())
        finally:
            raw.close()

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def test_a_tool_result_whose_json_arguments_are_laid_out_with_spaces_is_the_row_that_is_there(self):
        """The Opus review, should-fix 2: with main's real writer 4 of 5 spaced Codex tool results stayed doubled after the repair (head compacts a document held in an attribute)."""
        for number, arguments in enumerate(('{"cmd": "ls -la", "cwd": "/work"}', '{"cmd":  "git status",\n "cwd": "/work"}', '[1, 2, {"a": "b"}]', '{"cmd": "ls", "args": ["-l", "-a"]}')):
            body = codex_export(T0 + number, "codex.tool_result", session=f"c-{number}", tool_name="shell", call_id=f"call-{number}", success="true", arguments=arguments, output="ok")
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 1)
            self.assertEqual(self.main_stores(body), 1)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 8)
        self.assertEqual(self.repair()["duplicates"], 4)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 4)

    def test_arguments_that_differ_in_a_value_stay_two_rows(self):
        self.head_send(codex_export(T0, "codex.tool_result", tool_name="shell", call_id="call-1", success="true", arguments='{"cmd": "ls -la"}', output="ok"))
        self.head_ingest()
        self.main_stores(codex_export(T0, "codex.tool_result", tool_name="shell", call_id="call-1", success="true", arguments='{"cmd": "ls -lh"}', output="ok"))
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 2)


class Ingest(FromMain):
    def count(self) -> int:
        return self.one("SELECT COUNT(*) FROM telemetry_events")

    def test_two_requests_of_one_moment_and_one_sequence_number_with_other_long_notes_are_two_rows(self):
        """The first sequence-5 request of the review: the notes were 120 characters and both survived masking; at head the second was taken for a repeat (53 tokens and $1.50, where main
        stored 60 and $2.00)."""
        self.assertGreater(len(NOTE_ONE), 80)
        one, two = request(**{"delivery.note": NOTE_ONE}), request(**{"delivery.note": NOTE_TWO})
        for body in (one, two):
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))
        for body in (two, one, two, one):   # every resend, in any order, is a row that is there
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_third_request_that_differs_only_in_its_note_takes_the_next_slot(self):
        bodies = [request(**{"delivery.note": f"note number {n} " + "x" * 90}) for n in range(5)]
        for body in bodies:
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 1)
        for body in bodies:
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.count(), 5)

    def test_a_request_a_writer_masks_differently_is_still_one_row(self):
        body = request(**{"delivery.note": NOTE_ONE})
        self.head_send(body)
        self.head_ingest()
        (event,) = telemetry.normalize_logs(body)
        event.pop("ekey", None)   # a line the deployed receiver wrote has no key of its own and holds the deployed writer's marks (a mark is a wildcard only against such a record: the thirteenth Opus review, S2)
        event["attrs"]["delivery.note"] = "Delivery note of the first request: the parcel goes to [masked:secret], ring twice, leave nothing with the neighbours."
        self.assertEqual(telemetry.insert_events(self.conn, [event], time.time()), 0)

    def test_the_slots_of_a_key_are_bounded_and_the_record_past_them_is_kept_under_an_overflow_key_and_counted(self):
        """The twelfth round (Codex should-fix 2): the record past the last slot was only counted, and the spool cursor moved on: it is kept now, under a key made of what it says."""
        for number in range(telemetry.FAMILY_LIMIT + 2):
            self.head_send(request(**{"delivery.note": f"note {number} " + "y" * 90}))
            self.head_ingest()
        self.assertEqual(self.count(), telemetry.FAMILY_LIMIT + 2)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_family_overflow'"), 2)


def hook_line(prompt: str | None = None, *, event: str = "UserPromptSubmit", at: float = 1796261361.25, **more) -> dict:
    base = {"v": 1, "session_id": "s-1", "cwd": "/work", "permission_mode": "default", "effort": "high", "masked": {}}
    payload = {"prompt": prompt, "prompt_len": len(prompt)} if prompt is not None else {}
    return {**base, "at": at, "event": event, "payload": payload, **more}


class HookLines(FromMain):
    def write_spool(self, name: str, lines) -> Path:
        folder = self.root / name
        folder.mkdir(exist_ok=True)
        with open(folder / "20261201.jsonl", "a") as handle:
            for line in lines:
                handle.write(json.dumps({**line, "received_at": 5.0}) + "\n")
        return folder

    def head_reads(self, *lines) -> int:
        return hooks.ingest_spool(self.conn, self.write_spool("hook-spool", lines), time.time())["events"]

    def main_reads(self, *lines) -> int:
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            return self.main_hooks.ingest_spool(raw, self.write_spool("hook-spool-main", lines), time.time())["events"]
        finally:
            raw.close()

    def repair(self) -> dict:
        with db.transaction(self.conn):
            return upgrade.repair_late_rows(self.conn)

    def rows_of(self) -> int:
        return self.one("SELECT COUNT(*) FROM hook_events")

    def test_two_prompts_of_one_moment_are_two_rows_on_ingest_and_each_resend_is_a_row_that_is_there(self):
        self.assertEqual(self.head_reads(hook_line("alpha text"), hook_line("beta text")), 2)
        self.assertEqual(self.rows_of(), 2)
        self.read_again_from_the_start()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)
        self.assertEqual(self.rows_of(), 2)

    def test_two_session_starts_of_one_moment_with_other_start_kinds_are_two_rows(self):
        """The second case of the review: two same-time `SessionStart` hooks with the sources `startup` and `resume`."""
        first, second = hook_line(event="SessionStart", source="startup"), hook_line(event="SessionStart", source="resume")
        self.assertEqual(self.head_reads(first, second), 2)
        self.assertEqual(sorted(r["source"] for r in self.rows("SELECT source FROM hook_events")), ["resume", "startup"])
        self.read_again_from_the_start()
        self.assertEqual(hooks.ingest_spool(self.conn, self.root / "hook-spool", time.time())["events"], 0)

    def test_the_repair_keeps_a_session_start_with_another_start_kind_and_a_prompt_with_another_text(self):
        self.head_reads(hook_line(event="SessionStart", source="startup"), hook_line("alpha text"))
        self.assertEqual(self.main_reads(hook_line(event="SessionStart", source="resume"), hook_line("beta text")), 2)
        report = self.repair()
        self.assertEqual((report["duplicates"], report["rekeyed"], report["kept_distinct"]), (0, 2, 0))
        self.assertEqual(self.rows_of(), 4)

    def test_the_repair_removes_the_line_the_deployed_writer_stores_again(self):
        self.head_reads(hook_line(event="SessionStart", source="startup"), hook_line("alpha text"))
        self.assertEqual(self.main_reads(hook_line(event="SessionStart", source="startup"), hook_line("alpha text")), 2)
        self.assertEqual(self.repair()["duplicates"], 2)
        self.assertEqual(self.rows_of(), 2)

    def test_a_tool_event_that_was_slimmed_is_the_line_it_was_made_from(self):
        """The second should-fix: after the arguments moved to `tool_io` a genuine resend of the PreToolUse line left two rows with empty payloads."""
        slim = hook_line(event="PreToolUse", tool_name="Bash", tool_use_id="t-1", duration_ms=None, hidden=False)
        self.head_reads(slim)
        full = hook_line(event="PreToolUse", tool_name="Bash", tool_use_id="t-1", duration_ms=None, hidden=False)
        full["payload"] = {"tool_input": '{"command":"ls"}', "tool_input_len": 16, "tool_input_cut": False}
        self.assertEqual(self.main_reads(full), 1)
        # the arguments moved to `tool_io` with the slimming: the call's row holds them (the twelfth round: a field only the dropped row holds goes with it only when `tool_io` holds it)
        self.conn.execute("INSERT INTO tool_io(source_id, session_id, tool_use_id, tool_name, args, args_len, result, result_len, masked, at) VALUES (1, 's-1', 't-1', 'Bash', ?, 16, NULL, 0, '{}', 1.0)",
                          ('{"command":"ls"}',))
        report = self.repair()
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.rows_of(), 1)

    def test_a_prompt_that_lacks_a_field_the_other_has_is_another_line(self):
        self.head_reads(hook_line("alpha text"))
        other = hook_line("alpha text")
        other["payload"]["extra_field"] = "present only here"
        self.main_reads(other)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual(self.rows_of(), 2)


class Migrated(FromMain):
    def migrated(self, *bodies: dict) -> None:
        """A store the deployed writer wrote `bodies` into, opened by this version."""
        for body in bodies:
            self.main_send(body)
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def count(self) -> int:
        return self.one("SELECT COUNT(*) FROM telemetry_events")


class AfterTheUpgrade(Migrated):
    def prompt_request(self, prompt: str, at: int, **extra) -> dict:
        return export(record(at, **{"prompt.id": prompt}, model="model-a", input_tokens=7, output_tokens=0, cost_usd=0.5, **extra))

    def replay_across_two_prompts(self, order: str) -> None:
        b = self.prompt_request("p-B", T0)
        a = [self.prompt_request("p-A", T0 + n) for n in (1, 2, 3)]
        self.migrated(b)
        sends = {"first": [b, *a], "last": [*a, b], "between": [a[0], b, a[1], a[2]]}[order]
        for body in sends:
            self.head_send(body)
            self.head_ingest()
        self.assertEqual(self.totals(), (4, 28, 2.0), order)
        for body in (b, *a):   # and now every one of them is a row that is there
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 0, order)
        self.assertEqual(self.totals(), (4, 28, 2.0), order)

    def test_the_replay_of_one_prompt_never_takes_the_row_of_another_when_it_arrives_first(self):
        """The second must-fix: one request migrated for prompt B, then its replay and three requests for prompt A (same session, same second, same counters): B last took A's time and reached
        five rows and $2.50."""
        self.replay_across_two_prompts("first")

    def test_and_when_it_arrives_last(self):
        self.replay_across_two_prompts("last")

    def test_and_when_it_arrives_between_them(self):
        self.replay_across_two_prompts("between")

    def test_a_stored_row_that_belongs_to_another_original_key_is_not_claimed_for_an_event(self):
        """`claim_unreached` is limited to the rows of the event's own original key: the same moment and the same counters are not enough."""
        self.migrated(self.prompt_request("p-B", T0))
        (event,) = telemetry.normalize_logs(self.prompt_request("p-A", T0 + 1))
        event = telemetry.sanitize_event(event)
        self.assertFalse(telemetry.claim_unreached(self.conn, "claude_code", "s-1", event["ekey"], event, str(T0 + 1)))
        self.assertIsNone(self.one("SELECT at_ns FROM telemetry_events"), "the row of prompt B was not given the time of a request for prompt A")

    def clocks(self) -> tuple[int, str]:
        """A time in nanoseconds on a whole microsecond and an ISO stamp a nanosecond after it: the two clocks of one record, equal as floats of seconds."""
        at = T0 + 123456000
        stamp = datetime.fromtimestamp(at // 10**9, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S") + ".123456001Z"
        self.assertEqual(outcomes.iso_epoch(stamp), at / 1e9, "the review's case: they round to the same float")
        self.assertNotEqual(telemetry.iso_nanos(stamp), str(at))
        return at, stamp

    def stamped(self, at: int, stamp: str, **extra) -> dict:
        return export(record(at, **{"event.timestamp": stamp}, model="model-a", input_tokens=7, output_tokens=0, cost_usd=0.5, **extra))

    def test_an_exact_resend_whose_stamp_and_time_come_from_two_clocks_is_one_row(self):
        """The second part of the second must-fix: $0.50 became $1.00 when the OTLP time and the ISO stamp differed by one nanosecond."""
        at, stamp = self.clocks()
        body = self.stamped(at, stamp)
        self.migrated(body)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.assertEqual(self.one("SELECT at_ns FROM telemetry_events"), str(at), "the row keeps the time of the record that is its resend")

    def test_two_requests_a_nanosecond_apart_that_carry_other_stamps_are_still_two(self):
        at, stamp = self.clocks()
        other_stamp = stamp.replace(".123456001Z", ".123456009Z")
        self.migrated(self.stamped(at, stamp))
        self.head_send(self.stamped(at + 1, other_stamp))
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 14, 1.0))

    def test_a_late_copy_of_such_a_record_is_removed(self):
        at, stamp = self.clocks()
        body = self.stamped(at, stamp)
        self.head_send(body)
        self.head_ingest()
        raw = sqlite3.connect(self.where.db, isolation_level=None)
        raw.row_factory = sqlite3.Row
        try:
            self.assertEqual(self.main_telemetry.insert_events(raw, self.main_telemetry.normalize_logs(body), time.time()), 1)
        finally:
            raw.close()
        with db.transaction(self.conn):
            report = upgrade.repair_late_rows(self.conn)
        self.assertEqual(report["duplicates"], 1)
        self.assertEqual(self.count(), 1)


def log_record(text: str, *, at: int | None = T0, tokens: int = 7, cost: float = 0.5, **extra) -> dict:
    values = {"event.name": "log", "session.id": "s-1", "log.body": text, "model": "model-a", "input_tokens": tokens, "output_tokens": 0, "cost_usd": cost, **extra}
    attributes = [{"key": k, "value": ({"stringValue": v} if isinstance(v, str) else {"doubleValue": v} if isinstance(v, float) else {"intValue": str(v)})} for k, v in values.items()]
    out = {"attributes": attributes}
    if at is not None:
        out["timeUnixNano"] = str(at)
    return out


WITH_EMAIL = "Sent the report to nobody@example.org just now."


class ExplicitLogs(Migrated):
    def test_another_event_with_the_same_masked_text_is_not_suppressed_by_a_migrated_log(self):
        """The third must-fix: a migrated 7-token log suppressed a later 18-token log with the same masked text (the store held $0.50 of $2.00)."""
        self.migrated(export(log_record(WITH_EMAIL)))
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(export(log_record(WITH_EMAIL, tokens=18, cost=1.5)))
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.totals(), (2, 25, 2.0))
        for body in (export(log_record(WITH_EMAIL)), export(log_record(WITH_EMAIL, tokens=18, cost=1.5))):
            self.head_send(body)
            self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (2, 25, 2.0))

    def test_an_untimed_log_with_other_attributes_the_deployed_writer_stored_is_one_row_when_it_is_sent_again(self):
        """The same must-fix: an unchanged untimed log with attributes beside its message doubled from 7 to 14 tokens: the fallback key was made from the message alone."""
        body = export(log_record(WITH_EMAIL, at=None, **{"extra.flag": "yes", "extra.count": 3}))
        self.migrated(body)
        self.assertEqual(self.totals(), (1, 7, 0.5))
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.totals(), (1, 7, 0.5))

    def test_a_timed_log_with_a_message_masking_does_not_change_is_still_one_row(self):
        body = export(log_record("Queue drained."))
        self.migrated(body)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.count(), 1)


if __name__ == "__main__":
    unittest.main()
