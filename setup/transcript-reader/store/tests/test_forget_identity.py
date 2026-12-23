"""The identity a forgotten session is told by (the sixth review, must-fix 2).

A telemetry row's `session_id` column is masked and cut at 200 characters like any other text, so two sessions whose ids differ only in the part the cut removes hold one value
there. Forgetting one deleted both rows and the tombstone then suppressed the other session's next event. Each telemetry row and each tombstone now carries a digest of the whole id
the harness gave (`session_digest`, `forgotten.digest`), the receiver makes it before anything is masked and carries it through the spool, and `forget` and both spool readers tell
sessions apart by it. A row stored before the digest existed is digested from the id it holds when that is the id the harness gave; one that holds only a display form is counted as
unattributable and is removed, with a count in the report, by the display form alone. Every id here is made up."""

from __future__ import annotations

import json
import sys
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from base import StoreCase  # noqa: E402
from rstore import capture, config, db, forget, hooks, telemetry, upgrade  # noqa: E402
from test_telemetry import one_event_body, post  # noqa: E402
from test_upgrade_keys import FromMain  # noqa: E402

NOW = 1796284800.0
# Two session ids that differ only in the middle, which the 200-character display cap removes: one display form, two sessions.
ONE = "session-" + "a" * 140 + "-ONE-" + "b" * 140 + "-tail"
TWO = "session-" + "a" * 140 + "-TWO-" + "b" * 140 + "-tail"
OTHER = "5e5510a1-0000-4000-8000-0000000000aa"


def event(session: str, sequence: int) -> dict:
    return one_event_body("claude_code.api_request", session, **{"event.sequence": sequence, "input_tokens": 4, "output_tokens": 3, "cost_usd": 0.5})


class Colliding(StoreCase):
    def setUp(self):
        super().setUp()
        self.spool = telemetry.Spool(self.root / "otel-spool")
        self.receiver = telemetry.Receiver(self.spool, 0, max_body=400_000).start()
        self.addCleanup(self.receiver.stop)

    def send(self, session: str, sequence: int) -> None:
        self.assertEqual(post(self.receiver.port, "/v1/logs", json.dumps(event(session, sequence)).encode())[0], 200)

    def ingest(self) -> dict:
        return telemetry.ingest_spool(self.conn, self.root / "otel-spool", time.time())

    def sessions(self) -> list[tuple]:
        return [(r["session_digest"], r["sequence"]) for r in self.rows("SELECT session_digest, sequence FROM telemetry_events ORDER BY event_id")]

    def test_the_two_ids_really_share_a_display_form_and_have_two_digests(self):
        self.assertEqual(capture.display_id(ONE), capture.display_id(TWO))
        self.assertNotEqual(ONE, TWO)
        self.assertNotEqual(capture.owner_digest(ONE), capture.owner_digest(TWO))
        self.send(ONE, 1)
        self.send(TWO, 1)
        self.assertEqual(self.ingest()["events"], 2)
        self.assertEqual(self.one("SELECT COUNT(DISTINCT session_id) FROM telemetry_events"), 1)   # one display value
        self.assertEqual({r[0] for r in self.sessions()}, {capture.owner_digest(ONE), capture.owner_digest(TWO)})

    def test_forgetting_one_keeps_the_other_sessions_existing_events(self):
        self.send(ONE, 1)
        self.send(TWO, 2)
        self.ingest()
        report = forget.forget(self.conn, ONE, vacuum=False)
        self.assertEqual(report["forgotten"], [ONE])
        self.assertEqual(report["telemetry_by_display_id"], 0)
        self.assertEqual(self.sessions(), [(capture.owner_digest(TWO), 2)])

    def test_and_its_future_events(self):
        self.send(ONE, 1)
        self.send(TWO, 2)
        self.ingest()
        forget.forget(self.conn, ONE, vacuum=False)
        self.send(TWO, 3)   # the other session goes on
        self.send(ONE, 4)   # the forgotten one is not taken back
        result = self.ingest()
        self.assertEqual(result["events"], 1)
        self.assertEqual(self.sessions(), [(capture.owner_digest(TWO), 2), (capture.owner_digest(TWO), 3)])
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'otel_forgotten'"), 1)

    def test_the_tombstone_holds_the_digest_and_a_line_is_told_by_it_alone(self):
        forget.forget(self.conn, ONE, vacuum=False)
        self.assertEqual(self.one("SELECT digest FROM forgotten WHERE session_id = ?", ONE), capture.owner_digest(ONE))
        marks = capture.forgotten_marks(self.conn)
        line = {"session_id": capture.display_id(ONE), "session_digest": capture.owner_digest(TWO)}
        self.assertFalse(marks.covers(line))
        self.assertTrue(marks.covers({**line, "session_digest": capture.owner_digest(ONE)}))

    def test_a_hook_line_holds_the_id_itself_and_is_skipped_by_it(self):
        forget.forget(self.conn, OTHER, vacuum=False)
        marks = capture.forgotten_marks(self.conn)
        self.assertTrue(marks.covers({"session_id": OTHER}))
        self.assertFalse(marks.covers({"session_id": "5e5510a1-0000-4000-8000-0000000000bb"}))
        self.assertFalse(marks.covers({"session_id": ""}))

    def test_a_tombstone_written_without_a_digest_still_holds(self):
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES (?, 1)", (OTHER,))
        self.assertTrue(capture.forgotten_marks(self.conn).covers({"session_id": OTHER}))
        self.assertTrue(capture.forgotten_marks(self.conn).covers({"session_id": "x", "session_digest": capture.owner_digest(OTHER)}))

    def test_the_digest_is_a_digest_and_the_id_is_not_in_it(self):
        self.send(ONE, 1)
        self.ingest()
        (digest,) = [r[0] for r in self.sessions()]
        self.assertRegex(digest, r"^[0-9a-f]{32}$")
        self.assertNotIn("ONE", digest)


