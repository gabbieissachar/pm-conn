"""Two messages of one text that belong to other prompts are two records, and a preview removes what a write removes (the twelfth Codex review, must-fix 2).

Two identical progress messages carried other prompt ids, one written under `prompt.id` and one under `prompt_id`: no attribute is held by both, so only the typed prompt column told them
apart, and the search of an untimed log by what it says ignored it. A fresh ingest kept one of the two; after the deployed reader wrote both, a preview counted two removals (each late row
was the other's twin) and a write removed one. Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry, upgrade  # noqa: E402
from test_identity_proof import Mixed, log_record  # noqa: E402
from test_telemetry_simultaneous import export  # noqa: E402

TEXT = "Progress: the parcel left the depot and is on its way to the harbour"


def progress(prompt_attribute: str, prompt: str, text: str = TEXT, **extra) -> dict:
    """An untimed log of <text> that belongs to the prompt <prompt>, the id written under the attribute <prompt_attribute>."""
    return export(log_record(text, at=None, input_tokens=7, cost_usd=0.5, **{prompt_attribute: prompt}, **extra))


class Identity(Mixed):
    def test_two_identical_messages_of_other_prompts_are_two_rows_on_first_delivery_and_a_resend_adds_nothing(self):
        one, two = progress("prompt.id", "prompt-1"), progress("prompt_id", "prompt-2")
        self.assertEqual(self.head_stores(one), 1)
        self.assertEqual(self.head_stores(two), 1, "another prompt is another record")
        self.assertEqual(self.head_stores(one), 0)
        self.assertEqual(self.head_stores(two), 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))
        self.assertEqual(sorted(r[0] for r in self.conn.execute("SELECT prompt_id FROM telemetry_events")), ["prompt-1", "prompt-2"])

    def test_two_calls_of_one_message_are_two_rows_too(self):
        one, two = progress("call_id", "call-1"), progress("tool_use_id", "call-2")
        self.assertEqual(self.head_stores(one), 1)
        self.assertEqual(self.head_stores(two), 1)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))

    def test_the_same_message_of_one_prompt_is_still_one_row_whoever_wrote_it(self):
        self.assertEqual(self.head_stores(progress("prompt.id", "prompt-1")), 1)
        self.assertEqual(self.head_stores(progress("prompt.id", "prompt-1")), 0)
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1")), 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))

    def test_a_preview_and_a_write_remove_nothing_of_two_rows_the_deployed_reader_wrote_for_other_prompts(self):
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1")), 1)
        self.assertEqual(self.main_stores(progress("prompt_id", "prompt-2")), 1)
        preview = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(preview["duplicates"], 0)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))


class OneSurvivor(Mixed):
    def test_of_two_late_rows_that_say_one_thing_one_stays_in_the_preview_and_in_the_write(self):
        """Each of two rows the deployed writer stored (they differ only in an attribute the other lacks, so its keys differ) was the other's twin: the preview removed both."""
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1", note_a="first")), 1)
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1", note_b="second")), 1)
        first, second = [r[0] for r in self.conn.execute("SELECT event_id FROM telemetry_events ORDER BY event_id")]
        preview = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(preview["duplicates"], 1)
        self.assertEqual(preview["removed_ids"]["telemetry_events"], {second}, "the row stored first stays")
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual([r[0] for r in self.conn.execute("SELECT event_id FROM telemetry_events")], [first])
        self.assertEqual(self.billed(), (7, 0.5))

    def test_a_late_row_that_a_settled_row_repeats_goes_whichever_order_they_were_stored(self):
        self.assertEqual(self.head_stores(progress("prompt.id", "prompt-1")), 1)
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1", note_a="first")), 1)
        self.assertEqual(self.main_stores(progress("prompt.id", "prompt-1", note_b="second")), 1)
        preview = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(preview["duplicates"], 2)
        self.assertEqual(self.repair()["duplicates"], 2)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))


if __name__ == "__main__":
    unittest.main()
