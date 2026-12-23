"""A record is told from another session's by the digest of the whole session id (the thirteenth Codex review, must-fix 3).

Two sessions whose ids differ only where the 200-character display cap cuts share the display form their rows hold. The same untimed progress message from the second session was found
by what it says and counted as the first session's row: an ingest added nothing, and forgetting the first session then left the second none of its events. The comparison now holds the
owner digest of a stored row and of an incoming event (a row the deployed writer stored holds the id whole and no digest: it is told by that id), in an ingest, in the overflow and the twin
searches and in the repair. Every id, number and text is made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import capture, forget, upgrade  # noqa: E402
from test_forget_identity import ONE, TWO  # noqa: E402
from test_identity_proof import Mixed, log_record  # noqa: E402
from test_telemetry_simultaneous import export  # noqa: E402

TEXT = "Progress: the crate was lifted onto the quay and the manifest was signed"


def progress(session: str, attribute: str = "session.id", text: str = TEXT) -> dict:
    """An untimed progress message of <session>, the id written under the attribute <attribute>."""
    made = log_record(text, at=None, input_tokens=7, cost_usd=0.5)
    for item in made["attributes"]:
        if item["key"] == "session.id":
            item["key"], item["value"] = attribute, {"stringValue": session}
    return export(made)


class Ingest(Mixed):
    def test_the_same_untimed_message_of_a_second_session_is_its_own_row_and_a_forget_of_the_first_keeps_it(self):
        self.assertEqual(capture.display_id(ONE), capture.display_id(TWO))
        self.assertEqual(self.main_stores(progress(ONE)), 1)   # the deployed writer's row, found by what it says once the store is migrated
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.rows(), 1)
        self.assertEqual(self.head_stores(progress(TWO, "conversation.id")), 1, "another session, whatever the text says")
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))
        self.assertEqual(self.head_stores(progress(ONE)), 0, "a resend of either adds nothing")
        self.assertEqual(self.head_stores(progress(TWO, "conversation.id")), 0)
        forget.forget(self.conn, ONE, vacuum=False)
        self.assertEqual([r[0] for r in self.conn.execute("SELECT session_digest FROM telemetry_events")], [capture.owner_digest(TWO)])
        self.assertEqual(self.billed(), (7, 0.5))


class Repair(Mixed):
    def test_a_late_row_of_a_second_session_is_not_the_twin_of_the_first_sessions_row(self):
        self.assertEqual(self.head_stores(progress(ONE)), 1)
        self.assertEqual(self.main_stores(progress(TWO, "conversation.id")), 1)   # the deployed writer stores the id whole and no digest
        preview = upgrade.repair_late_rows(self.conn, dry_run=True)
        self.assertEqual(preview["duplicates"], 0)
        self.assertEqual(self.repair()["duplicates"], 0)
        self.assertEqual((self.rows(), self.billed()), (2, (14, 1.0)))
        self.assertEqual(sorted(r[0] for r in self.conn.execute("SELECT session_digest FROM telemetry_events")), sorted([capture.owner_digest(ONE), capture.owner_digest(TWO)]))

    def test_a_late_row_of_the_same_session_is_still_the_row_again(self):
        self.assertEqual(self.head_stores(progress(ONE)), 1)
        self.assertEqual(self.main_stores(progress(ONE)), 1)
        self.assertEqual(upgrade.repair_late_rows(self.conn, dry_run=True)["duplicates"], 1)
        self.assertEqual(self.repair()["duplicates"], 1)
        self.assertEqual((self.rows(), self.billed()), (1, (7, 0.5)))


if __name__ == "__main__":
    unittest.main()