class StoredBeforeTheDigest(FromMain):
    """Rows the deployed writer stored hold the whole id it was given; level 8 digests them from it."""

    def test_the_deployed_rows_are_digested_from_the_whole_id_and_forgetting_one_keeps_the_other(self):
        self.main_send(event(ONE, 1))
        self.main_send(event(TWO, 2))
        self.assertEqual(self.main_ingest()["events"], 2)
        self.assertEqual({r["session_id"] for r in self.rows("SELECT session_id FROM telemetry_events")}, {ONE, TWO})   # the deployed writer stored the id whole
        self.as_main_store()
        self.upgrade()
        self.assertEqual({r["session_digest"] for r in self.rows("SELECT session_digest FROM telemetry_events")}, {capture.owner_digest(ONE), capture.owner_digest(TWO)})
        self.assertIsNone(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'digest_unattributed:telemetry_events'"))
        forget.forget(self.conn, ONE, vacuum=False)
        self.assertEqual(self.rows("SELECT session_id, session_digest FROM telemetry_events"), [{"session_id": capture.display_id(TWO), "session_digest": capture.owner_digest(TWO)}])

    def test_a_line_the_deployed_receiver_wrote_for_the_forgotten_session_is_skipped_and_the_other_is_kept(self):
        self.main_send(event(ONE, 1))
        self.main_send(event(TWO, 2))
        self.main_ingest()
        self.as_main_store()
        self.upgrade()
        forget.forget(self.conn, ONE, vacuum=False)
        self.read_again_from_the_start()
        self.head_ingest()
        self.assertEqual([r["sequence"] for r in self.rows("SELECT sequence FROM telemetry_events")], [2])

    def test_existing_tombstones_get_their_digest(self):
        self.conn.execute("INSERT INTO forgotten(session_id, at) VALUES (?, 1)", (OTHER,))
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT digest FROM forgotten WHERE session_id = ?", OTHER), capture.owner_digest(OTHER))

    def test_rows_that_hold_only_a_display_form_have_no_provable_owner_and_forget_says_how_many_it_removed_on_that_evidence(self):
        form = capture.display_id(ONE)
        self.assertTrue(capture.is_shown_form(form))
        for sequence in (1, 2):   # what an earlier build of this version stored: the display form, no digest (the two sessions are indistinguishable)
            self.conn.execute("INSERT INTO telemetry_events(source, session_id, event_name, at, received_at, sequence, attrs, resource, masked, ekey) "
                              "VALUES ('claude_code', ?, 'api_request', ?, 1.0, ?, '{}', '{}', '{}', ?)", (form, float(sequence), sequence, f"k{sequence}"))
        self.as_main_store()
        self.upgrade()
        self.assertEqual(self.one("SELECT COUNT(*) FROM telemetry_events WHERE session_digest IS NULL"), 2)
        self.assertEqual(self.one("SELECT count FROM counters WHERE name = 'capture' AND key = 'digest_unattributed:telemetry_events'"), 2)
        report = forget.forget(self.conn, ONE, vacuum=False)
        self.assertEqual((report["telemetry_by_display_id"], self.one("SELECT COUNT(*) FROM telemetry_events")), (2, 0))


class TheColumns(StoreCase):
    def test_the_level_adds_the_columns_once_and_a_second_run_changes_nothing(self):
        columns = [r[1] for r in self.conn.execute("PRAGMA table_info(telemetry_events)")]
        self.assertEqual(columns.count("session_digest"), 1)
        self.assertIn("digest", [r[1] for r in self.conn.execute("PRAGMA table_info(forgotten)")])
        with db.transaction(self.conn):
            report = upgrade.session_digests(self.conn)
        self.assertEqual(report, {"digested": 0, "session_ids_rewritten": 0, "unattributed": 0, "late_rows": {table: {"rekeyed": 0, "moved_aside": 0, "kept_distinct": 0, "removed": 0} for table in ("telemetry_events", "hook_events")}})


if __name__ == "__main__":
    unittest.main()
