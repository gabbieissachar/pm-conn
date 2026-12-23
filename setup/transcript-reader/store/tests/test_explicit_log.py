"""A producer's own `log` event whose message masking changes is one row through the upgrade (the Opus review of round 9, nit 2).

The deployed writer stored the row with the message masked (an email address in it became a mark) and keyed it from that text; the upgrade gives the row the key this version makes from
the stored columns, which holds a digest of the masked message. An ingest keyed the same event from the message as the producer wrote it, so the resend of an event the deployed writer
had stored was a row of its own. When the key made from the raw message misses, the key made from the masked message is tried too (`telemetry.masked_body_key`). Every id and text is
made up."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from rstore import telemetry  # noqa: E402
from test_telemetry_precision import T0  # noqa: E402
from test_telemetry_simultaneous import export  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

STRING = lambda value: {"stringValue": value}   # noqa: E731


def message(text: str, at: int = T0, session: str = "s-1") -> dict:
    """An explicit `log` event: the producer named it `log` and put its message in `log.body`."""
    return {"timeUnixNano": str(at), "attributes": [{"key": "event.name", "value": STRING("log")}, {"key": "session.id", "value": STRING(session)}, {"key": "log.body", "value": STRING(text)}]}


WITH_EMAIL = "Sent the report to nobody@example.org just now."
PLAIN = "Queue drained."


class AfterTheUpgrade(FromMain):
    def migrated(self, *bodies: dict) -> None:
        for body in bodies:
            self.main_send(body)
        self.main_ingest()
        self.as_main_store()
        self.upgrade()

    def count(self) -> int:
        return self.one("SELECT COUNT(*) FROM telemetry_events")

    def test_a_message_with_an_email_the_deployed_writer_stored_is_the_row_that_is_there_when_it_is_sent_again(self):
        body = export(message(WITH_EMAIL))
        self.migrated(body)
        self.assertEqual(self.count(), 1)
        self.assertNotIn("nobody@example.org", self.one("SELECT attrs FROM telemetry_events"), "the deployed writer stored it masked")
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.count(), 1)

    def test_and_so_when_the_spool_the_deployed_receiver_wrote_is_read_again(self):
        self.migrated(export(message(WITH_EMAIL)))
        self.read_again_from_the_start()
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.count(), 1)

    def test_a_message_masking_does_not_change_still_works_as_before(self):
        body = export(message(PLAIN))
        self.migrated(body)
        self.head_send(body)
        self.assertEqual(self.head_ingest()["events"], 0)
        self.assertEqual(self.count(), 1)

    def test_another_message_at_the_same_moment_is_another_row(self):
        self.migrated(export(message(WITH_EMAIL)))
        self.head_send(export(message("Sent the report to someone@example.org later.")))
        self.assertEqual(self.head_ingest()["events"], 1, "(it masks to another text: the key made from it is another key)")
        self.head_send(export(message(PLAIN)))
        self.assertEqual(self.head_ingest()["events"], 1)
        self.assertEqual(self.count(), 3)


class ThisVersionOnly(FromMain):
    def test_an_event_this_version_stored_is_one_row_however_often_it_is_sent(self):
        body = export(message(WITH_EMAIL))
        for _ in range(3):
            self.head_send(body)
            self.head_ingest()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events"), 1)

    def test_the_key_made_from_the_masked_message_is_none_for_an_event_that_is_not_a_message(self):
        (event,) = telemetry.normalize_logs(export(message(WITH_EMAIL)))
        self.assertIsNotNone(telemetry.masked_body_key(event))
        self.assertNotEqual(telemetry.masked_body_key(event), event["ekey"], "masking changed the message: the two keys differ")
        (plain,) = telemetry.normalize_logs(export(message(PLAIN)))
        self.assertEqual(telemetry.masked_body_key(plain), plain["ekey"])
        self.assertIsNone(telemetry.masked_body_key({"name": "api_request", "attrs": {"log.body": "x"}}))
        self.assertIsNone(telemetry.masked_body_key({"name": "log", "attrs": {}}))


if __name__ == "__main__":
    unittest.main()
